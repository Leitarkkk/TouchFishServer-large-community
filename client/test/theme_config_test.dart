import 'dart:convert';

import 'package:flutter/material.dart' show Color;
import 'package:flutter_test/flutter_test.dart';
import 'package:touchfish_client/models/theme_config.dart';

Map<String, dynamic> _validLottie() => {
  'v': '5.7.4',
  'fr': 30,
  'ip': 0,
  'op': 60,
  'w': 200,
  'h': 200,
  'layers': [
    {'ty': 4, 'ind': 1, 'nm': 'shape', 'ks': {}},
  ],
};

void main() {
  group('TfThemeConfig parsing', () {
    test('built-in defaults cover all sections', () {
      final json = TfThemeConfig.builtIn.toJson();
      expect(
        json.keys,
        containsAll([
          'brand',
          'welcome',
          'colors',
          'shape',
          'typography',
          'motion',
        ]),
      );
      expect(TfThemeConfig.builtIn.welcome.layout, TfWelcomeLayout.hero);
      expect(TfThemeConfig.builtIn.shape.cornerRadius, 20);
      expect(TfThemeConfig.builtIn.motion.mode, TfMotionMode.full);
      expect(TfThemeConfig.builtIn.motion.lottie, isNull);
    });

    test('counts Unicode scalars like the server and ignores broken text', () {
      final brand = '🐟' * 40;
      final config = TfThemeConfig.fromJson({
        'brand': {'app_name': brand},
        'welcome': {'title': 'bad\ud800', 'button_text': '🐟' * 33},
      });
      expect(config.brand.appName, brand);
      expect(config.welcome.title, isEmpty);
      expect(config.welcome.buttonText, isEmpty);
    });

    test('missing fields fall back to defaults', () {
      final config = TfThemeConfig.fromJson(const {
        'brand': {'app_name': 'FishHub'},
        'welcome': {'layout': 'minimal'},
      });
      expect(config.brand.appName, 'FishHub');
      expect(config.brand.logoUrl, '');
      expect(config.welcome.layout, TfWelcomeLayout.minimal);
      expect(config.welcome.title, '');
      expect(config.colors.primary, TfThemeConfig.builtIn.colors.primary);
      expect(config.shape.cornerRadius, 20);
    });

    test('invalid field values fall back to built-in defaults', () {
      final config = TfThemeConfig.fromJson({
        'brand': {'app_name': 5, 'logo_url': 'javascript:alert(1)'},
        'welcome': {
          'layout': 'grid',
          'title': 'x' * 81,
          'subtitle': 'ok',
          'background_image_url': 'ftp://example.com/bg.png',
        },
        'colors': {'primary': 'red', 'secondary': '#123456'},
        'shape': {'corner_radius': 99},
        'typography': {'font_family': 'x' * 65},
        'motion': {
          'mode': 'warp',
          'lottie': {'v': '1'},
        },
      });
      expect(config.brand.appName, '');
      expect(config.brand.logoUrl, '');
      expect(config.welcome.layout, TfWelcomeLayout.hero);
      expect(config.welcome.title, '');
      expect(config.welcome.subtitle, 'ok');
      expect(config.welcome.backgroundImageUrl, '');
      expect(config.colors.primary, TfThemeConfig.builtIn.colors.primary);
      expect(config.colors.secondary, '#123456');
      expect(config.shape.cornerRadius, 20);
      expect(config.typography.fontFamily, '');
      expect(config.motion.mode, TfMotionMode.full);
      expect(config.motion.lottie, isNull);
    });

    test('non-object input does not throw', () {
      expect(
        TfThemeConfig.fromJson(null).toJson(),
        TfThemeConfig.builtIn.toJson(),
      );
      expect(
        TfThemeConfig.fromJson('broken').toJson(),
        TfThemeConfig.builtIn.toJson(),
      );
      expect(
        TfThemeConfig.fromJson(<dynamic>[]).toJson(),
        TfThemeConfig.builtIn.toJson(),
      );
    });

    test('round-trips toJson/fromJson', () {
      final source = TfThemeConfig.fromJson({
        'brand': {'app_name': 'Fish', 'logo_url': '/avatar/get_logo'},
        'welcome': {
          'layout': 'split',
          'title': 'Welcome',
          'subtitle': 'Sub',
          'description': 'Line1\nLine2',
          'button_text': 'Go',
          'background_image_url': '/file/get_file/abc',
        },
        'colors': {
          'primary': '#112233',
          'secondary': '#223344',
          'tertiary': '#334455',
          'dark_primary': '#AABBCC',
          'dark_secondary': '#BBCcdd',
          'dark_tertiary': '#CCDDEE',
        },
        'shape': {'corner_radius': 12},
        'typography': {'font_family': 'HarmonyOS Sans SC'},
        'motion': {'mode': 'reduce', 'lottie': _validLottie()},
      });
      final round = TfThemeConfig.fromJson(source.toJson());
      expect(round.toJson(), source.toJson());
      expect(round.welcome.description, 'Line1\nLine2');
    });

    test('multiline description normalizes CRLF and CR like the server', () {
      final config = TfThemeConfig.fromJson({
        'welcome': {'description': 'line1\r\nline2\rline3'},
      });
      expect(config.welcome.description, 'line1\nline2\nline3');
      // 单行字段仍拒绝回车
      final singleLine = TfThemeConfig.fromJson({
        'welcome': {'title': 'bad\rtitle'},
      });
      expect(singleLine.welcome.title, '');
    });
  });

  group('color helpers', () {
    test('parses and formats #RRGGBB', () {
      expect(isValidThemeHexColor('#6750A4'), isTrue);
      expect(isValidThemeHexColor('#6750a4'), isTrue);
      expect(isValidThemeHexColor('#FFF'), isFalse);
      expect(isValidThemeHexColor('6750A4'), isFalse);
      expect(parseThemeHexColor('#FF0000'), const Color(0xFFFF0000));
      expect(parseThemeHexColor('bad'), isNull);
      expect(formatThemeHexColor(const Color(0xFF0A0B0C)), '#0A0B0C');
    });
  });

  group('URL validation', () {
    test('accepts http/https and same-origin paths', () {
      for (final url in [
        '',
        'https://cdn.example.com/bg.png',
        'http://127.0.0.1:8000/file/get_file/a',
        '/file/get_file/a',
        '/avatar/get_logo',
      ]) {
        expect(isValidThemeUrl(url), isTrue, reason: url);
      }
    });

    test('rejects unsafe protocols and malformed urls', () {
      for (final url in [
        'javascript:alert(1)',
        'data:text/html,x',
        'ftp://example.com/a',
        '//evil.example/a',
        'file:///etc/passwd',
        '/../secret',
        'https://',
        'http://a b.com',
        'https://example.com/"onload="x',
        'https://user@evil.example/x',
        'https://user:pass@evil.example/x',
      ]) {
        expect(isValidThemeUrl(url), isFalse, reason: url);
      }
    });
  });

  group('Lottie validation', () {
    test('accepts a valid lottie document', () {
      final result = validateThemeLottie(_validLottie());
      expect(result.isValid, isTrue);
      expect(result.lottie, isNotNull);
      expect(validateThemeLottie(null).lottie, isNull);
    });

    test('rejects invalid structure with field path', () {
      expect(validateThemeLottie({'v': '1'}).errorField, 'motion.lottie.fr');
      expect(
        validateThemeLottie({
          'v': '',
          'fr': 30,
          'ip': 0,
          'op': 60,
          'w': 10,
          'h': 10,
          'layers': [{}],
        }).errorField,
        'motion.lottie.v',
      );
      expect(
        validateThemeLottie({
          'v': '1',
          'fr': 30,
          'ip': 0,
          'op': 60,
          'w': 10,
          'h': 10,
          'layers': <dynamic>[],
        }).errorField,
        'motion.lottie.layers',
      );
      expect(
        validateThemeLottie({
          'v': '1',
          'fr': 30,
          'ip': 0,
          'op': 60,
          'w': 10,
          'h': 10,
          'layers': ['x'],
        }).errorField,
        'motion.lottie.layers[0]',
      );
    });

    test('rejects external resource references', () {
      final external = _validLottie();
      (external['layers'] as List).add({
        'ty': 2,
        'u': 'https://evil.example/images/',
        'p': 'a.png',
      });
      expect(validateThemeLottie(external).isValid, isFalse);

      final traversal = _validLottie();
      (traversal['layers'] as List).add({'ty': 2, 'p': '../secret.png'});
      expect(validateThemeLottie(traversal).isValid, isFalse);

      final nestedUrl = _validLottie();
      (nestedUrl['layers'] as List).add({
        'ty': 2,
        'nm': 'https://evil.example',
      });
      expect(validateThemeLottie(nestedUrl).isValid, isFalse);
    });

    test('embedded raster data URI is consistent with the server', () {
      final embedded = _validLottie();
      embedded['assets'] = [
        {
          'id': 'img',
          'u': '',
          'e': 1,
          'p':
              'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
        },
      ];
      expect(validateThemeLottie(embedded).isValid, isTrue);

      // Bodymovin 默认导出的目录+文件名与裸文件名都指向外部文件
      for (final asset in [
        {'id': 'img', 'u': 'images/', 'p': 'img_0.png'},
        {'id': 'img', 'u': '', 'p': 'img_0.png'},
        {'id': 'img', 'u': '', 'p': 'data:image/svg+xml;base64,PHN2Zz4='},
        {'id': 'img', 'u': '', 'p': 'data:image/png;base64,'},
      ]) {
        final lottie = _validLottie();
        lottie['assets'] = [asset];
        expect(validateThemeLottie(lottie).isValid, isFalse, reason: '$asset');
      }
    });

    test('lottie bytes are encoded once per document identity', () {
      final lottie = _validLottie();
      final first = tfThemeLottieBytes(lottie);
      final second = tfThemeLottieBytes(lottie);
      expect(identical(first, second), isTrue);
      expect(jsonDecode(utf8.decode(first!)), lottie);
      expect(tfThemeLottieBytes(null), isNull);
      // 不同的文档对象不会错误复用缓存
      final changed = _validLottie()..['nm'] = 'other';
      expect(identical(tfThemeLottieBytes(changed), first), isFalse);
    });

    test('lottie upload size is measured on compact JSON, not raw bytes', () {
      final layers = <Map<String, dynamic>>[
        for (var i = 0; i < 12000; i++) {'ty': 4, 'ind': i},
      ];
      final lottie = <String, dynamic>{
        'v': '5.7.4',
        'fr': 30,
        'ip': 0,
        'op': 60,
        'w': 200,
        'h': 200,
        'layers': layers,
      };
      final compact = utf8.encode(jsonEncode(lottie));
      final pretty = utf8.encode(const JsonEncoder.withIndent('  ').convert(lottie));
      expect(compact.length, lessThanOrEqualTo(kThemeLottieMaxBytes));
      expect(pretty.length, greaterThan(kThemeLottieMaxBytes));
      final result = parseThemeLottieBytes(pretty);
      expect(result.isValid, isTrue);
      expect(result.lottie, isNotNull);
      expect(parseThemeLottieBytes(utf8.encode('{not json')).isValid, isFalse);
    });

    test('rejects documents larger than 512KB', () {
      final big = _validLottie();
      (big['layers'] as List).add({'ty': 4, 'nm': 'x' * 600000});
      expect(validateThemeLottie(big).errorField, 'motion.lottie');
    });

    test('json payload larger than 512KB is rejected after encode', () {
      final big = _validLottie();
      (big['layers'] as List).add({'ty': 4, 'nm': 'x' * 530000});
      expect(
        utf8.encode(jsonEncode(big)).length,
        greaterThan(kThemeLottieMaxBytes),
      );
      expect(
        TfThemeMotion.fromJson({'mode': 'full', 'lottie': big}).lottie,
        isNull,
      );
    });
  });

  group('presets', () {
    test('provides 4 to 6 valid presets', () {
      final presets = buildTfThemePresets();
      expect(presets.length, inInclusiveRange(4, 6));
      final ids = presets.map((p) => p.id).toSet();
      expect(ids.length, presets.length);
      for (final preset in presets) {
        final colors = preset.config.colors;
        expect(isValidThemeHexColor(colors.primary), isTrue);
        expect(isValidThemeHexColor(colors.darkPrimary), isTrue);
        expect(
          preset.config.shape.cornerRadius,
          inInclusiveRange(kThemeCornerRadiusMin, kThemeCornerRadiusMax),
        );
      }
    });
  });
}
