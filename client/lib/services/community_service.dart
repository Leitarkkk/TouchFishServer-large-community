import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../constants/app_constants.dart';
import '../models/server_info.dart';
import 'api/tf_api_client.dart';
import 'api/tf_crypto.dart';
import 'app_notification_service.dart';
import 'auth_state.dart';
import 'background_permission_service.dart';
import 'community_connections.dart';
import 'community_inbox.dart';
import 'chat_data_service.dart';
import 'chat_ws_service.dart';
import 'domain_trust_service.dart';
import 'external_auth_service.dart';
import 'feature_flags.dart';
import 'file_cache_service.dart';
import 'layout_compat_service.dart';
import '../widgets/layout/slot_renderer.dart';
import '../widgets/layout/tf_layout_icon.dart';
import 'layout_config_service.dart';
import 'layout_image_loader.dart';
import 'local_message_store.dart';
import 'media_proxy_service.dart';
import 'secure_credentials.dart';
import 'server_branding_service.dart';
import 'theme_config_service.dart';

/// A community is an origin, never its mutable list position or display name.
class Community {
  final String key;
  final ServerInfo server;
  String get name => server.displayName;
  String get baseUrl => key;

  final String? code;
  final String? publicKey;
  final String? _pin;
  bool get locked => (_pin != null || code != null) && publicKey == null;

  Community._(this.key, this.server, {this.code, this.publicKey, String? pin})
    : _pin = pin;

  Map<String, dynamic> toJson() => {
    ...server.toJson(),
    'code': ?code,
    'pin': ?_pin,
  };

  static Future<Community> _load(Map<String, dynamic> data) async {
    final item = Community.fromServer(ServerInfo.fromJson(data));
    final pin = data['pin'] as String?;
    final code = data['code'] as String?;
    if (pin == null && code == null) return item;
    if (pin != null && pin.startsWith('community_pin_')) {
      final raw = await SecureCredentials.instance.read(pin);
      if (raw != null) {
        try {
          final saved = jsonDecode(raw);
          if (saved['key'] == item.key && saved['code'] == code) {
            final pem = saved['publicKey'] as String;
            TfCrypto.parseRsaPublicKey(pem);
            return Community._(
              item.key,
              item.server,
              code: code,
              pin: pin,
              publicKey: pem,
            );
          }
        } catch (_) {
          // A corrupt or mismatched pin must never become an unpinned session.
        }
      }
    }
    return Community._(item.key, item.server, code: code, pin: pin);
  }

  factory Community.fromServer(ServerInfo server) {
    final scheme = server.useHttps ? 'https' : 'http';
    final port = server.apiPort.isEmpty
        ? '${AppConstants.defaultApiPort}'
        : server.apiPort;
    final address = server.address;
    if (address.isEmpty ||
        RegExp(r'[\s@/\\?#%]').hasMatch(address) ||
        !RegExp(r'^\d+$').hasMatch(port)) {
      throw const FormatException('Invalid server address');
    }
    final key = normalize('$scheme://$address:$port');
    return Community._(key, server);
  }

  static String normalize(String url) {
    if (!RegExp(
      r'^https?://(?:[a-zA-Z0-9.-]+|\[[\da-fA-F:.]+\])(?::\d+)?/?$',
      caseSensitive: false,
    ).hasMatch(url)) {
      throw const FormatException('Invalid HTTP(S) origin');
    }
    final uri = Uri.parse(url);
    if (!{'https', 'http'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        RegExp(r'[\s@\\%]').hasMatch(url) ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.port < 1 ||
        uri.port > 65535 ||
        (uri.path.isNotEmpty && uri.path != '/')) {
      throw const FormatException('Expected HTTP(S) origin');
    }
    return uri.origin;
  }

  factory Community.direct(String url, {String? name}) {
    final key = normalize(url);
    final uri = Uri.parse(key);
    return Community._(
      key,
      ServerInfo(
        displayName: name ?? uri.authority,
        address: uri.host.contains(':') ? '[${uri.host}]' : uri.host,
        apiPort: '${uri.port}',
        tcpPort: '',
        useHttps: uri.scheme == 'https',
        tryWss: uri.scheme == 'https',
      ),
    );
  }
}

class CommunityCredentials {
  final int uid;
  final String? username, token, refreshToken, password;
  CommunityCredentials(
    this.uid,
    this.username,
    this.token,
    this.refreshToken,
    this.password,
  );
}

class CommunityService extends ChangeNotifier {
  CommunityService._();
  static final instance = CommunityService._();
  final _background = CommunityConnections(
    (notice) => unawaited(AppNotificationService.instance.present(notice)),
  );
  static const _index = 'communities_v1';
  SharedPreferences? _prefs;
  List<Community> _items = const [];
  String? _activeKey;
  String? _legacyOwner;
  List<Community> get communities => _items;
  String? get activeKey => _activeKey;
  bool get initialized => _prefs != null;
  Community? get active => _items.where((e) => e.key == _activeKey).firstOrNull;

  // Logical migration: bind the old credential slot to ONE immutable URI. Do not
  // copy secrets, move databases, or overwrite the recoverable serversV2 list.
  String prefixFor(String key) {
    final pin = _items.where((item) => item.key == key).firstOrNull?._pin;
    if (pin != null) return '${pin}_';
    return key == _legacyOwner
        ? ''
        : 'community_${base64Url.encode(utf8.encode(key))}_';
  }

  Future<void>? _initializing;
  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    if (_initializing != null) return _initializing;
    if (identical(prefs, _prefs)) return;
    return _initializing ??= reload().whenComplete(() => _initializing = null);
  }

  // Keep metadata snapshots atomic across overlapping UI and notification
  // actions. A failed mutation must not poison subsequent operations.
  Future<void>? _pending;
  Future<T> _serialize<T>(Future<T> Function() task) async {
    final previous = _pending;
    final complete = Completer<void>();
    _pending = complete.future;
    try {
      if (previous != null) await previous;
      return await task();
    } finally {
      if (_pending == complete.future) _pending = null;
      complete.complete();
    }
  }

  Future<void> reload() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_index);
    if (raw != null) {
      try {
        final data = jsonDecode(raw) as Map<String, dynamic>;
        final items = await Future.wait([
          for (final item in data['servers'] as List) Community._load(item),
        ]);
        if (items.map((e) => e.key).toSet().length != items.length ||
            (items.isNotEmpty && data['active'] == null)) {
          throw const FormatException();
        }
        await _publish(prefs, items, data['active'], data['legacyOwner']);
      } on Object {
        // Do not silently fall back to serversV2: it no longer owns this
        // installation's session. Keep an intact copy before any future add.
        if (!prefs.containsKey('${_index}_recovery')) {
          await prefs.setString('${_index}_recovery', raw);
        }
        await _publish(prefs, [], null, null);
      }
      return;
    }
    final servers = prefs.getStringList('serversV2') ?? [];
    final older = prefs.getStringList('servers') ?? [];
    final rows = servers.isNotEmpty ? servers : older;
    final selected = prefs.getInt('selectedServerIndex') ?? 0;
    final unique = <String, Community>{};
    Community? owner;
    if (rows.isEmpty) {
      owner = Community.fromServer(
        ServerInfo(
          displayName: AppConstants.defaultServerDisplayName,
          address: AppConstants.defaultServerAddress,
          apiPort: '${AppConstants.defaultApiPort}',
          tcpPort: '${AppConstants.defaultTcpPort}',
          useHttps: AppConstants.defaultUseHttps,
        ),
      );
      unique[owner.key] = owner;
    }
    for (final (i, row) in rows.indexed) {
      late final Community item;
      try {
        item = servers.isNotEmpty
            ? Community.fromServer(ServerInfo.fromJson(jsonDecode(row)))
            : row.contains('://')
            ? Community.direct(row)
            : Community.fromServer(
                ServerInfo(
                  displayName: row,
                  address: row,
                  apiPort: '',
                  tcpPort: '',
                ),
              );
      } on Object {
        // Keep the untouched list for repair; never assign a bad row's secrets
        // to a neighbour merely because parsing shifted the selected index.
        continue;
      }
      unique[item.key] = item;
      if (i == selected) owner = item;
      await _migrateAliases(prefs, item);
    }
    if (owner == null) {
      await _publish(prefs, unique.values.toList(), null, null);
      return;
    }
    unique[owner.key] = owner;
    await _commit(prefs, unique.values.toList(), owner.key, owner.key);
  }

  // The native database already normalizes its URI. Older draft, room and web
  // stores used the raw API string, including host case and explicit :443/:80.
  // Copy first, never overwrite a newer value; commit the index last so an IO
  // interruption can retry without losing the pre-upgrade data.
  Future<void> _migrateAliases(SharedPreferences prefs, Community item) async {
    final server = item.server;
    final port = server.apiPort.isEmpty
        ? '${AppConstants.defaultApiPort}'
        : server.apiPort;
    final raw =
        '${server.useHttps ? 'https' : 'http'}://${server.address}:$port';
    if (raw == item.key) return;
    String encode(String value) => base64Url.encode(utf8.encode(value));
    for (final name in prefs.getKeys()) {
      String? target;
      if (_draftMatches(name, raw)) {
        final match = _draftPattern.firstMatch(name)!;
        final scope = utf8.decode(base64Url.decode(match[1]!));
        target = name.replaceFirst(
          match[1]!,
          encode('${item.key}${scope.substring(raw.length)}'),
        );
      } else if (name.startsWith('chat_room_prefs_${encode(raw)}:') ||
          const [
            'messages',
            'sync_mid',
            'sync_seq',
            'sync_enabled',
          ].any((kind) => name.startsWith('touchfish_$kind/${encode(raw)}/'))) {
        target = name.replaceFirst(encode(raw), encode(item.key));
      }
      if (target == null || prefs.containsKey(target)) continue;
      final ok = switch (prefs.get(name)) {
        String value => await prefs.setString(target, value),
        int value => await prefs.setInt(target, value),
        bool value => await prefs.setBool(target, value),
        _ => false,
      };
      if (!ok) throw StateError('Could not copy community data');
    }
  }

  Future<void> _commit(
    SharedPreferences prefs,
    List<Community> items,
    String? key,
    String? owner,
  ) async {
    final encoded = jsonEncode({
      'active': key,
      'legacyOwner': owner,
      'servers': [for (final item in items) item.toJson()],
    });
    if (!await prefs.setString(_index, encoded)) {
      await prefs.reload();
      throw StateError('Cannot persist communities');
    }
    final retired = _items
        .where(
          (old) =>
              old._pin != null &&
              !old.locked &&
              !items.any((next) => next._pin == old._pin),
        )
        .toList();
    await _publish(prefs, items, key, owner);
    // Only retire a secure pin after the replacement registry is durable.
    for (final old in retired) {
      await SecureCredentials.instance.delete(old._pin!);
    }
  }

  Future<void> _publish(
    SharedPreferences prefs,
    List<Community> items,
    String? key,
    String? owner,
  ) async {
    final selected = items.where((item) => item.key == key).firstOrNull;
    final changed =
        _activeKey != key ||
        !identical(prefs, _prefs) ||
        active?._pin != selected?._pin ||
        active?.locked != selected?.locked;
    if (key != null && !items.any((e) => e.key == key)) {
      throw const FormatException('Missing community');
    }
    _prefs = prefs;
    _items = List.unmodifiable(items);
    _activeKey = key;
    _legacyOwner = owner;
    CommunityInbox.instance
      ..activeId = selected?.key
      ..activeLabel = selected?.name;
    if (!changed) return;
    TfApiClient.instance.invalidateCache();
    ExternalAuthService.instance.clear();
    LayoutCompatService.instance.clearSessionOverrides();
    LayoutImageLoader.instance.clearCache();
    TfLayoutIcon.clearCache();
    TfSlotRenderer.clearFrameCache();
    await ServerBrandingService.instance.reset();
    final prefix = key == null ? 'no_community_' : prefixFor(key);
    FileCacheService.selectCommunity(key ?? '');
    await Future.wait([
      MediaProxyService.instance.selectCommunity(key ?? ''),
      ThemeConfigService.instance.init(prefix: prefix),
      LayoutConfigService.instance.init(prefix: prefix),
      FeatureFlags.instance.init(prefix: prefix),
    ]);
  }

  Future<CommunityCredentials?> credentialsFor(String key) async {
    await init();
    if (!_items.any((e) => e.key == key && !e.locked)) return null;
    final prefix = prefixFor(key);
    final prefs = _prefs!;
    final uid = prefs.getInt('${prefix}auth_uid');
    if (uid == null) return null;
    Future<String?> secret(String name) async {
      final storageKey = '$prefix$name';
      final plain = prefs.getString(storageKey);
      if (plain != null && plain.isNotEmpty) return plain;
      return SecureCredentials.instance.read(storageKey);
    }

    final token = await secret('auth_token');
    final password = await secret('auth_password');
    final refreshToken = await secret('auth_refresh_token');
    if ((token == null && password == null) ||
        !_items.any((e) => e.key == key && !e.locked) ||
        prefixFor(key) != prefix ||
        prefs.getInt('${prefix}auth_uid') != uid) {
      return null;
    }
    return CommunityCredentials(
      uid,
      prefs.getString('${prefix}auth_username'),
      token,
      refreshToken,
      password,
    );
  }

  bool _switching = false;
  bool get switching => _switching;

  Future<Community> addDirect(String url, {String? name}) async =>
      (await save(Community.direct(url, name: name)))!;

  /// The directory signature authorizes a proposal, not a silent replacement.
  /// Even a key-only change gets a fresh credential namespace. A direct add
  /// cannot downgrade an existing directory membership to an unpinned one.
  Future<Community?> save(
    Community item, {
    String? code,
    String? publicKey,
    Community? editing,
    Future<bool> Function(Community old, Community next)? confirmChange,
  }) => _serialize(() async {
    await init();
    if (_switching) throw StateError('Switch in progress');
    final known = _items.where((e) => e.key == item.key).firstOrNull;
    final byCode = code == null
        ? null
        : _items.where((e) => e.code == code).firstOrNull;
    final old = editing ?? byCode ?? known;
    if (old != null && !_items.contains(old)) throw StateError('Stale edit');
    if (known != null && known != old) {
      throw StateError('Origin already joined');
    }
    if (old?.locked == true) throw StateError('Unreadable pin');
    if (old != null && editing == null && code == null && publicKey == null) {
      return old;
    }
    if (old?.code != null && old!.code != code) {
      throw StateError('Pinned directory entry');
    }
    if (code != null && publicKey == null) {
      throw const FormatException('Missing key');
    }
    final pem = publicKey == null ? null : TfCrypto.normalizePem(publicKey);
    if (pem != null) TfCrypto.parseRsaPublicKey(pem);
    final changed =
        old != null &&
        (old.key != item.key || old.publicKey != pem || old.code != code);
    if (changed) {
      final accepted = await confirmChange?.call(
        old,
        Community._(item.key, item.server, code: code, publicKey: pem),
      );
      if (accepted != true) return null;
      if (!_items.contains(old) || _switching) {
        throw StateError('Stale confirmation');
      }
    }
    var pin = old?._pin;
    if (pem != null && (old == null || changed)) {
      pin = 'community_pin_${base64Url.encode(TfCrypto.generateIv())}';
      final record = jsonEncode({
        'key': item.key,
        'code': code,
        'publicKey': pem,
      });
      final secure = SecureCredentials.instance;
      if (!await secure.write(pin, record) ||
          await secure.read(pin) != record) {
        throw StateError('Secure storage required for pins');
      }
    } else if (publicKey == null) {
      pin = null;
    }
    final next = Community._(
      item.key,
      item.server,
      code: code,
      publicKey: pem,
      pin: pin,
    );
    final updated = [
      for (final e in _items) e == old ? next : e,
      if (old == null) next,
    ];
    if (_activeKey == null) {
      await _activate(updated, next.key, removeKey: changed ? old.key : null);
    } else if (changed && old.key == _activeKey) {
      await _activate(updated, next.key, removeKey: old.key);
    } else {
      if (changed) await _purge(old.key);
      await _commit(
        _prefs!,
        updated,
        _activeKey ?? next.key,
        changed && old.key == _legacyOwner ? null : _legacyOwner,
      );
      notifyListeners();
    }
    return next;
  });

  /// Switching is not logout: retain the old credentials, detach live state,
  /// then load only the destination slot. False also covers an offline target.
  Future<bool> switchTo(String key) => _serialize(() async {
    await init();
    if (_switching || !_items.any((e) => e.key == key)) return false;
    if (_items.any((e) => e.key == key && e.locked)) {
      await reload();
      if (_items.any((e) => e.key == key && e.locked)) {
        throw StateError('Unreadable pin');
      }
    }
    final auth = AuthState.instance;
    if (key == _activeKey && auth.isLoggedIn) return true;
    return _activate(_items, key);
  });

  /// Resolve a tap inside the same queue as edits and switches. Never switch
  /// first and discover afterwards that the recipient is no longer known.
  Future<bool> openRecipient(String key, int uid) => _serialize(() async {
    await init();
    final auth = AuthState.instance;
    if (key != _activeKey) {
      final saved = await credentialsFor(key);
      if (saved == null || saved.uid != uid) return false;
      if (!await _activate(_items, key)) return false;
    }
    return key == _activeKey &&
        active?.locked == false &&
        auth.isLoggedIn &&
        auth.uid == uid;
  });

  Future<void> remove(String key) => _serialize(() async {
    await init();
    final remaining = _items.where((e) => e.key != key).toList();
    if (remaining.length == _items.length) return;
    if (_switching) throw StateError('Switch in progress');
    if (_activeKey == key) {
      await _activate(remaining, remaining.firstOrNull?.key, removeKey: key);
    } else {
      await _purge(key);
      await _commit(
        _prefs!,
        remaining,
        _activeKey,
        _legacyOwner == key ? null : _legacyOwner,
      );
      notifyListeners();
    }
  });

  Future<void> _purge(String key) async {
    _background.remove(key);
    final prefs = _prefs!;
    final prefix = prefixFor(key);
    final item = _items.firstWhere((e) => e.key == key);
    // Do not delete a different record's credentials if a pin reference was
    // copied between rows in a damaged registry.
    if (_items.any(
      (e) => e.key != key && item._pin != null && e._pin == item._pin,
    )) {
      throw StateError('Conflicting pin reference');
    }
    await AuthState.clearStoredCredentials(prefs, prefix);
    await prefs.remove('$prefix${ThemeConfigService.defaultCacheKey}');
    await prefs.remove('$prefix${LayoutConfigService.defaultCacheKey}');
    await prefs.remove('$prefix${FeatureFlags.cacheKey}');
    for (final name in prefs.getKeys()) {
      if (_belongsToCommunity(name, key)) {
        await prefs.remove(name);
      }
    }
    await LocalMessageStore.instance.removeCommunity(key);
    await FileCacheService.removeCommunity(key);
    await MediaProxyService.instance.removeCommunity(key);
  }

  // Include the pre-migration aliases retained for recovery. Match an exact
  // origin, not an encoded prefix that could also name another community.
  static final _roomPattern = RegExp(
    r'^(?:chat_room_prefs_|touchfish_(?:messages|sync_mid|sync_seq|sync_enabled)/)([a-zA-Z0-9=_-]+)[:/]',
  );
  static bool _belongsToCommunity(String name, String key) {
    final draft = _draftPattern.firstMatch(name);
    final match = draft ?? _roomPattern.firstMatch(name);
    if (match == null) return false;
    try {
      var origin = utf8.decode(base64Url.decode(match[1]!));
      if (draft != null) {
        final split = origin.lastIndexOf(':');
        if (split < 0 || int.tryParse(origin.substring(split + 1)) == null) {
          return false;
        }
        origin = origin.substring(0, split);
      }
      return Community.normalize(origin) == key;
    } on FormatException {
      return false;
    }
  }

  static final _draftPattern = RegExp(
    r'^touchfish_(?:draft|draftmeta|ack)_([a-zA-Z0-9=\-]+)_',
  );
  static bool _draftMatches(String name, String key) {
    final match = _draftPattern.firstMatch(name);
    if (match == null) return false;
    try {
      final scope = utf8.decode(base64Url.decode(match[1]!));
      return scope.startsWith('$key:') &&
          int.tryParse(scope.substring(key.length + 1)) != null;
    } on FormatException {
      return false;
    }
  }

  Future<bool> _activate(
    List<Community> items,
    String? key, {
    String? removeKey,
  }) async {
    final auth = AuthState.instance;
    final previous = active;
    final session = auth.isLoggedIn
        ? ChatWsService.instance.authenticatedSession
        : null;
    _switching = true;
    notifyListeners();
    try {
      if (key != null) _background.remove(key);
      await BackgroundPermissionService.instance.clearBackgroundServiceConfig();
      await auth.detachCommunity();
      await ChatWsService.instance.disconnect();
      await ChatDataService.instance.reset();
      if (removeKey != null) await _purge(removeKey);
      await _commit(
        _prefs!,
        items,
        key,
        _legacyOwner == removeKey ? null : _legacyOwner,
      );
      if (previous != null &&
          session != null &&
          previous.key != key &&
          previous.key != removeKey &&
          items.contains(previous)) {
        unawaited(_background.keep(previous.key, previous.name, session));
      }
      if (key == null || active!.locked) return false;
      await auth.init();
      DomainTrustService.instance.refreshServerHost();
      final restored =
          auth.rememberedUid != null && await auth.restoreSavedSession();
      if (restored) {
        unawaited(ThemeConfigService.instance.refresh());
        unawaited(LayoutConfigService.instance.refresh());
      } else {
        // Keep neutral built-in styling until the user authenticates.
        ThemeConfigService.instance.clearToBuiltIn();
        LayoutConfigService.instance.clearToBuiltIn();
      }
      unawaited(ServerBrandingService.instance.refresh());
      return restored;
    } finally {
      _switching = false;
      notifyListeners();
    }
  }
}
