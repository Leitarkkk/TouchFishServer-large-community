import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:touchfish_client/l10n/app_localizations.dart';
import 'package:touchfish_client/screens/admin_summary_screen.dart';

Widget app(Widget screen) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  locale: const Locale('en'),
  home: screen,
);

const running = {'success': true, 'job_id': 'abc', 'status': 'running'};
const report = {
  'topics': ['Shipping'],
  'questions': ['When?'],
  'sentiment': 'Curious',
  'risks': ['Late release'],
  'suggestions': ['Publish dates'],
};

Future<void> submit(WidgetTester tester) async {
  await tester.enterText(find.byType(TextField), '42');
  final button = find.text('Generate summary');
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pump();
}

void main() {
  testWidgets('unauthenticated visitors cannot submit tasks', (tester) async {
    await tester.pumpWidget(app(const AdminSummaryScreen()));
    expect(find.text('You do not have administrator access.'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('polls one job and renders the five cards on a small screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final submitted = <(int, int)>[];
    final polls = <String>[];
    await tester.pumpWidget(
      app(
        SummaryTask(
          start: (gid, days) async {
            submitted.add((gid, days));
            return {...running, 'status': 'queued'};
          },
          poll: (id) async {
            polls.add(id);
            if (polls.length == 1) return running;
            return {
              ...running,
              'status': 'completed',
              'message_count': 12,
              'result': report,
            };
          },
        ),
      ),
    );
    await tester.tap(find.text('30 days'));
    await tester.pump();
    await submit(tester);
    expect(submitted, [(42, 30)]);
    expect(find.text('Queued'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Summarizing…'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(polls, ['abc', 'abc']);
    for (final text in [
      'Shipping',
      'When?',
      'Curious',
      'Late release',
      'Publish dates',
    ]) {
      await tester.ensureVisible(find.text(text));
      expect(
        find.ancestor(of: find.text(text), matching: find.byType(Card)),
        findsOneWidget,
      );
    }
    await tester.pump(const Duration(seconds: 6));
    expect(polls, hasLength(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('does not turn malformed pasted text into another group ID', (
    tester,
  ) async {
    var sent = false;
    await tester.pumpWidget(
      app(
        SummaryTask(
          start: (_, _) async {
            sent = true;
            return null;
          },
          poll: (_) async => null,
        ),
      ),
    );
    for (final invalid in ['-123', '12 34', '12.34', '9007199254740992', '']) {
      await tester.enterText(find.byType(TextField), invalid);
      await tester.tap(find.text('Generate summary'));
      await tester.pump();
      expect(sent, isFalse);
      expect(find.text('Enter a valid group ID.'), findsOneWidget);
    }
  });

  testWidgets(
    'shows disabled and quota errors, then handles an empty cache hit',
    (tester) async {
      var attempt = 0;
      var polls = 0;
      await tester.pumpWidget(
        app(
          SummaryTask(
            start: (_, _) async => switch (attempt++) {
              0 => {'success': false, 'error': 'ai_disabled'},
              1 => {'success': false, 'error': 'ai_quota_exceeded'},
              _ => {
                ...running,
                'cached': true,
                'status': 'completed',
                'message_count': 0,
                'result': report,
              },
            },
            poll: (_) async {
              polls++;
              return null;
            },
          ),
        ),
      );
      for (final text in [
        'AI summaries are disabled on this server.',
        'The server has reached its daily summary limit.',
        'No text messages in this period.',
      ]) {
        await submit(tester);
        await tester.pumpAndSettle();
        expect(find.text(text), findsOneWidget);
      }
      expect(find.text('Reused a recent task'), findsOneWidget);
      expect(find.text('Shipping'), findsNothing);
      expect(polls, 0);
    },
  );

  testWidgets(
    'stops on failure, ignores mismatched jobs and cancels on disposal',
    (tester) async {
      var polls = 0;
      await tester.pumpWidget(
        app(
          SummaryTask(
            start: (_, _) async => running,
            poll: (_) async => switch (polls++) {
              0 => {
                ...running,
                'status': 'failed',
                'failure_code': 'summary_failed',
              },
              _ => {
                ...running,
                'job_id': 'other',
                'status': 'completed',
                'message_count': 1,
                'result': report,
              },
            },
          ),
        ),
      );
      for (var i = 0; i < 2; i++) {
        await submit(tester);
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        expect(
          find.text('Could not generate the summary. Try again later.'),
          findsOneWidget,
        );
        expect(find.text('Shipping'), findsNothing);
      }
      await submit(tester);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
      expect(polls, 2);
      expect(tester.takeException(), isNull);
    },
  );
}
