import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:touchfish_client/l10n/app_localizations.dart';
import 'package:touchfish_client/models/layout_config.dart';
import 'package:touchfish_client/models/settings_service.dart';
import 'package:touchfish_client/services/community_service.dart';
import 'package:touchfish_client/widgets/layout/block_registry.dart';
import 'package:touchfish_client/widgets/layout/blocks/community_pulse_block.dart';
import 'package:touchfish_client/widgets/layout/blocks/custom_note_block.dart';
import 'package:touchfish_client/widgets/layout/blocks/invite_card_block.dart';
import 'package:touchfish_client/widgets/layout/blocks/masthead_block.dart';
import 'package:touchfish_client/widgets/layout/blocks/search_bar_block.dart';
import 'package:touchfish_client/widgets/markdown_renderer.dart';

TfLayoutBlockContext _scope(String page) => TfLayoutBlockContext(
  page: page,
  size: TfLayoutSize.expanded,
  config: TfLayoutConfig.builtIn,
);

Widget _harness(Widget child) {
  return MaterialApp(
    locale: const Locale('en'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );
}

Widget _routerHarness(Widget child) {
  final router = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(
        path: '/',
        builder: (context, state) =>
            Scaffold(body: SingleChildScrollView(child: child)),
      ),
      GoRoute(
        path: '/forum/search',
        builder: (context, state) =>
            const Scaffold(body: Text('forum-search-page')),
      ),
      GoRoute(
        path: '/search',
        builder: (context, state) =>
            const Scaffold(body: Text('universal-search-page')),
      ),
    ],
  );
  return MaterialApp.router(
    locale: const Locale('en'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    routerConfig: router,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SettingsService.instance.debugReset();
  });

  group('masthead', () {
    testWidgets('falls back to localized page title and renders subtitle', (
      tester,
    ) async {
      const block = TfLayoutBlock(
        id: 'm',
        type: 'masthead',
        variant: 'editorial',
        params: {'subtitle': 'Weekly digest'},
      );
      await tester.pumpWidget(
        _harness(MastheadBlock(block: block, scope: _scope('forum'))),
      );
      expect(find.text('Forum'), findsOneWidget);
      expect(find.text('Weekly digest'), findsOneWidget);
    });

    testWidgets('uses block title when present for every variant', (
      tester,
    ) async {
      for (final variant in ['editorial', 'center', 'compact']) {
        final block = TfLayoutBlock(
          id: 'm-$variant',
          type: 'masthead',
          variant: variant,
          title: 'Custom title',
        );
        await tester.pumpWidget(
          _harness(MastheadBlock(block: block, scope: _scope('account'))),
        );
        await tester.pump();
        expect(find.text('Custom title'), findsOneWidget, reason: variant);
        expect(tester.takeException(), isNull, reason: variant);
      }
    });
  });

  group('custom_note', () {
    testWidgets('renders markdown body with selectable renderer', (
      tester,
    ) async {
      const block = TfLayoutBlock(
        id: 'n',
        type: 'custom_note',
        title: 'Notice',
        params: {'body': '**Hello** layout note'},
      );
      await tester.pumpWidget(
        _harness(CustomNoteBlock(block: block, scope: _scope('forum'))),
      );
      await tester.pump();
      expect(find.text('Notice'), findsOneWidget);
      expect(find.byType(MarkdownRenderer), findsOneWidget);
      final renderer = tester.widget<MarkdownRenderer>(
        find.byType(MarkdownRenderer),
      );
      expect(renderer.selectable, isTrue);
      expect(renderer.allowImages, isFalse);
      expect(find.textContaining('Hello', findRichText: true), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('does not render remote images', (tester) async {
      const block = TfLayoutBlock(
        id: 'n-img',
        type: 'custom_note',
        params: {'body': 'before ![remote](https://example.com/a.png) after'},
      );
      await tester.pumpWidget(
        _harness(CustomNoteBlock(block: block, scope: _scope('forum'))),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(Image), findsNothing);
      expect(find.byType(RawImage), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('empty body collapses or shows compact empty state', (
      tester,
    ) async {
      const block = TfLayoutBlock(id: 'empty', type: 'custom_note');
      await tester.pumpWidget(
        _harness(CustomNoteBlock(block: block, scope: _scope('forum'))),
      );
      expect(find.byType(Card), findsNothing);
      expect(find.byType(MarkdownRenderer), findsNothing);

      const titled = TfLayoutBlock(
        id: 'empty-titled',
        type: 'custom_note',
        title: 'Notice',
      );
      await tester.pumpWidget(
        _harness(CustomNoteBlock(block: titled, scope: _scope('forum'))),
      );
      expect(find.text('Notice'), findsOneWidget);
      expect(find.text('No content'), findsOneWidget);
      expect(find.byType(MarkdownRenderer), findsNothing);
    });
  });

  group('search_bar', () {
    testWidgets('uses custom placeholder and falls back per page', (
      tester,
    ) async {
      const custom = TfLayoutBlock(
        id: 's',
        type: 'search_bar',
        params: {'placeholder': 'Find a topic'},
      );
      await tester.pumpWidget(
        _harness(SearchBarBlock(block: custom, scope: _scope('forum'))),
      );
      expect(find.text('Find a topic'), findsOneWidget);

      const fallback = TfLayoutBlock(id: 's2', type: 'search_bar');
      await tester.pumpWidget(
        _harness(SearchBarBlock(block: fallback, scope: _scope('forum'))),
      );
      expect(find.text('Search forums or posts'), findsOneWidget);

      await tester.pumpWidget(
        _harness(SearchBarBlock(block: fallback, scope: _scope('account'))),
      );
      expect(
        find.text('Search users, groups or messages (U123 / G123 for exact lookup)'),
        findsOneWidget,
      );
    });

    testWidgets('tapping forum search navigates to forum search route', (
      tester,
    ) async {
      const block = TfLayoutBlock(id: 's', type: 'search_bar');
      await tester.pumpWidget(
        _routerHarness(SearchBarBlock(block: block, scope: _scope('forum'))),
      );
      await tester.tap(find.byType(SearchBarBlock));
      await tester.pumpAndSettle();
      expect(find.text('forum-search-page'), findsOneWidget);
    });

    testWidgets('tapping non-forum search navigates to universal search', (
      tester,
    ) async {
      const block = TfLayoutBlock(id: 's', type: 'search_bar');
      await tester.pumpWidget(
        _routerHarness(SearchBarBlock(block: block, scope: _scope('account'))),
      );
      await tester.tap(find.byType(SearchBarBlock));
      await tester.pumpAndSettle();
      expect(find.text('universal-search-page'), findsOneWidget);
    });
  });

  group('invite_card', () {
    testWidgets('shows community invite code and copies it', (tester) async {
      SharedPreferences.setMockInitialValues({
        'communities_v1': jsonEncode({
          'active': 'https://a.example',
          'legacyOwner': null,
          'servers': [
            {
              'displayName': 'Alpha',
              'address': 'a.example',
              'apiPort': '443',
              'tcpPort': '',
              'useHttps': true,
              'code': 'ABC123',
            },
          ],
        }),
      });
      await CommunityService.instance.reload();
      expect(CommunityService.instance.active?.code, 'ABC123');

      final calls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );

      const block = TfLayoutBlock(id: 'i', type: 'invite_card');
      await tester.pumpWidget(
        _harness(InviteCardBlock(block: block, scope: _scope('forum'))),
      );
      expect(find.text('Invite pass'), findsOneWidget);
      expect(find.text('ABC123'), findsOneWidget);

      await tester.tap(find.byTooltip('Copy code'));
      await tester.pumpAndSettle();
      expect(
        calls.any(
          (call) =>
              call.method == 'Clipboard.setData' &&
              (call.arguments as Map)['text'] == 'ABC123',
        ),
        isTrue,
      );
      expect(find.text('Invite code copied'), findsOneWidget);
    });

    testWidgets('shows friendly empty state without a community code', (
      tester,
    ) async {
      await CommunityService.instance.reload();
      expect(CommunityService.instance.active?.code, isNull);

      const block = TfLayoutBlock(id: 'i', type: 'invite_card');
      await tester.pumpWidget(
        _harness(InviteCardBlock(block: block, scope: _scope('forum'))),
      );
      expect(
        find.text('No invite code is available for this community'),
        findsOneWidget,
      );
      expect(find.byTooltip('Copy code'), findsNothing);
    });
  });

  group('community_pulse', () {
    testWidgets('renders conservative placeholder with default and custom title', (
      tester,
    ) async {
      await CommunityService.instance.reload();
      const block = TfLayoutBlock(id: 'p', type: 'community_pulse');
      await tester.pumpWidget(
        _harness(CommunityPulseBlock(block: block, scope: _scope('forum'))),
      );
      expect(find.text('Community pulse'), findsOneWidget);
      expect(
        find.text("Community activity data isn't available yet"),
        findsOneWidget,
      );

      const titled = TfLayoutBlock(
        id: 'p2',
        type: 'community_pulse',
        title: 'Last 7 days',
      );
      await tester.pumpWidget(
        _harness(CommunityPulseBlock(block: titled, scope: _scope('forum'))),
      );
      expect(find.text('Last 7 days'), findsOneWidget);
    });
  });

  testWidgets('registry build dispatches generic builders', (tester) async {
    const block = TfLayoutBlock(
      id: 'note',
      type: 'custom_note',
      params: {'body': 'Body from registry'},
    );
    await tester.pumpWidget(
      _harness(
        Builder(
          builder: (context) => TfLayoutBlockRegistry.build(
            context,
            block,
            _scope('announcement'),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(CustomNoteBlock), findsOneWidget);
    expect(find.textContaining('Body from registry', findRichText: true), findsOneWidget);
  });
}
