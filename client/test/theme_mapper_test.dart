import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:touchfish_client/models/theme_config.dart';
import 'package:touchfish_client/theme/theme_mapper.dart';

void main() {
  group('color scheme mapping', () {
    test('light scheme uses server colors and readable foregrounds', () {
      const colors = TfThemeColors(
        primary: '#112233',
        secondary: '#445566',
        tertiary: '#778899',
        darkPrimary: '#AABBCC',
        darkSecondary: '#CCDDEE',
        darkTertiary: '#EEFF00',
      );
      final scheme = tfColorSchemeFromTheme(colors, Brightness.light);
      expect(scheme.brightness, Brightness.light);
      expect(scheme.primary, const Color(0xFF112233));
      expect(scheme.secondary, const Color(0xFF445566));
      expect(scheme.tertiary, const Color(0xFF778899));
      expect(
        tfContrastRatio(scheme.primary, scheme.onPrimary),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        tfContrastRatio(scheme.secondary, scheme.onSecondary),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        tfContrastRatio(scheme.tertiary, scheme.onTertiary),
        greaterThanOrEqualTo(4.5),
      );
    });

    test('dark scheme uses dark_* colors', () {
      const colors = TfThemeColors(
        primary: '#112233',
        darkPrimary: '#AABBCC',
        darkSecondary: '#112233',
        darkTertiary: '#FFEE00',
      );
      final scheme = tfColorSchemeFromTheme(colors, Brightness.dark);
      expect(scheme.brightness, Brightness.dark);
      expect(scheme.primary, const Color(0xFFAABBCC));
      expect(scheme.secondary, const Color(0xFF112233));
      expect(scheme.tertiary, const Color(0xFFFFEE00));
      expect(
        tfContrastRatio(scheme.primary, scheme.onPrimary),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        tfContrastRatio(scheme.secondary, scheme.onSecondary),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        tfContrastRatio(scheme.tertiary, scheme.onTertiary),
        greaterThanOrEqualTo(4.5),
      );
    });

    test('dark scheme falls back to dark defaults, not light defaults', () {
      const colors = TfThemeColors(
        darkPrimary: 'bad',
        darkSecondary: 'bad',
        darkTertiary: 'bad',
      );
      final scheme = tfColorSchemeFromTheme(colors, Brightness.dark);
      const defaults = TfThemeColors();
      expect(scheme.primary, parseThemeHexColor(defaults.darkPrimary));
      expect(scheme.secondary, parseThemeHexColor(defaults.darkSecondary));
      expect(scheme.tertiary, parseThemeHexColor(defaults.darkTertiary));
    });

    test('readable foreground always reaches 4.5:1 contrast', () {
      for (final color in const [
        Colors.black,
        Colors.white,
        Color(0xFF777777),
        Color(0xFFFFEB3B),
        Color(0xFF0000FF),
        Color(0xFF6750A4),
        Color(0xFF2E7D32),
      ]) {
        final foreground = tfReadableOnColor(color);
        expect(
          tfContrastRatio(color, foreground),
          greaterThanOrEqualTo(4.5),
          reason: 'foreground for $color is unreadable',
        );
      }
    });
  });

  group('ThemeData mapping', () {
    test('builds light and dark themes with custom corner radius', () {
      final config = TfThemeConfig.fromJson(const {
        'shape': {'corner_radius': 12},
        'typography': {'font_family': 'ServerFont'},
      });
      for (final brightness in Brightness.values) {
        final theme = tfBuildThemeData(
          config,
          brightness: brightness,
          fontFamily: 'LocalFont',
          cardOpacity: 1,
          transparentSurfaces: false,
        );
        expect(theme.colorScheme.brightness, brightness);
        final cardShape = theme.cardTheme.shape as RoundedRectangleBorder;
        final cardRadius = cardShape.borderRadius as BorderRadius;
        expect(cardRadius.topLeft.x, 12);
        final dialogShape = theme.dialogTheme.shape as RoundedRectangleBorder;
        final dialogRadius = dialogShape.borderRadius as BorderRadius;
        // 保持卡片 20 / 浮层 28 的相对层级：12 + (28 - 20) = 20
        expect(dialogRadius.topLeft.x, 20);
        expect(theme.textTheme.bodyMedium?.fontFamily, 'ServerFont');
      }
    });

    test('empty server font keeps local font family', () {
      final config = TfThemeConfig.fromJson(const {
        'typography': {'font_family': ''},
      });
      expect(tfResolvedFontFamily(config, 'LocalFont'), 'LocalFont');
      expect(tfResolvedFontFamily(config, null), isNull);
      final themed = tfBuildThemeData(
        config,
        brightness: Brightness.light,
        fontFamily: 'LocalFont',
      );
      expect(themed.textTheme.bodyMedium?.fontFamily, 'LocalFont');
    });

    test('transparent surfaces mode keeps scaffold transparent', () {
      final themed = tfBuildThemeData(
        TfThemeConfig.builtIn,
        brightness: Brightness.light,
        transparentSurfaces: true,
      );
      expect(themed.scaffoldBackgroundColor, Colors.transparent);
    });
  });

  group('asset url resolution', () {
    test('previews skip incomplete URLs and preserve mixed-case schemes', () {
      const base = 'https://server.example';
      const cdn = 'HTTPS://cdn.example/background.png';
      expect(tfResolveThemeAssetUrl(cdn, base), cdn);
      expect(tfResolveThemeAssetUrl('https://', base), isEmpty);
      expect(tfResolveThemeAssetUrl('partial', base), isEmpty);
      expect(tfResolveThemeAssetUrl('/file/get_file/image', null), isEmpty);
    });

    test('keeps absolute urls and joins relative paths', () {
      expect(
        tfResolveThemeAssetUrl('https://cdn.example.com/a.png', 'http://s:1'),
        'https://cdn.example.com/a.png',
      );
      expect(
        tfResolveThemeAssetUrl('/file/get_file/abc', 'http://s:1'),
        'http://s:1/file/get_file/abc',
      );
      expect(
        tfResolveThemeAssetUrl('/file/get_file/abc', 'http://s:1/'),
        'http://s:1/file/get_file/abc',
      );
      expect(tfResolveThemeAssetUrl('', 'http://s:1'), '');
    });
  });

  test('only the default blue palette follows the server theme colors', () {
    expect(tfThemeFollowsServer('blue'), isTrue);
    for (final local in ['red', 'green', 'purple', 'orange', 'custom']) {
      expect(tfThemeFollowsServer(local), isFalse, reason: local);
    }
  });
}
