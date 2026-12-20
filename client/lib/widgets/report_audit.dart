import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../services/save_text_file.dart';
import '../theme/tokens.dart';
import 'app_alert_dialog.dart';

/// Export a bounded, filtered snapshot; never save a partial page sequence.
class AuditExportButton extends StatelessWidget {
  const AuditExportButton({
    super.key,
    required this.post,
    this.save = saveTextFile,
  });
  final Future<String?> Function(String, Map<String, dynamic>) post;
  final Future<String?> Function(String, Uint8List) save;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: AppLocalizations.of(context)!.reportAudit,
    icon: const Icon(Icons.download_outlined),
    onPressed: () => _export(context),
  );

  Future<void> _export(BuildContext context) async {
    final l10n = AppLocalizations.of(context)!;
    var uid = '';
    var days = 1;
    var busy = false;
    String? error;
    await showAppDialog<void>(
      context,
      barrierDismissible: false,
      builder: (_, pop) => StatefulBuilder(
        builder: (context, update) {
          final target = int.tryParse(uid);
          final valid =
              uid.isEmpty ||
              (target != null && target >= 0 && target <= 2147483647);
          Future<void> export() async {
            if (busy || !valid) return;
            update(() {
              busy = true;
              error = null;
            });
            final end = DateTime.now().millisecondsSinceEpoch / 1000;
            final rows = <dynamic>[];
            int? cursor;
            try {
              // At most 10 pages in memory. Reject rather than silently truncate.
              for (var page = 0; page < 10; page++) {
                final raw = await post('/admin/audit/export', {
                  'target_uid': ?target,
                  'start': end - Duration(days: days).inSeconds,
                  'end': end,
                  'limit': 100,
                  'before_id': ?cursor,
                });
                if (!context.mounted) return;
                if (jsonDecode(raw ?? 'null') case {
                  'success': true,
                  'audit_logs': List items,
                  'next_before': int? next,
                }) {
                  rows.addAll(items);
                  cursor = next;
                  if (cursor == null) break;
                } else {
                  throw const FormatException();
                }
              }
              if (cursor != null) {
                error = l10n.reportAuditLimit;
              } else {
                final json = const JsonEncoder.withIndent('  ').convert(rows);
                final path = await save(
                  'audit-${end.toInt()}.json',
                  utf8.encode(json),
                );
                if (context.mounted && path != null) {
                  pop();
                  return;
                }
              }
            } on Exception {
              error = l10n.punishmentCreateFailed;
            }
            if (context.mounted) update(() => busy = false);
          }

          return AlertDialog(
            scrollable: true,
            title: Text(l10n.reportAudit),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  keyboardType: TextInputType.number,
                  enabled: !busy,
                  decoration: InputDecoration(labelText: l10n.reportAuditUser),
                  onChanged: (value) => update(() => uid = value.trim()),
                ),
                Wrap(
                  spacing: TFSpace.sm,
                  children: [
                    for (final period in [1, 7])
                      ChoiceChip(
                        label: Text(
                          period == 1
                              ? l10n.browserClearDataRangeDay
                              : l10n.browserClearDataRangeWeek,
                        ),
                        selected: days == period,
                        onSelected: busy
                            ? null
                            : (_) => update(() => days = period),
                      ),
                  ],
                ),
                if (busy) const LinearProgressIndicator(),
                if (error != null) Text(error!),
              ],
            ),
            actions: [
              TextButton(
                onPressed: busy ? null : () => pop(),
                child: Text(l10n.cancel),
              ),
              FilledButton(
                onPressed: busy || !valid ? null : export,
                child: Text(l10n.save),
              ),
            ],
          );
        },
      ),
    );
  }
}
