import 'package:flutter_test/flutter_test.dart';
import 'package:touchfish_client/models/app_notification.dart';
import 'package:touchfish_client/models/notification_model.dart';

import 'dart:async';
import 'package:touchfish_client/services/community_inbox.dart';

void main() {
  test('a message notification keeps its mid on cold start', () {
    final n = AppNotification.fromNotificationInfo(
      const NotificationInfo(
        timeStamp: 1,
        event: 'message.plain',
        title: 'x',
        content: 'body',
        roomId: 'G8',
        mid: 123,
      ),
    );
    expect(AppNotification.parsePayload(n.payload).route, '/chat/G8?mid=123');
  });
  test(
    'identical mids in two communities stay separate, including on tap',
    () async {
      const n = AppNotification(
        id: 'G8:123',
        title: 'Test',
        body: 'ok',
        route: '/chat/G8?mid=123',
        topic: 'message.group',
        roomId: 'G8',
        senderKey: 'G8',
      );
      final a = n.inCommunity('a', 9);
      final b = n.inCommunity('b', 9);
      expect(a.id, isNot(b.id));
      expect(a.senderKey, isNot(b.senderKey));
      final inbox = CommunityInbox();
      final opened = <String>[];
      final pending = inbox.open(
        AppNotification.parsePayload(a.payload).route,
        opened.add,
      );
      expect(opened, isEmpty);
      final selected = <String>[];
      inbox.bind((id, uid) async {
        selected.add(id);
        return id == 'a' && uid == 9;
      });
      await pending;
      expect(selected, ['a']);
      expect(opened, ['/chat/G8?mid=123']);
      await inbox.open(b.route, opened.add);
      await inbox.open(n.inCommunity('a', 2).route, opened.add);
      expect(opened, hasLength(1));
    },
  );

  test(
    'switches are serialized and a slow earlier tap cannot open late',
    () async {
      final inbox = CommunityInbox();
      final gate = Completer<void>();
      final opened = <String>[];
      final switching = <String>[];
      inbox.bind((id, uid) async {
        switching.add(id);
        if (id == 'a') await gate.future;
        return true;
      });
      final first = inbox.open('/chat/G1?communityId=a&uid=3', opened.add);
      await Future<void>.delayed(Duration.zero);
      final next = inbox.open(
        '/chat/G2?communityId=b&uid=3&mid=87',
        opened.add,
      );
      gate.complete();
      await Future.wait([first, next]);
      expect(switching, ['a', 'b']);
      expect(opened, ['/chat/G2?mid=87']);
    },
  );
  test('reply actions are tied to both community and recipient', () {
    const n = AppNotification(
      id: 'G1',
      title: 'room',
      body: 'ok',
      route: '/chat/G1',
      topic: 'message.group',
      roomId: 'G1',
    );
    final a = n.inCommunity('east', 7);
    expect(a.canReplyIn('east', 7), isTrue);
    expect(a.canReplyIn('west', 7), isFalse);
    expect(a.canReplyIn('east', 1), isFalse);
    expect(n.canReplyIn('east', 7), isFalse);
    expect(n.canReplyIn(null, null), isFalse);
    expect(CommunityInbox.matches(a.route, 'east', 7), isTrue);
    expect(CommunityInbox.matches(a.route, 'west', 7), isFalse);
    expect(CommunityInbox.matches(a.route, 'east', 9), isFalse);
    expect(CommunityInbox.matches(a.route, null, 7), isFalse);
    expect(CommunityInbox.matches('/chat/G1', 'east', 7), isFalse);
  });
}
