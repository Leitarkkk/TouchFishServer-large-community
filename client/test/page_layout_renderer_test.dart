import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:touchfish_client/l10n/app_localizations.dart';
import 'package:touchfish_client/models/layout_config.dart';
import 'package:touchfish_client/models/settings_service.dart';
import 'package:touchfish_client/widgets/layout/block_registry.dart';
import 'package:touchfish_client/widgets/layout/page_layout_renderer.dart';

Widget _harness(Widget child) {
  return MaterialApp(
    locale: const Locale('en'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: SingleChildScrollView(child: SizedBox(width: 900, child: child)),
    ),
  );
}

TfLayoutBlock _note(String id, String title) =>
    TfLayoutBlock(id: id, type: 'custom_note', title: title);

TfSlotLayout _slot(List<TfLayoutBlock> blocks) => TfSlotLayout(blocks: blocks);

TfLayoutConfig _configFor(String page, Map<TfLayoutSize, TfPageLayout?> sizes) {
  return TfLayoutConfig(pages: {page: sizes});
}

Widget _fallback(BuildContext context) => const Text('legacy-fallback');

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

  group('TfPageLayoutRenderer fallback', () {
    testWidgets('uses fallbackBuilder when no layout is configured', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          TfPageLayoutRenderer(
            page: 'forum',
            size: TfLayoutSize.expanded,
            config: TfLayoutConfig.builtIn,
            fallbackBuilder: _fallback,
          ),
        ),
      );
      expect(find.text('legacy-fallback'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('uses fallbackBuilder when layout slots are empty', (
      tester,
    ) async {
      final config = _configFor('forum', {
        TfLayoutSize.expanded: const TfPageLayout(),
      });
      await tester.pumpWidget(
        _harness(
          TfPageLayoutRenderer(
            page: 'forum',
            size: TfLayoutSize.expanded,
            config: config,
            fallbackBuilder: _fallback,
          ),
        ),
      );
      expect(find.text('legacy-fallback'), findsOneWidget);
    });

    testWidgets('admin compact size is disabled and falls back', (
      tester,
    ) async {
      final layout = TfPageLayout(
        slots: {
          'main': _slot([_note('m', 'AdminBlock')]),
        },
      );
      final config = _configFor('admin', {
        TfLayoutSize.compact: layout,
        TfLayoutSize.expanded: layout,
      });
      await tester.pumpWidget(
        _harness(
          TfPageLayoutRenderer(
            page: 'admin',
            size: TfLayoutSize.compact,
            config: config,
            fallbackBuilder: _fallback,
          ),
        ),
      );
      expect(find.text('legacy-fallback'), findsOneWidget);
      expect(find.text('AdminBlock'), findsNothing);
    });
  });

  group('TfPageLayoutRenderer slots', () {
    testWidgets('renders configured slots in page spec order', (tester) async {
      final layout = TfPageLayout(
        slots: {
          'main': _slot([_note('m', 'MainBlock')]),
          'header': _slot([_note('h', 'HeaderBlock')]),
        },
      );
      final config = _configFor('forum', {TfLayoutSize.expanded: layout});
      final calls = <String>[];
      await tester.pumpWidget(
        _harness(
          TfPageLayoutRenderer(
            page: 'forum',
            size: TfLayoutSize.expanded,
            config: config,
            fallbackBuilder: _fallback,
            slotLayoutBuilder: (context, slotName, slot, slotWidget) {
              calls.add(slotName);
              return KeyedSubtree(
                key: ValueKey('slot-$slotName'),
                child: slotWidget,
              );
            },
          ),
        ),
      );
      expect(calls, ['header', 'main']);
      expect(find.byKey(const ValueKey('slot-header')), findsOneWidget);
      expect(find.byKey(const ValueKey('slot-main')), findsOneWidget);
      expect(find.text('legacy-fallback'), findsNothing);
      final headerTop = tester.getTopLeft(find.text('HeaderBlock')).dy;
      final mainTop = tester.getTopLeft(find.text('MainBlock')).dy;
      expect(headerTop, lessThan(mainTop));
      expect(tester.takeException(), isNull);
    });

    testWidgets('respects explicit slotOrder', (tester) async {
      final layout = TfPageLayout(
        slots: {
          'header': _slot([_note('h', 'HeaderBlock')]),
          'main': _slot([_note('m', 'MainBlock')]),
        },
      );
      final config = _configFor('forum', {TfLayoutSize.expanded: layout});
      final calls = <String>[];
      await tester.pumpWidget(
        _harness(
          TfPageLayoutRenderer(
            page: 'forum',
            size: TfLayoutSize.expanded,
            config: config,
            fallbackBuilder: _fallback,
            slotOrder: const ['main', 'header', 'missing'],
            slotLayoutBuilder: (context, slotName, slot, slotWidget) {
              calls.add(slotName);
              return slotWidget;
            },
          ),
        ),
      );
      expect(calls, ['main', 'header']);
    });

    testWidgets('constrains width when maxWidth is provided', (tester) async {
      final layout = TfPageLayout(
        slots: {
          'main': _slot([_note('m', 'MainBlock')]),
        },
      );
      final config = _configFor('forum', {TfLayoutSize.expanded: layout});
      await tester.pumpWidget(
        _harness(
          TfPageLayoutRenderer(
            page: 'forum',
            size: TfLayoutSize.expanded,
            config: config,
            fallbackBuilder: _fallback,
            maxWidth: 320,
          ),
        ),
      );
      final constrained = tester.widget<ConstrainedBox>(
        find.byWidgetPredicate(
          (widget) =>
              widget is ConstrainedBox && widget.constraints.maxWidth == 320,
        ),
      );
      expect(constrained.constraints.maxWidth, 320);
      expect(find.text('MainBlock'), findsOneWidget);
    });
  });

  group('TfPageLayoutRenderer medium fallback', () {
    testWidgets('forum medium falls back to expanded layout', (tester) async {
      final layout = TfPageLayout(
        slots: {
          'main': _slot([_note('m', 'ExpandedForumBlock')]),
        },
      );
      final config = _configFor('forum', {
        TfLayoutSize.expanded: layout,
        TfLayoutSize.compact: null,
        TfLayoutSize.medium: null,
      });
      await tester.pumpWidget(
        _harness(
          TfPageLayoutRenderer(
            page: 'forum',
            size: TfLayoutSize.medium,
            config: config,
            fallbackBuilder: _fallback,
          ),
        ),
      );
      expect(find.text('ExpandedForumBlock'), findsOneWidget);
      expect(find.text('legacy-fallback'), findsNothing);
    });

    testWidgets('forum medium falls back when expanded is missing', (
      tester,
    ) async {
      final layout = TfPageLayout(
        slots: {
          'main': _slot([_note('m', 'CompactForumBlock')]),
        },
      );
      final config = _configFor('forum', {TfLayoutSize.compact: layout});
      expect(config.pageLayout('forum', TfLayoutSize.medium), isNull);
      await tester.pumpWidget(
        _harness(
          TfPageLayoutRenderer(
            page: 'forum',
            size: TfLayoutSize.medium,
            config: config,
            fallbackBuilder: _fallback,
          ),
        ),
      );
      expect(find.text('legacy-fallback'), findsOneWidget);
      expect(find.text('CompactForumBlock'), findsNothing);
    });

    testWidgets('announcement medium falls back to compact layout', (
      tester,
    ) async {
      final layout = TfPageLayout(
        slots: {
          'main': _slot([_note('m', 'CompactAnnouncementBlock')]),
        },
      );
      final config = _configFor('announcement', {TfLayoutSize.compact: layout});
      await tester.pumpWidget(
        _harness(
          TfPageLayoutRenderer(
            page: 'announcement',
            size: TfLayoutSize.medium,
            config: config,
            fallbackBuilder: _fallback,
          ),
        ),
      );
      expect(find.text('CompactAnnouncementBlock'), findsOneWidget);
      expect(find.text('legacy-fallback'), findsNothing);
    });
  });
}
