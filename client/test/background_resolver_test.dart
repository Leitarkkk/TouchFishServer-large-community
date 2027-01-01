import 'package:flutter_test/flutter_test.dart';
import 'package:touchfish_client/models/layout_config.dart';
import 'package:touchfish_client/theme/background_resolver.dart';

void main() {
  group('tfResolveEffectiveBackground', () {
    test('local file wins over configured server background', () {
      final result = tfResolveEffectiveBackground(
        localPath: 'C:/tmp/wall.png',
        localBlur: 6.5,
        localScale: 1.2,
        localDim: 0.4,
        server: const TfLayoutBackground(
          imageUrl: 'https://example.com/bg.jpg',
          fit: 'contain',
          dim: 50,
          blur: 12,
          scale: 150,
        ),
      );
      expect(result.source, TfBackgroundSource.localFile);
      expect(result.location, 'C:/tmp/wall.png');
      expect(result.fit, 'cover');
      expect(result.blurSigma, 6.5);
      expect(result.dimAlpha, 0.4);
      expect(result.scale, 1.2);
      expect(result.isServer, isFalse);
    });

    test('maps server values from protocol units', () {
      final result = tfResolveEffectiveBackground(
        localPath: '',
        localBlur: 10,
        localScale: 1.12,
        localDim: 0.6,
        server: const TfLayoutBackground(
          imageUrl: 'https://example.com/bg.jpg',
          fit: 'contain',
          dim: 14,
          blur: 8,
          scale: 100,
        ),
      );
      expect(result.source, TfBackgroundSource.serverUrl);
      expect(result.location, 'https://example.com/bg.jpg');
      expect(result.fit, 'contain');
      expect(result.blurSigma, 8.0);
      expect(result.dimAlpha, closeTo(0.14, 1e-9));
      expect(result.scale, 1.0);
      expect(result.isServer, isTrue);
    });

    test('accepts relative same-origin server url and repeat fit', () {
      final result = tfResolveEffectiveBackground(
        localPath: '',
        localBlur: 10,
        localScale: 1.12,
        localDim: 0.6,
        server: const TfLayoutBackground(
          imageUrl: '/file/get_file/bg.png',
          fit: 'repeat',
          dim: 0,
          blur: 0,
          scale: 200,
        ),
      );
      expect(result.source, TfBackgroundSource.serverUrl);
      expect(result.location, '/file/get_file/bg.png');
      expect(result.fit, 'repeat');
      expect(result.scale, 2.0);
    });

    test('empty or invalid server url resolves to none', () {
      for (final url in [
        '',
        '   ',
        'javascript:alert(1)',
        'file:///etc/passwd',
        '//evil.example/bg.png',
        'https://example.com/a b.png',
      ]) {
        final result = tfResolveEffectiveBackground(
          localPath: '',
          localBlur: 10,
          localScale: 1.12,
          localDim: 0.6,
          server: TfLayoutBackground(imageUrl: url, dim: 20, blur: 5),
        );
        expect(
          result.source,
          TfBackgroundSource.none,
          reason: 'url "$url" must not become a server background',
        );
        expect(result.location, '');
        expect(result.fit, 'cover');
        expect(result.blurSigma, 0);
        expect(result.dimAlpha, 0);
        expect(result.scale, 1);
        expect(result.isServer, isFalse);
      }
    });

    test('empty local path falls through to server background', () {
      final result = tfResolveEffectiveBackground(
        localPath: '',
        localBlur: 10,
        localScale: 1.12,
        localDim: 0.6,
        server: const TfLayoutBackground(
          imageUrl: 'https://example.com/bg.webp',
          fit: 'cover',
          dim: 14,
          blur: 0,
          scale: 100,
        ),
      );
      expect(result.source, TfBackgroundSource.serverUrl);
      expect(result.isServer, isTrue);
    });

    test('clamps dim and scale ranges and validates fit', () {
      final high = tfResolveEffectiveBackground(
        localPath: '',
        localBlur: 10,
        localScale: 1.12,
        localDim: 0.6,
        server: const TfLayoutBackground(
          imageUrl: 'https://example.com/bg.jpg',
          fit: 'stretch',
          dim: 250,
          blur: 4,
          scale: 500,
        ),
      );
      expect(high.fit, 'cover');
      expect(high.dimAlpha, 1.0);
      expect(high.scale, 4.0);

      final low = tfResolveEffectiveBackground(
        localPath: '',
        localBlur: 10,
        localScale: 1.12,
        localDim: 0.6,
        server: const TfLayoutBackground(
          imageUrl: 'https://example.com/bg.jpg',
          fit: 'stretch',
          dim: -20,
          blur: 4,
          scale: 2,
        ),
      );
      expect(low.dimAlpha, 0.0);
      expect(low.scale, 0.1);

      final localDim = tfResolveEffectiveBackground(
        localPath: 'C:/tmp/a.png',
        localBlur: 10,
        localScale: 1.12,
        localDim: 1.5,
        server: const TfLayoutBackground(),
      );
      expect(localDim.dimAlpha, 0.9);
    });
  });
}
