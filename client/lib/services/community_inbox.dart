import 'dart:async';

/// The session coordinator resolves *saved* community ids only. Never navigate
/// before it has restored the exact recipient, including on a cold launch.
typedef OpenCommunity = Future<bool> Function(String communityId, int uid);

class CommunityInbox {
  static final instance = CommunityInbox();
  String? activeId;
  String? activeLabel;
  final _ready = Completer<void>();
  late OpenCommunity _select;
  int _generation = 0;
  Future<void> _tail = Future.value();

  static bool matches(String route, String? id, int uid) {
    final target = Uri.tryParse(route)?.queryParameters;
    if (target == null || id == null) return false;
    return target['communityId'] == id && target['uid'] == '$uid';
  }

  void bind(OpenCommunity select) {
    _select = select;
    if (!_ready.isCompleted) _ready.complete();
  }

  Future<void> open(String route, void Function(String) navigate) {
    final generation = ++_generation;
    _tail = _tail
        .then((_) async {
          if (generation != _generation) return;
          final uri = Uri.tryParse(route);
          if (uri == null ||
              uri.hasAuthority ||
              uri.hasScheme ||
              !uri.path.startsWith('/')) {
            return;
          }
          final query = {...uri.queryParameters};
          final id = query.remove('communityId');
          final uid = int.tryParse(query.remove('uid') ?? '');
          if (id == null || id.isEmpty || uid == null || uid < 0) return;
          await _ready.future;
          if (generation != _generation || !await _select(id, uid)) return;
          if (generation != _generation) return;
          navigate(
            query.isEmpty
                ? uri.path
                : uri.replace(queryParameters: query).toString(),
          );
        })
        .catchError((Object _) {
          // Removal, offline restore, or expired credentials: stay put. A later
          // notification must still be able to start a new selection.
        });
    return _tail;
  }
}
