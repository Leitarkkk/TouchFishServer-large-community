import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:touchfish_client/services/api/tf_api_client.dart';
import 'package:touchfish_client/services/community_service.dart';

void main() {
  final python = Platform.environment['TF_TEST_PYTHON'];
  test(
    'encrypted group and friend admissions against the Python server',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      PackageInfo.setMockInitialValues(
        appName: 'TouchFish',
        packageName: 'touchfish_client',
        version: '1.0.0',
        buildNumber: '1',
        buildSignature: '',
      );
      HttpOverrides.global = null; // This test uses a real loopback listener.
      final proc = await Process.start(python!, [
        '../tests/challenge_loopback.py',
      ]);
      addTearDown(() async {
        await proc.stdin.close();
        await proc.exitCode.timeout(
          const Duration(seconds: 10),
          onTimeout: () {
            proc.kill();
            return -1;
          },
        );
      });
      proc.stderr.transform(utf8.decoder).listen(stderr.write);
      final line = await proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .firstWhere((s) => s.startsWith('{'));
      final data = jsonDecode(line);
      SharedPreferences.setMockInitialValues({
        'serversV2': [
          jsonEncode({
            'address': '127.0.0.1',
            'apiPort': '${data['port']}',
            'useHttps': false,
          }),
        ],
      });
      await CommunityService.instance.init();
      final api = TfApiClient.instance;
      final int owner = data['owner'], guest = data['guest'], gid = data['gid'];
      final String password = data['password'];
      final items = [
        {'prompt': 'Colour?', 'answer': 'Blue'},
      ];
      for (final group in [gid, null]) {
        expect(
          await api.requestQuestions(owner, password, gid: group),
          isEmpty,
        );
        expect(
          await api.requestQuestions(
            owner,
            password,
            gid: group,
            update: items,
          ),
          hasLength(1),
        );
        final start = group == null
            ? (await api.addFriend(guest, password, owner, 'hi')).challenge
            : await api.joinGroup(guest, password, gid);
        expect(start?['questions'].toString(), isNot(contains('Blue')));
        final reply = await api.answerRequest(
          guest,
          password,
          target: group ?? owner,
          isGroup: group != null,
          submission: {
            'cid': start!['challenge'],
            'answers': ['Blue'],
          },
        );
        expect(reply?['pending'], false);
      }
      expect(await api.getFriendList(guest, password), contains(owner));
      expect(await api.getGroupMembers(guest, password, gid), isNotNull);
    },
    skip: python == null
        ? 'Set TF_TEST_PYTHON to the server venv Python'
        : false,
  );
}
