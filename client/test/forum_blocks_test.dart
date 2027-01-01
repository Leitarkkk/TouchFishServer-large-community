import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:touchfish_client/l10n/app_localizations.dart';
import 'package:touchfish_client/models/forum_model.dart';
import 'package:touchfish_client/models/layout_config.dart';
import 'package:touchfish_client/models/settings_service.dart';
import 'package:touchfish_client/screens/forum_screen.dart';
import 'package:touchfish_client/services/snackbar_service.dart';
import 'package:touchfish_client/widgets/forum_post_card.dart';
import 'package:touchfish_client/widgets/layout/block_registry.dart';
import 'package:touchfish_client/widgets/layout/blocks/forum_blocks.dart';
import 'package:touchfish_client/widgets/layout/blocks/forum_layout.dart';
import 'package:touchfish_client/widgets/ui/error_state.dart';

const _scope = TfLayoutBlockContext(
  page: 'forum',
  size: TfLayoutSize.expanded,
  config: TfLayoutConfig.builtIn,
);

Forum _forum(String id, String name, {String? description}) {
  final now = DateTime(2025, 1, 1);
  return Forum(
    id: id,
    name: name,
    description: description ?? 'Description $name',
    isPublic: true,
    isCommunity: true,
    createdByUid: '1',
    createdAt: now,
    updatedAt: now,
  );
}

ForumPost _post(String id, String forumId, String title, DateTime createdAt) {
  return ForumPost(
    id: id,
    forumId: forumId,
    authorUid: 'u-$id',
    title: title,
    content: 'content $title',
    isPinned: false,
    createdAt: createdAt,
    updatedAt: createdAt,
    commentCount: 2,
  );
}

List<ForumPost> _posts() => [
  _post('p1', 'f1', 'First post', DateTime(2025, 3, 3)),
  _post('p2', 'f2', 'Second post', DateTime(2025, 3, 2)),
  _post('p3', 'f1', 'Third post', DateTime(2025, 3, 1)),
];

Widget _harness(Widget child) {
  return MaterialApp(
    locale: const Locale('en'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );
}

Widget _layoutHarness(Widget child) {
  return MaterialApp(
    locale: const Locale('en'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: child),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    registerForumLayoutBlocks();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SettingsService.instance.debugReset();
    TouchFishSnackbarService.instance.clear();
  });

  tearDown(() {
    TouchFishSnackbarService.instance.clear();
  });

  test('registerForumLayoutBlocks registers real builders', () {
    for (final type in ['board_directory', 'pending_boards', 'topic_stream']) {
      expect(
        TfLayoutBlockRegistry.builderFor(type),
        isNotNull,
        reason: 'missing builder for $type',
      );
    }
  });

  group('board_directory', () {
    testWidgets('index renders boards with joined first and opens on tap', (
      tester,
    ) async {
      final opened = <String>[];
      await tester.pumpWidget(
        _harness(
          ForumBoardDirectoryBlock(
            block: const TfLayoutBlock(
              id: 'boards',
              type: 'board_directory',
              variant: 'index',
            ),
            scope: _scope,
            loader: () async => ForumBoardDirectoryData(
              forums: [_forum('1', 'Announcements'), _forum('2', 'Developers')],
              joinedIds: const {'2'},
            ),
            onOpen: (forum) => opened.add(forum.id),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Announcements'), findsOneWidget);
      expect(find.text('Developers'), findsOneWidget);
      final devY = tester.getTopLeft(find.text('Developers')).dy;
      final announcementsY = tester.getTopLeft(find.text('Announcements')).dy;
      expect(devY, lessThan(announcementsY));

      await tester.tap(find.text('Developers'));
      expect(opened, ['2']);
    });

    testWidgets('row variant renders horizontal strip with joined first', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          ForumBoardDirectoryBlock(
            block: const TfLayoutBlock(
              id: 'boards-row',
              type: 'board_directory',
              variant: 'row',
            ),
            scope: _scope,
            loader: () async => ForumBoardDirectoryData(
              forums: [_forum('1', 'Announcements'), _forum('2', 'Developers')],
              joinedIds: const {'2'},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Announcements'), findsOneWidget);
      expect(find.text('Developers'), findsOneWidget);
      final devX = tester.getTopLeft(find.text('Developers')).dx;
      final announcementsX = tester.getTopLeft(find.text('Announcements')).dx;
      expect(devX, lessThan(announcementsX));
    });

    testWidgets('grid variant renders cards and opens on tap', (tester) async {
      final opened = <String>[];
      await tester.pumpWidget(
        _harness(
          ForumBoardDirectoryBlock(
            block: const TfLayoutBlock(
              id: 'boards-grid',
              type: 'board_directory',
              variant: 'grid',
            ),
            scope: _scope,
            loader: () async => ForumBoardDirectoryData(
              forums: [_forum('1', 'Announcements'), _forum('2', 'Developers')],
            ),
            onOpen: (forum) => opened.add(forum.id),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Announcements'), findsOneWidget);
      expect(find.text('Developers'), findsOneWidget);
      await tester.tap(find.text('Developers'));
      expect(opened, ['2']);
    });

    testWidgets('shows loading, error and retry states', (tester) async {
      var calls = 0;
      final completer = Completer<ForumBoardDirectoryData>();
      await tester.pumpWidget(
        _harness(
          ForumBoardDirectoryBlock(
            block: const TfLayoutBlock(id: 'b', type: 'board_directory'),
            scope: _scope,
            loader: () {
              calls++;
              if (calls == 1) return completer.future;
              return Future.value(
                ForumBoardDirectoryData(forums: [_forum('1', 'Announcements')]),
              );
            },
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      completer.completeError(Exception('boom'));
      await tester.pump();
      await tester.pump();
      expect(find.byType(ErrorState), findsOneWidget);
      expect(find.text('Failed to load forums'), findsOneWidget);

      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(calls, 2);
      expect(find.text('Announcements'), findsOneWidget);
    });

    testWidgets('shows empty state for an empty directory', (tester) async {
      await tester.pumpWidget(
        _harness(
          ForumBoardDirectoryBlock(
            block: const TfLayoutBlock(id: 'b', type: 'board_directory'),
            scope: _scope,
            loader: () async => const ForumBoardDirectoryData(forums: []),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('No results found'), findsOneWidget);
    });
  });

  group('pending_boards', () {
    const pending = PendingForumApproval(
      queueId: 101,
      creatorUid: '7',
      forumName: 'New Board',
      introduction: 'A brand new board',
    );

    testWidgets('is hidden for non-admin users and skips loading', (
      tester,
    ) async {
      var loaded = false;
      await tester.pumpWidget(
        _harness(
          ForumPendingBoardsBlock(
            block: const TfLayoutBlock(id: 'p', type: 'pending_boards'),
            scope: _scope,
            loader: () async {
              loaded = true;
              return const [pending];
            },
          ),
        ),
      );
      await tester.pump();

      expect(loaded, isFalse);
      expect(find.byType(Card), findsNothing);
      expect(find.text('Pending Forums'), findsNothing);
    });

    testWidgets('admin can approve a pending board through callback', (
      tester,
    ) async {
      var loads = 0;
      final approved = <int>[];
      await tester.pumpWidget(
        _harness(
          ForumPendingBoardsBlock(
            block: const TfLayoutBlock(id: 'p', type: 'pending_boards'),
            scope: _scope,
            isAdminOverride: true,
            loader: () async {
              loads++;
              return const [pending];
            },
            approveAction: (forum) async {
              approved.add(forum.queueId);
              return true;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Pending Forums'), findsOneWidget);
      expect(find.text('New Board'), findsOneWidget);
      expect(find.text('A brand new board'), findsOneWidget);

      await tester.tap(find.text('Approve Forum'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Approve Forum').last);
      await tester.pumpAndSettle();

      expect(approved, [101]);
      expect(loads, greaterThanOrEqualTo(2));
      TouchFishSnackbarService.instance.clear();
    });

    testWidgets('admin can reject a pending board through callback', (
      tester,
    ) async {
      final rejected = <int>[];
      String? rejectedReason;
      await tester.pumpWidget(
        _harness(
          ForumPendingBoardsBlock(
            block: const TfLayoutBlock(id: 'p', type: 'pending_boards'),
            scope: _scope,
            isAdminOverride: true,
            loader: () async => const [pending],
            rejectAction: (forum, reason) async {
              rejected.add(forum.queueId);
              rejectedReason = reason;
              return true;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Reject Forum'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reject Forum').last);
      await tester.pumpAndSettle();

      expect(rejected, [101]);
      expect(rejectedReason, isNull);
      TouchFishSnackbarService.instance.clear();
    });

    testWidgets('shows empty and load failure states for admins', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          ForumPendingBoardsBlock(
            key: const ValueKey('empty'),
            block: const TfLayoutBlock(id: 'p', type: 'pending_boards'),
            scope: _scope,
            isAdminOverride: true,
            loader: () async => const [],
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('No forums are waiting for review.'), findsOneWidget);

      var calls = 0;
      await tester.pumpWidget(
        _harness(
          ForumPendingBoardsBlock(
            key: const ValueKey('error'),
            block: const TfLayoutBlock(id: 'p2', type: 'pending_boards'),
            scope: _scope,
            isAdminOverride: true,
            loader: () async {
              calls++;
              if (calls == 1) throw Exception('boom');
              return const [pending];
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Failed to load pending forums'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('New Board'), findsOneWidget);
    });
  });

  group('topic_stream', () {
    testWidgets('editorial renders ForumPostCards from injected loader', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          ForumTopicStreamBlock(
            block: const TfLayoutBlock(
              id: 't',
              type: 'topic_stream',
              variant: 'editorial',
            ),
            scope: _scope,
            loader: (_) async => _posts(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ForumPostCard), findsNWidgets(3));
      expect(find.text('First post'), findsOneWidget);
      expect(find.text('Third post'), findsOneWidget);
    });

    testWidgets('magazine lays out two columns when width allows', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          ForumTopicStreamBlock(
            block: const TfLayoutBlock(
              id: 't',
              type: 'topic_stream',
              variant: 'magazine',
            ),
            scope: _scope,
            loader: (_) async => _posts(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ForumPostCard), findsNWidgets(3));
      final firstX = tester.getTopLeft(find.text('First post')).dx;
      final secondX = tester.getTopLeft(find.text('Second post')).dx;
      expect(secondX, greaterThan(firstX));
    });

    testWidgets('compact renders dense rows without ForumPostCard', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          ForumTopicStreamBlock(
            block: const TfLayoutBlock(
              id: 't',
              type: 'topic_stream',
              variant: 'compact',
            ),
            scope: _scope,
            loader: (_) async => _posts(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ForumPostCard), findsNothing);
      expect(find.text('First post'), findsOneWidget);
      expect(find.text('Second post'), findsOneWidget);
    });

    testWidgets('passes clamped page size to loader', (tester) async {
      var received = -1;
      await tester.pumpWidget(
        _harness(
          ForumTopicStreamBlock(
            block: const TfLayoutBlock(
              id: 't',
              type: 'topic_stream',
              params: {'page_size': 100},
            ),
            scope: _scope,
            loader: (pageSize) async {
              received = pageSize;
              return _posts();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(received, 50);
    });

    testWidgets('shows empty state', (tester) async {
      await tester.pumpWidget(
        _harness(
          ForumTopicStreamBlock(
            block: const TfLayoutBlock(id: 't', type: 'topic_stream'),
            scope: _scope,
            loader: (_) async => const [],
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('No posts yet'), findsOneWidget);
    });

    testWidgets('shows error state and retries', (tester) async {
      var calls = 0;
      await tester.pumpWidget(
        _harness(
          ForumTopicStreamBlock(
            block: const TfLayoutBlock(id: 't', type: 'topic_stream'),
            scope: _scope,
            loader: (_) async {
              calls++;
              if (calls == 1) throw Exception('boom');
              return _posts();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ErrorState), findsOneWidget);
      expect(find.text('Failed to load forums'), findsOneWidget);

      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(calls, 2);
      expect(find.text('First post'), findsOneWidget);
    });
  });

  group('ForumLayoutView', () {
    TfLayoutConfig config() => TfLayoutConfig(
      pages: {
        'forum': {
          TfLayoutSize.expanded: TfPageLayout(
            slots: {
              'header': TfSlotLayout(
                blocks: const [
                  TfLayoutBlock(
                    id: 'h',
                    type: 'custom_note',
                    title: 'HeaderNote',
                    params: {'body': 'header body'},
                  ),
                ],
              ),
              'main': TfSlotLayout(
                blocks: const [
                  TfLayoutBlock(
                    id: 'm',
                    type: 'custom_note',
                    title: 'MainNote',
                    params: {'body': 'main body'},
                  ),
                ],
              ),
              'aside': TfSlotLayout(
                blocks: const [
                  TfLayoutBlock(
                    id: 'a',
                    type: 'custom_note',
                    title: 'AsideNote',
                    params: {'body': 'aside body'},
                  ),
                ],
              ),
            },
          ),
        },
      },
    );

    testWidgets('expanded puts header on top and main beside aside', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        _layoutHarness(
          ForumLayoutView(config: config(), size: TfLayoutSize.expanded),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('HeaderNote'), findsOneWidget);
      expect(find.text('MainNote'), findsOneWidget);
      expect(find.text('AsideNote'), findsOneWidget);

      final headerY = tester.getTopLeft(find.text('HeaderNote')).dy;
      final mainY = tester.getTopLeft(find.text('MainNote')).dy;
      final mainX = tester.getTopLeft(find.text('MainNote')).dx;
      final asideY = tester.getTopLeft(find.text('AsideNote')).dy;
      final asideX = tester.getTopLeft(find.text('AsideNote')).dx;
      expect(headerY, lessThan(mainY));
      expect(asideX, greaterThan(mainX));
      expect((asideY - mainY).abs(), lessThan(40));
    });

    testWidgets('medium falls back to expanded config but stacks slots', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(700, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        _layoutHarness(
          ForumLayoutView(config: config(), size: TfLayoutSize.medium),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('MainNote'), findsOneWidget);
      expect(find.text('AsideNote'), findsOneWidget);
      final mainBottom = tester.getBottomLeft(find.text('MainNote')).dy;
      final asideTop = tester.getTopLeft(find.text('AsideNote')).dy;
      expect(asideTop, greaterThan(mainBottom));
    });

    testWidgets('uses fallback builder when no forum layout is configured', (
      tester,
    ) async {
      await tester.pumpWidget(
        _layoutHarness(
          ForumLayoutView(
            config: TfLayoutConfig.builtIn,
            size: TfLayoutSize.expanded,
            fallbackBuilder: (_) => const Text('legacy-fallback'),
          ),
        ),
      );
      expect(find.text('legacy-fallback'), findsOneWidget);
    });
  });

  testWidgets('ForumScreen renders legacy tabbed tree without a page config', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const ForumScreen(),
      ),
    );
    await tester.pump();
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.byType(ForumScreen), findsOneWidget);
    expect(find.text('Forum'), findsOneWidget);
    expect(find.text('Joined'), findsOneWidget);
    expect(find.text('Explore'), findsOneWidget);
    expect(find.byType(TabBar), findsOneWidget);
    expect(find.byType(ForumLayoutView), findsNothing);
    expect(find.byType(ForumBoardDirectoryBlock), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
