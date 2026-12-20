import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:touchfish_client/services/api/tf_api_client.dart';
import 'package:touchfish_client/services/community_service.dart';
import 'package:touchfish_client/services/theme_config_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('late HTTPS responses cannot redirect later theme refreshes', () async {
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
    final communities = CommunityService.instance;
    final probing = Completer<void>();
    final probe = Completer<http.Response>();
    final api = http.runWithClient(
      () => TfApiClient.instance,
      () => MockClient((request) async {
        if (request.url.host == 'old.example' &&
            request.url.path == '/client/theme') {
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
    await communities.init();
    final service = ThemeConfigService.instance;
    final oldRefresh = service.refresh();
    await probing.future;
    await communities.switchTo(communities.communities.last.key);
    expect(Uri.parse(await api.getBaseUrl()).host, 'new.example');
    await service.refresh();
    expect(service.config.brand.appName, 'new.example');

    probe.complete(
      http.Response(
        jsonEncode({
          'version': 9,
          'theme': {
            'brand': {'app_name': 'old.example'},
          },
        }),
        200,
      ),
    );
    await oldRefresh;
    expect(service.config.brand.appName, 'new.example');
    await service.refresh();
    expect(service.config.brand.appName, 'new.example');
  });
}
