import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:touchfish_client/l10n/app_localizations.dart';
import 'package:touchfish_client/screens/about_screen.dart';
import 'package:touchfish_client/screens/theme_editor_screen.dart';
import 'package:touchfish_client/services/api/tf_api_client.dart';
import 'package:touchfish_client/services/community_service.dart';

const pro = {
  'version': 'V5',
  'issuer': '测试发行方',
  'edition': 'Pro',
  'features': {'theme_presets': true},
};

Widget app(Widget home) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  locale: const Locale('en'),
  home: home,
);

void serveInfo(Map<String, dynamic> Function() response) {
  http.runWithClient(
    () => TfApiClient.instance.rebuildHttpClient(),
    () => MockClient((request) async {
      expect(request.url.path, '/info');
      return http.Response.bytes(
        utf8.encode(jsonEncode(response())),
        200,
        headers: {'content-type': 'application/json'},
      );
    }),
  );
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await CommunityService.instance.init();
    PackageInfo.setMockInitialValues(
      appName: 'Test',
      packageName: 'touchfish_client',
      version: '0.5.2',
      buildNumber: '52',
      buildSignature: '',
    );
  });

  testWidgets(
    'About separates server edition from client version and OSS licenses',
    (tester) async {
      serveInfo(() => {'license': pro});
      await tester.pumpWidget(app(const AboutScreen()));
      await tester.pumpAndSettle();
      expect(find.text('0.5.2'), findsOneWidget);
      expect(find.text('Server license'), findsOneWidget);
      expect(find.text('V5'), findsOneWidget);
      expect(find.text('Pro'), findsOneWidget);
      expect(find.text('测试发行方'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'About works on Community and legacy servers without inventing an issuer',
    (tester) async {
      serveInfo(
        () => {
          'license': {'version': 'V5', 'issuer': null, 'edition': 'Community'},
        },
      );
      await tester.pumpWidget(app(const AboutScreen()));
      await tester.pumpAndSettle();
      expect(find.text('Community'), findsOneWidget);
      expect(find.text('—'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      serveInfo(() => {});
      await tester.pumpWidget(app(const AboutScreen()));
      await tester.pumpAndSettle();
      expect(find.text('Server license'), findsNothing);
      expect(find.text('0.5.2'), findsOneWidget);
    },
  );

  test(
    'only an explicit Pro entitlement enables presets; basic theme still parses',
    () {
      for (final bad in [
        null,
        false,
        {...pro, 'version': 'unknown'},
        {...pro, 'edition': 'Community'},
        {...pro, 'issuer': null},
        {...pro, 'issuer': 'bad\nissuer'},
        {
          ...pro,
          'features': {'theme_presets': 'true'},
        },
        {...pro, 'features': false},
      ]) {
        final config = TfServerConfig.fromJson({
          'license': bad,
          'theme': {
            'colors': {'primary': '#112233'},
          },
        });
        expect(config.license?.themePresets ?? false, isFalse);
        expect(config.theme.colors.primary, '#112233');
      }
      final config = TfServerConfig.fromJson({'license': pro});
      expect(config.license?.themePresets, isTrue);
    },
  );

  testWidgets('a preset is applied only while the server still grants access', (
    tester,
  ) async {
    final choices = <String>[];
    var active = true;
    serveInfo(
      () => {
        'license': active ? pro : {...pro, 'edition': 'Community'},
      },
    );
    Widget picker(TfServerLicense? license) => app(
      Scaffold(
        body: ThemePresetPicker(
          license: license,
          onSelected: (preset) => choices.add(preset.id),
        ),
      ),
    );
    await tester.pumpWidget(picker(null));
    await tester.pumpAndSettle();
    expect(find.byType(ActionChip), findsNothing);
    expect(find.textContaining('Presets require Pro'), findsOneWidget);
    await tester.pumpWidget(picker(TfServerLicense.parse(pro)));
    await tester.pumpAndSettle();
    expect(find.byType(ActionChip), findsNWidgets(6));
    await tester.tap(find.byType(ActionChip).first);
    await tester.pumpAndSettle();
    expect(choices, hasLength(1));
    active = false;
    await tester.tap(find.byType(ActionChip).last);
    await tester.pumpAndSettle();
    expect(choices, hasLength(1));
    expect(find.byType(ActionChip), findsNothing);
    expect(find.textContaining('Presets require Pro'), findsOneWidget);
  });
}
