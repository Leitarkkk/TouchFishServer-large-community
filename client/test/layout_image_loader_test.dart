import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:touchfish_client/services/layout_image_loader.dart';

final Uint8List pngBytes = Uint8List.fromList(const [
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
]);

final Uint8List jpegBytes = Uint8List.fromList(const [
  0xFF,
  0xD8,
  0xFF,
  0xE0,
  0x00,
  0x10,
  0x4A,
  0x46,
]);

final Uint8List gifBytes = Uint8List.fromList(const [
  0x47,
  0x49,
  0x46,
  0x38,
  0x39,
  0x61,
  0x01,
  0x00,
]);

final Uint8List webpBytes = Uint8List.fromList(const [
  0x52,
  0x49,
  0x46,
  0x46,
  0x20,
  0x00,
  0x00,
  0x00,
  0x57,
  0x45,
  0x42,
  0x50,
  0x56,
  0x50,
  0x38,
  0x20,
]);

void main() {
  group('isValidLayoutImageBytes', () {
    test('accepts PNG, JPEG, WebP and GIF magic bytes', () {
      expect(isValidLayoutImageBytes(pngBytes), isTrue);
      expect(isValidLayoutImageBytes(jpegBytes), isTrue);
      expect(isValidLayoutImageBytes(webpBytes), isTrue);
      expect(isValidLayoutImageBytes(gifBytes), isTrue);
    });

    test('rejects SVG, HTML and plain text', () {
      expect(
        isValidLayoutImageBytes(
          Uint8List.fromList(
            '<svg xmlns="http://www.w3.org/2000/svg"></svg>'.codeUnits,
          ),
        ),
        isFalse,
      );
      expect(
        isValidLayoutImageBytes(
          Uint8List.fromList('<html><body>hi</body></html>'.codeUnits),
        ),
        isFalse,
      );
      expect(
        isValidLayoutImageBytes(Uint8List.fromList('hello'.codeUnits)),
        isFalse,
      );
      expect(isValidLayoutImageBytes(Uint8List(0)), isFalse);
    });
  });

  group('LayoutImageLoader', () {
    test('loads each supported image format based on magic bytes', () async {
      for (final bytes in [pngBytes, jpegBytes, webpBytes, gifBytes]) {
        final loader = LayoutImageLoader(
          client: MockClient((_) async => http.Response.bytes(bytes, 200)),
        );
        final result = await loader.load('https://cdn.example.com/image.bin');
        expect(result, equals(bytes));
      }
    });

    test('ignores Content-Type and rejects spoofed images', () async {
      final spoofed = LayoutImageLoader(
        client: MockClient(
          (_) async => http.Response.bytes(
            Uint8List.fromList('<html>not an image</html>'.codeUnits),
            200,
            headers: {'content-type': 'image/png'},
          ),
        ),
      );
      expect(await spoofed.load('https://cdn.example.com/spoof.png'), isNull);

      final real = LayoutImageLoader(
        client: MockClient(
          (_) async => http.Response.bytes(
            pngBytes,
            200,
            headers: {'content-type': 'text/html'},
          ),
        ),
      );
      expect(
        await real.load('https://cdn.example.com/real.png'),
        equals(pngBytes),
      );
    });

    test('rejects unsafe or invalid URLs without requesting', () async {
      var requests = 0;
      final loader = LayoutImageLoader(
        client: MockClient((_) async {
          requests++;
          return http.Response.bytes(pngBytes, 200);
        }),
      );

      const badUrls = [
        '',
        '   ',
        'not a url',
        'example.com/a.png',
        'javascript:alert(1)',
        'data:image/png;base64,AAAA',
        'file:///etc/passwd',
        'ftp://example.com/a.png',
        'https://user:pass@example.com/a.png',
        'https://user@example.com/a.png',
        '//evil.example.com/a.png',
        '/../secret.png',
        r'..\secret.png',
        r'https://example.com\@evil.com/a.png',
        'https://example.com/a b.png',
        'https://',
        'java\nscript:alert(1)',
      ];

      for (final url in badUrls) {
        expect(
          await loader.load(url),
          isNull,
          reason: 'expected rejection for "$url"',
        );
      }
      expect(requests, 0);
    });

    test('blocks loopback, private, link-local and multicast hosts', () async {
      var requests = 0;
      final loader = LayoutImageLoader(
        client: MockClient((_) async {
          requests++;
          return http.Response.bytes(pngBytes, 200);
        }),
      );

      const blocked = [
        'http://localhost/a.png',
        'http://LOCALHOST/a.png',
        'http://127.0.0.1/a.png',
        'http://127.1/a.png',
        'http://10.0.0.5/a.png',
        'http://172.16.0.1/a.png',
        'http://192.168.1.10/a.png',
        'http://169.254.169.254/latest/meta-data',
        'http://100.64.0.1/a.png',
        'http://224.0.0.1/a.png',
        'http://0.0.0.0/a.png',
        'http://2130706433/a.png',
        'http://0x7f000001/a.png',
        'http://[::1]/a.png',
        'http://[::]/a.png',
        'http://[fe80::1]/a.png',
        'http://[fc00::1]/a.png',
        'http://[ff02::1]/a.png',
        'http://[::ffff:127.0.0.1]/a.png',
      ];

      for (final url in blocked) {
        expect(
          await loader.load(url),
          isNull,
          reason: 'expected blocked host for "$url"',
        );
      }
      expect(requests, 0);
    });

    test('resolves relative URLs against baseUrl', () async {
      final seen = <String>[];
      final loader = LayoutImageLoader(
        client: MockClient((request) async {
          seen.add(request.url.toString());
          return http.Response.bytes(pngBytes, 200);
        }),
      );

      expect(
        await loader.load(
          '/res/background.png',
          baseUrl: 'https://forum.example.com/',
        ),
        equals(pngBytes),
      );
      expect(
        await loader.load(
          '/res/other.png',
          baseUrl: 'https://forum.example.com',
        ),
        equals(pngBytes),
      );
      expect(seen, [
        'https://forum.example.com/res/background.png',
        'https://forum.example.com/res/other.png',
      ]);
    });

    test('rejects relative URLs when no baseUrl is supplied', () async {
      var requests = 0;
      final loader = LayoutImageLoader(
        client: MockClient((_) async {
          requests++;
          return http.Response.bytes(pngBytes, 200);
        }),
      );

      expect(await loader.load('/res/background.png'), isNull);
      expect(
        await loader.load('/res/background.png', baseUrl: 'not-a-url'),
        isNull,
      );
      expect(requests, 0);
    });

    test('rejects bodies larger than 5 MB by content-length', () async {
      var requests = 0;
      final loader = LayoutImageLoader(
        client: MockClient((_) async {
          requests++;
          return http.Response.bytes(
            pngBytes,
            200,
            headers: {'content-length': '${5 * 1024 * 1024 + 1}'},
          );
        }),
      );

      expect(await loader.load('https://cdn.example.com/big.png'), isNull);
      expect(requests, 1);
    });

    test(
      'rejects bodies larger than 5 MB even without content-length',
      () async {
        final big = Uint8List(5 * 1024 * 1024 + 1);
        big.setRange(0, pngBytes.length, pngBytes);
        final loader = LayoutImageLoader(
          client: MockClient((_) async => http.Response.bytes(big, 200)),
        );

        expect(await loader.load('https://cdn.example.com/big.png'), isNull);
      },
    );

    test('returns null when the request times out', () async {
      final pending = Completer<http.Response>();
      final loader = LayoutImageLoader(
        client: MockClient((_) => pending.future),
        timeout: const Duration(milliseconds: 20),
      );

      expect(await loader.load('https://cdn.example.com/slow.png'), isNull);
    });

    test('sends no cookies or auth headers', () async {
      http.Request? captured;
      final loader = LayoutImageLoader(
        client: MockClient((request) async {
          captured = request;
          return http.Response.bytes(pngBytes, 200);
        }),
      );

      await loader.load('https://cdn.example.com/a.png');
      expect(captured, isNotNull);
      final names = captured!.headers.keys
          .map((key) => key.toLowerCase())
          .toSet();
      expect(names, isNot(contains('authorization')));
      expect(names, isNot(contains('cookie')));
      expect(names, isNot(contains('proxy-authorization')));
      expect(
        names.where(
          (name) =>
              name.contains('auth') ||
              name.contains('cookie') ||
              name.contains('token'),
        ),
        isEmpty,
      );
    });

    test('rejects redirects to loopback or private hosts', () async {
      const targets = [
        'http://127.0.0.1/internal.png',
        'http://10.0.0.5/internal.png',
        'http://192.168.0.1/internal.png',
        'http://169.254.169.254/internal.png',
        'http://localhost/internal.png',
        'http://[::1]/internal.png',
        'http://[::ffff:127.0.0.1]/internal.png',
      ];

      for (final target in targets) {
        final seen = <String>[];
        final loader = LayoutImageLoader(
          client: MockClient((request) async {
            seen.add(request.url.toString());
            return http.Response('', 302, headers: {'location': target});
          }),
        );

        expect(
          await loader.load('https://cdn.example.com/start.png'),
          isNull,
          reason: 'expected rejection for redirect to $target',
        );
        expect(seen, [
          'https://cdn.example.com/start.png',
        ], reason: 'must not request $target');
      }
    });

    test('rejects redirects with credentials or invalid locations', () async {
      for (final location in [
        '',
        'https://user:pass@cdn.example.com/x.png',
        'javascript:alert(1)',
        'ftp://cdn.example.com/x.png',
        r'https://cdn.example.com\x.png',
        'https://cdn.example.com/a b.png',
      ]) {
        final loader = LayoutImageLoader(
          client: MockClient((request) async {
            if (request.url.path == '/start.png') {
              return http.Response('', 302, headers: {'location': location});
            }
            return http.Response.bytes(pngBytes, 200);
          }),
        );
        expect(
          await loader.load('https://cdn.example.com/start.png'),
          isNull,
          reason: 'expected rejection for redirect to $location',
        );
      }
    });

    test('follows valid relative and absolute redirects', () async {
      final seen = <String>[];
      final loader = LayoutImageLoader(
        client: MockClient((request) async {
          seen.add(request.url.toString());
          if (request.url.path == '/start.png') {
            return http.Response('', 302, headers: {'location': '/final.png'});
          }
          if (request.url.path == '/final.png') {
            return http.Response(
              '',
              301,
              headers: {'location': 'https://img.example.com/cdn/final.png'},
            );
          }
          if (request.url.path == '/cdn/final.png') {
            return http.Response.bytes(pngBytes, 200);
          }
          return http.Response('', 404);
        }),
      );

      expect(
        await loader.load('https://cdn.example.com/start.png'),
        equals(pngBytes),
      );
      expect(seen, [
        'https://cdn.example.com/start.png',
        'https://cdn.example.com/final.png',
        'https://img.example.com/cdn/final.png',
      ]);
    });

    test('stops after three redirect hops', () async {
      final seen = <String>[];
      final loader = LayoutImageLoader(
        client: MockClient((request) async {
          seen.add(request.url.toString());
          final step = int.tryParse(request.url.pathSegments.last) ?? 0;
          return http.Response('', 302, headers: {'location': '/${step + 1}'});
        }),
      );

      expect(await loader.load('https://cdn.example.com/1'), isNull);
      expect(seen, [
        'https://cdn.example.com/1',
        'https://cdn.example.com/2',
        'https://cdn.example.com/3',
        'https://cdn.example.com/4',
      ]);
    });

    test('caches bytes by absolute URL and clearCache resets it', () async {
      var requests = 0;
      final loader = LayoutImageLoader(
        client: MockClient((_) async {
          requests++;
          return http.Response.bytes(pngBytes, 200);
        }),
      );

      final first = await loader.load(
        '/a.png',
        baseUrl: 'https://cdn.example.com',
      );
      final second = await loader.load('https://cdn.example.com/a.png');
      expect(first, isNotNull);
      expect(second, same(first));
      expect(requests, 1);

      loader.clearCache();
      final third = await loader.load(
        '/a.png',
        baseUrl: 'https://cdn.example.com',
      );
      expect(third, equals(pngBytes));
      expect(requests, 2);
    });

    test('bounds cached entries with LRU eviction', () async {
      final counts = <String, int>{};
      final loader = LayoutImageLoader(
        maxCacheEntries: 2,
        client: MockClient((request) async {
          final path = request.url.path;
          counts[path] = (counts[path] ?? 0) + 1;
          return http.Response.bytes(
            Uint8List.fromList([...pngBytes, path.codeUnitAt(1)]),
            200,
          );
        }),
      );

      await loader.load('https://cdn.example.com/a.png');
      await loader.load('https://cdn.example.com/b.png');
      await loader.load('https://cdn.example.com/a.png');
      await loader.load('https://cdn.example.com/c.png');
      await loader.load('https://cdn.example.com/b.png');

      expect(counts['/a.png'], 1);
      expect(counts['/b.png'], 2);
      expect(counts['/c.png'], 1);
    });

    test('returns null on failures without throwing', () async {
      final throwing = LayoutImageLoader(
        client: MockClient((_) async => throw http.ClientException('offline')),
      );
      expect(await throwing.load('https://cdn.example.com/a.png'), isNull);

      final notFound = LayoutImageLoader(
        client: MockClient((_) async => http.Response('missing', 404)),
      );
      expect(await notFound.load('https://cdn.example.com/a.png'), isNull);
    });
  });
}
