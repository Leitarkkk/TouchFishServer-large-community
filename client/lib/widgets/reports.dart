import 'dart:convert';

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../services/api/tf_api_client.dart';
import '../services/auth_state.dart';
import '../theme/tokens.dart';
import 'app_alert_dialog.dart';
import 'report_audit.dart';

typedef ReportPost = Future<String?> Function(String, Map<String, dynamic>);

Future<String?> _authenticatedPost(
  String path,
  Map<String, dynamic> body,
) async {
  final auth = AuthState.instance;
  if (auth.uid == null || auth.password == null) return null;
  return TfApiClient.instance.secretPost(
    path,
    {...body, 'detail_error': true},
    uid: auth.uid,
    password: auth.password,
  );
}

class ReportTarget {
  final String type;
  final int id;
  final int? fid;

  const ReportTarget.message(this.id) : type = 'message', fid = null;
  const ReportTarget.user(this.id) : type = 'user', fid = null;
  const ReportTarget.post(this.id, int forumId) : type = 'post', fid = forumId;

  String label(AppLocalizations l10n) {
    final title = switch (type) {
      'message' => l10n.reportMessage,
      'user' => l10n.reportUser,
      _ => l10n.reportPost,
    };
    return '$title #$id';
  }
}

Future<void> showReport(
  BuildContext context,
  ReportTarget target, {
  ReportPost post = _authenticatedPost,
}) async {
  final viewStatus = await showAppDialog<bool>(
    context,
    barrierDismissible: false,
    builder: (_, pop) => _ReportDialog(target, post, pop),
  );
  if (viewStatus == true && context.mounted) {
    await showMyReports(context, post: post);
  }
}

class _ReportDialog extends StatefulWidget {
  const _ReportDialog(this.target, this.post, this.pop);
  final ReportTarget target;
  final ReportPost post;
  final TouchFishDialogPop<bool> pop;

  @override
  State<_ReportDialog> createState() => _ReportDialogState();
}

class _ReportDialogState extends State<_ReportDialog> {
  String _details = '';
  bool _busy = false;
  bool _failed = false;
  int? _receipt;

  Future<void> _submit() async {
    if (_busy) return;
    final target = widget.target;
    final reason = _details.trim();
    final l10n = AppLocalizations.of(context)!;
    setState(() => _busy = true);
    int? receipt;
    try {
      final raw = await widget.post('/report/create', {
        'target_type': target.type,
        'target_id': target.id,
        if (target.fid != null) 'fid': target.fid,
        'reason': reason.isEmpty ? l10n.reportDefaultReason : reason,
      });
      final response = jsonDecode(raw ?? 'null');
      if (response case {'success': true, 'id': int id}) receipt = id;
    } on FormatException {
      // A legacy server may return non-JSON. Keep the user's draft.
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _failed = receipt == null;
      _receipt = receipt;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    if (_receipt != null) {
      return AlertDialog(
        title: Text('${l10n.reportSubmitted} #$_receipt'),
        content: Text(l10n.reportPending),
        actions: [
          TextButton(onPressed: () => widget.pop(), child: Text(l10n.confirm)),
          FilledButton(
            onPressed: () => widget.pop(true),
            child: Text(l10n.reportMine),
          ),
        ],
      );
    }
    return AlertDialog(
      scrollable: true,
      title: Text(widget.target.label(l10n)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(l10n.reportDefaultReason),
          const SizedBox(height: TFSpace.md),
          TextField(
            enabled: !_busy,
            minLines: 1,
            maxLines: 3,
            maxLength: 500,
            decoration: InputDecoration(
              labelText: l10n.reportDetails,
              errorText: _failed ? l10n.ticketSubmitFailed : null,
            ),
            onChanged: (value) => _details = value,
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => widget.pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: Text(l10n.ticketComposeSubmit),
        ),
      ],
    );
  }
}

Future<void> showMyReports(
  BuildContext context, {
  ReportPost post = _authenticatedPost,
}) => Navigator.of(
  context,
).push<void>(MaterialPageRoute(builder: (_) => ReportList(post: post)));

class ReportList extends StatefulWidget {
  const ReportList({
    super.key,
    this.admin = false,
    this.post = _authenticatedPost,
  });
  final bool admin;
  final ReportPost post;

  @override
  State<ReportList> createState() => _ReportListState();
}

class _ReportListState extends State<ReportList> {
  final _items = <Map<String, dynamic>>[];
  int? _before;
  bool _loading = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool refresh = false}) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _failed = false;
      if (refresh) {
        _items.clear();
        _before = null;
      }
    });
    try {
      final raw = await widget
          .post(widget.admin ? '/admin/reports/list' : '/report/list', {
            if (widget.admin) 'status': 'pending',
            if (_before != null) 'before_id': _before,
          });
      final response = jsonDecode(raw ?? 'null');
      if (response case {
        'success': true,
        'reports': List items,
        'next_before': int? cursor,
      }) {
        _items.addAll(items.whereType<Map<String, dynamic>>());
        _before = cursor;
      } else {
        _failed = true;
      }
    } on FormatException {
      _failed = true;
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.admin ? l10n.reportQueue : l10n.reportMine),
        actions: [
          if (widget.admin) AuditExportButton(post: widget.post),
          IconButton(
            tooltip: l10n.refresh,
            icon: const Icon(Icons.refresh),
            onPressed: _loading ? null : () => _load(refresh: true),
          ),
        ],
      ),
      body: ListView.builder(
        itemCount: _items.length + 1,
        itemBuilder: (_, index) {
          if (index == _items.length) {
            if (_loading) {
              return const Center(child: CircularProgressIndicator());
            }
            if (_failed) {
              return Column(
                children: [
                  Text(l10n.reportLoadFailed),
                  TextButton(onPressed: _load, child: Text(l10n.retry)),
                ],
              );
            }
            if (_items.isEmpty) return Center(child: Text(l10n.reportEmpty));
            if (_before != null) {
              return TextButton(onPressed: _load, child: Text(l10n.reportMore));
            }
            return const SizedBox.shrink();
          }
          final item = _items[index];
          final target = switch (item['target_type']) {
            'message' => l10n.reportMessage,
            'post' => l10n.reportPost,
            _ => l10n.reportUser,
          };
          final status = switch (item['status']) {
            'pending' => l10n.reportPending,
            'processing' => l10n.ticketStatusProcessing,
            'resolved' => l10n.ticketStatusResolved,
            'dismissed' => l10n.reportDismissed,
            _ => '—',
          };
          final title = "#${item['id']} · $target #${item['target_id']}";
          if (widget.admin) {
            final source = item['source'] == 'moderation'
                ? l10n.reportManual
                : l10n.ticketReport;
            return ListTile(
              title: Text("$title · UID ${item['target_uid']}"),
              subtitle: Text(
                [
                  "$source: ${item['reason']}",
                  if (item['preview'] case String text) text,
                ].join('\n'),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: _loading
                  ? null
                  : () async {
                      final changed = await _review(context, item, widget.post);
                      if (mounted && changed == true) {
                        await _load(refresh: true);
                      }
                    },
            );
          }
          return ListTile(
            title: Text(title),
            subtitle: Text("${item['reason']}"),
            trailing: Text(status),
          );
        },
      ),
    );
  }
}

Future<bool?> _review(
  BuildContext context,
  Map<String, dynamic> item,
  ReportPost post,
) {
  final l10n = AppLocalizations.of(context)!;
  final choices = {
    'dismiss': l10n.reportDismiss,
    if (item['target_type'] != 'user') 'delete': l10n.messageActionDelete,
    'mute': l10n.punishmentKindMute,
    'ban': l10n.punishmentKindBan,
  };
  String? action;
  var days = 1;
  var reason = '';
  var busy = false;
  var failed = false;
  return showAppDialog<bool>(
    context,
    barrierDismissible: false,
    builder: (_, pop) => StatefulBuilder(
      builder: (context, update) {
        final timed = action == 'mute' || action == 'ban';
        Future<void> submit() async {
          if (busy) return;
          update(() => busy = true);
          final raw = await post('/admin/reports/handle', {
            'report_id': item['id'],
            'action': action,
            'reason': reason,
            if (timed) 'duration_seconds': Duration(days: days).inSeconds,
          });
          if (!context.mounted) return;
          try {
            if (jsonDecode(raw ?? 'null') case {'success': true}) {
              pop(true);
              return;
            }
          } on FormatException {
            // Keep the details for retry, just as for a rejected decision.
          }
          update(() {
            busy = false;
            failed = true;
          });
        }

        return AlertDialog(
          scrollable: true,
          title: Text("#${item['id']} · UID ${item['target_uid']}"),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: TFSpace.sm,
                children: [
                  for (final entry in choices.entries)
                    ChoiceChip(
                      label: Text(entry.value),
                      selected: entry.key == action,
                      onSelected: busy
                          ? null
                          : (_) => update(() => action = entry.key),
                    ),
                ],
              ),
              if (timed) ...[
                Text(l10n.punishmentDurationLabel),
                Wrap(
                  spacing: TFSpace.sm,
                  children: [
                    for (final day in [1, 7, 30])
                      ChoiceChip(
                        label: Text('${day}d'),
                        selected: day == days,
                        onSelected: busy
                            ? null
                            : (_) => update(() => days = day),
                      ),
                  ],
                ),
              ],
              TextField(
                maxLength: 500,
                maxLines: 3,
                minLines: 1,
                enabled: !busy,
                decoration: InputDecoration(
                  labelText: l10n.punishmentReasonLabel,
                  errorText: failed ? l10n.punishmentCreateFailed : null,
                ),
                onChanged: (value) => update(() => reason = value.trim()),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => pop(),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: busy || action == null || reason.isEmpty
                  ? null
                  : submit,
              child: Text(l10n.confirm),
            ),
          ],
        );
      },
    ),
  );
}
