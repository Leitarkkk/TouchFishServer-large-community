import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:touchfish_client/l10n/app_localizations.dart';
import 'package:touchfish_client/models/layout_config.dart';
import 'package:touchfish_client/models/settings_service.dart';
import 'package:touchfish_client/models/theme_config.dart';
import 'package:touchfish_client/widgets/layout/block_registry.dart';
import 'package:touchfish_client/widgets/layout/slot_renderer.dart';
import 'package:touchfish_client/theme/layout_style_mapper.dart';

Widget _harness(Widget child) {
  return MaterialApp(
    locale: const Locale('en'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: SingleChildScrollView(child: SizedBox(width: 600, child: child)),
    ),
  );
}

TfLayoutBlock _block(
  String id, {
  String type = 'custom_note',
  int span = 12,
  String title = '',
  String style = '',
  String accent = '',
  String bg = '',
  int? opacity,
  int? blur,
  bool borderless = false,
}) {
  return TfLayoutBlock(
    id: id,
    type: type,
    span: span,
    title: title,
    style: style,
    accent: accent,
    bg: bg,
    opacity: opacity,
    blur: blur,
    borderless: borderless,
  );
}

Widget _slot(
  List<TfLayoutBlock> blocks, {
  TfLayoutSlotMode mode = TfLayoutSlotMode.grid,
  TfLayoutSize size = TfLayoutSize.expanded,
  TfLayoutConfig config = TfLayoutConfig.builtIn,
}) {
  return TfSlotRenderer(
    slot: TfSlotLayout(mode: mode, blocks: blocks),
    page: 'forum',
    size: size,
    config: config,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SettingsService.instance.debugReset();
    TfLayoutBlockRegistry.resetForTest();
  });

  tearDown(() {
    TfLayoutBlockRegistry.resetForTest();
  });

  group('TfSlotRenderer grid', () {
    testWidgets('renders spans 8 and 4 in one row with flex 8 and 4', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          _slot([
            _block('a', span: 8, title: 'A'),
            _block('b', span: 4, title: 'B'),
          ]),
        ),
      );
      expect(find.byType(Row), findsOneWidget);
      final row = tester.widget<Row>(find.byType(Row));
      expect(row.crossAxisAlignment, CrossAxisAlignment.start);
      final flexes = row.children
          .whereType<Expanded>()
          .map((child) => child.flex)
          .toList();
      expect(flexes, [8, 4]);
      expect(find.byKey(const ValueKey('tf-block-a')), findsOneWidget);
      expect(find.byKey(const ValueKey('tf-block-b')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('wraps spans 8 and 8 into two rows', (tester) async {
      await tester.pumpWidget(
        _harness(
          _slot([
            _block('a', span: 8, title: 'A'),
            _block('b', span: 8, title: 'B'),
          ]),
        ),
      );
      expect(find.byType(Row), findsNWidgets(2));
      final rows = tester
          .widgetList<Row>(find.byType(Row))
          .toList(growable: false);
      for (final row in rows) {
        final flexes = row.children
            .whereType<Expanded>()
            .map((child) => child.flex)
            .toList();
        expect(flexes, [8, 4]);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('forces compact blocks to span all 12 columns', (tester) async {
      await tester.pumpWidget(
        _harness(
          _slot([
            _block('a', span: 4, title: 'Compact'),
          ], size: TfLayoutSize.compact),
        ),
      );
      expect(find.byType(Row), findsOneWidget);
      final row = tester.widget<Row>(find.byType(Row));
      final flexes = row.children
          .whereType<Expanded>()
          .map((child) => child.flex)
          .toList();
      expect(flexes, [12]);
      expect(row.children.length, 1);
    });
  });

  group('TfSlotRenderer blocks', () {
    testWidgets('renders placeholder for unknown block type without crash', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(_slot([_block('u', type: 'unknown_block_type')])),
      );
      expect(tester.takeException(), isNull);
      expect(find.text("This block isn't available yet"), findsOneWidget);
      expect(find.byKey(const ValueKey('tf-block-u')), findsOneWidget);
    });

    testWidgets('error boundary catches throwing registered builder', (
      tester,
    ) async {
      TfLayoutBlockRegistry.register(
        'masthead',
        (context, block, scope) => throw StateError('boom'),
      );
      await tester.pumpWidget(
        _harness(_slot([_block('bad', type: 'masthead', title: 'Broken')])),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Broken'), findsOneWidget);
      expect(find.text("This block isn't available yet"), findsOneWidget);
      expect(find.byType(Card), findsOneWidget);
    });

    testWidgets('applies style surface when style is set', (tester) async {
      const style = TfCardStyle(
        id: 'glass',
        name: 'Glass',
        bg: '#112233',
        accent: '#AABBCC',
        opacity: 80,
        blur: 18,
        radius: 16,
      );
      const config = TfLayoutConfig(styles: [style]);
      final block = _block('styled', title: 'Styled', style: 'glass');
      await tester.pumpWidget(_harness(_slot([block], config: config)));

      expect(find.byType(TfLayoutSurface), findsOneWidget);
      final surface = tester.widget<TfLayoutSurface>(
        find.byType(TfLayoutSurface),
      );
      expect(surface.style.styleId, 'glass');
      expect(surface.style.blurSigma, 18.0);
      expect(surface.style.backgroundColor, parseThemeHexColor('#112233'));
      expect(
        find.descendant(
          of: find.byType(TfLayoutSurface),
          matching: find.byType(ClipRRect),
        ),
        findsWidgets,
      );
      expect(
        find.descendant(
          of: find.byType(TfLayoutSurface),
          matching: find.byType(BackdropFilter),
        ),
        findsOneWidget,
      );
      final decorated = tester.widget<DecoratedBox>(
        find
            .descendant(
              of: find.byType(TfLayoutSurface),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      final decoration = decorated.decoration as BoxDecoration;
      expect(
        decoration.color,
        parseThemeHexColor('#112233')!.withValues(alpha: 0.8),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('does not add a surface when block has no style or overrides', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(_slot([_block('plain', title: 'Plain')])),
      );
      expect(find.byType(TfLayoutSurface), findsNothing);
      expect(find.text('Plain'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('free mode renders positioned blocks inside a Stack', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          TfSlotRenderer(
            slot: const TfSlotLayout(
              mode: TfLayoutSlotMode.free,
              designWidth: 600,
              blocks: [
                TfLayoutBlock(
                  id: 'a',
                  type: 'custom_note',
                  title: 'First',
                  x: 0,
                  y: 10,
                  w: 50,
                  h: 120,
                  z: 1,
                ),
                TfLayoutBlock(
                  id: 'b',
                  type: 'custom_note',
                  title: 'Second',
                  x: 40,
                  y: 80,
                  w: 50,
                  h: 140,
                  z: 2,
                ),
              ],
            ),
            page: 'forum',
            size: TfLayoutSize.expanded,
            config: TfLayoutConfig.builtIn,
          ),
        ),
      );
      expect(find.byType(TfLayoutSurface), findsNothing);
      expect(find.text('First'), findsOneWidget);
      expect(find.text('Second'), findsOneWidget);
      expect(find.byType(Positioned), findsNWidgets(2));
      final firstTop = tester.getTopLeft(find.byKey(const ValueKey('tf-block-a'))).dy;
      final secondTop = tester.getTopLeft(find.byKey(const ValueKey('tf-block-b'))).dy;
      expect(secondTop - firstTop, closeTo(70.0, 0.5));
      expect(find.byType(Row), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('empty slot renders shrink', (tester) async {
      await tester.pumpWidget(_harness(_slot(const [])));
      expect(find.byType(Card), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
