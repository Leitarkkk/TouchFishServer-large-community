import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/theme_config.dart';
import '../utils/talker.dart';
import 'api/tf_api_client.dart';

typedef TfThemeFetcher = Future<TfClientThemeResponse> Function(String? etag);
typedef TfPreferencesProvider = Future<SharedPreferences> Function();

/// 客户端主题配置服务（TOU-34）：
/// - 启动时先读本地缓存（缓存优先渲染，不等待网络）
/// - 刷新时带 ETag / 版本比对
/// - 非法值、配置缺失、断网时回落内置主题，不崩溃
class ThemeConfigService extends ChangeNotifier {
  ThemeConfigService({
    TfThemeFetcher? fetcher,
    TfPreferencesProvider? preferences,
    String cacheKey = defaultCacheKey,
  }) : _fetcher =
           fetcher ??
           ((etag) => TfApiClient.instance.fetchClientTheme(etag: etag)),
       _preferences = preferences ?? SharedPreferences.getInstance,
       _cacheKey = cacheKey;

  static const String defaultCacheKey = 'client_theme_cache_v1';
  static final ThemeConfigService instance = ThemeConfigService();

  final TfThemeFetcher _fetcher;
  final TfPreferencesProvider _preferences;
  final String _cacheKey;

  TfThemeConfig _config = TfThemeConfig.builtIn;
  int _version = 0;
  String? _etag;
  bool _initialized = false;
  int _refreshGeneration = 0;

  TfThemeConfig get config => _config;
  int get version => _version;
  String? get etag => _etag;
  bool get initialized => _initialized;

  /// 是否已应用过服务端主题（含缓存）。
  bool get hasRemoteTheme => _version > 0;

  /// 启动时调用：从本地缓存恢复主题。任何损坏都静默回落内置主题。
  Future<void> init() async {
    try {
      final prefs = await _preferences();
      final raw = prefs.getString(_cacheKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final map = Map<String, dynamic>.from(decoded);
          final cachedVersion = map['version'] is int
              ? map['version'] as int
              : 0;
          final cachedEtag = map['etag'] is String
              ? map['etag'] as String
              : null;
          final rawTheme = map['theme'];
          if (rawTheme is Map) {
            _config = TfThemeConfig.fromJson(
              Map<String, dynamic>.from(rawTheme),
            );
            _version = cachedVersion;
            _etag = cachedEtag;
          } else {
            _config = TfThemeConfig.builtIn;
            _version = cachedVersion;
            _etag = null;
          }
        }
      }
    } catch (e) {
      talker.warning(
        'ThemeConfigService failed to read cache; using built-in theme',
        e,
      );
      _config = TfThemeConfig.builtIn;
      _version = 0;
      _etag = null;
    }
    _initialized = true;
    notifyListeners();
  }

  /// 切换或编辑当前服务器后调用：丢弃上一台服务器的主题、版本与 ETag，
  /// 清理缓存并立刻向新服务器拉取；旧服务器的在途响应会被丢弃。
  Future<void> switchServer() async {
    _refreshGeneration++;
    _config = TfThemeConfig.builtIn;
    _version = 0;
    _etag = null;
    notifyListeners();
    try {
      final prefs = await _preferences();
      await prefs.remove(_cacheKey);
    } catch (e) {
      talker.warning('ThemeConfigService failed to clear cache', e);
    }
    await refresh();
  }

  /// 拉取服务端主题。失败/断网时保持当前主题。
  ///
  /// 收到 200 即说明 ETag 已变化，以服务端响应为准：服务端删除主题、重置配置或
  /// 从备份恢复导致版本号回退时也要生效，不能因为本地版本号更大而永远拒绝。
  /// 并发刷新用 generation 丢弃旧请求的迟到响应。
  Future<void> refresh() async {
    final generation = ++_refreshGeneration;
    try {
      final result = await _fetcher(_etag);
      if (generation != _refreshGeneration) return;
      if (result.notModified) {
        final newEtag = result.etag;
        if (newEtag != null && newEtag != _etag) {
          _etag = newEtag;
          await _persist();
          if (generation != _refreshGeneration) return;
        }
        return;
      }
      if (!result.isOk || result.payload == null) {
        return;
      }
      final payload = result.payload!;
      final serverVersion = payload['version'] is int
          ? payload['version'] as int
          : null;
      final rawTheme = payload['theme'];
      if (rawTheme is! Map) {
        // 服务端配置被删除/缺失：回落内置主题，而不是保留坏状态或崩溃
        _config = TfThemeConfig.builtIn;
        _version = serverVersion ?? (_version > 0 ? _version : 1);
        _etag = result.etag;
        await _persist();
        if (generation != _refreshGeneration) return;
        notifyListeners();
        return;
      }
      final parsed = TfThemeConfig.fromJson(
        Map<String, dynamic>.from(rawTheme),
      );
      _config = parsed;
      _version = serverVersion ?? (_version > 0 ? _version : 1);
      _etag = result.etag ?? _etag;
      await _persist();
      if (generation != _refreshGeneration) return;
      notifyListeners();
    } catch (e) {
      if (generation != _refreshGeneration) return;
      talker.warning(
        'ThemeConfigService refresh failed; keeping current theme',
        e,
      );
    }
  }

  Future<void> _persist() async {
    try {
      final prefs = await _preferences();
      await prefs.setString(
        _cacheKey,
        jsonEncode({
          'version': _version,
          'etag': _etag,
          'theme': _config.toJson(),
        }),
      );
    } catch (e) {
      talker.warning('ThemeConfigService failed to persist cache', e);
    }
  }
}
