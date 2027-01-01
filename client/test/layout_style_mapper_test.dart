import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:touchfish_client/models/layout_config.dart';
import 'package:touchfish_client/models/theme_config.dart';
import 'package:touchfish_client/theme/layout_style_mapper.dart';

const _glassStyle = TfCardStyle(
  id: 'glass',
  name: 'Glass',
  bg: '#112233',
  accent: '#AABBCC',
  opacity: 80,
  blur: 18,
  radius: 16,
  border: TfLayoutBorder(color: '#FFFFFF', width: 2, opacity: 50),
  shadow: TfCardShadow.soft,
  frame: TfLayoutFrame(
    imageUrl: 'https://cdn.example.com/frame.png',
    slice: 28,
  ),
);

Widget _host(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  group('tfResolveCardStyle', () {
    test('returns defaults when no style or overrides are provided', () {
      final resolved = tfResolveCardStyle(styles: const [], defaultRadius: 20);
      expect(resolved.styleId, '');
      expect(resolved.backgroundColor, isNull);
      expect(resolved.accentColor, isNull);
      expect(resolved.opacity, 1.0);
      expect(resolved.blurSigma, 0.0);
      expect(resolved.radius, 20.0);
      expect(resolved.border, isNull);
      expect(resolved.shadows, isEmpty);
      expect(resolved.frame, isNull);
      expect(resolved.borderless, isFalse);

      expect(
        tfResolveCardStyle(styles: const []).radius,
        isNull,
        reason: 'radius stays unset when no default is supplied',
      );
    });

    test('looks up the style by id and resolves its fields', () {
      final resolved = tfResolveCardStyle(
        styles: const [_glassStyle],
        styleId: 'glass',
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
      );
      expect(resolved.styleId, 'glass');
      expect(resolved.backgroundColor, parseThemeHexColor('#112233'));
      expect(resolved.accentColor, parseThemeHexColor('#AABBCC'));
      expect(resolved.opacity, closeTo(0.8, 1e-9));
      expect(resolved.blurSigma, 18.0);
      expect(resolved.radius, 16.0);
      expect(resolved.border, isNotNull);
      expect(resolved.border!.top.width, 2.0);
      expect(resolved.shadows, isNotEmpty);
      expect(resolved.frame, same(_glassStyle.frame));
    });

    test('block overrides take precedence over style fields', () {
      final resolved = tfResolveCardStyle(
        styles: const [_glassStyle],
        styleId: 'glass',
        accent: '#FF0000',
        bg: '#00FF00',
        opacity: 40,
        blur: 4,
        borderless: true,
      );
      expect(resolved.styleId, 'glass');
      expect(resolved.backgroundColor, parseThemeHexColor('#00FF00'));
      expect(resolved.accentColor, parseThemeHexColor('#FF0000'));
      expect(resolved.opacity, closeTo(0.4, 1e-9));
      expect(resolved.blurSigma, 4.0);
      expect(resolved.border, isNull);
      expect(resolved.borderless, isTrue);
    });

    test('ignores empty overrides and falls back when style is missing', () {
      final resolved = tfResolveCardStyle(
        styles: const [_glassStyle],
        styleId: 'glass',
        accent: '',
        bg: '',
      );
      expect(resolved.accentColor, parseThemeHexColor('#AABBCC'));
      expect(resolved.backgroundColor, parseThemeHexColor('#112233'));

      final missing = tfResolveCardStyle(
        styles: const [_glassStyle],
        styleId: 'unknown',
        accent: '#123456',
        bg: '#654321',
        opacity: 55,
        blur: 9,
      );
      expect(missing.styleId, '');
      expect(missing.accentColor, parseThemeHexColor('#123456'));
      expect(missing.backgroundColor, parseThemeHexColor('#654321'));
      expect(missing.opacity, closeTo(0.55, 1e-9));
      expect(missing.blurSigma, 9.0);
      expect(missing.border, isNull);
      expect(missing.frame, isNull);
      expect(missing.shadows, isEmpty);
    });

    test('caps opacity at 0.75 in background image mode', () {
      double opacityFor(int styleOpacity) => tfResolveCardStyle(
        styles: [TfCardStyle(id: 's', opacity: styleOpacity)],
        styleId: 's',
        backgroundImageMode: true,
      ).opacity;

      expect(opacityFor(94), closeTo(0.75, 1e-9));
      expect(opacityFor(50), closeTo(0.5, 1e-9));
      expect(opacityFor(100), closeTo(0.75, 1e-9));
      expect(
        tfResolveCardStyle(styles: const [], backgroundImageMode: true).opacity,
        closeTo(0.75, 1e-9),
      );
    });

    test('reduceTransparency forces opacity to 1 and blur to 0', () {
      final resolved = tfResolveCardStyle(
        styles: const [_glassStyle],
        styleId: 'glass',
        opacity: 25,
        blur: 12,
        reduceTransparency: true,
      );
      expect(resolved.opacity, 1.0);
      expect(resolved.blurSigma, 0.0);
      expect(resolved.frame, same(_glassStyle.frame));
    });

    test('radius falls back to defaultRadius and clamps to 0..40', () {
      expect(
        tfResolveCardStyle(styles: const [], defaultRadius: 24).radius,
        24.0,
      );
      expect(
        tfResolveCardStyle(
          styles: const [TfCardStyle(id: 's', radius: 12)],
          styleId: 's',
          defaultRadius: 24,
        ).radius,
        12.0,
      );
      expect(
        tfResolveCardStyle(
          styles: const [TfCardStyle(id: 's', radius: 99)],
          styleId: 's',
        ).radius,
        40.0,
      );
      expect(
        tfResolveCardStyle(
          styles: const [TfCardStyle(id: 's', radius: -4)],
          styleId: 's',
        ).radius,
        0.0,
      );
      expect(
        tfResolveCardStyle(styles: const [], defaultRadius: -5).radius,
        0.0,
      );
      expect(
        tfResolveCardStyle(styles: const [], defaultRadius: 100).radius,
        40.0,
      );
    });

    test('converts border color, opacity and width', () {
      const style = TfCardStyle(
        id: 'bordered',
        border: TfLayoutBorder(color: '#FF0000', width: 2.5, opacity: 50),
      );
      final resolved = tfResolveCardStyle(
        styles: const [style],
        styleId: 'bordered',
      );
      final border = resolved.border;
      expect(border, isA<Border>());
      expect(border!.top.width, 2.5);
      expect(border.bottom.width, 2.5);
      final expected = parseThemeHexColor('#FF0000')!;
      expect(border.top.color.r, closeTo(expected.r, 1e-6));
      expect(border.top.color.g, closeTo(expected.g, 1e-6));
      expect(border.top.color.b, closeTo(expected.b, 1e-6));
      expect(border.top.color.a, closeTo(0.5, 0.01));
    });

    test('borderless removes an explicit border', () {
      final resolved = tfResolveCardStyle(
        styles: const [TfCardStyle(id: 'bordered', border: TfLayoutBorder())],
        styleId: 'bordered',
        borderless: true,
      );
      expect(resolved.borderless, isTrue);
      expect(resolved.border, isNull);
    });

    test('shadow presets map none, soft and lifted distinctly', () {
      final scheme = ColorScheme.fromSeed(seedColor: Colors.blue);
      TfResolvedCardStyle resolve(TfCardShadow shadow) => tfResolveCardStyle(
        styles: [TfCardStyle(id: 's', shadow: shadow)],
        styleId: 's',
        colorScheme: scheme,
      );

      final none = resolve(TfCardShadow.none);
      final soft = resolve(TfCardShadow.soft);
      final lifted = resolve(TfCardShadow.lifted);
      expect(none.shadows, isEmpty);
      expect(soft.shadows, isNotEmpty);
      expect(lifted.shadows, isNotEmpty);
      expect(soft.shadows, isNot(equals(lifted.shadows)));
      expect(
        lifted.shadows.first.blurRadius,
        greaterThan(soft.shadows.first.blurRadius),
      );
      expect(
        lifted.shadows.first.offset.dy,
        greaterThan(soft.shadows.first.offset.dy),
      );
      expect(
        lifted.shadows.first.color.a,
        greaterThan(soft.shadows.first.color.a),
      );
      expect(soft.shadows.first.color.r, closeTo(scheme.shadow.r, 1e-6));
    });
  });

  group('tfFrameCenterSlice', () {
    test('computes center slice for 96, 192 and 288px images', () {
      const frame = TfLayoutFrame(slice: 28);
      expect(
        tfFrameCenterSlice(frame, const Size(96, 96)),
        const Rect.fromLTRB(28, 28, 68, 68),
      );
      expect(
        tfFrameCenterSlice(frame, const Size(192, 192)),
        const Rect.fromLTRB(28, 28, 164, 164),
      );
      expect(
        tfFrameCenterSlice(frame, const Size(288, 288)),
        const Rect.fromLTRB(28, 28, 260, 260),
      );
    });

    test('returns null when the image is too small', () {
      const frame = TfLayoutFrame(slice: 28);
      expect(tfFrameCenterSlice(frame, const Size(56, 96)), isNull);
      expect(tfFrameCenterSlice(frame, const Size(96, 56)), isNull);
      expect(tfFrameCenterSlice(frame, const Size(40, 40)), isNull);
    });
  });

  group('tfFrameDecorationImage', () {
    test('builds decoration image with centerSlice and fill fit', () {
      const frame = TfLayoutFrame(
        imageUrl: 'https://cdn.example.com/frame.png',
        slice: 28,
      );
      final provider = MemoryImage(Uint8List.fromList([0]));
      final decoration = tfFrameDecorationImage(
        frame,
        provider,
        imageSize: const Size(96, 96),
      );
      expect(decoration, isNotNull);
      expect(decoration!.image, same(provider));
      expect(decoration.centerSlice, const Rect.fromLTRB(28, 28, 68, 68));
      expect(decoration.fit, BoxFit.fill);
    });

    test('returns null for missing frame, provider or invalid slices', () {
      const frame = TfLayoutFrame(
        imageUrl: 'https://cdn.example.com/frame.png',
        slice: 28,
      );
      final provider = MemoryImage(Uint8List.fromList([0]));
      expect(
        tfFrameDecorationImage(null, provider, imageSize: const Size(96, 96)),
        isNull,
      );
      expect(
        tfFrameDecorationImage(frame, null, imageSize: const Size(96, 96)),
        isNull,
      );
      expect(
        tfFrameDecorationImage(frame, provider, imageSize: const Size(40, 40)),
        isNull,
      );

      const svgFrame = TfLayoutFrame(
        imageUrl: 'https://cdn.example.com/frame.svg',
        slice: 28,
      );
      expect(
        tfFrameDecorationImage(
          svgFrame,
          provider,
          imageSize: const Size(96, 96),
        ),
        isNull,
      );
      const emptyFrame = TfLayoutFrame(imageUrl: '', slice: 28);
      expect(
        tfFrameDecorationImage(
          emptyFrame,
          provider,
          imageSize: const Size(96, 96),
        ),
        isNull,
      );
    });
  });

  test('tfBackdropFilter returns null for non-positive blur', () {
    expect(tfBackdropFilter(0), isNull);
    expect(tfBackdropFilter(-4), isNull);
    expect(tfBackdropFilter(12), isNotNull);
  });

  group('tfResolvedBoxDecoration', () {
    test('maps background color, radius, border and shadows', () {
      final resolved = tfResolveCardStyle(
        styles: const [_glassStyle],
        styleId: 'glass',
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
      );
      final decoration = tfResolvedBoxDecoration(
        resolved,
        fallbackColor: Colors.red,
      );
      final expected = parseThemeHexColor('#112233')!;
      expect(decoration.color!.r, closeTo(expected.r, 1e-6));
      expect(decoration.color!.g, closeTo(expected.g, 1e-6));
      expect(decoration.color!.b, closeTo(expected.b, 1e-6));
      expect(decoration.color!.a, closeTo(0.8, 0.01));
      expect(
        decoration.borderRadius,
        const BorderRadius.all(Radius.circular(16)),
      );
      expect(decoration.border, same(resolved.border));
      expect(decoration.boxShadow, same(resolved.shadows));
    });

    test('uses fallback color and allows a null radius', () {
      final resolved = tfResolveCardStyle(styles: const []);
      final decoration = tfResolvedBoxDecoration(
        resolved,
        fallbackColor: Colors.red,
      );
      expect(decoration.color, Colors.red);
      expect(decoration.borderRadius, isNull);
      expect(decoration.border, isNull);
      expect(decoration.boxShadow, isEmpty);
    });
  });

  group('TfLayoutSurface', () {
    testWidgets('adds BackdropFilter only when blur is positive', (
      tester,
    ) async {
      final blurred = tfResolveCardStyle(
        styles: const [TfCardStyle(id: 'blurred', blur: 12)],
        styleId: 'blurred',
      );
      await tester.pumpWidget(
        _host(TfLayoutSurface(style: blurred, child: const Text('content'))),
      );
      expect(find.byType(BackdropFilter), findsOneWidget);
      expect(find.text('content'), findsOneWidget);

      final clear = tfResolveCardStyle(styles: const []);
      await tester.pumpWidget(
        _host(TfLayoutSurface(style: clear, child: const Text('content'))),
      );
      expect(find.byType(BackdropFilter), findsNothing);
    });

    testWidgets('draws a fallback border when the frame fails or is missing', (
      tester,
    ) async {
      const framed = TfCardStyle(
        id: 'framed',
        accent: '#FF0000',
        frame: TfLayoutFrame(
          imageUrl: 'https://cdn.example.com/frame.png',
          slice: 28,
        ),
      );
      final resolved = tfResolveCardStyle(
        styles: const [framed],
        styleId: 'framed',
      );

      for (final child in [
        TfLayoutSurface(
          style: resolved,
          frameFailed: true,
          child: const Text('framed'),
        ),
        TfLayoutSurface(style: resolved, child: const Text('framed')),
      ]) {
        await tester.pumpWidget(_host(child));
        final borders = tester
            .widgetList<DecoratedBox>(
              find.descendant(
                of: find.byType(TfLayoutSurface),
                matching: find.byType(DecoratedBox),
              ),
            )
            .map((box) => (box.decoration as BoxDecoration).border)
            .where((border) => border != null)
            .toList();
        expect(borders, hasLength(1));
        final border = borders.single! as Border;
        expect(border.top.color, parseThemeHexColor('#FF0000'));
        expect(border.top.width, 1.0);
      }
    });

    testWidgets('preserves ambient text styles', (tester) async {
      final resolved = tfResolveCardStyle(styles: const [], defaultRadius: 16);
      TextStyle? ambient;
      TextStyle? inside;
      await tester.pumpWidget(
        _host(
          Builder(
            builder: (context) {
              ambient = DefaultTextStyle.of(context).style;
              return TfLayoutSurface(
                style: resolved,
                padding: const EdgeInsets.all(8),
                child: Builder(
                  builder: (innerContext) {
                    inside = DefaultTextStyle.of(innerContext).style;
                    return const Text('styled');
                  },
                ),
              );
            },
          ),
        ),
      );
      expect(inside, ambient);
      expect(find.text('styled'), findsOneWidget);
    });
  });
}
