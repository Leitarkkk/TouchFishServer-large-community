import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/layout_config.dart';
import '../models/server_info.dart';
import '../utils/talker.dart';
import 'api/tf_api_client.dart';
import 'auth_state.dart';
import 'community_service.dart';

typedef TfLayoutFetcher = Future<TfClientLayoutResponse> Function(String? etag);
typedef TfPreferencesProvider = Future<SharedPreferences> Function();

/// 客户端布局配置服务（P1.3）：
/// - 启动时先读本地缓存（缓存优先渲染，不等待网络）
/// - 刷新时带 ETag / 版本比对
/// - 非法值、配置缺失、断网时回落内置布局，不崩溃
class LayoutConfigService extends ChangeNotifier {
  LayoutConfigService({
    TfLayoutFetcher? fetcher,
    TfPreferencesProvider? preferences,
    String cacheKey = defaultCacheKey,
  }) : _fetcher =
           fetcher ??
           ((etag) => TfApiClient.instance.fetchClientLayout(etag: etag)),
       _preferences = preferences ?? SharedPreferences.getInstance,
       _cacheKey = cacheKey;

  static const String defaultCacheKey = 'client_layout_cache_v1';
  static final LayoutConfigService instance = LayoutConfigService();

  final TfLayoutFetcher _fetcher;
  final TfPreferencesProvider _preferences;
  String _cacheKey;

  TfLayoutConfig _config = TfLayoutConfig.builtIn;
  TfLayoutConfig? _draftConfig;
  bool _draftPreviewEnabled = false;
  int _draftGeneration = 0;
  int _version = 0;
  String? _etag;
  bool _initialized = false;
  int _refreshGeneration = 0;
  String? _serverKey;

  // 不做 HTTPS 探测：离线也要能在首帧前核对缓存归属。
  static String? _selectedServerKey(SharedPreferences prefs) {
    // The saved origin owns its own namespace after migration. Keep the old
    // selection format for pre-migration caches, never for a different origin.
    ServerInfo? server;
    if (prefs.containsKey('communities_v1')) {
      server = CommunityService.instance.active?.server;
    } else {
      final servers = prefs.getStringList('serversV2');
      final index = prefs.getInt('selectedServerIndex') ?? 0;
      if (servers != null && index >= 0 && index < servers.length) {
        server = ServerInfo.fromJson(jsonDecode(servers[index]));
      }
    }
    if (server == null) return null;
    return jsonEncode([server.address, server.apiPort, server.useHttps]);
  }

  TfLayoutConfig get config =>
      (_draftPreviewEnabled && _draftConfig != null) ? _draftConfig! : _config;
  TfLayoutConfig get publishedConfig => _config;
  TfLayoutConfig? get draftConfig => _draftConfig;
  bool get draftPreviewEnabled => _draftPreviewEnabled;
  int get version => _version;
  String? get etag => _etag;
  bool get initialized => _initialized;

  /// 是否已应用过服务端布局（含缓存）。
  bool get hasRemoteLayout => _version > 0;

  bool get schemaCompatible => config.isSchemaCompatible;

  /// 开启服务端布局草稿预览（仅 root 可调用默认 loader）。
  /// 返回 true 表示已成功加载草稿并开启预览，否则返回 false 且不抛异常。
  Future<bool> enableDraftPreview({
    Future<Map<String, dynamic>?> Function()? loader,
  }) async {
    final generation = ++_draftGeneration;
    try {
      final Map<String, dynamic>? raw;
      if (loader != null) {
        raw = await loader();
      } else {
        final auth = AuthState.instance;
        final uid = auth.uid;
        if (auth.currentUser?.isRoot != true || uid == null) {
          return false;
        }
        raw = await TfApiClient.instance.fetchLayoutDraft(uid, auth.password);
      }
      if (generation != _draftGeneration) return false;
      if (raw == null || raw.isEmpty) return false;
      _draftConfig = TfLayoutConfig.fromJson(raw);
      _draftPreviewEnabled = true;
      notifyListeners();
      return true;
    } catch (e) {
      talker.warning('LayoutConfigService enableDraftPreview failed', e);
      return false;
    }
  }

  /// 关闭草稿预览并清空内存中的草稿配置。
  void disableDraftPreview() {
    _draftGeneration++;
    if (!_draftPreviewEnabled && _draftConfig == null) return;
    _draftPreviewEnabled = false;
    _draftConfig = null;
    notifyListeners();
  }

  /// 启动时调用：从本地缓存恢复布局。任何损坏都静默回落内置布局。
  Future<void> init({String? prefix}) async {
    if (prefix != null) _cacheKey = '$prefix$defaultCacheKey';
    final generation = ++_refreshGeneration;
    _serverKey = null;
    _config = TfLayoutConfig.builtIn;
    _version = 0;
    _etag = null;
    try {
      final prefs = await _preferences();
      if (generation != _refreshGeneration) return;
      _serverKey = _selectedServerKey(prefs);
      final raw = prefs.getString(_cacheKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        // A pre-M2 snapshot had no server stamp. Only the original migration
        // owner can still read the unprefixed slot; never import a different
        // explicit stamp, or reuse this exception for a new/pinned origin.
        final legacyOwner = prefix == '' && CommunityService.instance.active != null;
        if (decoded is Map &&
            (decoded['server'] == _serverKey ||
                (legacyOwner && !decoded.containsKey('server')))) {
          final map = Map<String, dynamic>.from(decoded);
          final cachedVersion = map['version'] is int
              ? map['version'] as int
              : 0;
          final cachedEtag = map['etag'] is String
              ? map['etag'] as String
              : null;
          final rawLayout = map['layout'];
          if (rawLayout is Map) {
            _config = TfLayoutConfig.fromJson(
              Map<String, dynamic>.from(rawLayout),
            );
            _version = cachedVersion;
            _etag = cachedEtag;
          } else {
            _config = TfLayoutConfig.builtIn;
            _version = cachedVersion;
            _etag = null;
          }
        }
      }
    } catch (e) {
      if (generation != _refreshGeneration) return;
      talker.warning(
        'LayoutConfigService failed to read cache; using built-in layout',
        e,
      );
      _config = TfLayoutConfig.builtIn;
      _version = 0;
      _etag = null;
    }
    _initialized = true;
    notifyListeners();
  }

  /// Clears the active in-memory layout back to built-in defaults (e.g. before
  /// login or after logout) without wiping the persisted per-community cache.
  void clearToBuiltIn() {
    _refreshGeneration++;
    _draftGeneration++;
    final hadDraft = _draftPreviewEnabled || _draftConfig != null;
    _draftPreviewEnabled = false;
    _draftConfig = null;
    if (!hadDraft &&
        _config == TfLayoutConfig.builtIn &&
        _version == 0 &&
        _etag == null) {
      return;
    }
    _config = TfLayoutConfig.builtIn;
    _version = 0;
    _etag = null;
    notifyListeners();
  }

  /// 切换或编辑当前服务器后调用：丢弃上一台服务器的布局、版本与 ETag，
  /// 清理缓存并立刻向新服务器拉取；旧服务器的在途响应会被丢弃。
  Future<void> switchServer() async {
    final generation = ++_refreshGeneration;
    _draftGeneration++;
    _draftPreviewEnabled = false;
    _draftConfig = null;
    _serverKey = null;
    _config = TfLayoutConfig.builtIn;
    _version = 0;
    _etag = null;
    notifyListeners();
    try {
      final prefs = await _preferences();
      if (generation != _refreshGeneration) return;
      _serverKey = _selectedServerKey(prefs);
      await prefs.remove(_cacheKey);
    } catch (e) {
      talker.warning('LayoutConfigService failed to clear cache', e);
    }
    if (generation == _refreshGeneration) await refresh();
  }

  /// 拉取服务端布局。失败/断网时保持当前布局。
  ///
  /// 收到 200 即说明 ETag 已变化，以服务端响应为准：服务端删除布局、重置配置或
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
      // 缺失的布局也属于新响应，不能复用上一个响应体的校验标签。
      var config = TfLayoutConfig.fromJson(payload['layout']);
      final outerSchema = payload['schema'];
      if (outerSchema is int && outerSchema > config.schema) {
        config = config.copyWith(schema: outerSchema);
      }
      _config = config;
      _version = serverVersion ?? (_version > 0 ? _version : 1);
      _etag = result.etag;
      notifyListeners();
      await _persist();
    } catch (e) {
      if (generation != _refreshGeneration) return;
      talker.warning(
        'LayoutConfigService refresh failed; keeping current layout',
        e,
      );
    }
  }

  Future<void> _persist() async {
    final generation = _refreshGeneration;
    try {
      final prefs = await _preferences();
      if (generation != _refreshGeneration) return;
      if (!hasRemoteLayout || _serverKey != _selectedServerKey(prefs)) return;
      await prefs.setString(
        _cacheKey,
        jsonEncode({
          'server': _serverKey,
          'version': _version,
          'etag': _etag,
          'layout': _config.toJson(),
        }),
      );
    } catch (e) {
      talker.warning('LayoutConfigService failed to persist cache', e);
    }
  }
}
