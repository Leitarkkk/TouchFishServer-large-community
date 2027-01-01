import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:touchfish_client/l10n/app_localizations.dart';
import 'package:touchfish_client/models/announcement_model.dart';
import 'package:touchfish_client/models/layout_config.dart';
import 'package:touchfish_client/models/settings_service.dart';
import 'package:touchfish_client/screens/announcement_screen.dart';
import 'package:touchfish_client/widgets/layout/block_registry.dart';
import 'package:touchfish_client/widgets/layout/blocks/announcement_blocks.dart';
import 'package:touchfish_client/widgets/layout/page_layout_renderer.dart';
import 'package:touchfish_client/widgets/layout/tf_shell_app_bar.dart';
import 'package:touchfish_client/widgets/markdown_renderer.dart';

TfLayoutBlockContext _scope() => const TfLayoutBlockContext(
  page: 'announcement',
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

Announcement _announcement(
  int timestamp,
  String content, {
  int sender = 1,
  String? senderName,
}) {
  return Announcement(
    timeStamp: '$timestamp',
    sender: sender,
    content: content,
    senderName: senderName ?? 'Sender $sender',
  );
}

List<Announcement> _sampleAnnouncements([int count = 3]) {
  return [
    for (var i = 0; i < count; i++)
      _announcement(
        1700000000 - i * 60,
        '**Hello** announcement $i',
        sender: i + 1,
        senderName: 'User ${i + 1}',
      ),
  ];
}

TfLayoutBlock _feedBlock({
  String variant = 'list',
  int? pageSize,
  String title = '',
}) {
  return TfLayoutBlock(
    id: 'feed',
    type: 'announcement_feed',
    variant: variant,
    title: title,
    params: pageSize == null ? const {} : {'page_size': pageSize},
  );
}

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 20));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SettingsService.instance.debugReset();
    TfLayoutBlockRegistry.resetForTest();
    registerAnnouncementLayoutBlocks();
  });

  tearDown(() {
    TfLayoutBlockRegistry.resetForTest();
  });

  group('announcement block registration', () {
    test('registers real builders for announcement blocks', () {
      expect(
        TfLayoutBlockRegistry.builderFor('announcement_feed'),
        buildAnnouncementFeedBlock,
      );
      expect(
        TfLayoutBlockRegistry.builderFor('pinned_announcement'),
        buildPinnedAnnouncementBlock,
      );
      expect(
        TfLayoutBlockRegistry.builderFor('announcement_feed'),
        isNot(equals(null)),
      );
    });

    testWidgets('registry builders resolve injected scope loader', (
      tester,
    ) async {
      final items = _sampleAnnouncements(2);
      await tester.pumpWidget(
        _harness(
          AnnouncementBlockScope(
            loader: () async => items,
            child: Builder(
              builder: (context) => TfLayoutBlockRegistry.build(
                context,
                _feedBlock(variant: 'card'),
                _scope(),
              ),
            ),
          ),
        ),
      );
      await _flush(tester);
      expect(find.byType(AnnouncementCard), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });
  });

  group('announcement_feed variants', () {
    testWidgets('card variant renders cards and markdown content', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          AnnouncementFeedBlock(
            block: _feedBlock(variant: 'card'),
            scope: _scope(),
            loader: () async => _sampleAnnouncements(2),
          ),
        ),
      );
      await _flush(tester);

      expect(
        find.byKey(const ValueKey('announcement-feed-card')),
        findsOneWidget,
      );
      expect(find.byType(AnnouncementCard), findsNWidgets(2));
      expect(find.text('User 1'), findsOneWidget);
      expect(find.text('User 2'), findsOneWidget);
      expect(find.byType(MarkdownRenderer), findsNWidgets(2));
      expect(
        find.textContaining('Hello', findRichText: true),
        findsNWidgets(2),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('list variant renders compact rows distinct from cards', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          AnnouncementFeedBlock(
            block: _feedBlock(variant: 'list'),
            scope: _scope(),
            loader: () async => _sampleAnnouncements(2),
          ),
        ),
      );
      await _flush(tester);

      expect(
        find.byKey(const ValueKey('announcement-feed-list')),
        findsOneWidget,
      );
      expect(find.byType(AnnouncementListRow), findsNWidgets(2));
      expect(find.byType(AnnouncementCard), findsNothing);
      expect(find.byType(AnnouncementTimelineItem), findsNothing);
      expect(find.text('User 1'), findsOneWidget);
      expect(find.byType(MarkdownRenderer), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('timeline variant renders timeline items with timestamps', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          AnnouncementFeedBlock(
            block: _feedBlock(variant: 'timeline'),
            scope: _scope(),
            loader: () async => _sampleAnnouncements(2),
          ),
        ),
      );
      await _flush(tester);

      expect(
        find.byKey(const ValueKey('announcement-feed-timeline')),
        findsOneWidget,
      );
      expect(find.byType(AnnouncementTimelineItem), findsNWidgets(2));
      expect(find.byType(AnnouncementListRow), findsNothing);
      expect(find.text('User 1'), findsOneWidget);
      expect(find.byType(MarkdownRenderer), findsNWidgets(2));
      // Time stamps are rendered in the left column.
      expect(find.textContaining('2023-11-'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('slices loaded notifications to page_size', (tester) async {
      await tester.pumpWidget(
        _harness(
          AnnouncementFeedBlock(
            block: _feedBlock(variant: 'list', pageSize: 5),
            scope: _scope(),
            loader: () async => _sampleAnnouncements(8),
          ),
        ),
      );
      await _flush(tester);

      expect(find.byType(AnnouncementListRow), findsNWidgets(5));
      expect(find.text('User 5'), findsOneWidget);
      expect(find.text('User 6'), findsNothing);
    });

    test('clamps page_size between 5 and 50 with default 20', () {
      expect(announcementPageSize(_feedBlock(pageSize: 1)), 5);
      expect(announcementPageSize(_feedBlock(pageSize: 999)), 50);
      expect(announcementPageSize(_feedBlock()), 20);
      expect(
        announcementPageSize(
          const TfLayoutBlock(
            id: 'f',
            type: 'announcement_feed',
            params: {'page_size': 'bad'},
          ),
        ),
        20,
      );
    });

    testWidgets('renders loading skeleton before data arrives', (tester) async {
      final completer = Completer<List<Announcement>>();
      await tester.pumpWidget(
        _harness(
          AnnouncementFeedBlock(
            block: _feedBlock(variant: 'card'),
            scope: _scope(),
            loader: () => completer.future,
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey('announcement-feed-loading')),
        findsOneWidget,
      );
      expect(find.byType(AnnouncementCard), findsNothing);

      completer.complete(_sampleAnnouncements(1));
      await _flush(tester);
      expect(
        find.byKey(const ValueKey('announcement-feed-loading')),
        findsNothing,
      );
      expect(find.byType(AnnouncementCard), findsOneWidget);
    });

    testWidgets('shows error state and retries', (tester) async {
      var calls = 0;
      Future<List<Announcement>> loader() async {
        calls++;
        if (calls == 1) throw Exception('network down');
        return _sampleAnnouncements(1);
      }

      await tester.pumpWidget(
        _harness(
          AnnouncementFeedBlock(
            block: _feedBlock(variant: 'list'),
            scope: _scope(),
            loader: loader,
          ),
        ),
      );
      await _flush(tester);

      expect(
        find.byKey(const ValueKey('announcement-feed-error')),
        findsOneWidget,
      );
      expect(find.text('Failed to load announcements'), findsOneWidget);
      expect(find.byType(AnnouncementListRow), findsNothing);

      await tester.tap(find.text('Retry'));
      await _flush(tester);
      expect(calls, 2);
      expect(find.byType(AnnouncementListRow), findsOneWidget);
      expect(
        find.byKey(const ValueKey('announcement-feed-error')),
        findsNothing,
      );
    });

    testWidgets('renders empty state when no announcements exist', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          AnnouncementFeedBlock(
            block: _feedBlock(variant: 'list'),
            scope: _scope(),
            loader: () async => const <Announcement>[],
          ),
        ),
      );
      await _flush(tester);

      expect(
        find.byKey(const ValueKey('announcement-feed-empty')),
        findsOneWidget,
      );
      expect(find.text('No announcements yet'), findsOneWidget);
      expect(find.byType(AnnouncementListRow), findsNothing);
    });

    testWidgets('external refresh signal reloads the feed', (tester) async {
      var calls = 0;
      final signal = AnnouncementRefreshSignal();
      addTearDown(signal.dispose);
      Future<List<Announcement>> loader() async {
        calls++;
        return _sampleAnnouncements(1);
      }

      await tester.pumpWidget(
        _harness(
          AnnouncementFeedBlock(
            block: _feedBlock(variant: 'list'),
            scope: _scope(),
            loader: loader,
            refreshListenable: signal,
          ),
        ),
      );
      await _flush(tester);
      expect(calls, 1);

      signal.trigger();
      await _flush(tester);
      expect(calls, 2);
      expect(find.byType(AnnouncementListRow), findsOneWidget);
    });
  });

  group('announcement admin actions', () {
    testWidgets('shows edit and delete actions only for admins', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          AnnouncementFeedBlock(
            block: _feedBlock(variant: 'card'),
            scope: _scope(),
            loader: () async => _sampleAnnouncements(1),
            isAdmin: true,
          ),
        ),
      );
      await _flush(tester);
      expect(find.byTooltip('Edit Announcement'), findsOneWidget);
      expect(find.byTooltip('Delete announcement'), findsOneWidget);

      await tester.pumpWidget(
        _harness(
          AnnouncementFeedBlock(
            block: _feedBlock(variant: 'card'),
            scope: _scope(),
            loader: () async => _sampleAnnouncements(1),
            isAdmin: false,
          ),
        ),
      );
      await _flush(tester);
      expect(find.byTooltip('Edit Announcement'), findsNothing);
      expect(find.byTooltip('Delete announcement'), findsNothing);
    });

    testWidgets('list and timeline variants expose admin actions too', (
      tester,
    ) async {
      for (final variant in ['list', 'timeline']) {
        await tester.pumpWidget(
          _harness(
            AnnouncementFeedBlock(
              block: _feedBlock(variant: variant),
              scope: _scope(),
              loader: () async => _sampleAnnouncements(1),
              isAdmin: true,
            ),
          ),
        );
        await _flush(tester);
        expect(
          find.byTooltip('Edit Announcement'),
          findsOneWidget,
          reason: variant,
        );
        expect(
          find.byTooltip('Delete announcement'),
          findsOneWidget,
          reason: variant,
        );
      }
    });
  });

  group('markdown rendering setting', () {
    testWidgets('falls back to selectable text when markdown is disabled', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        'enableMarkdownRendering': false,
      });
      SettingsService.instance.debugReset();
      await SettingsService.instance.init();

      await tester.pumpWidget(
        _harness(
          AnnouncementFeedBlock(
            block: _feedBlock(variant: 'card'),
            scope: _scope(),
            loader: () async => _sampleAnnouncements(1),
          ),
        ),
      );
      await _flush(tester);

      expect(find.byType(MarkdownRenderer), findsNothing);
      expect(find.byType(SelectableText), findsOneWidget);
    });
  });

  group('pinned_announcement', () {
    testWidgets('shows the newest (first) announcement prominently', (
      tester,
    ) async {
      final items = [
        _announcement(
          1700000200,
          '**Pinned** newest body',
          sender: 7,
          senderName: 'Newest Admin',
        ),
        _announcement(
          1700000100,
          'Older body',
          sender: 8,
          senderName: 'Older Admin',
        ),
      ];
      await tester.pumpWidget(
        _harness(
          PinnedAnnouncementBlock(
            block: const TfLayoutBlock(id: 'pin', type: 'pinned_announcement'),
            scope: _scope(),
            loader: () async => items,
          ),
        ),
      );
      await _flush(tester);

      expect(
        find.byKey(const ValueKey('pinned-announcement-card')),
        findsOneWidget,
      );
      expect(find.text('Pinned'), findsOneWidget);
      expect(find.byIcon(Icons.push_pin), findsOneWidget);
      expect(find.text('Newest Admin'), findsOneWidget);
      expect(find.text('Older Admin'), findsNothing);
      expect(find.byType(MarkdownRenderer), findsOneWidget);
      expect(find.textContaining('Pinned', findRichText: true), findsWidgets);
      expect(
        find.textContaining('Older body', findRichText: true),
        findsNothing,
      );
    });

    testWidgets('renders nothing when list is empty', (tester) async {
      await tester.pumpWidget(
        _harness(
          PinnedAnnouncementBlock(
            block: const TfLayoutBlock(id: 'pin', type: 'pinned_announcement'),
            scope: _scope(),
            loader: () async => const <Announcement>[],
          ),
        ),
      );
      await _flush(tester);

      expect(
        find.byKey(const ValueKey('pinned-announcement-card')),
        findsNothing,
      );
      expect(find.byType(Card), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('uses block title override when provided', (tester) async {
      await tester.pumpWidget(
        _harness(
          PinnedAnnouncementBlock(
            block: const TfLayoutBlock(
              id: 'pin',
              type: 'pinned_announcement',
              title: 'Notice board',
            ),
            scope: _scope(),
            loader: () async => _sampleAnnouncements(1),
          ),
        ),
      );
      await _flush(tester);
      expect(find.text('Notice board'), findsOneWidget);
      expect(find.text('Pinned'), findsNothing);
    });
  });

  group('AnnouncementScreen layout wiring', () {
    testWidgets('legacy fallback renders the existing list when unconfigured', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: AnnouncementScreen(
            layoutConfigOverride: TfLayoutConfig.builtIn,
            announcementLoader: () async => _sampleAnnouncements(2),
          ),
        ),
      );
      await _flush(tester);

      expect(find.byType(TfPageLayoutRenderer), findsNothing);
      expect(find.byType(AnnouncementCard), findsNWidgets(2));
      expect(find.byType(AppBar), findsOneWidget);
      expect(find.byIcon(Icons.notifications_outlined), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'configured expanded page uses renderer and side-by-side aside',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final config = TfLayoutConfig.fromJson({
          'schema': 1,
          'pages': {
            'announcement': {
              'expanded': {
                'slots': {
                  'header': [
                    {'id': 'h', 'type': 'masthead', 'span': 12},
                  ],
                  'main': [
                    {
                      'id': 'f',
                      'type': 'announcement_feed',
                      'span': 12,
                      'variant': 'list',
                    },
                  ],
                  'aside': [
                    {
                      'id': 'a',
                      'type': 'custom_note',
                      'span': 12,
                      'params': {'body': 'Aside note body'},
                    },
                  ],
                },
              },
            },
          },
        });
        expect(
          config.hasPageConfig('announcement', TfLayoutSize.expanded),
          isTrue,
        );

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: AnnouncementScreen(
              layoutConfigOverride: config,
              announcementLoader: () async => _sampleAnnouncements(2),
            ),
          ),
        );
        await _flush(tester);

        expect(find.byType(TfPageLayoutRenderer), findsOneWidget);
        expect(find.byType(AnnouncementListRow), findsNWidgets(2));
        expect(
          find.textContaining('Aside note body', findRichText: true),
          findsOneWidget,
        );
        expect(find.byType(AppBar), findsOneWidget);
        expect(find.byIcon(Icons.notifications_outlined), findsOneWidget);

        final feedBox = tester.getTopLeft(
          find.byKey(const ValueKey('announcement-feed-list')),
        );
        final asideBox = tester.getTopLeft(
          find.textContaining('Aside note body', findRichText: true),
        );
        expect(feedBox.dx, lessThan(asideBox.dx));
        expect((feedBox.dy - asideBox.dy).abs(), lessThan(120));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('configured page avoids duplicate app bar with shell chrome', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(500, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final config = TfLayoutConfig.fromJson({
        'schema': 1,
        'pages': {
          'announcement': {
            'compact': {
              'slots': {
                'main': [
                  {
                    'id': 'f',
                    'type': 'announcement_feed',
                    'span': 12,
                    'variant': 'card',
                  },
                ],
              },
            },
          },
        },
      });

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: TfShellChromeScope(
            hasShellAppBar: true,
            child: AnnouncementScreen(
              layoutConfigOverride: config,
              announcementLoader: () async => _sampleAnnouncements(1),
            ),
          ),
        ),
      );
      await _flush(tester);

      expect(find.byType(TfPageLayoutRenderer), findsOneWidget);
      expect(find.byType(AppBar), findsNothing);
      expect(find.byType(AnnouncementCard), findsOneWidget);
      expect(find.byIcon(Icons.notifications_outlined), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
