import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

import 'api/tf_crypto.dart';

/// A signed directory result, not a grant to replace an existing profile.
class DirectoryRecord {
  const DirectoryRecord._(this.code, this.name, this.baseUrl, this.publicKey);

  final String code;
  final String name;
  final String baseUrl;
  final String publicKey;

  /// Compare against the same code's last user-accepted URL and community PEM.
  bool changedFrom(String baseUrl, String publicKey) =>
      this.baseUrl != baseUrl || this.publicKey != publicKey;
}

class DirectoryResolver {
  DirectoryResolver({
    this.directoryUrl = const String.fromEnvironment('TOUCHFISH_DIRECTORY_URL'),
    this.trustedKeys = const String.fromEnvironment('TOUCHFISH_DIRECTORY_KEYS'),
    http.Client? client,
    int Function()? nowSeconds,
  }) : _client = client,
       _nowSeconds =
           nowSeconds ?? (() => DateTime.now().millisecondsSinceEpoch ~/ 1000);

  final String directoryUrl;
  final String trustedKeys;
  final http.Client? _client;
  final int Function() _nowSeconds;

  static final _code = RegExp(r'^[0-9A-HJKMNP-TV-Za-hjkmnp-tv-z]{8,10}$');
  static final _url = RegExp(
    r'^https://(?:[A-Za-z0-9.-]+|\[[a-fA-F0-9:.]+\])(?::[1-9][0-9]{0,4})?(?:/[A-Za-z0-9._~/%+-]*)?$',
  );

  static Uri _https(String value, {bool origin = true}) {
    // Check the raw authority too: Uri.parse can discard empty userinfo.
    if (value.length > 2048 || !_url.hasMatch(value)) {
      throw const FormatException('Invalid directory HTTPS URL');
    }
    final uri = Uri.parse(value);
    if (uri.host.replaceAll('.', '').isEmpty ||
        uri.port > 65535 ||
        (origin && value.indexOf('/', 'https://'.length) != -1)) {
      throw const FormatException('Invalid directory origin');
    }
    return uri;
  }

  static Uint8List _decode(String text, int length) {
    final bytes = base64Decode(text);
    if (bytes.length != length || base64Encode(bytes) != text) {
      throw const FormatException('Invalid directory key or signature');
    }
    return bytes;
  }

  /// No lookup, configuration check or chat credentials on direct connections.
  Future<DirectoryRecord> resolve(String code) async {
    if (!_code.hasMatch(code)) {
      throw const FormatException('Invalid community code');
    }
    code = code.toUpperCase();
    final url = _https(directoryUrl).resolve('/directory/resolve/$code');
    final keys = [
      for (final text in trustedKeys.split(','))
        SimplePublicKey(_decode(text, 32), type: KeyPairType.ed25519),
    ];
    final client = _client ?? http.Client();
    try {
      final body = await _fetch(
        client,
        url,
      ).timeout(const Duration(seconds: 10));
      return await _verify(body, code, keys);
    } finally {
      if (_client == null) client.close();
    }
  }

  Future<Object?> _fetch(http.Client client, Uri url) async {
    final request = http.Request('GET', url)..followRedirects = false;
    final response = await client.send(request);
    if (response.statusCode != 200) {
      throw http.ClientException('Directory HTTP ${response.statusCode}');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      if (bytes.length + chunk.length > 16384) {
        throw const FormatException('Oversized directory record');
      }
      bytes.add(chunk);
    }
    return jsonDecode(utf8.decode(bytes.takeBytes()));
  }

  Future<DirectoryRecord> _verify(
    Object? data,
    String code,
    List<SimplePublicKey> keys,
  ) async {
    if (data is! Map<String, dynamic> ||
        data.length != 8 ||
        data['code'] != code ||
        data['name'] is! String ||
        data['icon'] is! String ||
        data['base_url'] is! String ||
        data['public_key'] is! String ||
        data['api_min_version'] is! int ||
        data['issued_at'] is! int ||
        data['signature'] is! String) {
      throw const FormatException('Invalid directory record');
    }
    final signature = _decode(data.remove('signature'), 64);
    final sorted = {
      for (final key in data.keys.toList()..sort()) key: data[key],
    };
    final message = utf8.encode(
      'touchfish/directory/v1\n${jsonEncode(sorted)}',
    );
    for (final key in keys) {
      final valid = await Ed25519().verify(
        message,
        signature: Signature(signature, publicKey: key),
      );
      if (valid) return _validatedRecord(data);
    }
    throw const FormatException('Invalid directory signature');
  }

  DirectoryRecord _validatedRecord(Map<String, dynamic> data) {
    final age = _nowSeconds() - (data['issued_at'] as int);
    if (age < -60 || age > 300) {
      throw const FormatException('Stale or future directory record');
    }
    final version = data['api_min_version'] as int;
    if (version < 1 || version > 5) {
      throw const FormatException('Unsupported community API');
    }
    final name = data['name'] as String;
    final icon = data['icon'] as String;
    final baseUrl = data['base_url'] as String;
    final pem = data['public_key'] as String;
    if (name.trim().isEmpty ||
        name.runes.length > 80 ||
        RegExp(
          r'[\p{C}\p{Z}]',
          unicode: true,
        ).hasMatch(name.replaceAll(' ', ''))) {
      throw const FormatException('Invalid community name');
    }
    _https(baseUrl);
    if (icon.isNotEmpty) _https(icon, origin: false);
    try {
      if (pem.length > 4096 ||
          TfCrypto.normalizePem(pem) != pem ||
          TfCrypto.parseRsaPublicKey(pem).modulus!.bitLength < 2048) {
        throw const FormatException('Invalid community key');
      }
    } catch (_) {
      throw const FormatException('Invalid community RSA public key');
    }
    return DirectoryRecord._(data['code'], name, baseUrl, pem);
  }
}
