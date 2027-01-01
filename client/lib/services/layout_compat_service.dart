import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/layout_config.dart';
import '../utils/talker.dart';
import 'community_service.dart';

const String kLayoutDisplayModePrefsKey = 'layout_display_mode_v1';

enum TfCommunityDisplayMode { auto, compat, site }

/// 社区级兼容模式服务（P2.4）：
/// - 按社区 key 本地持久化三态偏好（auto / compat / site），换账号不丢
/// - 维护会话级临时选择与“每社区每布局版本仅提示一次”去重状态
/// - 提供纯函数构建兼容模式布局与提取聊天详情消息面板样式区块
class LayoutCompatService extends ChangeNotifier {
  LayoutCompatService._();

  static final LayoutCompatService instance = LayoutCompatService._();

  Future<SharedPreferences> Function() _prefsProvider =
      SharedPreferences.getInstance;
  final Map<String, TfCommunityDisplayMode> _modes = {};
  final Map<String, bool> _sessionChoices = {};
  final Set<String> _prompted = {};
  bool _initialized = false;
  int _loadGeneration = 0;

  bool get initialized => _initialized;

  @visibleForTesting
  void configureForTest({
    Future<SharedPreferences> Function()? prefsProvider,
  }) {
    if (prefsProvider != null) {
      _prefsProvider = prefsProvider;
    }
  }

  @visibleForTesting
  void resetForTest() {
    _loadGeneration++;
    _prefsProvider = SharedPreferences.getInstance;
    _modes.clear();
    _sessionChoices.clear();
    _prompted.clear();
    _initialized = false;
    notifyListeners();
  }

  String _resolveKey(String? communityKey) {
    if (communityKey != null && communityKey.isNotEmpty) {
      return communityKey;
    }
    return CommunityService.instance.activeKey ?? '';
  }

  Future<void> init() async {
    final generation = ++_loadGeneration;
    try {
      final prefs = await _prefsProvider();
      if (generation != _loadGeneration) return;
      _modes.clear();
      final raw = prefs.getString(kLayoutDisplayModePrefsKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            final key = entry.key.toString();
            if (key.isEmpty) continue;
            _modes[key] = _parseMode(entry.value);
          }
        }
      }
    } catch (e) {
      if (generation != _loadGeneration) return;
      talker.warning(
        'LayoutCompatService failed to load display mode preferences',
        e,
      );
      _modes.clear();
    }
    _initialized = true;
    notifyListeners();
  }

  TfCommunityDisplayMode modeFor(String communityKey) {
    final key = _resolveKey(communityKey);
    if (key.isEmpty) return TfCommunityDisplayMode.auto;
    return _modes[key] ?? TfCommunityDisplayMode.auto;
  }

  Future<void> setMode(
    String communityKey,
    TfCommunityDisplayMode mode,
  ) async {
    final key = _resolveKey(communityKey);
    if (key.isEmpty) return;
    _loadGeneration++;
    _modes[key] = mode;
    _sessionChoices.remove(key);
    notifyListeners();
    try {
      final prefs = await _prefsProvider();
      await prefs.setString(
        kLayoutDisplayModePrefsKey,
        jsonEncode({
          for (final entry in _modes.entries) entry.key: entry.value.name,
        }),
      );
    } catch (e) {
      talker.warning(
        'LayoutCompatService failed to persist display mode preference',
        e,
      );
    }
  }

  /// 会话级临时选择（未勾选“记住此社区的选择”时使用）。
  void setSessionChoice(String communityKey, {required bool useCompat}) {
    final key = _resolveKey(communityKey);
    if (key.isEmpty) return;
    if (_sessionChoices[key] == useCompat) return;
    _sessionChoices[key] = useCompat;
    notifyListeners();
  }

  /// 清空本次会话内的临时兼容模式选择。
  void clearSessionOverrides() {
    if (_sessionChoices.isEmpty) return;
    _sessionChoices.clear();
    notifyListeners();
  }

  String _promptKey(String communityKey, int version) =>
      '${_resolveKey(communityKey)}|$version';

  bool hasPrompted(String communityKey, int version) =>
      _prompted.contains(_promptKey(communityKey, version));

  void markPrompted(String communityKey, int version) {
    _prompted.add(_promptKey(communityKey, version));
  }

  /// 计算当前是否启用兼容模式：
  /// - `compat` 恒 true
  /// - `site` 恒 false
  /// - `auto` 看会话临时选择，默认 false（绝不未经用户同意强切）
  bool isCompatActiveFor(String? communityKey) {
    final key = _resolveKey(communityKey);
    if (key.isEmpty) return false;
    return switch (modeFor(key)) {
      TfCommunityDisplayMode.compat => true,
      TfCommunityDisplayMode.site => false,
      TfCommunityDisplayMode.auto => _sessionChoices[key] ?? false,
    };
  }

  TfLayoutConfig resolveEffectiveConfig(
    TfLayoutConfig raw, {
    String? communityKey,
  }) {
    if (isCompatActiveFor(communityKey)) {
      return tfBuildCompatLayoutConfig(raw);
    }
    return raw;
  }

  static TfCommunityDisplayMode _parseMode(dynamic raw) {
    return switch (raw) {
      'compat' => TfCommunityDisplayMode.compat,
      'site' => TfCommunityDisplayMode.site,
      _ => TfCommunityDisplayMode.auto,
    };
  }
}

/// 纯函数：由原始布局配置派生兼容模式布局。
///
/// - 保留：schema、styles、icons、background、shell.home、shell.nav
/// - 调整：shell.appBar.mode 强制为 'pinned'（保留其余字段）；
///   清空自定义 pages，回落客户端内置默认布局。
TfLayoutConfig tfBuildCompatLayoutConfig(TfLayoutConfig raw) {
  final appBar = TfAppBarConfig(
    mode: 'pinned',
    height: raw.shell.appBar.height,
    opacity: raw.shell.appBar.opacity,
    blur: raw.shell.appBar.blur,
    border: raw.shell.appBar.border,
    items: raw.shell.appBar.items,
    hiddenItems: raw.shell.appBar.hiddenItems,
  );
  final shell = TfShellConfig(
    home: raw.shell.home,
    nav: raw.shell.nav,
    appBar: appBar,
  );
  return TfLayoutConfig(
    schema: raw.schema,
    shell: shell,
    background: raw.background,
    styles: raw.styles,
    icons: raw.icons,
    pages: const {},
  );
}

/// 纯函数：从原始 chat_detail 页面布局的 main 槽位中提取 message_panel 区块，
/// 供兼容模式下继续保留站点的消息变体与气泡样式。
TfLayoutBlock? tfExtractMessagePanelBlock(
  TfLayoutConfig raw,
  TfLayoutSize size,
) {
  final mainSlot = raw.pageLayout('chat_detail', size)?.slots['main'];
  if (mainSlot == null) return null;
  for (final block in mainSlot.blocks) {
    if (block.type == 'message_panel') return block;
  }
  return null;
}
