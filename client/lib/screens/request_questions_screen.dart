import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../services/api/tf_api_client.dart';
import '../services/auth_state.dart';
import '../theme/tokens.dart';
import '../widgets/request_quiz.dart';

void openRequestQuestions(BuildContext context, {int? gid}) {
  final uid = AuthState.instance.uid;
  final password = AuthState.instance.password;
  if (uid == null || password == null) return;
  final api = TfApiClient.instance;
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => RequestQuestionsScreen(
        isGroup: gid != null,
        load: () => api.requestQuestions(uid, password, gid: gid),
        save: (items) async =>
            await api.requestQuestions(
              uid,
              password,
              gid: gid,
              update: items,
            ) !=
            null,
      ),
    ),
  );
}

class _Draft {
  _Draft([Map<String, dynamic>? row])
    : id = row?['qid'],
      prompt = row?['prompt'] ?? '',
      originalMode = row?['match_mode'] ?? 'exact';

  final String? id;
  final String originalMode;
  late String mode = originalMode;
  String prompt;
  String answer = '';
  bool get canKeep => id != null && mode == originalMode;

  Map<String, dynamic> toJson() => {
    'qid': ?id,
    'prompt': prompt.trim(),
    'match_mode': mode,
    if (answer.isNotEmpty) 'answer': answer.trim(),
  };
}

class RequestQuestionsScreen extends StatefulWidget {
  const RequestQuestionsScreen({
    super.key,
    required this.isGroup,
    required this.load,
    required this.save,
  });

  final bool isGroup;
  final Future<List<Map<String, dynamic>>?> Function() load;
  final Future<bool> Function(List<Map<String, dynamic>> items) save;

  @override
  State<RequestQuestionsScreen> createState() => _RequestQuestionsScreenState();
}

class _RequestQuestionsScreenState extends State<RequestQuestionsScreen> {
  final _form = GlobalKey<FormState>();
  List<_Draft>? _items;
  bool _loading = true;
  bool _saving = false;
  bool _saveFailed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final result = await widget.load();
      if (mounted) _items = result?.map(_Draft.new).toList();
    } catch (_) {
      _items = null;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save() async {
    final errors = _form.currentState!.validateGranularly();
    if (errors.isNotEmpty) {
      Scrollable.ensureVisible(errors.first.context);
      return;
    }
    setState(() {
      _saving = true;
      _saveFailed = false;
    });
    try {
      if (await widget.save(_items!.map((d) => d.toJson()).toList())) {
        if (mounted) Navigator.of(context).pop();
        return;
      }
    } catch (_) {
      // Keep the entire draft, including any replacement answers, for retry.
    }
    if (mounted) {
      setState(() {
        _saving = false;
        _saveFailed = true;
      });
    }
  }

  void _move(int index, int offset) {
    setState(() => _items!.insert(index + offset, _items!.removeAt(index)));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final items = _items;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.isGroup
              ? l10n.requestGroupQuestions
              : l10n.requestFriendQuestions,
        ),
        actions: [
          TextButton(
            onPressed: items == null || _saving ? null : _save,
            child: Text(l10n.save),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : items == null
          ? Center(
              child: TextButton.icon(
                icon: const Icon(Icons.refresh),
                label: Text('${l10n.commonLoadFailed} · ${l10n.retry}'),
                onPressed: () {
                  setState(() => _loading = true);
                  _load();
                },
              ),
            )
          : SafeArea(
              child: AbsorbPointer(
                absorbing: _saving,
                child: Form(
                  key: _form,
                  // Keep all five fields mounted for form validation, even after scrolling.
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(TFSpace.page),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(l10n.requestQuestionsHelp),
                        if (_saveFailed)
                          Text(
                            l10n.commonFailedOperation,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        if (_saving) const LinearProgressIndicator(),
                        for (var i = 0; i < items.length; i++)
                          _card(l10n, items[i], i),
                        if (items.length < 5)
                          TextButton.icon(
                            onPressed: () =>
                                setState(() => items.add(_Draft())),
                            icon: const Icon(Icons.add),
                            label: Text(l10n.requestQuestionAdd),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
    );
  }

  Widget _card(AppLocalizations l10n, _Draft d, int index) {
    return Card(
      key: ObjectKey(d),
      child: Padding(
        padding: const EdgeInsets.all(TFSpace.md),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(child: Text('${index + 1}')),
                IconButton(
                  tooltip: l10n.requestQuestionUp,
                  icon: const Icon(Icons.arrow_upward),
                  onPressed: index == 0 ? null : () => _move(index, -1),
                ),
                IconButton(
                  tooltip: l10n.requestQuestionDown,
                  icon: const Icon(Icons.arrow_downward),
                  onPressed: index == _items!.length - 1
                      ? null
                      : () => _move(index, 1),
                ),
                IconButton(
                  tooltip: l10n.requestQuestionRemove,
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => setState(() => _items!.removeAt(index)),
                ),
              ],
            ),
            TextFormField(
              initialValue: d.prompt,
              decoration: InputDecoration(
                labelText: l10n.requestQuestionPrompt,
              ),
              onChanged: (value) => d.prompt = value,
              validator: (value) => validQuestionText(value ?? '')
                  ? null
                  : l10n.requestQuizRequired,
            ),
            SwitchListTile.adaptive(
              title: Text(l10n.requestQuestionCase),
              value: d.mode == 'ignore_case',
              onChanged: (value) =>
                  setState(() => d.mode = value ? 'ignore_case' : 'exact'),
            ),
            TextFormField(
              initialValue: d.answer,
              autocorrect: false,
              enableSuggestions: false,
              obscureText: true,
              decoration: InputDecoration(
                labelText: l10n.requestQuizAnswer,
                helperText: d.canKeep ? l10n.requestQuestionKeep : null,
                helperMaxLines: 2,
              ),
              onChanged: (value) => d.answer = value,
              validator: (value) =>
                  (d.canKeep && value == '') || validQuestionText(value ?? '')
                  ? null
                  : l10n.requestQuizRequired,
            ),
          ],
        ),
      ),
    );
  }
}
