import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/layout_config.dart';
import '../../../models/settings_service.dart';
import '../../../theme/tokens.dart';
import '../../markdown_renderer.dart';
import '../block_registry.dart';

Widget buildCustomNoteBlock(
  BuildContext context,
  TfLayoutBlock block,
  TfLayoutBlockContext scope,
) => CustomNoteBlock(block: block, scope: scope);

class CustomNoteBlock extends StatelessWidget {
  final TfLayoutBlock block;
  final TfLayoutBlockContext scope;

  const CustomNoteBlock({
    super.key,
    required this.block,
    required this.scope,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final rawBody = block.params['body'];
    final body = rawBody is String ? rawBody.trim() : '';
    final title = block.title.trim();

    if (body.isEmpty) {
      if (title.isEmpty) return const SizedBox.shrink();
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(TFSpace.lg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: scheme.onSurface,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: TFSpace.sm),
              Text(
                l10n.layoutCustomNoteEmpty,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }

    final renderMarkdown = SettingsService.instance.getValue<bool>(
      'enableMarkdownRendering',
      true,
    );

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(TFSpace.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (title.isNotEmpty) ...[
              Text(
                title,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: scheme.onSurface,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: TFSpace.sm),
            ],
            if (renderMarkdown)
              MarkdownRenderer(
                data: body,
                selectable: true,
                allowImages: false,
              )
            else
              SelectableText(body),
          ],
        ),
      ),
    );
  }
}
