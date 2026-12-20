import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:touchfish_client/services/api/tf_api_client.dart';
import 'package:touchfish_client/services/theme_config_service.dart';

void main() {
  test('late HTTPS discovery cannot redirect later theme refreshes', () async {
    SharedPreferences.setMockInitialValues({
      'serversV2': [
        jsonEncode({'address': 'old.example', 'useHttps': true}),
        jsonEncode({'address': 'new.example'}),
      ],
    });
    PackageInfo.setMockInitialValues(
      appName: 'TouchFish',
      packageName: 'touchfish_client',
      version: '1.0.0',
      buildNumber: '1',
      buildSignature: '',
    );
    final prefs = await SharedPreferences.getInstance();
    final probing = Completer<void>();
    final probe = Completer<http.Response>();
    final api = http.runWithClient(
      () => TfApiClient.instance,
      () => MockClient((request) async {
        if (request.url.path == '/info') {
          probing.complete();
          return probe.future;
        }
        return http.Response(
          jsonEncode({
            'version': 1,
            'theme': {
              'brand': {'app_name': request.url.host},
            },
          }),
          200,
        );
      }),
    );
    final service = ThemeConfigService();
    final oldRefresh = service.refresh();
    await probing.future;
    await prefs.setInt('selectedServerIndex', 1);
    api.invalidateCache();
    await service.switchServer();
    expect(service.config.brand.appName, 'new.example');

    probe.complete(http.Response('{}', 200));
    await oldRefresh;
    await service.refresh();
    expect(service.config.brand.appName, 'new.example');
  });
}
