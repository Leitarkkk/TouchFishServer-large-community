import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/layout_block_specs.dart';
import '../../../models/layout_config.dart';
import '../../../theme/tokens.dart';

class TfLayoutPlaceholderBlock extends StatelessWidget {
  final TfLayoutBlock block;

  const TfLayoutPlaceholderBlock({super.key, required this.block});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final spec = kLayoutBlocks[block.type];
    final title = block.title.trim().isNotEmpty
        ? block.title.trim()
        : (spec != null && spec.label.trim().isNotEmpty
              ? spec.label
              : block.type);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(TFSpace.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.widgets_outlined,
                  size: TFSize.iconSm,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: TFSpace.sm),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: scheme.onSurface,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: TFSpace.xs),
            Text(
              block.type,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: TFSpace.sm),
            Text(
              l10n.layoutBlockPlaceholder,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
