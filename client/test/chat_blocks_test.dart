import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:touchfish_client/l10n/app_localizations.dart';
import 'package:touchfish_client/models/announcement_model.dart';
import 'package:touchfish_client/models/chat_model.dart';
import 'package:touchfish_client/models/layout_config.dart';
import 'package:touchfish_client/models/settings_service.dart';
import 'package:touchfish_client/routes/app_routes.dart';
import 'package:touchfish_client/screens/chat_screen.dart';
import 'package:touchfish_client/services/api/tf_api_client.dart';
import 'package:touchfish_client/services/feature_flags.dart';
import 'package:touchfish_client/theme/tokens.dart';
import 'package:touchfish_client/widgets/chat/chat_list_header.dart';
import 'package:touchfish_client/widgets/chat_list_widget.dart';
import 'package:touchfish_client/widgets/layout/block_registry.dart';
import 'package:touchfish_client/widgets/layout/blocks/chat_blocks.dart';
import 'package:touchfish_client/widgets/layout/tf_shell_app_bar.dart';
import 'package:touchfish_client/widgets/ui/empty_state.dart';
import 'package:touchfish_client/widgets/ui/skeleton.dart';

TfLayoutBlockContext _scope([TfLayoutConfig config = TfLayoutConfig.builtIn]) =>
    TfLayoutBlockContext(
      page: 'chat',
      size: TfLayoutSize.expanded,
      config: config,
    );

Widget _harness(Widget child) {
  return MaterialApp(
    locale: const Locale('en'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: child),
  );
}

Widget _routerHarness({
  required Widget home,
  void Function(String path)? onRoute,
}) {
  final router = GoRouter(
    initialLocation: '/home',
    routes: [
      GoRoute(path: '/home', builder: (context, state) => home),
      GoRoute(
        path: AppRoutes.announcement,
        builder: (context, state) {
          onRoute?.call(AppRoutes.announcement);
          return const Scaffold(body: Text('announcement-page'));
        },
      ),
      GoRoute(
        path: AppRoutes.forum,
        builder: (context, state) {
          onRoute?.call(AppRoutes.forum);
          return const Scaffold(body: Text('forum-page'));
        },
      ),
      GoRoute(
        path: '/chat/:roomId',
        builder: (context, state) {
          final path = '/chat/${state.pathParameters['roomId']}';
          onRoute?.call(path);
          return Scaffold(body: Text('chat-room:$path'));
        },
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

List<ChatRoom> _sampleRooms({int pinned = 0, int unpinned = 0}) {
  final now = DateTime.now();
  return [
    for (var i = 0; i < pinned; i++)
      ChatRoom(
        id: 'G_pinned_$i',
        name: 'Pinned $i',
        type: ChatType.group,
        lastMessage: 'Last pinned $i',
        lastMessageTime: now.subtract(Duration(minutes: i)),
        unreadCount: i == 0 ? 3 : 0,
        isPinned: true,
      ),
    for (var i = 0; i < unpinned; i++)
      ChatRoom(
        id: 'G_$i',
        name: 'Room $i',
        type: ChatType.group,
        lastMessage: 'Message $i',
        lastMessageTime: now.subtract(Duration(minutes: i + pinned)),
        isPinned: false,
      ),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SettingsService.instance.debugReset();
    FeatureFlags.instance.resetForTest();
    TfLayoutBlockRegistry.resetForTest();
    registerChatLayoutBlocks();
  });

  tearDown(() {
    TfLayoutBlockRegistry.resetForTest();
    FeatureFlags.instance.resetForTest();
  });

  group('chat block registration', () {
    test('registers all 4 chat layout blocks', () {
      expect(
        TfLayoutBlockRegistry.builderFor('announcement_ticker'),
        buildChatAnnouncementTickerBlock,
      );
      expect(
        TfLayoutBlockRegistry.builderFor('pinned_chats'),
        buildChatPinnedChatsBlock,
      );
      expect(
        TfLayoutBlockRegistry.builderFor('conversation_list'),
        buildChatConversationListBlock,
      );
      expect(
        TfLayoutBlockRegistry.builderFor('welcome_card'),
        buildChatWelcomeCardBlock,
      );
    });
  });

  group('announcement_ticker block', () {
    testWidgets('shows latest announcement and navigates on tap', (
      tester,
    ) async {
      String? visited;
      final block = const TfLayoutBlock(
        id: 'ticker',
        type: 'announcement_ticker',
      );
      await tester.pumpWidget(
        _routerHarness(
          onRoute: (path) => visited = path,
          home: Scaffold(
            body: ChatBlockScope(
              announcementLoader: () async => [
                Announcement(
                  timeStamp: '1700000001',
                  sender: 1,
                  content: '**Server** maintenance tonight\nSecond line',
                ),
                Announcement(
                  timeStamp: '1700000000',
                  sender: 1,
                  content: 'Older announcement',
                ),
              ],
              child: Builder(
                builder: (context) =>
                    TfLayoutBlockRegistry.build(context, block, _scope()),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));

      expect(
        find.byKey(const ValueKey('chat-announcement-ticker')),
        findsOneWidget,
      );
      expect(find.textContaining('Server maintenance tonight'), findsOneWidget);
      expect(find.textContaining('Older announcement'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('chat-announcement-ticker')));
      await tester.pumpAndSettle();
      expect(visited, AppRoutes.announcement);
    });

    testWidgets('silently falls back to placeholder when empty', (
      tester,
    ) async {
      final block = const TfLayoutBlock(
        id: 'ticker',
        type: 'announcement_ticker',
      );
      await tester.pumpWidget(
        _harness(
          ChatAnnouncementTickerBlock(
            block: block,
            scope: _scope(),
            loader: () async => const [],
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));

      final l10n = AppLocalizations.of(
        tester.element(find.byType(ChatAnnouncementTickerBlock)),
      )!;
      expect(find.text(l10n.announcementNoAnnouncements), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('silently falls back to placeholder on load error', (
      tester,
    ) async {
      final block = const TfLayoutBlock(
        id: 'ticker',
        type: 'announcement_ticker',
      );
      await tester.pumpWidget(
        _harness(
          ChatAnnouncementTickerBlock(
            block: block,
            scope: _scope(),
            loader: () async => throw Exception('network down'),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));

      final l10n = AppLocalizations.of(
        tester.element(find.byType(ChatAnnouncementTickerBlock)),
      )!;
      expect(find.text(l10n.announcementNoAnnouncements), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('pinned_chats block', () {
    testWidgets('filters pinned rooms, respects max_items, navigates on tap', (
      tester,
    ) async {
      String? visited;
      final rooms = _sampleRooms(pinned: 7, unpinned: 3);
      final block = const TfLayoutBlock(
        id: 'pinned',
        type: 'pinned_chats',
        title: 'Pinned',
        params: {'max_items': 3},
      );
      await tester.pumpWidget(
        _routerHarness(
          onRoute: (path) => visited = path,
          home: Scaffold(
            body: ChatBlockScope(
              roomsOverride: rooms,
              child: Builder(
                builder: (context) =>
                    TfLayoutBlockRegistry.build(context, block, _scope()),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('chat-pinned-chats')), findsOneWidget);
      expect(find.text('Pinned 0'), findsOneWidget);
      expect(find.text('Pinned 2'), findsOneWidget);
      expect(find.text('Pinned 3'), findsNothing);
      expect(find.text('Room 0'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('chat-pinned-chip-G_pinned_0')));
      await tester.pumpAndSettle();
      expect(visited, '/chat/G_pinned_0');
    });

    testWidgets('renders nothing when no pinned rooms exist', (tester) async {
      final rooms = _sampleRooms(pinned: 0, unpinned: 3);
      final block = const TfLayoutBlock(id: 'pinned', type: 'pinned_chats');
      await tester.pumpWidget(
        _harness(
          ChatPinnedChatsBlock(
            block: block,
            scope: _scope(),
            roomsOverride: rooms,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('chat-pinned-chats')), findsNothing);
    });
  });

  group('conversation_list 3 variants', () {
    testWidgets('comfortable uses default ListTile without wrapping Card', (
      tester,
    ) async {
      final rooms = _sampleRooms(unpinned: 2);
      await tester.pumpWidget(
        _harness(
          ChatConversationListBlock(
            block: const TfLayoutBlock(
              id: 'list',
              type: 'conversation_list',
              variant: 'comfortable',
            ),
            scope: _scope(),
            roomsOverride: rooms,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final tile = tester.widget<ListTile>(find.byType(ListTile).first);
      final avatar = tester.widget<CircleAvatar>(
        find.byType(CircleAvatar).first,
      );
      expect(tile.dense, isNull);
      expect(tile.contentPadding, isNull);
      expect(avatar.radius, 20);
      expect(find.byType(Card), findsNothing);
    });

    testWidgets('compact tightens density, padding, and avatar radius', (
      tester,
    ) async {
      final rooms = _sampleRooms(unpinned: 2);
      await tester.pumpWidget(
        _harness(
          ChatConversationListBlock(
            block: const TfLayoutBlock(
              id: 'list',
              type: 'conversation_list',
              variant: 'compact',
            ),
            scope: _scope(),
            roomsOverride: rooms,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final tile = tester.widget<ListTile>(find.byType(ListTile).first);
      final avatar = tester.widget<CircleAvatar>(
        find.byType(CircleAvatar).first,
      );
      expect(tile.dense, isTrue);
      expect(tile.visualDensity, VisualDensity.compact);
      expect(
        tile.contentPadding,
        const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      );
      expect(avatar.radius, 16);
      expect(find.byType(Card), findsNothing);
    });

    testWidgets('card wraps each room in a flat outlined rounded Card', (
      tester,
    ) async {
      final rooms = _sampleRooms(unpinned: 2);
      await tester.pumpWidget(
        _harness(
          ChatConversationListBlock(
            block: const TfLayoutBlock(
              id: 'list',
              type: 'conversation_list',
              variant: 'card',
            ),
            scope: _scope(),
            roomsOverride: rooms,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(Card), findsNWidgets(2));
      final card = tester.widget<Card>(find.byType(Card).first);
      expect(card.elevation, 0);
      expect(
        card.margin,
        const EdgeInsets.symmetric(horizontal: TFSpace.sm, vertical: 4),
      );
      expect(card.shape, isA<RoundedRectangleBorder>());
      final shape = card.shape! as RoundedRectangleBorder;
      expect(shape.borderRadius, TFRadius.mdRadius);
    });

    testWidgets('empty list with headerSliver keeps header and EmptyState', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          const ChatListWidget(
            chatRooms: [],
            headerSliver: SliverToBoxAdapter(child: Text('header-marker')),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(CustomScrollView), findsOneWidget);
      expect(find.text('header-marker'), findsOneWidget);
      expect(find.byType(EmptyState), findsOneWidget);
    });

    testWidgets('loading list with headerSliver keeps header and ListSkeleton', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          const ChatListWidget(
            chatRooms: [],
            isLoading: true,
            headerSliver: SliverToBoxAdapter(child: Text('header-loading')),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(CustomScrollView), findsOneWidget);
      expect(find.text('header-loading'), findsOneWidget);
      expect(find.byType(ListSkeleton), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('welcome_card & TfChatEmptyDetailView', () {
    testWidgets('welcome_card shows brand fallback and respects FeatureFlags', (
      tester,
    ) async {
      String? visited;
      final block = const TfLayoutBlock(id: 'welcome', type: 'welcome_card');
      await tester.pumpWidget(
        _routerHarness(
          onRoute: (path) => visited = path,
          home: Scaffold(
            body: ChatWelcomeCardBlock(block: block, scope: _scope()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final l10n = AppLocalizations.of(
        tester.element(find.byType(ChatWelcomeCardBlock)),
      )!;
      expect(find.text(l10n.appName), findsOneWidget);
      expect(find.text(l10n.chatSelectPlaceholder), findsOneWidget);
      expect(
        find.byKey(const ValueKey('chat-welcome-forum-action')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('chat-welcome-announcement-action')),
        findsOneWidget,
      );

      await FeatureFlags.instance.apply(
        const TfFeatureFlags(forum: false, announcement: true),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('chat-welcome-forum-action')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('chat-welcome-announcement-action')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('chat-welcome-announcement-action')),
      );
      await tester.pumpAndSettle();
      expect(visited, AppRoutes.announcement);
    });

    testWidgets('TfChatEmptyDetailView falls back when unconfigured', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        _harness(
          const TfChatEmptyDetailView(
            layoutConfigOverride: TfLayoutConfig.builtIn,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('chat-empty-detail-fallback')),
        findsOneWidget,
      );
      final l10n = AppLocalizations.of(
        tester.element(find.byType(TfChatEmptyDetailView)),
      )!;
      expect(find.text(l10n.chatSelectPlaceholder), findsOneWidget);
    });

    testWidgets('TfChatEmptyDetailView renders configured empty_detail slot', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final config = TfLayoutConfig.fromJson({
        'schema': 1,
        'pages': {
          'chat': {
            'expanded': {
              'slots': {
                'empty_detail': [
                  {'id': 'welcome-1', 'type': 'welcome_card', 'span': 12},
                ],
              },
            },
          },
        },
      });

      await tester.pumpWidget(
        _harness(TfChatEmptyDetailView(layoutConfigOverride: config)),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('chat-empty-detail-configured')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('chat-welcome-card')), findsOneWidget);
    });
  });

  group('ChatListScreen chrome & layout integration', () {
    testWidgets(
      'suppresses own AppBar and keeps ChatListHeader toolbar under shell app bar',
      (tester) async {
        tester.view.physicalSize = const Size(400, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final config = TfLayoutConfig.fromJson({
          'schema': 1,
          'pages': {
            'chat': {
              'compact': {
                'slots': {
                  'list_header': [
                    {
                      'id': 'header-note',
                      'type': 'custom_note',
                      'params': {'body': 'Configured header'},
                    },
                  ],
                  'list': [
                    {
                      'id': 'conv-list',
                      'type': 'conversation_list',
                      'variant': 'card',
                    },
                  ],
                },
              },
            },
          },
        });

        await tester.pumpWidget(
          _harness(
            TfShellChromeScope(
              hasShellAppBar: true,
              child: ChatListScreen(layoutConfigOverride: config),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(AppBar), findsNothing);
        expect(find.byType(ChatListHeader), findsOneWidget);
        final listWidget = tester.widget<ChatListWidget>(
          find.byType(ChatListWidget),
        );
        expect(listWidget.variant, 'card');
        expect(listWidget.headerSliver, isNotNull);
      },
    );

    testWidgets('keeps own AppBar when shell app bar is absent', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        _harness(
          const TfShellChromeScope(
            hasShellAppBar: false,
            child: ChatListScreen(
              layoutConfigOverride: TfLayoutConfig.builtIn,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(AppBar), findsOneWidget);
      expect(find.byType(ChatListHeader), findsOneWidget);
      final listWidget = tester.widget<ChatListWidget>(
        find.byType(ChatListWidget),
      );
      expect(listWidget.variant, 'comfortable');
      expect(listWidget.headerSliver, isNull);
    });
  });

  group('10,000 chat rooms virtualization regression', () {
    for (final withHeader in [false, true]) {
      testWidgets(
        'virtualizes 10,000 rooms (${withHeader ? "with" : "without"} headerSliver)',
        (tester) async {
          tester.view.physicalSize = const Size(400, 800);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final rooms = _sampleRooms(unpinned: 10000);
          final stopwatch = Stopwatch()..start();

          await tester.pumpWidget(
            _harness(
              ChatListWidget(
                chatRooms: rooms,
                variant: 'comfortable',
                headerSliver: withHeader
                    ? const SliverToBoxAdapter(
                        child: SizedBox(
                          height: 48,
                          child: Center(child: Text('sticky-header-sliver')),
                        ),
                      )
                    : null,
              ),
            ),
          );
          await tester.pump();
          stopwatch.stop();

          expect(tester.takeException(), isNull);
          expect(stopwatch.elapsedMilliseconds, lessThan(5000));
          if (withHeader) {
            expect(find.text('sticky-header-sliver'), findsOneWidget);
          }
          expect(find.text('Room 0'), findsOneWidget);
          expect(find.text('Room 5000'), findsNothing);
          expect(find.text('Room 9999'), findsNothing);

          final scrollableState = tester.state<ScrollableState>(
            find.byType(Scrollable).first,
          );
          scrollableState.position.jumpTo(
            scrollableState.position.maxScrollExtent,
          );
          await tester.pump();

          expect(tester.takeException(), isNull);
          expect(find.text('Room 9999'), findsOneWidget);
          expect(find.text('Room 0'), findsNothing);
        },
      );
    }
  });
}
