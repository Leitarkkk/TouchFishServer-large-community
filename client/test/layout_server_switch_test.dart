import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:touchfish_client/services/api/tf_api_client.dart';
import 'package:touchfish_client/services/community_service.dart';
import 'package:touchfish_client/services/layout_config_service.dart';
import 'package:touchfish_client/services/theme_config_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'late layout responses cannot redirect later layout refreshes',
    () async {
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
      final paths = <String>[];
      final api = http.runWithClient(
        () => TfApiClient.instance,
        () => MockClient((request) async {
          paths.add('${request.url.host}${request.url.path}');
          if (request.url.host == 'old.example' &&
              request.url.path == '/client/layout') {
            probing.complete();
            return probe.future;
          }
          if (request.url.path == '/client/layout') {
            return http.Response(
              jsonEncode({
                'schema': 1,
                'version': 1,
                'layout': {
                  'shell': {'home': request.url.host == 'new.example'
                      ? 'forum'
                      : 'account'},
                },
              }),
              200,
              headers: {'etag': '"${request.url.host}-layout"'},
            );
          }
          if (request.url.path == '/client/theme') {
            return http.Response(
              jsonEncode({
                'version': 1,
                'theme': {
                  'brand': {'app_name': request.url.host},
                },
              }),
              200,
              headers: {'etag': '"${request.url.host}-theme"'},
            );
          }
          return http.Response('not found', 404);
        }),
      );
      await communities.init();
      final layout = LayoutConfigService.instance;
      final oldRefresh = layout.refresh();
      await probing.future;
      await communities.switchTo(communities.communities.last.key);
      expect(Uri.parse(await api.getBaseUrl()).host, 'new.example');
      await layout.refresh();
      expect(layout.config.shell.home, 'forum');

      final theme = ThemeConfigService.instance;
      await theme.refresh();
      expect(theme.config.brand.appName, 'new.example');

      probe.complete(
        http.Response(
          jsonEncode({
            'schema': 1,
            'version': 9,
            'layout': {
              'shell': {'home': 'account'},
            },
          }),
          200,
          headers: {'etag': '"old.example-layout"'},
        ),
      );
      await oldRefresh;
      expect(layout.config.shell.home, 'forum');
      await layout.refresh();
      expect(layout.config.shell.home, 'forum');
      expect(theme.config.brand.appName, 'new.example');

      expect(paths, contains('old.example/client/layout'));
      expect(paths, contains('new.example/client/layout'));
      expect(paths, contains('new.example/client/theme'));
      expect(paths, isNot(contains('old.example/client/theme')));
    },
  );
}
