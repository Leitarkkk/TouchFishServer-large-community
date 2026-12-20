import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:touchfish_client/screens/login_screen.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:touchfish_client/l10n/app_localizations.dart';
import 'package:touchfish_client/services/auth_state.dart';
import 'package:touchfish_client/services/community_service.dart';
import 'package:touchfish_client/services/directory_resolver.dart';
import 'package:touchfish_client/widgets/server_selector.dart';

const _testPem = '''
-----BEGIN PUBLIC KEY-----
MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA7n/+pzC9JOmR1AtTSdug
QeEQpAUzTmBeMufpLtLBoZ07mxHOTwcXDFwYgX8urwr3C6xQ772q+FJAAU30kmLL
JX/HpyM8CX2HolU4u5E7iztTYg7p0WNGYAXU1ZI6EGkjqlTRPppl2eNtssW4z18c
aOMgG7QGI3q1+NJxExizAMMeY7R9qko/ZeXG7/uSQDwGRkadeyB0YOZ/P8+b7kBL
kPphMOs7+1VuFFtXpcnKmA6SaiCmwaSLPn4wFGjq9DO43DDIcNUmdQoueRVVLeyT
QXrtiEB2jU44VFxfyerkbKhzRAE4772pVDcxP/K6+z8LwHp3Eo6u87w3qVeoP3lN
CQIDAQAB
-----END PUBLIC KEY-----
''';

class _Record implements DirectoryRecord {
  _Record(this.baseUrl);
  @override
  final String baseUrl;
  @override
  String get code => '1234ABCD';
  @override
  String get name => 'Study group';
  @override
  String get publicKey => _testPem;
  @override
  bool changedFrom(String url, String key) =>
      baseUrl != url || publicKey != key;
}

void main() {
  testWidgets(
    'a code preview cannot authorize a changed URL without a second confirmation',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      await AuthState.instance.init();
      final service = CommunityService.instance;
      var origin = 'https://first.example';
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Center(
              child: ServerSelector(
                resolveCode: (code) async {
                  expect(code, '1234ABCD');
                  return _Record(origin);
                },
              ),
            ),
          ),
        ),
      );
      Future<void> tap(Finder finder) async {
        await tester.tap(finder);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump();
      }

      await tap(find.byType(ServerSelector));
      await tap(find.text('Community code'));
      await tester.enterText(find.byType(TextField), '1234ABCD');
      await tap(find.text('Look up'));
      expect(find.textContaining(origin), findsOneWidget);
      expect(service.activeKey, isNot(origin));
      await tap(find.text('Join community').last);
      expect(service.activeKey, origin);
      origin = 'https://second.example';
      await tap(find.byType(ServerSelector));
      await tap(find.byTooltip('Look up'));
      await tap(find.text('Join community').last);
      expect(find.text('Confirm identity change'), findsOneWidget);
      expect(find.textContaining('https://first.example'), findsNWidgets(2));
      expect(find.textContaining('https://second.example'), findsOneWidget);
      await tap(find.text('Cancel'));
      expect(service.activeKey, 'https://first.example');
      expect(service.active?.publicKey, _testPem);
    },
  );

  testWidgets(
    'a directory outage preserves the active community and allows direct add and removal',
    (tester) async {
      Future<void> settle() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump();
      }

      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      await AuthState.instance.init();
      final communities = CommunityService.instance;
      final activeBeforeLookup = communities.activeKey;
      var lookups = 0;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Center(
              child: ServerSelector(
                resolveCode: (code) async {
                  lookups++;
                  throw TimeoutException('Directory unavailable');
                },
              ),
            ),
          ),
        ),
      );
      await settle();
      await tester.tap(find.byType(ServerSelector));
      await settle();
      expect(find.text('Community code'), findsOneWidget);
      await tester.tap(find.text('Community code'));
      await settle();
      expect(find.byType(TextField), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await settle();
      await tester.tap(find.text('Community code'));
      await settle();
      await tester.enterText(find.byType(TextField), '1234ABCD');
      await tester.tap(find.text('Look up'));
      await settle();
      expect(find.textContaining('Code lookup or signature'), findsOneWidget);
      expect(communities.activeKey, activeBeforeLookup);
      expect(communities.communities, hasLength(1));
      await tester.tap(find.text('Add Server'));
      await settle();
      await tester.enterText(
        find.byKey(const Key('community-address')),
        'https://TEST.example:443/',
      );
      await tester.tap(find.text('Add'));
      await settle();
      expect(communities.activeKey, 'https://test.example');
      expect(lookups, 1);
      expect(find.text('test.example'), findsOneWidget);
      await tester.tap(find.byType(ServerSelector));
      await settle();
      await tester.tap(find.byTooltip('Delete Server').last);
      await settle();
      expect(find.textContaining('local history'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await settle();
      expect(communities.communities, hasLength(2));
    },
  );

  testWidgets(
    'switching on the login page destroys the previous password form',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 1500);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const events = MethodChannel(
        'dev.fluttercommunity.plus/connectivity_status',
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        events,
        (_) async => null,
      );
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      await AuthState.instance.init();
      final service = CommunityService.instance;
      final other = await service.addDirect('https://other.example');
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: LoginScreen(),
        ),
      );
      await tester.pump();
      final password = find.byWidgetPredicate(
        (widget) => widget is TextField && widget.obscureText,
      );
      await tester.enterText(password, 'do-not-forward');
      await service.switchTo(other.key);
      await tester.pump();
      await tester.pump();
      expect(tester.widget<TextField>(password).controller!.text, isEmpty);
    },
  );
}
