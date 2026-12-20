import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../services/api/tf_api_client.dart';
import '../services/auth_state.dart';
import '../theme/tokens.dart';
import '../widgets/admin_ui.dart';

class AdminSummaryScreen extends StatelessWidget {
  const AdminSummaryScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final auth = AuthState.instance;
    return ListenableBuilder(
      listenable: auth,
      builder: (context, _) {
        final uid = auth.uid;
        if (!auth.isAdmin || uid == null) {
          final l10n = AppLocalizations.of(context)!;
          return AdminPageScaffold(
            title: l10n.adminSummary,
            body: AdminEmptyState(message: l10n.adminAccessDenied),
          );
        }
        final api = TfApiClient.instance;
        return SummaryTask(
          key: ValueKey(uid),
          start: (gid, days) =>
              api.startAiSummary(uid, auth.password, gid, days),
          poll: (id) => api.pollAiSummary(uid, auth.password, id),
        );
      },
    );
  }
}

typedef SummaryResponse = Future<Map<String, dynamic>?>;

class SummaryTask extends StatefulWidget {
  const SummaryTask({super.key, required this.start, required this.poll});

  final SummaryResponse Function(int gid, int days) start;
  final SummaryResponse Function(String jobId) poll;

  @override
  State<SummaryTask> createState() => _SummaryTaskState();
}

class _SummaryTaskState extends State<SummaryTask> {
  final _group = TextEditingController();
  int _days = 7;
  Timer? _timer;
  bool _busy = false;
  bool _queued = false;
  bool _cached = false;
  String? _error;
  int? _count;
  Map<String, String> _sections = {};

  @override
  void dispose() {
    _timer?.cancel();
    _group.dispose();
    super.dispose();
  }

  void _reset() {
    _error = null;
    _sections = {};
    _count = null;
    _cached = false;
  }

  void _start() {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    final text = _group.text;
    final gid = RegExp(r'^[0-9]{1,16}$').hasMatch(text)
        ? int.tryParse(text)
        : null;
    // IDs must round-trip exactly on the web as well as native platforms.
    if (gid == null || gid > 9007199254740991) return _fail('gid');
    setState(() {
      _reset();
      _busy = _queued = true;
    });
    _request(() => widget.start(gid, _days));
  }

  void _fail(String? error) {
    setState(() {
      _error = error ?? 'failed';
      _busy = false;
    });
  }

  // Schedule only after the last request returns. No overlapping polls or
  // outstanding periodic timers when the page closes or the account changes.
  Future<void> _request(
    SummaryResponse Function() send, {
    String? jobId,
    int left = 180,
  }) async {
    try {
      final data = await send();
      if (!mounted) return;
      if (data == null || data['success'] != true || data['error'] != null) {
        return _fail(data?['error']?.toString());
      }
      final id = data['job_id'];
      if (id is! String || id.isEmpty || (jobId != null && id != jobId)) {
        return _fail(null);
      }
      if (jobId == null) _cached = data['cached'] == true;
      switch (data['status']) {
        case 'queued':
        case 'running':
          if (left <= 0) return _fail(null);
          setState(() => _queued = data['status'] == 'queued');
          _timer = Timer(const Duration(seconds: 2), () {
            _request(() => widget.poll(id), jobId: id, left: left - 1);
          });
        case 'completed':
          final result = data['result'];
          final count = data['message_count'];
          if (result is! Map || count is! int || count < 0) return _fail(null);
          final sections = {'sentiment': result['sentiment'] as String};
          for (final key in ['topics', 'questions', 'risks', 'suggestions']) {
            sections[key] = (result[key] as List).cast<String>().join('\n');
          }
          setState(() {
            _busy = false;
            _count = count;
            _sections = sections;
          });
        default:
          _fail(data['failure_code']?.toString());
      }
    } catch (_) {
      if (mounted) _fail(null);
    }
  }

  String _message(AppLocalizations l10n) => switch (_error) {
    'gid' => l10n.adminSummaryInvalidGroup,
    'ai_disabled' => l10n.adminSummaryDisabled,
    'ai_quota_exceeded' => l10n.adminSummaryQuota,
    'PERMISSION_DENIED' => l10n.adminAccessDenied,
    'RESOURCE_GROUP_NOT_FOUND' => l10n.groupProfileNotFound,
    _ => l10n.adminSummaryFailed,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final days = {
      1: l10n.adminSummaryDay,
      7: l10n.adminSummaryWeek,
      30: l10n.adminSummaryMonth,
    };
    final labels = {
      'topics': l10n.adminSummaryTopics,
      'questions': l10n.adminSummaryQuestions,
      'sentiment': l10n.adminSummarySentiment,
      'risks': l10n.adminSummaryRisks,
      'suggestions': l10n.adminSummarySuggestions,
    };
    final theme = Theme.of(context);
    return AdminPageScaffold(
      title: l10n.adminSummary,
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(TFSpace.page),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: TFSpace.lg,
          children: [
            TextField(
              controller: _group,
              enabled: !_busy,
              keyboardType: TextInputType.number,
              onChanged: (_) => setState(_reset),
              decoration: InputDecoration(labelText: l10n.groupProfileGroupId),
            ),
            Wrap(
              spacing: TFSpace.sm,
              children: [
                for (final entry in days.entries)
                  ChoiceChip(
                    label: Text(entry.value),
                    selected: _days == entry.key,
                    onSelected: _busy
                        ? null
                        : (_) => setState(() {
                            _reset();
                            _days = entry.key;
                          }),
                  ),
              ],
            ),
            Text(l10n.adminSummaryPrivacy, style: theme.textTheme.bodySmall),
            FilledButton.icon(
              icon: const Icon(Icons.auto_awesome_outlined),
              onPressed: _busy ? null : _start,
              label: Text(l10n.adminSummaryGenerate),
            ),
            if (_busy) ...[
              const LinearProgressIndicator(),
              Semantics(
                liveRegion: true,
                child: Text(
                  _queued ? l10n.adminSummaryQueued : l10n.adminSummaryRunning,
                ),
              ),
            ],
            if (_error != null)
              Semantics(
                liveRegion: true,
                child: Text(
                  _message(l10n),
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ),
            if (_count != null) ...[
              if (_cached) Text(l10n.adminSummaryCached),
              if (_count == 0)
                Text(l10n.adminSummaryEmpty)
              else ...[
                Text(l10n.adminSummaryCount(_count!)),
                for (final entry in labels.entries)
                  Card(
                    margin: EdgeInsets.zero,
                    child: Padding(
                      padding: const EdgeInsets.all(TFSpace.card),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: TFSpace.sm,
                        children: [
                          Semantics(
                            header: true,
                            child: Text(
                              entry.value,
                              style: theme.textTheme.titleMedium,
                            ),
                          ),
                          Text(
                            _sections[entry.key]!.isEmpty
                                ? '—'
                                : _sections[entry.key]!,
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}
