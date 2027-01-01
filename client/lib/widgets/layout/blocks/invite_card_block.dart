import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/layout_config.dart';
import '../../../services/community_service.dart';
import '../../../theme/tokens.dart';
import '../../../utils/clipboard_utils.dart';
import '../block_registry.dart';

Widget buildInviteCardBlock(
  BuildContext context,
  TfLayoutBlock block,
  TfLayoutBlockContext scope,
) => InviteCardBlock(block: block, scope: scope);

class InviteCardBlock extends StatelessWidget {
  final TfLayoutBlock block;
  final TfLayoutBlockContext scope;

  const InviteCardBlock({super.key, required this.block, required this.scope});

  Future<void> _copyCode(BuildContext context, String code, String copiedText) async {
    final l10n = AppLocalizations.of(context)!;
    final copied = await copyTextToClipboard(code);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(copied ? copiedText : l10n.copyFailedText),
        duration: const Duration(milliseconds: 800),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final community = CommunityService.instance.active;
    final code = community?.code?.trim() ?? '';
    final title = block.title.trim().isNotEmpty
        ? block.title.trim()
        : l10n.layoutInviteTitle;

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
                  Icons.confirmation_number_outlined,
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
            if (code.isEmpty)
              Text(
                l10n.layoutInviteEmpty,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              )
            else ...[
              Text(
                l10n.layoutInviteCodeLabel,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: TFSpace.xs),
              Row(
                children: [
                  Expanded(
                    child: SelectableText(
                      code,
                      maxLines: 1,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        color: scheme.onSurface,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 1.2,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: l10n.layoutInviteCopy,
                    icon: const Icon(Icons.copy, size: TFSize.iconSm),
                    onPressed: () =>
                        _copyCode(context, code, l10n.layoutInviteCopied),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
