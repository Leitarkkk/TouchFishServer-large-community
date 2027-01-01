import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:touchfish_client/l10n/app_localizations.dart';
import 'package:touchfish_client/models/forum_model.dart';
import 'package:touchfish_client/models/layout_block_specs.dart';
import 'package:touchfish_client/models/layout_config.dart';
import 'package:touchfish_client/models/settings_service.dart';
import 'package:touchfish_client/widgets/layout/block_registry.dart';
import 'package:touchfish_client/widgets/layout/blocks/forum_blocks.dart';
import 'package:touchfish_client/widgets/layout/slot_renderer.dart';

Widget _canvasHarness(Widget child, {required double width}) {
  return MaterialApp(
    locale: const Locale('en'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: SingleChildScrollView(
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: width, child: child),
        ),
      ),
    ),
  );
}

List<Map<String, dynamic>> _collectBlockMetas(WidgetTester tester) {
  return tester
      .widgetList<MetaData>(find.byType(MetaData))
      .map((widget) => widget.metaData)
      .whereType<Map<String, dynamic>>()
      .where((map) => map['tf_layout_block'] == true)
      .toList(growable: false);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SettingsService.instance.debugReset();
    TfLayoutBlockRegistry.resetForTest();
    TfBlockErrorReporter.reset();
  });

  tearDown(() {
    TfLayoutBlockRegistry.resetForTest();
    TfBlockErrorReporter.reset();
  });

  group('TfSlotRenderer free canvas scaling', () {
    for (final spec in [
      (size: TfLayoutSize.compact, designWidth: 390, actualWidth: 312.0),
      (size: TfLayoutSize.medium, designWidth: 768, actualWidth: 640.0),
      (size: TfLayoutSize.expanded, designWidth: 1280, actualWidth: 960.0),
    ]) {
      testWidgets('scales positions and sizes proportionally on ${spec.size.name}', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final scale = spec.actualWidth / spec.designWidth;
        await tester.pumpWidget(
          _canvasHarness(
            TfSlotRenderer(
              slot: TfSlotLayout(
                mode: TfLayoutSlotMode.free,
                designWidth: spec.designWidth,
                blocks: const [
                  TfLayoutBlock(
                    id: 'card-a',
                    type: 'custom_note',
                    title: 'A',
                    x: 10,
                    y: 40,
                    w: 50,
                    h: 200,
                    z: 1,
                  ),
                ],
              ),
              page: 'forum',
              size: spec.size,
              config: TfLayoutConfig.builtIn,
            ),
            width: spec.actualWidth,
          ),
        );

        final rect = tester.getRect(find.byKey(const ValueKey('tf-block-card-a')));
        expect(rect.left, closeTo(0.10 * spec.actualWidth, 0.5));
        expect(rect.width, closeTo(0.50 * spec.actualWidth, 0.5));
        expect(rect.top, closeTo(40.0 * scale, 0.5));
        expect(rect.height, closeTo(200.0 * scale, 0.5));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('forces full width for message_panel on compact', (
      tester,
    ) async {
      TfLayoutBlockRegistry.register(
        'message_panel',
        (context, block, scope) => const ColoredBox(color: Colors.blue),
      );
      await tester.pumpWidget(
        _canvasHarness(
          TfSlotRenderer(
            slot: const TfSlotLayout(
              mode: TfLayoutSlotMode.free,
              designWidth: 390,
              blocks: [
                TfLayoutBlock(
                  id: 'msg',
                  type: 'message_panel',
                  x: 25,
                  y: 20,
                  w: 40,
                  h: 360,
                  z: 1,
                ),
              ],
            ),
            page: 'chat_detail',
            size: TfLayoutSize.compact,
            config: TfLayoutConfig.builtIn,
          ),
          width: 360,
        ),
      );

      final rect = tester.getRect(find.byKey(const ValueKey('tf-block-msg')));
      expect(rect.left, closeTo(0.0, 0.5));
      expect(rect.width, closeTo(360.0, 0.5));
      expect(tester.takeException(), isNull);
    });
  });

  group('TfSlotRenderer free canvas stacking & rotation', () {
    testWidgets('sorts blocks stably by ascending z (higher z on top)', (
      tester,
    ) async {
      await tester.pumpWidget(
        _canvasHarness(
          TfSlotRenderer(
            slot: const TfSlotLayout(
              mode: TfLayoutSlotMode.free,
              designWidth: 400,
              blocks: [
                TfLayoutBlock(
                  id: 'top',
                  type: 'custom_note',
                  title: 'Top',
                  x: 0,
                  y: 0,
                  w: 60,
                  h: 100,
                  z: 10,
                ),
                TfLayoutBlock(
                  id: 'low-1',
                  type: 'custom_note',
                  title: 'Low 1',
                  x: 0,
                  y: 0,
                  w: 60,
                  h: 100,
                  z: 2,
                ),
                TfLayoutBlock(
                  id: 'low-2',
                  type: 'custom_note',
                  title: 'Low 2',
                  x: 0,
                  y: 0,
                  w: 60,
                  h: 100,
                  z: 2,
                ),
                TfLayoutBlock(
                  id: 'mid',
                  type: 'custom_note',
                  title: 'Mid',
                  x: 0,
                  y: 0,
                  w: 60,
                  h: 100,
                  z: 5,
                ),
              ],
            ),
            page: 'forum',
            size: TfLayoutSize.expanded,
            config: TfLayoutConfig.builtIn,
          ),
          width: 400,
        ),
      );

      final stack = tester.widget<Stack>(
        find.descendant(
          of: find.byType(TfSlotRenderer),
          matching: find.byType(Stack),
        ),
      );
      final ids = stack.children
          .whereType<Positioned>()
          .map((p) => (p.child as KeyedSubtree).key)
          .map((k) => (k as ValueKey<String>).value)
          .toList(growable: false);
      expect(ids, [
        'tf-block-low-1',
        'tf-block-low-2',
        'tf-block-mid',
        'tf-block-top',
      ]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('rotated blocks (-20 and 30 deg) keep buttons clickable', (
      tester,
    ) async {
      var negClicks = 0;
      var posClicks = 0;
      TfLayoutBlockRegistry.register('search_bar', (context, block, scope) {
        return Center(
          child: ElevatedButton(
            onPressed: () {
              if (block.id == 'rot-neg') negClicks++;
              if (block.id == 'rot-pos') posClicks++;
            },
            child: Text('Tap ${block.id}'),
          ),
        );
      });

      await tester.pumpWidget(
        _canvasHarness(
          TfSlotRenderer(
            slot: const TfSlotLayout(
              mode: TfLayoutSlotMode.free,
              designWidth: 800,
              blocks: [
                TfLayoutBlock(
                  id: 'rot-neg',
                  type: 'search_bar',
                  x: 10,
                  y: 80,
                  w: 30,
                  h: 120,
                  z: 1,
                  rotate: -20,
                ),
                TfLayoutBlock(
                  id: 'rot-pos',
                  type: 'search_bar',
                  x: 55,
                  y: 80,
                  w: 30,
                  h: 120,
                  z: 2,
                  rotate: 30,
                ),
                TfLayoutBlock(
                  id: 'spacer',
                  type: 'custom_note',
                  x: 0,
                  y: 260,
                  w: 10,
                  h: 60,
                  z: 0,
                ),
              ],
            ),
            page: 'forum',
            size: TfLayoutSize.expanded,
            config: TfLayoutConfig.builtIn,
          ),
          width: 800,
        ),
      );

      final negTransform = tester.widget<Transform>(
        find.descendant(
          of: find.byKey(const ValueKey('tf-block-rot-neg')),
          matching: find.byType(Transform),
        ).first,
      );
      final posTransform = tester.widget<Transform>(
        find.descendant(
          of: find.byKey(const ValueKey('tf-block-rot-pos')),
          matching: find.byType(Transform),
        ).first,
      );
      expect(
        negTransform.transform.entry(1, 0),
        closeTo(math.sin(-20.0 * math.pi / 180.0), 0.001),
      );
      expect(
        posTransform.transform.entry(1, 0),
        closeTo(math.sin(30.0 * math.pi / 180.0), 0.001),
      );

      await tester.tap(find.text('Tap rot-neg'));
      await tester.tap(find.text('Tap rot-pos'));
      await tester.pump();
      expect(negClicks, 1);
      expect(posClicks, 1);
      expect(tester.takeException(), isNull);
    });
  });

  group('TfSlotRenderer fixed height & scroll isolation', () {
    testWidgets('tall non-scrolling block does not squeeze adjacent block', (
      tester,
    ) async {
      TfLayoutBlockRegistry.register(
        'invite_card',
        (context, block, scope) => const SizedBox(
          height: 900,
          child: Align(
            alignment: Alignment.topCenter,
            child: Text('Very tall content'),
          ),
        ),
      );
      await tester.pumpWidget(
        _canvasHarness(
          TfSlotRenderer(
            slot: const TfSlotLayout(
              mode: TfLayoutSlotMode.free,
              designWidth: 400,
              blocks: [
                TfLayoutBlock(
                  id: 'tall',
                  type: 'invite_card',
                  x: 0,
                  y: 0,
                  w: 100,
                  h: 120,
                  z: 1,
                ),
                TfLayoutBlock(
                  id: 'neighbor',
                  type: 'custom_note',
                  title: 'Neighbor',
                  x: 0,
                  y: 130,
                  w: 100,
                  h: 100,
                  z: 1,
                ),
              ],
            ),
            page: 'forum',
            size: TfLayoutSize.compact,
            config: TfLayoutConfig.builtIn,
          ),
          width: 400,
        ),
      );

      final tallRect = tester.getRect(find.byKey(const ValueKey('tf-block-tall')));
      final neighborRect = tester.getRect(
        find.byKey(const ValueKey('tf-block-neighbor')),
      );
      expect(tallRect.height, closeTo(120.0, 0.5));
      expect(neighborRect.top, closeTo(130.0, 0.5));
      expect(neighborRect.height, closeTo(100.0, 0.5));
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('tf-block-tall')),
          matching: find.byType(SingleChildScrollView),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('self-scrolling block avoids outer SingleChildScrollView', (
      tester,
    ) async {
      TfLayoutBlockRegistry.register(
        'message_panel',
        (context, block, scope) => const SizedBox.expand(),
      );
      await tester.pumpWidget(
        _canvasHarness(
          TfSlotRenderer(
            slot: const TfSlotLayout(
              mode: TfLayoutSlotMode.free,
              designWidth: 400,
              blocks: [
                TfLayoutBlock(
                  id: 'msg',
                  type: 'message_panel',
                  x: 0,
                  y: 0,
                  w: 100,
                  h: 360,
                  z: 1,
                ),
              ],
            ),
            page: 'chat_detail',
            size: TfLayoutSize.compact,
            config: TfLayoutConfig.builtIn,
          ),
          width: 400,
        ),
      );

      expect(
        find.descendant(
          of: find.byKey(const ValueKey('tf-block-msg')),
          matching: find.byType(SingleChildScrollView),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('TfRenderedBlockMeta & TfBlockErrorReporter', () {
    testWidgets('mounts MetaData in free mode with expected fields', (
      tester,
    ) async {
      await tester.pumpWidget(
        _canvasHarness(
          TfSlotRenderer(
            slot: const TfSlotLayout(
              mode: TfLayoutSlotMode.free,
              designWidth: 600,
              blocks: [
                TfLayoutBlock(
                  id: 'note-1',
                  type: 'custom_note',
                  overlap: true,
                  x: 0,
                  y: 0,
                  w: 50,
                  h: 140,
                ),
                TfLayoutBlock(
                  id: 'search-1',
                  type: 'search_bar',
                  overlap: false,
                  x: 50,
                  y: 0,
                  w: 50,
                  h: 80,
                ),
              ],
            ),
            page: 'forum',
            size: TfLayoutSize.expanded,
            config: TfLayoutConfig.builtIn,
          ),
          width: 600,
        ),
      );

      final metas = _collectBlockMetas(tester);
      expect(metas.length, 2);

      final noteMeta = metas.firstWhere((m) => m['id'] == 'note-1');
      expect(noteMeta, {
        'tf_layout_block': true,
        'id': 'note-1',
        'type': 'custom_note',
        'overlap': true,
        'fixed_height': true,
        'min_w': kLayoutBlocks['custom_note']!.minWidth.toDouble(),
        'min_h': kLayoutBlocks['custom_note']!.minHeight.toDouble(),
        'interactive': false,
      });

      final searchMeta = metas.firstWhere((m) => m['id'] == 'search-1');
      expect(searchMeta, {
        'tf_layout_block': true,
        'id': 'search-1',
        'type': 'search_bar',
        'overlap': false,
        'fixed_height': true,
        'min_w': kLayoutBlocks['search_bar']!.minWidth.toDouble(),
        'min_h': kLayoutBlocks['search_bar']!.minHeight.toDouble(),
        'interactive': true,
      });
    });

    testWidgets('mounts MetaData in grid mode with fixed_height false', (
      tester,
    ) async {
      await tester.pumpWidget(
        _canvasHarness(
          TfSlotRenderer(
            slot: const TfSlotLayout(
              mode: TfLayoutSlotMode.grid,
              blocks: [
                TfLayoutBlock(id: 'mast-1', type: 'masthead', span: 12),
              ],
            ),
            page: 'forum',
            size: TfLayoutSize.expanded,
            config: TfLayoutConfig.builtIn,
          ),
          width: 600,
        ),
      );

      final metas = _collectBlockMetas(tester);
      expect(metas, hasLength(1));
      expect(metas.first['id'], 'mast-1');
      expect(metas.first['fixed_height'], isFalse);
      expect(metas.first['interactive'], isFalse);
    });

    testWidgets('TfBlockErrorReporter records, clears, and resets errors', (
      tester,
    ) async {
      var shouldThrow = true;
      TfLayoutBlockRegistry.register('invite_card', (context, block, scope) {
        if (shouldThrow) throw StateError('boom');
        return const Text('Recovered');
      });

      Widget buildWidget() => _canvasHarness(
        TfSlotRenderer(
          slot: const TfSlotLayout(
            mode: TfLayoutSlotMode.free,
            designWidth: 400,
            blocks: [
              TfLayoutBlock(
                id: 'flaky',
                type: 'invite_card',
                x: 0,
                y: 0,
                w: 100,
                h: 160,
              ),
            ],
          ),
          page: 'forum',
          size: TfLayoutSize.compact,
          config: TfLayoutConfig.builtIn,
        ),
        width: 400,
      );

      await tester.pumpWidget(buildWidget());
      expect(tester.takeException(), isNull);
      expect(TfBlockErrorReporter.recentErrorBlockIds.value, {'flaky'});

      shouldThrow = false;
      await tester.pumpWidget(buildWidget());
      expect(find.text('Recovered'), findsOneWidget);
      expect(TfBlockErrorReporter.recentErrorBlockIds.value, isEmpty);

      TfBlockErrorReporter.report('manual-1');
      TfBlockErrorReporter.report('manual-2');
      expect(TfBlockErrorReporter.recentErrorBlockIds.value, {
        'manual-1',
        'manual-2',
      });
      TfBlockErrorReporter.clear('manual-1');
      expect(TfBlockErrorReporter.recentErrorBlockIds.value, {'manual-2'});
      TfBlockErrorReporter.reset();
      expect(TfBlockErrorReporter.recentErrorBlockIds.value, isEmpty);
    });
  });

  group('ForumBoardDirectoryBlock row contrast with background image', () {
    testWidgets('adds translucent surface backdrop when background image is on', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        'backgroundImagePath': '/fake/bg.png',
      });
      SettingsService.instance.debugReset();
      await SettingsService.instance.init();

      final now = DateTime(2025, 1, 1);
      await tester.pumpWidget(
        _canvasHarness(
          ForumBoardDirectoryBlock(
            block: const TfLayoutBlock(
              id: 'boards-row',
              type: 'board_directory',
              variant: 'row',
            ),
            scope: const TfLayoutBlockContext(
              page: 'forum',
              size: TfLayoutSize.compact,
              config: TfLayoutConfig.builtIn,
            ),
            loader: () async => ForumBoardDirectoryData(
              forums: [
                Forum(
                  id: '1',
                  name: 'General',
                  description: 'General talk',
                  isPublic: true,
                  isCommunity: true,
                  createdByUid: '1',
                  createdAt: now,
                  updatedAt: now,
                ),
              ],
            ),
          ),
          width: 360,
        ),
      );
      await tester.pumpAndSettle();

      final materials = tester
          .widgetList<Material>(
            find.descendant(
              of: find.byType(ForumBoardDirectoryBlock),
              matching: find.byType(Material),
            ),
          )
          .where((m) => m.shape is RoundedRectangleBorder)
          .toList(growable: false);
      expect(materials, isNotEmpty);
      expect(materials.first.color!.a, lessThanOrEqualTo(0.75));
      expect(find.text('General'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
