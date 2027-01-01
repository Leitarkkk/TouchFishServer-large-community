import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:touchfish_client/l10n/app_localizations.dart';
import 'package:touchfish_client/models/layout_config.dart';
import 'package:touchfish_client/services/layout_compat_service.dart';
import 'package:touchfish_client/widgets/layout/layout_compat_guard.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LayoutCompatService.instance.resetForTest();
  });

  tearDown(() {
    LayoutCompatService.instance.resetForTest();
  });

  group('tfEvaluateCompatIssues', () {
    test('returns no issues for compatible healthy blocks', () {
      final issues = tfEvaluateCompatIssues(
        config: TfLayoutConfig.builtIn,
        textScaleFactor: 1.0,
        blocks: const [
          TfMeasuredBlockRect(
            blockId: 'a',
            blockType: 'hero',
            rect: Rect.fromLTWH(0, 0, 300, 120),
            allowOverlap: false,
            isFixedHeight: true,
            minWidth: 160,
            minHeight: 80,
          ),
          TfMeasuredBlockRect(
            blockId: 'b',
            blockType: 'forum_feed',
            rect: Rect.fromLTWH(0, 120, 300, 240),
            allowOverlap: false,
            isFixedHeight: false,
            minWidth: 200,
            minHeight: 160,
          ),
        ],
      );
      expect(issues, isEmpty);
    });

    test('detects overlapping non-exempt blocks once per pair', () {
      final issues = tfEvaluateCompatIssues(
        config: TfLayoutConfig.builtIn,
        textScaleFactor: 1.0,
        blocks: const [
          TfMeasuredBlockRect(
            blockId: 'a',
            blockType: 'hero',
            rect: Rect.fromLTWH(0, 0, 100, 100),
            allowOverlap: false,
            isFixedHeight: false,
            minWidth: 50,
            minHeight: 50,
          ),
          TfMeasuredBlockRect(
            blockId: 'b',
            blockType: 'hero',
            rect: Rect.fromLTWH(50, 50, 100, 100),
            allowOverlap: false,
            isFixedHeight: false,
            minWidth: 50,
            minHeight: 50,
          ),
          // Borderline 2x2 area (4.0) should not trigger (> 4.0 required).
          TfMeasuredBlockRect(
            blockId: 'c',
            blockType: 'hero',
            rect: Rect.fromLTWH(148, 148, 100, 100),
            allowOverlap: false,
            isFixedHeight: false,
            minWidth: 50,
            minHeight: 50,
          ),
        ],
      );
      final overlaps = issues
          .where((i) => i.kind == TfCompatIssueKind.interactiveOverlap)
          .toList();
      expect(overlaps, hasLength(1));
      expect(overlaps.first.blockId, 'a');
    });

    test('exempts overlap when either block sets allowOverlap true', () {
      final issues = tfEvaluateCompatIssues(
        config: TfLayoutConfig.builtIn,
        textScaleFactor: 1.0,
        blocks: const [
          TfMeasuredBlockRect(
            blockId: 'a',
            blockType: 'hero',
            rect: Rect.fromLTWH(0, 0, 100, 100),
            allowOverlap: true,
            isFixedHeight: false,
            minWidth: 50,
            minHeight: 50,
          ),
          TfMeasuredBlockRect(
            blockId: 'b',
            blockType: 'hero',
            rect: Rect.fromLTWH(20, 20, 100, 100),
            allowOverlap: false,
            isFixedHeight: false,
            minWidth: 50,
            minHeight: 50,
          ),
        ],
      );
      expect(issues, isEmpty);
    });

    test('triggers largeFontFixedHeight at 1.7x text scale when fixed height exists', () {
      final issues = tfEvaluateCompatIssues(
        config: TfLayoutConfig.builtIn,
        textScaleFactor: 1.7,
        blocks: const [
          TfMeasuredBlockRect(
            blockId: 'banner',
            blockType: 'hero',
            rect: Rect.fromLTWH(0, 0, 300, 100),
            allowOverlap: false,
            isFixedHeight: true,
            minWidth: 100,
            minHeight: 60,
          ),
          TfMeasuredBlockRect(
            blockId: 'badge',
            blockType: 'spacer',
            rect: Rect.fromLTWH(0, 120, 300, 80),
            allowOverlap: false,
            isFixedHeight: true,
            minWidth: 100,
            minHeight: 40,
          ),
        ],
      );
      final fontIssues = issues
          .where((i) => i.kind == TfCompatIssueKind.largeFontFixedHeight)
          .toList();
      expect(fontIssues, hasLength(1));
      expect(fontIssues.first.blockId, 'banner');
    });

    test('triggers blockTooSmallOrOverflow when below min size minus 1px', () {
      final issues = tfEvaluateCompatIssues(
        config: TfLayoutConfig.builtIn,
        textScaleFactor: 1.0,
        blocks: const [
          TfMeasuredBlockRect(
            blockId: 'small',
            blockType: 'forum_feed',
            rect: Rect.fromLTWH(0, 0, 198, 120),
            allowOverlap: false,
            isFixedHeight: false,
            minWidth: 200,
            minHeight: 100,
          ),
          TfMeasuredBlockRect(
            blockId: 'exact-tolerance',
            blockType: 'forum_feed',
            rect: Rect.fromLTWH(0, 150, 199.5, 99.5),
            allowOverlap: false,
            isFixedHeight: false,
            minWidth: 200,
            minHeight: 100,
          ),
        ],
      );
      final sizeIssues = issues
          .where((i) => i.kind == TfCompatIssueKind.blockTooSmallOrOverflow)
          .toList();
      expect(sizeIssues, hasLength(1));
      expect(sizeIssues.first.blockId, 'small');
    });

    test('only enforces minHeight on fixed-height freeform blocks', () {
      final issues = tfEvaluateCompatIssues(
        config: TfLayoutConfig.builtIn,
        textScaleFactor: 1.0,
        blocks: const [
          TfMeasuredBlockRect(
            blockId: 'grid-loading',
            blockType: 'topic_stream',
            rect: Rect.fromLTWH(0, 0, 824, 80),
            allowOverlap: false,
            isFixedHeight: false,
            minWidth: 320,
            minHeight: 240,
          ),
          TfMeasuredBlockRect(
            blockId: 'free-short',
            blockType: 'community_pulse',
            rect: Rect.fromLTWH(0, 100, 320, 126),
            allowOverlap: false,
            isFixedHeight: true,
            minWidth: 220,
            minHeight: 140,
          ),
        ],
      );
      final sizeIssues = issues
          .where((i) => i.kind == TfCompatIssueKind.blockTooSmallOrOverflow)
          .toList();
      expect(sizeIssues, hasLength(1));
      expect(sizeIssues.first.blockId, 'free-short');
    });

    test('triggers schemaIncompatible and renderError', () {
      final issues = tfEvaluateCompatIssues(
        config: TfLayoutConfig(schema: kLayoutSupportedSchema + 1),
        textScaleFactor: 1.0,
        blocks: const [
          TfMeasuredBlockRect(
            blockId: 'broken',
            blockType: 'forum_feed',
            rect: Rect.fromLTWH(0, 0, 300, 200),
            allowOverlap: false,
            isFixedHeight: false,
            minWidth: 100,
            minHeight: 100,
            hasError: true,
          ),
        ],
      );
      expect(
        issues.map((i) => i.kind),
        containsAll([
          TfCompatIssueKind.schemaIncompatible,
          TfCompatIssueKind.renderError,
        ]),
      );
    });
  });

  group('TfLayoutCompatGuard', () {
    Widget buildOverlappingChild() {
      return Stack(
        children: [
          Positioned(
            left: 0,
            top: 0,
            width: 120,
            height: 120,
            child: MetaData(
              metaData: const {
                'tf_layout_block': true,
                'id': 'b1',
                'type': 'hero',
                'overlap': false,
                'fixed_height': false,
                'min_w': 50,
                'min_h': 50,
              },
              child: const SizedBox.expand(),
            ),
          ),
          Positioned(
            left: 60,
            top: 60,
            width: 120,
            height: 120,
            child: MetaData(
              metaData: const {
                'tf_layout_block': true,
                'id': 'b2',
                'type': 'hero',
                'overlap': false,
                'fixed_height': false,
                'min_w': 50,
                'min_h': 50,
              },
              child: const SizedBox.expand(),
            ),
          ),
        ],
      );
    }

    testWidgets(
      'prompts on overlap and choosing compat without remember sets session choice only',
      (tester) async {
        const site = 'https://guard-session.example:443';
        await LayoutCompatService.instance.init();

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: TfLayoutCompatGuard(
                communityKeyOverride: site,
                layoutVersionOverride: 3,
                rawConfigOverride: TfLayoutConfig.builtIn,
                child: buildOverlappingChild(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('检测到布局显示异常'), findsOneWidget);
        expect(find.text('记住此社区的选择'), findsOneWidget);

        await tester.tap(find.text('以兼容模式打开'));
        await tester.pumpAndSettle();

        expect(
          LayoutCompatService.instance.modeFor(site),
          TfCommunityDisplayMode.auto,
        );
        expect(LayoutCompatService.instance.isCompatActiveFor(site), isTrue);
        expect(LayoutCompatService.instance.hasPrompted(site, 3), isTrue);
      },
    );

    testWidgets(
      'checking remember and keeping site layout persists site mode',
      (tester) async {
        const site = 'https://guard-keep.example:443';
        await LayoutCompatService.instance.init();

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: TfLayoutCompatGuard(
                communityKeyOverride: site,
                layoutVersionOverride: 1,
                rawConfigOverride: TfLayoutConfig.builtIn,
                child: buildOverlappingChild(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('记住此社区的选择'));
        await tester.pump();
        await tester.tap(find.text('保持原样'));
        await tester.pumpAndSettle();

        expect(
          LayoutCompatService.instance.modeFor(site),
          TfCommunityDisplayMode.site,
        );
        expect(LayoutCompatService.instance.isCompatActiveFor(site), isFalse);
      },
    );

    testWidgets(
      'draft preview suppresses modal dialog and shows diagnostic badge with exit action',
      (tester) async {
        const site = 'https://guard-draft.example:443';
        var exited = false;
        await LayoutCompatService.instance.init();

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: TfLayoutCompatGuard(
                communityKeyOverride: site,
                layoutVersionOverride: 2,
                rawConfigOverride: TfLayoutConfig.builtIn,
                draftPreviewOverride: true,
                onExitDraftPreview: () => exited = true,
                child: buildOverlappingChild(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('检测到布局显示异常'), findsNothing);
        expect(find.textContaining('草稿预览中 · 发现 1 项异常'), findsOneWidget);
        expect(find.text('退出预览'), findsOneWidget);

        await tester.tap(find.text('退出预览'));
        await tester.pump();
        expect(exited, isTrue);
      },
    );

    testWidgets('draft preview badge reports pass when no issues found', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: TfLayoutCompatGuard(
              communityKeyOverride: 'https://guard-ok.example:443',
              layoutVersionOverride: 1,
              rawConfigOverride: TfLayoutConfig.builtIn,
              draftPreviewOverride: true,
              child: SizedBox(width: 300, height: 300),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('草稿预览中 · 兼容检测通过'), findsOneWidget);
      expect(find.text('退出预览'), findsOneWidget);
    });
  });
}
