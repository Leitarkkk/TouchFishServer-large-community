import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/export.dart';
import 'package:touchfish_client/models/app_notification.dart';
import 'package:touchfish_client/services/api/tf_crypto.dart';
import 'package:touchfish_client/services/chat_ws_service.dart';
import 'package:touchfish_client/services/community_connections.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'independent peers with identical uid and mid reconnect and retire separately',
    () async {
      final keys =
          (RSAKeyGenerator()..init(
                ParametersWithRandom(
                  RSAKeyGeneratorParameters(BigInt.from(65537), 2048, 32),
                  FortunaRandom()
                    ..seed(KeyParameter(TfCrypto.generateAesKey())),
                ),
              ))
              .generateKeyPair();
      final notices = StreamController<AppNotification>.broadcast();
      final pool = CommunityConnections(notices.add);
      addTearDown(() async {
        pool.clear();
        await notices.close();
      });
      final peers = <String, WebSocket>{};
      final retriedHandshake = Completer<void>();
      final retryAllowed = Completer<void>();
      final logins = <String, int>{};
      final publishers = <String, void Function()>{};
      Future<ChatWsSession> serve(String id) async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((request) async {
          final ws = await WebSocketTransformer.upgrade(request);
          peers[id] = ws;
          Uint8List? key;
          await for (final frame in ws) {
            final packet = jsonDecode(frame as String);
            if (key == null) {
              final rsa = OAEPEncoding.withSHA256(RSAEngine())
                ..init(
                  false,
                  PrivateKeyParameter<RSAPrivateKey>(
                    keys.privateKey as RSAPrivateKey,
                  ),
                );
              key = rsa.process(base64Decode(packet['aes_key']));
              continue;
            }
            final body = jsonDecode(
              TfCrypto.aesDecrypt(
                base64Decode(packet['content']),
                key,
                base64Decode(packet['iv']),
              ),
            );
            expect(body['token'], 'test-$id');
            logins[id] = (logins[id] ?? 0) + 1;
            if (id == 'c') {
              if (logins[id] == 1) {
                await ws.close();
                return;
              }
              retriedHandshake.complete();
              await retryAllowed.future;
            }
            ws.add(jsonEncode({'type': 'AUTH.LOGIN_SUCCEEDED'}));
            publishers[id] = () {
              final iv = TfCrypto.generateIv();
              final message = jsonEncode({
                'type': 'MESSAGE.NEW',
                'message': {
                  'title': '2026-03-06 10:20:30',
                  'event': id == 'b' ? 'message.file' : 'message.plain',
                  'sender': 'U45',
                  'room_id': 'G1',
                  'mid': 7,
                  'content': id,
                  'should_alert': true,
                },
              });
              ws.add(
                jsonEncode({
                  'iv': base64Encode(iv),
                  'content': base64Encode(
                    TfCrypto.aesEncrypt(message, key!, iv),
                  ),
                }),
              );
            };
          }
        });
        return ChatWsSession(
          uri: Uri.parse('ws://127.0.0.1:${server.port}'),
          uid: 2,
          token: 'test-$id',
          publicKey: keys.publicKey as RSAPublicKey,
        );
      }

      final c = await serve('c');
      expect(await pool.keep('c', 'C', c), isFalse);
      await retriedHandshake.future.timeout(const Duration(seconds: 7));
      retryAllowed.complete();
      pool.remove('c');
      logins.remove('c');
      final a = await serve('a');
      final b = await serve('b');
      expect(await pool.keep('a', 'A', a), isTrue);
      expect(await pool.keep('b', 'B', b), isTrue);
      final received = notices.stream.take(2).toList();
      publishers['a']!();
      publishers['b']!();
      final notifications = await received.timeout(const Duration(seconds: 3));
      expect(
        notifications.map((n) => n.communityId),
        unorderedEquals(['a', 'b']),
      );
      for (final n in notifications) {
        expect(n.title, endsWith(' · G1'));
        if (n.communityId == 'b') {
          expect(n.body, isNot('b'), reason: 'never display raw file hash');
        } else {
          expect(n.body, n.communityId);
        }
        expect(Uri.parse(n.route).queryParameters['mid'], '7');
        expect(n.id, contains(n.communityId!));
      }
      await peers['a']!.close();
      await Future<void>.delayed(const Duration(milliseconds: 950));
      expect(logins, {
        'a': 1,
        'b': 1,
      }, reason: 'background must not race foreground backoff');
      final retried = notices.stream.first;
      for (var i = 0; i < 60 && logins['a'] == 1; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(logins, {'a': 2, 'b': 1});
      await Future<void>.delayed(const Duration(milliseconds: 50));
      publishers['a']!();
      expect(
        (await retried.timeout(const Duration(seconds: 3))).communityId,
        'a',
      );
      pool.remove('a');
      expect(pool.communities, ['b']);
      final next = notices.stream.first;
      publishers['b']!();
      expect((await next).communityId, 'b');
    },
  );
}
