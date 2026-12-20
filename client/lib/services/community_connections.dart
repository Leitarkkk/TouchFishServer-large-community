import 'dart:async';

import '../models/app_notification.dart';
import '../models/notification_model.dart';
import '../utils/l10n.dart';
import 'chat_ws_service.dart';

/// Background peers deliver banners only. Never feed a non-selected event to
/// the foreground ChatDataService: it catches up from its own cursor on resume.
class CommunityConnections {
  CommunityConnections(this.present);
  final void Function(AppNotification) present;
  final _peers = <String, ChatWsService>{};
  Iterable<String> get communities => _peers.keys;

  Future<bool> keep(String id, String label, ChatWsSession session) async {
    remove(id);
    final peer = ChatWsService.background(session);
    _peers[id] = peer;
    peer.eventStream.listen((event) {
      if (!identical(peer, _peers[id]) || !peer.isAuthenticated) return;
      final data = event.notification;
      if (data == null || event.type != 'MESSAGE.NEW') return;
      final NotificationInfo info;
      try {
        info = NotificationInfo.fromServerMessageInfo(data);
      } on Object {
        return;
      }
      if (info.event != 'message.plain' && info.event != 'message.file') return;
      if (info.shouldAlert == false ||
          info.senderUid == null ||
          info.senderUid == session.uid) {
        return;
      }
      final room = AppNotification.roomIdFor(info);
      if (room == null || !RegExp(r'^[GU][0-9]+$').hasMatch(room)) return;
      present(
        AppNotification(
          id: '$room:${info.mid ?? info.identityKey}',
          title: room,
          body: info.event == 'message.file'
              ? currentAppLocalizations().mediaFileMessage
              : info.content,
          topic: room.startsWith('G') ? 'message.group' : 'message.private',
          route: AppNotification.messageRoute(room, info.mid),
          senderKey: room,
          roomId: room,
        ).inCommunity(id, session.uid, label: label),
      );
    });
    return peer.connect();
  }

  void remove(String id) => _peers.remove(id)?.dispose();
  void clear() {
    for (final id in _peers.keys.toList()) {
      remove(id);
    }
  }
}
