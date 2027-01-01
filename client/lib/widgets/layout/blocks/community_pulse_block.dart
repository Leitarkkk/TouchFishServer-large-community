import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/layout_config.dart';
import '../../../services/community_service.dart';
import '../../../theme/tokens.dart';
import '../block_registry.dart';
import '../tf_layout_icon.dart';

Widget buildCommunityPulseBlock(
  BuildContext context,
  TfLayoutBlock block,
  TfLayoutBlockContext scope,
) => CommunityPulseBlock(block: block, scope: scope);

class CommunityPulseBlock extends StatelessWidget {
  final TfLayoutBlock block;
  final TfLayoutBlockContext scope;

  const CommunityPulseBlock({
    super.key,
    required this.block,
    required this.scope,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final title = block.title.trim().isNotEmpty
        ? block.title.trim()
        : l10n.layoutCommunityPulseTitle;
    final community = CommunityService.instance.active;
    final communityName = community?.name.trim() ?? '';

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(TFSpace.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                TfLayoutIcon(
                  slot: 'block.pulse',
                  fallback: Icons.monitor_heart_outlined,
                  size: TFSize.iconSm,
                  color: scheme.primary,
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
            const SizedBox(height: TFSpace.md),
            Text(
              l10n.layoutCommunityPulseEmpty,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            if (communityName.isNotEmpty) ...[
              const SizedBox(height: TFSpace.sm),
              Text(
                communityName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
