import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:touchfish_client/services/api/tf_api_client.dart';
import 'package:touchfish_client/services/auth_state.dart';
import 'package:touchfish_client/services/community_service.dart';
import 'package:touchfish_client/services/secure_credentials.dart';
import 'package:touchfish_client/services/feature_flags.dart';
import 'package:touchfish_client/services/theme_config_service.dart';
import 'package:touchfish_client/services/local_message_store_web.dart' as web;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final communities = CommunityService.instance;
  final auth = AuthState.instance;
  const a = 'https://a.example';
  const b = 'http://b.example:7102';
  final oldServers = [
    jsonEncode({
      'address': 'b.example',
      'apiPort': '7102',
      'displayName': 'Bee',
    }),
    jsonEncode({
      'address': 'A.Example',
      'apiPort': '443',
      'displayName': 'Aye',
      'useHttps': true,
    }),
  ];
  setUp(() {
    SharedPreferences.setMockInitialValues({
      'serversV2': oldServers,
      'selectedServerIndex': 1,
      'auth_uid': 7,
      'auth_username': 'Alice',
      'auth_refresh_token': 'refresh-A',
    });
    FlutterSecureStorage.setMockInitialValues({'auth_token': 'token-A'});
    SecureCredentials.instance.resetProbeState();
  });

  test(
    'upgrade binds the existing secure and plaintext session to the selected URI offline, once',
    () async {
      await auth.init();
      expect(communities.activeKey, a);
      expect(await TfApiClient.instance.getBaseUrl(), a);
      expect(communities.communities.map((e) => e.key), [b, a]);
      expect(auth.token, 'token-A');
      expect((await communities.credentialsFor(a))?.refreshToken, 'refresh-A');
      expect(await communities.credentialsFor(b), isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('serversV2'), oldServers);
      await prefs.setInt('selectedServerIndex', 0);
      await prefs.reload();
      await communities.reload();
      expect(communities.activeKey, a);
      expect((await communities.credentialsFor(a))?.uid, 7);
      expect(await communities.credentialsFor(b), isNull);
    },
  );

  test(
    'a broken selected legacy entry is recoverable, never reassigned to a neighbour',
    () async {
      SharedPreferences.setMockInitialValues({
        'serversV2': [oldServers.first, '{broken'],
        'selectedServerIndex': 1,
        'auth_uid': 7,
        'auth_password': 'do-not-move',
      });
      await auth.init();
      final prefs = await SharedPreferences.getInstance();
      expect(communities.activeKey, isNull);
      expect(communities.communities.single.key, b);
      expect(auth.rememberedUid, isNull);
      expect(auth.token, isNull);
      expect(prefs.getString('auth_password'), 'do-not-move');
      expect(prefs.getStringList('serversV2')!.last, '{broken');
      await prefs.setStringList('serversV2', oldServers);
      await communities.reload();
      await auth.init();
      expect(communities.activeKey, a);
      expect(auth.token, 'token-A');
    },
  );

  test(
    'canonical migration keeps old drafts and web history; offline switching restores theme and flags',
    () async {
      final prefs = await SharedPreferences.getInstance();
      String encoded(String text) => base64Url.encode(utf8.encode(text));
      const old = 'https://A.Example:443';
      String draft(String key) =>
          'touchfish_draft_${encoded('$key:7')}_chat_RzE=';
      String history(String key) => 'touchfish_messages/${encoded(key)}/7/G1';
      await prefs.setString(draft(old), 'old draft');
      await prefs.setString(history(old), 'old history');
      await prefs.setString(
        ThemeConfigService.defaultCacheKey,
        jsonEncode({'version': 3, 'etag': 'a', 'theme': {}}),
      );
      await prefs.setString(
        FeatureFlags.cacheKey,
        jsonEncode({'forum': false}),
      );
      await auth.init();
      expect(prefs.getString(draft(a)), 'old draft');
      expect(prefs.getString(history(a)), 'old history');
      expect(ThemeConfigService.instance.etag, 'a');
      expect(FeatureFlags.instance.forum, isFalse);
      await communities.switchTo(b);
      expect(ThemeConfigService.instance.etag, isNull);
      expect(FeatureFlags.instance.forum, isTrue);
      expect(await communities.switchTo(a), isFalse);
      expect(ThemeConfigService.instance.etag, 'a');
      expect(FeatureFlags.instance.forum, isFalse);
      expect((await communities.credentialsFor(a))?.token, 'token-A');
      await prefs.setString(history(b), 'other history');
      web.LocalMessageStore.instance.configureScope(b, 7);
      await web.LocalMessageStore.instance.emergencyTrimForQuota();
      expect(prefs.getString(history(a)), 'old history');
      expect(prefs.getString(history(b)), isNull);
    },
  );

  test(
    'direct origins reject ambiguous input and normalized duplicates are idempotent',
    () async {
      for (final v in [
        'https://@a.example',
        'https://a.example?',
        'https://a.example/path/..',
        'http://a.example:0',
        'https://a.example:',
        'https://a.example#',
        'file:///tmp',
      ]) {
        expect(() => Community.direct(v), throwsFormatException, reason: v);
      }
      await auth.init();
      await communities.addDirect('https://A.Example:443/');
      expect(communities.communities, hasLength(2));
    },
  );

  test('concurrent adds serialize without losing a record', () async {
    await auth.init();
    await Future.wait([
      communities.addDirect('http://c.example'),
      communities.addDirect('http://d.example'),
    ]);
    await communities.reload();
    expect(communities.communities.map((e) => e.key), [
      b,
      a,
      'http://c.example',
      'http://d.example',
    ]);
  });

  test(
    'corrupt new registry never reattaches legacy secrets automatically',
    () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('communities_v1', 'broken');
      await auth.init();
      expect(auth.token, isNull);
      expect(communities.activeKey, isNull);
      expect(prefs.getString('communities_v1'), 'broken');
      await expectLater(
        TfApiClient.instance.resolveServerHost(),
        throwsStateError,
      );
    },
  );
}
