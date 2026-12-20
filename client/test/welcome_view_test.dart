import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lottie/lottie.dart';
import 'package:touchfish_client/l10n/app_localizations.dart';
import 'package:touchfish_client/models/theme_config.dart';
import 'package:touchfish_client/theme/theme_mapper.dart';
import 'package:touchfish_client/widgets/welcome_view.dart';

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

TfThemeConfig _config({
  String layout = 'hero',
  String title = 'My Title',
  String subtitle = 'My Subtitle',
  String button = 'Start Now',
  String description = '',
  Map<String, dynamic>? motion,
  String background = '',
}) => TfThemeConfig.fromJson({
  'welcome': {
    'layout': layout,
    'title': title,
    'subtitle': subtitle,
    'button_text': button,
    'description': description,
    'background_image_url': background,
  },
  'motion': ?motion,
});

Widget _app(
  TfThemeConfig config, {
  VoidCallback? onStart,
  bool reduceSystemMotion = false,
}) {
  return MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('en'),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(disableAnimations: reduceSystemMotion),
      child: child ?? const SizedBox.shrink(),
    ),
    home: Scaffold(
      body: ThemeWelcomeView(
        config: config,
        onStart: onStart,
        baseUrl: 'http://127.0.0.1:1',
      ),
    ),
  );
}

void main() {
  testWidgets(
    'welcome titles stay readable with a dark primary on dark surfaces',
    (tester) async {
      for (final layout in TfWelcomeLayout.values) {
        final config = _config(
          layout: layout.name,
        ).copyWith(colors: const TfThemeColors(darkPrimary: '#000000'));
        final theme = tfBuildThemeData(config, brightness: Brightness.dark);
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: theme,
            home: Scaffold(body: ThemeWelcomeView(config: config)),
          ),
        );
        await tester.pumpAndSettle();
        final title = tester.widget<Text>(find.text('My Title'));
        expect(
          tfContrastRatio(title.style!.color!, theme.colorScheme.surface),
          greaterThanOrEqualTo(4.5),
          reason: layout.name,
        );
      }
    },
  );

  testWidgets('hero layout renders copy and triggers start', (tester) async {
    var started = 0;
    await tester.pumpWidget(
      _app(_config(description: 'Hero description'), onStart: () => started++),
    );
    await tester.pump();

    expect(find.text('My Title'), findsOneWidget);
    expect(find.text('My Subtitle'), findsOneWidget);
    expect(find.text('Hero description'), findsOneWidget);
    expect(find.text('Start Now'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.ensureVisible(find.text('Start Now'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start Now'));
    await tester.pump();
    expect(started, 1);
  });

  testWidgets('split and minimal layouts render without crashing', (
    tester,
  ) async {
    for (final layout in ['hero', 'split', 'minimal']) {
      await tester.pumpWidget(_app(_config(layout: layout)));
      await tester.pump();
      expect(find.text('My Title'), findsOneWidget, reason: layout);
      expect(find.text('My Subtitle'), findsOneWidget, reason: layout);
      expect(find.text('Start Now'), findsOneWidget, reason: layout);
      expect(tester.takeException(), isNull, reason: layout);
    }
  });

  testWidgets('switching layouts does not throw', (tester) async {
    for (final layout in ['split', 'minimal', 'hero']) {
      await tester.pumpWidget(_app(_config(layout: layout)));
      await tester.pump();
      expect(tester.takeException(), isNull, reason: layout);
    }
  });

  testWidgets('split layout works on a narrow screen', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_app(_config(layout: 'split')));
    await tester.pump();
    expect(find.text('My Title'), findsOneWidget);
    expect(find.text('Start Now'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('minimal layout retains the configured description', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(_config(layout: 'minimal', description: 'Office hours')),
    );
    await tester.pump();
    expect(find.text('Office hours'), findsOneWidget);
  });

  testWidgets('minimal layout hides feature list', (tester) async {
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    await tester.pumpWidget(_app(_config(layout: 'minimal')));
    await tester.pump();
    expect(find.text(l10n.welcomeFeatureLightweightTitle), findsNothing);
  });

  testWidgets('missing background image shows placeholder and keeps content', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(_config(background: 'http://127.0.0.1:1/missing.png')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(
      find.byKey(const ValueKey('welcome-bg-placeholder')),
      findsOneWidget,
    );
    expect(find.text('My Title'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reduce motion shows static fallback instead of Lottie', (
    tester,
  ) async {
    final config = _config(
      motion: {'mode': 'reduce', 'lottie': _validLottie()},
    );
    await tester.pumpWidget(_app(config));
    await tester.pump();
    expect(find.byKey(const ValueKey('welcome-lottie-static')), findsOneWidget);
    expect(find.byType(Lottie), findsNothing);
  });

  testWidgets('system disableAnimations shows static fallback', (tester) async {
    final config = _config(motion: {'mode': 'full', 'lottie': _validLottie()});
    await tester.pumpWidget(_app(config, reduceSystemMotion: true));
    await tester.pump();
    expect(find.byKey(const ValueKey('welcome-lottie-static')), findsOneWidget);
    expect(find.byType(Lottie), findsNothing);
  });

  testWidgets('invalid Lottie falls back to static', (tester) async {
    final config = TfThemeConfig.fromJson({
      'welcome': {'title': 'Invalid Lottie'},
      'motion': {
        'mode': 'full',
        'lottie': {'v': '1'},
      },
    });
    expect(config.motion.lottie, isNull);
    await tester.pumpWidget(_app(config));
    await tester.pump();
    expect(find.byKey(const ValueKey('welcome-lottie-static')), findsOneWidget);
    expect(find.byType(Lottie), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('valid Lottie with full motion uses Lottie widget', (
    tester,
  ) async {
    final config = _config(motion: {'mode': 'full', 'lottie': _validLottie()});
    await tester.pumpWidget(_app(config));
    await tester.pump();
    expect(find.byType(Lottie), findsOneWidget);
    expect(find.byKey(const ValueKey('welcome-lottie-static')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Lottie playback is capped at 30fps', (tester) async {
    final sixty = _validLottie()..['fr'] = 120;
    await tester.pumpWidget(
      _app(_config(motion: {'mode': 'full', 'lottie': sixty})),
    );
    await tester.pump();
    final builder = tester.widget<LottieBuilder>(find.byType(LottieBuilder));
    expect(builder.frameRate, const FrameRate(30));
    await tester.pumpWidget(const SizedBox.shrink());

    final fifteen = _validLottie()..['fr'] = 15;
    await tester.pumpWidget(
      _app(_config(motion: {'mode': 'full', 'lottie': fifteen})),
    );
    await tester.pump();
    final slower = tester.widget<LottieBuilder>(find.byType(LottieBuilder));
    expect(slower.frameRate, const FrameRate(15));
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
