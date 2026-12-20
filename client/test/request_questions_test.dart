import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:touchfish_client/l10n/app_localizations.dart';
import 'package:touchfish_client/models/notification_model.dart';
import 'package:touchfish_client/widgets/request_quiz.dart';
import 'package:touchfish_client/screens/request_questions_screen.dart';
import 'package:touchfish_client/screens/friend_requests_screen.dart';

Widget app(Widget child) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  locale: const Locale('en'),
  home: Scaffold(body: child),
);

const challenge = {
  'challenge': 'nonce',
  'attempts_remaining': 3,
  'questions': [
    {'qid': 'first', 'prompt': 'First?', 'match_mode': 'exact'},
    {'qid': 'second', 'prompt': 'Second?', 'match_mode': 'ignore_case'},
  ],
};

void main() {
  test(
    'automatic admission appears in group notifications without approval actions',
    () {
      final notice = NotificationInfo.fromServerJson({
        'info': {
          'event': 'group.join.auto',
          'sender': '1',
          'meta': {'gid': 42},
        },
      });
      expect(notice.isInviteEvent, isTrue);
      expect(notice.groupEventGid, 42);
      expect(notice.groupRequestRid, isNull);
    },
  );

  testWidgets('friend requests expose the question editor', (tester) async {
    await tester.pumpWidget(app(const FriendRequestsScreen()));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Friend request questions'), findsOneWidget);
  });

  testWidgets('all five questions validate even when outside the viewport', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var saves = 0;
    await tester.pumpWidget(
      app(
        RequestQuestionsScreen(
          isGroup: true,
          load: () async => List.generate(
            5,
            (i) => {'qid': '$i', 'prompt': 'prompt $i', 'match_mode': 'exact'},
          ),
          save: (items) async {
            saves++;
            return false;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    await tester.fling(
      find.byType(Scrollable).first,
      const Offset(0, -1500),
      2800,
    );
    await tester.pumpAndSettle();
    expect(find.text('Add question'), findsNothing);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(saves, 0);
  });

  testWidgets('editor reorders questions without replacing secret answers', (
    tester,
  ) async {
    List<Map<String, dynamic>>? saved;
    await tester.pumpWidget(
      app(
        RequestQuestionsScreen(
          isGroup: true,
          load: () async => [
            {'qid': '1', 'prompt': 'first', 'match_mode': 'exact'},
            {'qid': '2', 'prompt': 'second', 'match_mode': 'ignore_case'},
          ],
          save: (items) async {
            saved = items;
            return false;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Move down').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'updated');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(saved, [
      {'qid': '2', 'prompt': 'updated', 'match_mode': 'ignore_case'},
      {'qid': '1', 'prompt': 'first', 'match_mode': 'exact'},
    ]);
    expect(find.text('updated'), findsOneWidget);
    expect(find.text('Operation failed, please retry'), findsOneWidget);
  });

  testWidgets('new questions require an answer and can be removed', (
    tester,
  ) async {
    List<Map<String, dynamic>>? saved;
    await tester.pumpWidget(
      app(
        RequestQuestionsScreen(
          isGroup: false,
          load: () async => [],
          save: (items) async {
            saved = items;
            return false;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add question'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'prompt');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(saved, isNull);
    await tester.enterText(find.byType(TextField).last, 'answer');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(saved, [
      {'prompt': 'prompt', 'answer': 'answer', 'match_mode': 'exact'},
    ]);
    await tester.tap(find.byTooltip('Remove question'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(saved, isEmpty);
  });

  testWidgets('quiz requires all answers and preserves prompt order', (
    tester,
  ) async {
    Map<String, dynamic>? payload;
    await tester.pumpWidget(
      app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () async =>
                payload = await showRequestQuiz(context, challenge),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('3 attempts remaining'), findsOneWidget);
    expect(find.text('First?'), findsOneWidget);
    expect(find.text('Second?'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'yes');
    await tester.tap(find.text('Submit answers'));
    await tester.pumpAndSettle();
    expect(payload, isNull);
    await tester.enterText(find.byType(TextField).last, 'no');
    await tester.tap(find.text('Submit answers'));
    await tester.pumpAndSettle();
    expect(payload, {
      'cid': 'nonce',
      'answers': ['yes', 'no'],
    });
  });

  testWidgets('manual review never sends partial answers', (tester) async {
    Map<String, dynamic>? payload;
    await tester.pumpWidget(
      app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () async =>
                payload = await showRequestQuiz(context, challenge),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'draft');
    await tester.tap(find.text('Request manual review'));
    await tester.pumpAndSettle();
    expect(payload, {'cid': 'nonce', 'manual': true});
  });
}
