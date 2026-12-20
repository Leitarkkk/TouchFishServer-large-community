import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:touchfish_client/l10n/app_localizations.dart';
import 'package:touchfish_client/widgets/reports.dart';
import 'package:touchfish_client/widgets/report_audit.dart';

void main() {
  testWidgets('audit export keeps user and time filters across pages', (
    tester,
  ) async {
    String? saved;
    final calls = <Map<String, dynamic>>[];
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: AuditExportButton(
            post: (path, body) async {
              expect(path, '/admin/audit/export');
              calls.add(body);
              final first = calls.length == 1;
              return jsonEncode({
                'success': true,
                'audit_logs': [
                  {'id': first ? 2 : 1, 'reason': '复核'},
                ],
                'next_before': first ? 2 : null,
              });
            },
            save: (name, bytes) async {
              saved = utf8.decode(bytes);
              return name;
            },
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('Export audit log'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '0');
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(calls.first['target_uid'], 0);
    expect(calls.first['end'] - calls.first['start'], closeTo(86400, 0.01));
    expect(calls.last, {...calls.first, 'before_id': 2});
    expect(saved, contains('复核'));
    expect(jsonDecode(saved!).length, 2);
  });

  testWidgets('moderator reviews a timeout with a reason, then refreshes', (
    tester,
  ) async {
    var handled = false;
    Future<String?> local(String path, Map<String, dynamic> body) async {
      if (path == '/admin/reports/handle') {
        expect(body, {
          'report_id': 8,
          'reason': 'verified',
          'action': 'delete',
        });
        handled = true;
        return '{"success":true,"id":8,"audit_id":3}';
      }
      expect(path, '/admin/reports/list');
      expect(body['status'], 'pending');
      return jsonEncode({
        'success': true,
        'reports': [
          if (!handled)
            {
              'id': 8,
              'target_type': 'message',
              'target_id': 4,
              'target_uid': 2,
              'status': 'pending',
              'source': 'moderation',
              'reason': 'timeout',
              'preview': 'text for human review',
            },
        ],
        'next_before': null,
      });
    }

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: ReportList(admin: true, post: local),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('timeout'), findsOneWidget);
    await tester.tap(find.textContaining('text for human review'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    await tester.enterText(find.byType(TextField), 'verified');
    await tester.pump();
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNotNull,
    );
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(handled, isTrue);
    expect(find.text('No reports yet'), findsOneWidget);
  });

  for (final target in [
    const ReportTarget.message(42),
    const ReportTarget.user(0),
    const ReportTarget.post(3, 0),
  ]) {
    testWidgets('submit ${target.type} and view own report status', (
      tester,
    ) async {
      final calls = <String>[];
      Future<String?> local(String path, Map<String, dynamic> body) async {
        calls.add(path);
        if (path == '/report/create') {
          expect(body, {
            'target_type': target.type,
            'target_id': target.id,
            if (target.type == 'post') 'fid': 0,
            'reason': 'abusive',
          });
          return '{"success":true,"id":7,"status":"pending"}';
        }
        expect(body, isEmpty);
        return jsonEncode({
          'success': true,
          'reports': [
            {
              'id': 7,
              'status': 'resolved',
              'target_type': target.type,
              'target_id': target.id,
              'reason': 'abusive',
              'fid': target.fid,
            },
          ],
          'next_before': null,
        });
      }

      await tester.pumpWidget(app(target, local));
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), ' abusive ');
      await tester.tap(find.text('Submit'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Report submitted'), findsOneWidget);
      await tester.tap(find.text('My reports'));
      await tester.pumpAndSettle();
      expect(find.text('Resolved'), findsOneWidget);
      expect(find.text('abusive'), findsOneWidget);
      expect(calls, ['/report/create', '/report/list']);
    });
  }

  testWidgets('failed submission preserves details for retry', (tester) async {
    await tester.pumpWidget(
      app(const ReportTarget.user(1), (_, _) async => null),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'details');
    await tester.tap(find.text('Submit'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Submit failed'), findsOneWidget);
    expect(find.text('details'), findsOneWidget);
  });
}

Widget app(ReportTarget target, ReportPost post) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  locale: const Locale('en'),
  home: Scaffold(
    body: Builder(
      builder: (context) => TextButton(
        onPressed: () => showReport(context, target, post: post),
        child: const Text('Open'),
      ),
    ),
  ),
);
