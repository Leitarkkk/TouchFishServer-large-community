import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:pointycastle/asn1.dart';
import 'package:pointycastle/export.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:touchfish_client/models/message_model.dart';
import 'package:touchfish_client/services/api/tf_api_client.dart';
import 'package:touchfish_client/services/api/tf_crypto.dart';
import 'package:touchfish_client/services/auth_state.dart';
import 'package:touchfish_client/services/community_service.dart';
import 'package:touchfish_client/services/community_inbox.dart';
import 'package:touchfish_client/services/draft_service.dart';
import 'package:touchfish_client/services/feature_flags.dart';
import 'package:touchfish_client/services/file_cache_service.dart';
import 'package:touchfish_client/services/theme_config_service.dart';
import 'package:touchfish_client/services/local_message_store.dart';

class _Directories extends PathProviderPlatform {
  _Directories(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
  @override
  Future<String?> getTemporaryPath() async => path;
}

// Two independently keyed, loopback-only protocol peers. Decode actual API
// traffic to check the destination of every password, JWT and logout.
class _Peer {
  _Peer(this.name);
  final String name;
  final requests = <String>[];
  final slowLogin = Completer<void>();
  final resumeLogin = Completer<void>();
  late HttpServer server;
  late String pem;
  String get url => 'http://127.0.0.1:${server.port}';

  Future<void> start() async {
    final generator = RSAKeyGenerator()
      ..init(
        ParametersWithRandom(
          RSAKeyGeneratorParameters(BigInt.from(65537), 2048, 64),
          FortunaRandom()..seed(KeyParameter(TfCrypto.generateAesKey())),
        ),
      );
    final pair = generator.generateKeyPair();
    final key = pair.publicKey as RSAPublicKey;
    final rsa = ASN1Sequence(
      elements: [ASN1Integer(key.modulus!), ASN1Integer(key.exponent!)],
    );
    final spki = ASN1Sequence(
      elements: [
        ASN1AlgorithmIdentifier.fromName(
          'rsaEncryption',
          parameters: ASN1Null(),
        ),
        ASN1BitString(stringValues: rsa.encode()),
      ],
    );
    pem = TfCrypto.normalizePem(base64.encode(spki.encode()));
    final profile = {'uid': 7, 'username': name, 'stat': 'user'};
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final path = req.uri.path;
      if (path == '/auth/username/slow') {
        slowLogin.complete();
        await resumeLogin.future;
      }
      if (req.method == 'GET') {
        req.response.write(switch (path) {
          '/get_rsa_pub' => pem,
          '/info' => jsonEncode({
            'features': {'forum': name == 'B'},
          }),
          '/client/theme' => jsonEncode({
            'version': 1,
            'theme': {
              'brand': {'app_name': name},
            },
          }),
          '/auth/uid/7' ||
          '/auth/username/slow' ||
          '/auth/username/A' ||
          '/auth/username/B' => jsonEncode(profile),
          _ => '{}',
        });
      } else {
        final envelope = jsonDecode(await utf8.decodeStream(req));
        final cipher = OAEPEncoding.withSHA256(RSAEngine())
          ..init(false, PrivateKeyParameter<RSAPrivateKey>(pair.privateKey));
        final aes = cipher.process(base64.decode(envelope['key']));
        final body = TfCrypto.aesDecrypt(
          base64.decode(envelope['content']),
          aes,
          base64.decode(envelope['iv']),
        );
        requests.add('$path $body');
        final data = jsonDecode(body);
        final reply = switch (path) {
          '/auth/login' when data['password'] == 'password-$name' => {
            'token': 'token-$name',
            'refresh_token': 'refresh-$name',
          },
          '/auth/validate' => {'valid': data['token'] == 'token-$name'},
          '/auth/query_self' => profile,
          _ => <String, dynamic>{},
        };
        final iv = TfCrypto.generateIv();
        req.response.write(
          jsonEncode({
            'iv': base64.encode(iv),
            'content': base64.encode(
              TfCrypto.aesEncrypt(jsonEncode(reply), aes, iv),
            ),
          }),
        );
      }
      await req.response.close();
    });
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  test(
    'real logins A/B/A: restore history and drafts for the same UID, logout only A',
    () async {
      final a = _Peer('A'), b = _Peer('B');
      await Future.wait([a.start(), b.start()]);
      final root = await Directory.systemTemp.createTemp('tf-community-');
      final old = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Directories(root.path);
      final store = LocalMessageStore.instance;
      addTearDown(() async {
        store.closeAllForTesting();
        await a.server.close(force: true);
        await b.server.close(force: true);
        PathProviderPlatform.instance = old;
        await root.delete(recursive: true);
      });
      const alias = 'https://OLD.Example:443';
      final aliasScope = base64Url.encode(utf8.encode('$alias:7'));
      final aliasDraft = 'touchfish_draft_${aliasScope}_chat_G15';
      SharedPreferences.setMockInitialValues({
        'serversV2': [
          jsonEncode({'address': '127.0.0.1', 'apiPort': '${a.server.port}'}),
          jsonEncode({
            'address': 'OLD.Example',
            'apiPort': '443',
            'useHttps': true,
          }),
        ],
        'auth_uid': 7,
        'auth_username': 'A',
        aliasDraft: 'alias draft',
      });
      FlutterSecureStorage.setMockInitialValues({'auth_token': 'token-A'});
      final communities = CommunityService.instance;
      final auth = AuthState.instance;
      final drafts = DraftService.instance;
      final theme = ThemeConfigService.instance;
      final flags = FeatureFlags.instance;
      const room = 'G15';
      store.configureScope(a.url, 7);
      await store.saveMessages(room, [
        ChatMessage(
          id: '1',
          text: 'pre-upgrade',
          timestamp: DateTime.utc(2025),
          isMe: false,
        ),
      ]);
      final aFile = File((await store.databasePath())!);
      store.closeAllForTesting();
      await auth.init();
      expect(await auth.restoreSavedSession(), isTrue);
      expect((await store.loadMessages(room)).single.text, 'pre-upgrade');
      await communities.remove('https://old.example');
      expect(
        (await SharedPreferences.getInstance()).containsKey(aliasDraft),
        isFalse,
      );
      expect(auth.token, 'token-A');
      await drafts.saveDraft('chat', room, {'content': 'draft-A'});
      await theme.refresh();
      await TfApiClient.instance.fetchServerInfo();
      expect(flags.forum, isFalse);
      expect(theme.config.brand.appName, 'A');
      final cacheA =
          (await FileCacheService.instance.getCacheManager())!.config.cacheKey;
      final other = await communities.addDirect('${b.url}/');
      expect(await communities.switchTo(other.key), isFalse);
      expect(auth.uid, isNull);
      expect(flags.forum, isTrue);
      expect(theme.config.brand.appName, isNot('A'));
      expect(
        (await FileCacheService.instance.getCacheManager())!.config.cacheKey,
        isNot(cacheA),
      );
      await theme.refresh();
      expect(theme.config.brand.appName, 'B');
      expect(auth.password, isNull);
      expect(await TfApiClient.instance.getBaseUrl(), b.url);
      expect(await auth.login('B', 'password-B'), isNull);
      expect(await drafts.loadDraft('chat', room), isNull);
      expect(await store.loadMessages(room), isEmpty);
      await drafts.saveDraft('chat', room, {'content': 'draft-B'});
      await store.saveRoomSyncPoint(room, 41);
      final inbox = CommunityInbox.instance;
      expect(inbox.activeId, b.url);
      inbox.bind(communities.openRecipient);
      final opened = <String>[];
      final tap = Uri(
        path: '/chat/G15',
        queryParameters: {'communityId': a.url, 'uid': '7', 'mid': '37'},
      );
      await inbox.open(
        tap.toString().replaceFirst('uid=7', 'uid=8'),
        opened.add,
      );
      expect(communities.activeKey, b.url);
      expect(opened, isEmpty);
      await inbox.open(tap.toString(), opened.add);
      expect(opened, ['/chat/G15?mid=37']);
      expect(inbox.activeId, a.url);
      expect(auth.currentUser?.username, 'A');
      expect(flags.forum, isFalse);
      expect(theme.config.brand.appName, 'A');
      expect(
        (await FileCacheService.instance.getCacheManager())!.config.cacheKey,
        cacheA,
      );
      expect(auth.token, 'token-A');
      expect((await drafts.loadDraft('chat', room))?['content'], 'draft-A');
      expect(await store.getRoomSyncSeq(room), isNull);
      expect(a.requests.join(), isNot(contains('/auth/logout')));
      await auth.logout();
      expect(await communities.credentialsFor(a.url), isNull);
      expect(
        (await communities.credentialsFor(b.url))?.refreshToken,
        'refresh-B',
      );
      expect(await communities.switchTo(b.url), isTrue);
      expect(await store.getRoomSyncSeq(room), 41);
      expect((await drafts.loadDraft('chat', room))?['content'], 'draft-B');
      expect(a.requests.join(), isNot(contains('-B')));
      expect(b.requests.join(), isNot(contains('-A')));
      expect(b.requests.join(), isNot(contains('/auth/logout')));
      final bFile = File((await store.databasePath())!);
      await communities.remove(a.url);
      await inbox.open(tap.toString(), opened.add);
      expect(opened, hasLength(1));
      expect(await aFile.exists(), isFalse);
      expect(await bFile.exists(), isTrue);
      expect(auth.token, 'token-B');
      expect(communities.activeKey, b.url);
      await communities.addDirect(a.url);
      await auth.logout();
      final late = auth.login('slow', 'password-B');
      await b.slowLogin.future;
      await communities.switchTo(a.url);
      b.resumeLogin.complete();
      expect(await late, isNotNull);
      expect(a.requests.join(), isNot(contains('password-B')));
      expect(auth.isLoggedIn, isFalse);
      expect(await auth.login('A', 'password-A'), isNull);
      expect(await store.loadMessages(room), isEmpty);
      expect(await drafts.loadDraft('chat', room), isNull);
      await communities.remove(a.url);
      expect(communities.activeKey, b.url);
      expect(await communities.credentialsFor(a.url), isNull);
      expect(auth.uid, isNull);
      await communities.remove(b.url);
      expect(await bFile.exists(), isFalse);
      expect(communities.communities, isEmpty);
      expect(communities.activeKey, isNull);
      await communities.reload();
      expect(communities.communities, isEmpty);
      await expectLater(TfApiClient.instance.getBaseUrl(), throwsStateError);

      // A saved pin overrides a different key returned over the network.
      const code = '1234ABCD';
      final pinned = await communities.save(
        Community.direct(a.url),
        code: code,
        publicKey: a.pem,
      );
      expect(pinned?.publicKey, a.pem);
      expect(await auth.login('A', 'password-A'), isNull);
      expect((await communities.credentialsFor(a.url))?.token, 'token-A');
      await communities.reload();
      expect(communities.active?.code, code);
      expect(communities.active?.publicKey, a.pem);
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getString('communities_v1'),
        isNot(contains('BEGIN PUBLIC KEY')),
      );
      final denied = await communities.save(
        Community.direct(b.url),
        code: code,
        publicKey: a.pem,
        confirmChange: (old, next) async {
          expect(old.key, a.url);
          expect(next.key, b.url);
          return false;
        },
      );
      expect(denied, isNull);
      expect(communities.activeKey, a.url);
      expect(auth.token, 'token-A');
      expect(
        await communities.save(
          Community.direct(a.url),
          code: code,
          publicKey: b.pem,
        ),
        isNull,
      );
      await communities.save(
        Community.direct(a.url),
        code: code,
        publicKey: b.pem,
        confirmChange: (old, next) async =>
            old.publicKey == a.pem && next.publicKey == b.pem,
      );
      expect(auth.isLoggedIn, isFalse);
      expect(await communities.credentialsFor(a.url), isNull);
      expect(
        (await TfApiClient.instance.getRsaPublicKey()).modulus,
        TfCrypto.parseRsaPublicKey(b.pem).modulus,
      );
      await communities.save(
        Community.direct(b.url),
        code: code,
        publicKey: b.pem,
        confirmChange: (old, next) async => true,
      );
      expect(communities.activeKey, b.url);
      expect(await communities.credentialsFor(b.url), isNull);
      expect(await auth.login('B', 'password-B'), isNull);
      await auth.detachCommunity();
      FlutterSecureStorage.setMockInitialValues({});
      await communities.reload();
      await auth.init();
      expect(communities.active?.locked, isTrue);
      expect(auth.token, isNull);
      await expectLater(
        TfApiClient.instance.getRsaPublicKey(),
        throwsStateError,
      );
    },
  );
}
