import 'dart:collection';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../models/theme_config.dart';
import '../theme/theme_mapper.dart';

const int kLayoutImageMaxBytes = 5 * 1024 * 1024;
const Duration kLayoutImageTimeout = Duration(seconds: 10);
const int kLayoutImageMaxRedirects = 3;

/// Returns true only when [bytes] starts with a PNG / JPEG / WebP / GIF
/// magic header. Callers must never trust the HTTP `Content-Type`.
bool isValidLayoutImageBytes(Uint8List bytes) {
  bool starts(List<int> signature, {int offset = 0}) {
    if (bytes.length < offset + signature.length) return false;
    for (var i = 0; i < signature.length; i++) {
      if (bytes[offset + i] != signature[i]) return false;
    }
    return true;
  }

  if (starts(const [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])) {
    return true;
  }
  if (starts(const [0xff, 0xd8, 0xff])) return true;
  if (starts(const [0x47, 0x49, 0x46, 0x38, 0x37, 0x61]) ||
      starts(const [0x47, 0x49, 0x46, 0x38, 0x39, 0x61])) {
    return true;
  }
  if (starts(const [0x52, 0x49, 0x46, 0x46]) &&
      starts(const [0x57, 0x45, 0x42, 0x50], offset: 8)) {
    return true;
  }
  return false;
}

/// Safely loads external and same-origin layout images (backgrounds / frames).
///
/// * Validates URLs with [isValidThemeUrl] and resolves relative paths against
///   a supplied base URL.
/// * Rejects credentials, internal/private hosts, and cross-origin redirects
///   to them. Same-origin redirects of relative assets on the configured server
///   are allowed so localhost/LAN deployments keep working.
/// * Note: DNS rebinding cannot be prevented here without low-level socket IP
///   pinning (not available on Web or via the standard `package:http` client).
/// * Never sends cookies or auth headers.
/// * Enforces a 5 MB body limit and 10 s timeout, validates magic bytes only.
/// * Returns null on every failure instead of throwing.
/// * Caches successful loads in memory by absolute URL with LRU bounds.
class LayoutImageLoader {
  LayoutImageLoader({
    http.Client? client,
    Duration timeout = kLayoutImageTimeout,
    int maxBytes = kLayoutImageMaxBytes,
    int maxRedirects = kLayoutImageMaxRedirects,
    int maxCacheEntries = 64,
    int maxCacheBytes = 32 * 1024 * 1024,
  }) : _client = client,
       _timeout = timeout,
       _maxBytes = maxBytes,
       _maxRedirects = maxRedirects,
       _maxCacheEntries = maxCacheEntries,
       _maxCacheBytes = maxCacheBytes;

  static final LayoutImageLoader instance = LayoutImageLoader();

  final http.Client? _client;
  final Duration _timeout;
  final int _maxBytes;
  final int _maxRedirects;
  final int _maxCacheEntries;
  final int _maxCacheBytes;
  final LinkedHashMap<String, Uint8List> _cache =
      LinkedHashMap<String, Uint8List>();
  int _cacheBytes = 0;

  /// Loads the image at [url]. Relative URLs (starting with `/`) are resolved
  /// against [baseUrl]. Returns null on any failure and never throws.
  Future<Uint8List?> load(String url, {String? baseUrl}) async {
    try {
      final trimmed = url.trim();
      final allowSameOriginLocal = trimmed.startsWith('/');
      final uri = _resolveInitialUri(trimmed, baseUrl);
      if (uri == null) return null;
      final key = uri.toString();
      final cached = _cacheGet(key);
      if (cached != null) return cached;
      final bytes = await _fetch(
        uri,
        allowSameOriginLocal: allowSameOriginLocal,
      );
      if (bytes == null) return null;
      _cachePut(key, bytes);
      return bytes;
    } catch (_) {
      return null;
    }
  }

  /// Drops all cached image bytes.
  void clearCache() {
    _cache.clear();
    _cacheBytes = 0;
  }

  Future<Uint8List?> _fetch(
    Uri initial, {
    bool allowSameOriginLocal = false,
  }) async {
    final client = _client ?? http.Client();
    try {
      return await _fetchWithRedirects(
        client,
        initial,
        allowSameOriginLocal: allowSameOriginLocal,
      ).timeout(_timeout);
    } finally {
      if (_client == null) client.close();
    }
  }

  Future<Uint8List?> _fetchWithRedirects(
    http.Client client,
    Uri initial, {
    bool allowSameOriginLocal = false,
  }) async {
    var current = initial;
    var redirects = 0;
    while (true) {
      final request = http.Request('GET', current)
        ..followRedirects = false
        ..headers['Accept'] = 'image/png, image/jpeg, image/webp, image/gif';
      final response = await client.send(request);
      final status = response.statusCode;
      if (_isRedirectStatus(status)) {
        final location = _readHeader(response.headers, 'location');
        await _discard(response);
        if (redirects >= _maxRedirects) return null;
        final next = _resolveRedirect(
          current,
          location,
          originRoot: allowSameOriginLocal ? initial : null,
        );
        if (next == null) return null;
        redirects++;
        current = next;
        continue;
      }
      if (status < 200 || status >= 300) {
        await _discard(response);
        return null;
      }
      final headerLength = _readHeader(response.headers, 'content-length');
      if (headerLength != null) {
        final length = int.tryParse(headerLength.trim());
        if (length == null || length < 0 || length > _maxBytes) {
          await _discard(response);
          return null;
        }
      }
      if (response.contentLength != null &&
          response.contentLength! > _maxBytes) {
        await _discard(response);
        return null;
      }
      final bytes = await _readLimitedBody(response);
      if (bytes == null) return null;
      if (!isValidLayoutImageBytes(bytes)) return null;
      return bytes;
    }
  }

  Future<Uint8List?> _readLimitedBody(http.StreamedResponse response) async {
    final builder = BytesBuilder(copy: false);
    try {
      await for (final chunk in response.stream) {
        if (builder.length + chunk.length > _maxBytes) return null;
        builder.add(chunk);
      }
    } catch (_) {
      return null;
    }
    return builder.takeBytes();
  }

  Future<void> _discard(http.StreamedResponse response) async {
    try {
      await response.stream.listen((_) {}).cancel();
    } catch (_) {}
  }

  Uri? _resolveInitialUri(String url, String? baseUrl) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return null;
    if (!isValidThemeUrl(trimmed)) return null;
    if (trimmed.startsWith('/')) {
      final candidate = tfResolveThemeAssetUrl(trimmed, baseUrl);
      if (candidate.isEmpty) return null;
      if (!isValidThemeUrl(candidate)) return null;
      final Uri uri;
      try {
        uri = Uri.parse(candidate);
      } catch (_) {
        return null;
      }
      // Same-origin relative assets (e.g. /res/frames/gilded@2x.png) belong to
      // the configured TouchFish server itself, which may run on localhost/LAN.
      // Redirects and external absolute URLs still go through _isBlockedHost.
      if (!uri.hasScheme || (uri.scheme != 'http' && uri.scheme != 'https')) {
        return null;
      }
      if (!uri.hasAuthority || uri.host.isEmpty) return null;
      if (uri.userInfo.isNotEmpty || uri.authority.contains('@')) return null;
      return uri;
    }
    final Uri uri;
    try {
      uri = Uri.parse(trimmed);
    } catch (_) {
      return null;
    }
    return _validateAbsoluteHttpUri(uri);
  }

  Uri? _resolveRedirect(Uri current, String? location, {Uri? originRoot}) {
    if (location == null) return null;
    final trimmed = location.trim();
    if (trimmed.isEmpty) return null;
    for (final rune in trimmed.runes) {
      if (rune <= 0x20 || rune == 0x7f) return null;
    }
    if (trimmed.contains('\\') ||
        trimmed.contains('"') ||
        trimmed.contains("'") ||
        trimmed.contains('<') ||
        trimmed.contains('>') ||
        trimmed.contains('`')) {
      return null;
    }
    final Uri resolved;
    try {
      resolved = current.resolve(trimmed);
    } catch (_) {
      return null;
    }
    final isSameOriginLocal =
        originRoot != null &&
        resolved.hasScheme &&
        (resolved.scheme == 'http' || resolved.scheme == 'https') &&
        resolved.scheme == originRoot.scheme &&
        resolved.host.toLowerCase() == originRoot.host.toLowerCase() &&
        resolved.port == originRoot.port;
    return _validateAbsoluteHttpUri(
      resolved,
      skipHostBlock: isSameOriginLocal,
    );
  }

  Uri? _validateAbsoluteHttpUri(Uri uri, {bool skipHostBlock = false}) {
    if (!uri.hasScheme || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return null;
    }
    if (!uri.hasAuthority || uri.host.isEmpty) return null;
    if (uri.userInfo.isNotEmpty || uri.authority.contains('@')) return null;
    if (!skipHostBlock && _isBlockedHost(uri.host)) return null;
    return uri;
  }

  bool _isRedirectStatus(int status) =>
      status == 301 ||
      status == 302 ||
      status == 303 ||
      status == 307 ||
      status == 308;

  String? _readHeader(Map<String, String> headers, String name) {
    final target = name.toLowerCase();
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == target) return entry.value;
    }
    return null;
  }

  Uint8List? _cacheGet(String key) {
    final value = _cache.remove(key);
    if (value != null) {
      _cache[key] = value;
    }
    return value;
  }

  void _cachePut(String key, Uint8List bytes) {
    final existing = _cache.remove(key);
    if (existing != null) _cacheBytes -= existing.lengthInBytes;
    if (_maxCacheEntries <= 0 ||
        _maxCacheBytes <= 0 ||
        bytes.lengthInBytes > _maxCacheBytes) {
      return;
    }
    _cache[key] = bytes;
    _cacheBytes += bytes.lengthInBytes;
    while (_cache.isNotEmpty &&
        (_cache.length > _maxCacheEntries || _cacheBytes > _maxCacheBytes)) {
      final oldestKey = _cache.keys.first;
      final removed = _cache.remove(oldestKey)!;
      _cacheBytes -= removed.lengthInBytes;
    }
  }
}

bool _isBlockedHost(String rawHost) {
  var host = rawHost.trim().toLowerCase();
  if (host.startsWith('[') && host.endsWith(']')) {
    host = host.substring(1, host.length - 1);
  }
  if (host.endsWith('.')) host = host.substring(0, host.length - 1);
  if (host.isEmpty) return true;
  if (host == 'localhost' ||
      host.endsWith('.localhost') ||
      host == 'localhost.localdomain' ||
      host == 'ip6-localhost' ||
      host == 'ip6-loopback') {
    return true;
  }
  final zoneIndex = host.indexOf('%');
  if (zoneIndex >= 0) host = host.substring(0, zoneIndex);
  if (host.contains(':')) {
    final ipv6 = _parseIpv6(host);
    return ipv6 == null ? true : _isBlockedIpv6(ipv6);
  }
  final ipv4 = _parseLooseIpv4(host);
  if (ipv4 != null) return _isBlockedIpv4(ipv4);
  return false;
}

int? _parseIpv4Part(String part) {
  if (part.isEmpty) return null;
  if (part.startsWith('0x') || part.startsWith('0X')) {
    if (part.length <= 2) return null;
    return int.tryParse(part.substring(2), radix: 16);
  }
  if (part.length > 1 && part.startsWith('0')) {
    return int.tryParse(part, radix: 8);
  }
  return int.tryParse(part);
}

List<int>? _parseIpv4(String host) {
  final parts = host.split('.');
  if (parts.length != 4) return null;
  final nums = <int>[];
  for (final part in parts) {
    final value = int.tryParse(part);
    if (value == null || value < 0 || value > 255) return null;
    nums.add(value);
  }
  return nums;
}

List<int>? _parseLooseIpv4(String host) {
  if (!RegExp(r'^[0-9a-fA-FxX.]+$').hasMatch(host)) return null;
  final parts = host.split('.');
  if (parts.isEmpty || parts.length > 4) return null;
  final nums = <int>[];
  for (final part in parts) {
    final value = _parseIpv4Part(part);
    if (value == null || value < 0) return null;
    nums.add(value);
  }
  int value;
  if (nums.length == 1) {
    value = nums[0];
  } else if (nums.length == 2) {
    if (nums[0] > 0xff || nums[1] > 0xffffff) return null;
    value = (nums[0] << 24) | nums[1];
  } else if (nums.length == 3) {
    if (nums[0] > 0xff || nums[1] > 0xff || nums[2] > 0xffff) return null;
    value = (nums[0] << 24) | (nums[1] << 16) | nums[2];
  } else {
    if (nums.any((n) => n > 0xff)) return null;
    value = (nums[0] << 24) | (nums[1] << 16) | (nums[2] << 8) | nums[3];
  }
  if (value < 0 || value > 0xffffffff) return null;
  return [
    (value >> 24) & 0xff,
    (value >> 16) & 0xff,
    (value >> 8) & 0xff,
    value & 0xff,
  ];
}

List<int>? _parseIpv6(String input) {
  if (!input.contains(':')) return null;
  var value = input;
  if (value.contains('.')) {
    final lastColon = value.lastIndexOf(':');
    if (lastColon < 0) return null;
    final v4 = _parseIpv4(value.substring(lastColon + 1));
    if (v4 == null) return null;
    final hi = ((v4[0] << 8) | v4[1]).toRadixString(16);
    final lo = ((v4[2] << 8) | v4[3]).toRadixString(16);
    value = '${value.substring(0, lastColon + 1)}$hi:$lo';
  }
  final doubleColon = value.indexOf('::');
  final List<String> head;
  final List<String> tail;
  if (doubleColon >= 0) {
    if (value.indexOf('::', doubleColon + 2) >= 0) return null;
    final left = value.substring(0, doubleColon);
    final right = value.substring(doubleColon + 2);
    head = left.isEmpty ? <String>[] : left.split(':');
    tail = right.isEmpty ? <String>[] : right.split(':');
    if (head.any((part) => part.isEmpty) || tail.any((part) => part.isEmpty)) {
      return null;
    }
    final missing = 8 - head.length - tail.length;
    if (missing < 1) return null;
  } else {
    head = value.split(':');
    if (head.length != 8 || head.any((part) => part.isEmpty)) return null;
    tail = const <String>[];
  }
  final groups = <int>[];
  final missing = 8 - head.length - tail.length;
  final parts = <String>[
    ...head,
    ...List<String>.filled(doubleColon >= 0 ? missing : 0, '0'),
    ...tail,
  ];
  if (parts.length != 8) return null;
  for (final part in parts) {
    if (part.length > 4) return null;
    final group = int.tryParse(part, radix: 16);
    if (group == null || group < 0 || group > 0xffff) return null;
    groups.add(group);
  }
  return groups;
}

bool _isBlockedIpv4(List<int> b) {
  final a = b[0];
  final c = b[1];
  if (a == 0 || a == 10 || a == 127) return true;
  if (a == 100 && c >= 64 && c <= 127) return true;
  if (a == 169 && c == 254) return true;
  if (a == 172 && c >= 16 && c <= 31) return true;
  if (a == 192 && c == 168) return true;
  if (a == 198 && (c == 18 || c == 19)) return true;
  if (a >= 224) return true;
  return false;
}

bool _isBlockedIpv6(List<int> g) {
  bool prefixZero(int count) {
    for (var i = 0; i < count; i++) {
      if (g[i] != 0) return false;
    }
    return true;
  }

  if (prefixZero(8)) return true;
  if (prefixZero(7) && g[7] == 1) return true;
  final first = g[0];
  if ((first & 0xfe00) == 0xfc00) return true;
  if ((first & 0xffc0) == 0xfe80) return true;
  if ((first & 0xff00) == 0xff00) return true;
  if (prefixZero(5) && g[5] == 0xffff) {
    return _isBlockedIpv4([
      (g[6] >> 8) & 0xff,
      g[6] & 0xff,
      (g[7] >> 8) & 0xff,
      g[7] & 0xff,
    ]);
  }
  if (prefixZero(6)) {
    return _isBlockedIpv4([
      (g[6] >> 8) & 0xff,
      g[6] & 0xff,
      (g[7] >> 8) & 0xff,
      g[7] & 0xff,
    ]);
  }
  if (g[0] == 0x0064 &&
      g[1] == 0xff9b &&
      g[2] == 0 &&
      g[3] == 0 &&
      g[4] == 0 &&
      g[5] == 0) {
    return _isBlockedIpv4([
      (g[6] >> 8) & 0xff,
      g[6] & 0xff,
      (g[7] >> 8) & 0xff,
      g[7] & 0xff,
    ]);
  }
  return false;
}
