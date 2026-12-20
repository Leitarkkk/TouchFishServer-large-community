import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:touchfish_client/services/directory_resolver.dart';

void main() {
  final vector =
      jsonDecode(File('../docs/api/directory-v1.json').readAsStringSync())
          as Map<String, dynamic>;
  final record = vector['record'] as Map<String, dynamic>;
  final code = record['code'] as String;
  final directoryKey = vector['directory_key'] as String;
  final now = record['issued_at'] as int;

  DirectoryResolver resolver({
    Object? body,
    String? keys,
    String url = 'https://directory.example',
    int? clock,
    int status = 200,
  }) => DirectoryResolver(
    directoryUrl: url,
    trustedKeys: keys ?? directoryKey,
    nowSeconds: () => clock ?? now,
    client: MockClient((request) async {
      expect(request.method, 'GET');
      expect(request.url.toString(), '$url/directory/resolve/$code');
      expect(request.headers.containsKey('authorization'), isFalse);
      expect(request.followRedirects, isFalse);
      return http.Response.bytes(
        utf8.encode(jsonEncode(body ?? record)),
        status,
      );
    }),
  );

  test(
    'verifies the shared Python vector and compares both TOFU pins',
    () async {
      final result = await resolver().resolve(code);
      expect(result.code, code);
      expect(result.name, record['name']);
      expect(result.baseUrl, record['base_url']);
      expect(result.publicKey, record['public_key']);
      expect(result.changedFrom(result.baseUrl, result.publicKey), isFalse);
      expect(
        result.changedFrom('https://other.example', result.publicKey),
        isTrue,
      );
      expect(result.changedFrom(result.baseUrl, 'another key'), isTrue);
    },
  );

  test(
    'requires an exact record for the requested code and a trusted key',
    () async {
      for (final field in record.keys) {
        final data = Map<String, dynamic>.of(record);
        final old = data[field];
        data[field] = old is int ? old + 1 : '${old}x';
        await expectLater(
          resolver(body: data).resolve(code),
          throwsFormatException,
          reason: field,
        );
      }
      final other = vector['rotated_directory_key'] as String;
      final rotated = {...record, 'signature': vector['rotated_signature']};
      await expectLater(
        resolver(body: rotated).resolve(code),
        throwsFormatException,
      );
      final result = await resolver(
        keys: '$directoryKey,$other',
        body: rotated,
      ).resolve(code);
      expect(
        result.changedFrom(record['base_url'], record['public_key']),
        isFalse,
      );
      await expectLater(
        resolver(keys: other).resolve(code),
        throwsFormatException,
      );
      expect(
        (await resolver(keys: '$other,$directoryKey').resolve(code)).code,
        code,
      );
      expect(
        (await resolver(keys: '$directoryKey,$other').resolve(code)).code,
        code,
      );
      final substituted = DirectoryResolver(
        directoryUrl: 'https://directory.example',
        trustedKeys: directoryKey,
        nowSeconds: () => now,
        client: MockClient(
          (_) async =>
              http.Response.bytes(utf8.encode(jsonEncode(record)), 200),
        ),
      );
      await expectLater(substituted.resolve('ABCD1234'), throwsFormatException);
    },
  );

  test(
    'rejects malformed records, stale or future signatures and redirects',
    () async {
      for (final body in [
        [],
        {},
        {'signature': false},
        {...record, 'unknown': 1},
        {
          ...record,
          'signature': base64Encode([1, 2]),
        },
        {...record, 'issued_at': now.toString()},
        {...record, 'api_min_version': 5.0},
        {...record, 'name': 'x' * 20000},
      ]) {
        await expectLater(
          resolver(body: body).resolve(code),
          throwsFormatException,
        );
      }
      expect((await resolver(clock: now + 300).resolve(code)).code, code);
      expect((await resolver(clock: now - 60).resolve(code)).code, code);
      await expectLater(
        resolver(clock: now + 301).resolve(code),
        throwsFormatException,
      );
      await expectLater(
        resolver(clock: now - 61).resolve(code),
        throwsFormatException,
      );
      for (final status in [302, 404, 503]) {
        await expectLater(
          resolver(status: status).resolve(code),
          throwsA(isA<http.ClientException>()),
        );
      }
    },
  );

  test(
    'invalid code, directory origin or missing trust fails before networking',
    () async {
      const url = 'https://directory.example';
      var count = 0;
      final client = MockClient((_) async {
        count++;
        return http.Response('', 500);
      });
      for (final config in [
        ('', directoryKey, code),
        ('http://directory.example', directoryKey, code),
        ('https://@directory.example', directoryKey, code),
        ('$url?q=1', directoryKey, code),
        (url, '', code),
        (url, 'bad', code),
        (url, '$directoryKey,', code),
        (url, directoryKey, 'ABC'),
        (url, directoryKey, 'ABC/1234'),
        (url, directoryKey, 'ABCDEFGHI'),
        (url, directoryKey, 'ABCD1234567'),
      ]) {
        final resolver = DirectoryResolver(
          directoryUrl: config.$1,
          trustedKeys: config.$2,
          client: client,
        );
        await expectLater(resolver.resolve(config.$3), throwsFormatException);
      }
      expect(count, 0);
      expect((await resolver().resolve(code.toLowerCase())).code, code);
    },
  );

  test('checks metadata even if signed by a trusted replacement key', () async {
    final algorithm = Ed25519();
    final replacement = await algorithm.newKeyPair();
    final newKey = base64Encode((await replacement.extractPublicKey()).bytes);
    Future<DirectoryRecord> signed(Map<String, dynamic> changes) async {
      final data = {...record, ...changes}..remove('signature');
      final fields = {
        for (final key in data.keys.toList()..sort()) key: data[key],
      };
      final message = utf8.encode(
        'touchfish/directory/v1\n${jsonEncode(fields)}',
      );
      final signature = await algorithm.sign(message, keyPair: replacement);
      data['signature'] = base64Encode(signature.bytes);
      return resolver(keys: '$directoryKey,$newKey', body: data).resolve(code);
    }

    final original = await resolver().resolve(code);
    final moved = await signed({'base_url': 'https://new.example', 'icon': ''});
    expect(moved.changedFrom(original.baseUrl, original.publicKey), isTrue);
    final renamed = await signed({'name': 'new name'});
    expect(renamed.changedFrom(original.baseUrl, original.publicKey), isFalse);
    for (final change in [
      {'name': 'bad\u202ename'},
      {'name': ''},
      {'icon': 'javascript:alert(0)'},
      {'api_min_version': 6},
      {'public_key': 'not PEM'},
      {'base_url': 'http://fish.example'},
      {'base_url': 'https://fish.example:0'},
      {'base_url': 'https://@fish.example'},
      {'base_url': 'https://fish.example/a/..'},
      {'base_url': 'https://fish.example?x'},
    ]) {
      await expectLater(
        signed(change),
        throwsFormatException,
        reason: change.toString(),
      );
    }
  });
}
