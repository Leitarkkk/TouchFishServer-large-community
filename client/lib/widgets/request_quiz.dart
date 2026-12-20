import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../theme/tokens.dart';

bool validQuestionText(String value) =>
    value.trim().isNotEmpty &&
    value.runes.length <= 200 &&
    !value.contains('\u0000');

Future<Map<String, dynamic>?> showRequestQuiz(
  BuildContext context,
  Map<String, dynamic> challenge,
) {
  final cid = challenge['challenge'];
  final rows = challenge['questions'];
  final remaining = challenge['attempts_remaining'];
  if (cid is! String ||
      cid.isEmpty ||
      remaining is! int ||
      rows is! List ||
      rows.isEmpty ||
      rows.length > 5 ||
      rows.any((item) => item is! Map || item['prompt'] is! String)) {
    throw const FormatException('Invalid request challenge');
  }
  final l10n = AppLocalizations.of(context)!;
  final form = GlobalKey<FormState>();
  final answers = List.filled(rows.length, '');
  return showDialog<Map<String, dynamic>>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: Text(l10n.requestQuizTitle),
      content: Form(
        key: form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.requestQuizDescription),
            const SizedBox(height: TFSpace.sm),
            Text(l10n.requestQuizAttempts(remaining)),
            for (var i = 0; i < rows.length; i++) ...[
              const SizedBox(height: TFSpace.lg),
              Text(rows[i]['prompt'] as String),
              TextFormField(
                decoration: InputDecoration(labelText: l10n.requestQuizAnswer),
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: i == rows.length - 1
                    ? TextInputAction.done
                    : TextInputAction.next,
                validator: (value) => validQuestionText(value ?? '')
                    ? null
                    : l10n.requestQuizRequired,
                onChanged: (value) => answers[i] = value.trim(),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: Text(l10n.commonCancel),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, {'cid': cid, 'manual': true}),
          child: Text(l10n.requestQuizManual),
        ),
        FilledButton(
          onPressed: () {
            if (form.currentState!.validate()) {
              Navigator.pop(ctx, {'cid': cid, 'answers': answers});
            }
          },
          child: Text(l10n.requestQuizSubmit),
        ),
      ],
    ),
  );
}

String requestQuizError(AppLocalizations l10n, Object? code, String fallback) =>
    switch (code) {
      'CHALLENGE_INVALID' => l10n.requestQuizExpired,
      'RATE_LIMITED' => l10n.requestQuizLimit,
      'FRIEND_BLOCKED' => l10n.friendRequestBlocked,
      _ => fallback,
    };
