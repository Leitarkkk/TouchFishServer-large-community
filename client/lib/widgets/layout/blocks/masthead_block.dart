import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/layout_config.dart';
import '../../../theme/tokens.dart';
import '../block_registry.dart';

String tfLayoutPageTitle(AppLocalizations l10n, String page) {
  return switch (page) {
    'chat' || 'chat_detail' => l10n.navChat,
    'announcement' => l10n.announcementTitle,
    'forum' => l10n.forumTitle,
    'account' => l10n.navAccount,
    'admin' => l10n.adminTitle,
    _ => page.isNotEmpty ? page : l10n.appName,
  };
}

Color? _parseAccent(String hex) {
  if (hex.length != 7 || !hex.startsWith('#')) return null;
  final value = int.tryParse(hex.substring(1), radix: 16);
  if (value == null) return null;
  return Color(0xFF000000 | value);
}

Widget buildMastheadBlock(
  BuildContext context,
  TfLayoutBlock block,
  TfLayoutBlockContext scope,
) => MastheadBlock(block: block, scope: scope);

class MastheadBlock extends StatelessWidget {
  final TfLayoutBlock block;
  final TfLayoutBlockContext scope;

  const MastheadBlock({super.key, required this.block, required this.scope});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final title = block.title.trim().isNotEmpty
        ? block.title.trim()
        : tfLayoutPageTitle(l10n, scope.page);
    final rawSubtitle = block.params['subtitle'];
    final subtitle = rawSubtitle is String ? rawSubtitle.trim() : '';
    final accent = _parseAccent(block.accent) ?? scheme.primary;
    final variant = block.variant.isEmpty ? 'editorial' : block.variant;

    final titleWidget = Text(
      title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      textAlign: variant == 'center' ? TextAlign.center : TextAlign.start,
      style: theme.textTheme.headlineSmall?.copyWith(
        color: scheme.onSurface,
        fontWeight: FontWeight.w700,
      ),
    );
    final subtitleWidget = subtitle.isEmpty
        ? null
        : Text(
            subtitle,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            textAlign: variant == 'center' ? TextAlign.center : TextAlign.start,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          );

    final Widget content;
    switch (variant) {
      case 'center':
        content = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            titleWidget,
            if (subtitleWidget != null) ...[
              const SizedBox(height: TFSpace.xs),
              subtitleWidget,
            ],
          ],
        );
      case 'compact':
        content = Row(
          children: [
            Container(
              width: 3,
              height: 28,
              decoration: BoxDecoration(
                color: accent,
                borderRadius: BorderRadius.circular(TFSpace.xs),
              ),
            ),
            const SizedBox(width: TFSpace.sm),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: scheme.onSurface,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (subtitleWidget != null)
                    DefaultTextStyle.merge(
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      child: Text(subtitle),
                    ),
                ],
              ),
            ),
          ],
        );
      default:
        content = Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 4,
              height: 38,
              decoration: BoxDecoration(
                color: accent,
                borderRadius: BorderRadius.circular(TFSpace.xs),
              ),
            ),
            const SizedBox(width: TFSpace.md),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  titleWidget,
                  if (subtitleWidget != null) ...[
                    const SizedBox(height: TFSpace.xs),
                    subtitleWidget,
                  ],
                ],
              ),
            ),
          ],
        );
    }

    final padding = variant == 'compact'
        ? const EdgeInsets.symmetric(
            horizontal: TFSpace.lg,
            vertical: TFSpace.md,
          )
        : const EdgeInsets.all(TFSpace.lg);
    return Card(
      child: Padding(
        padding: padding,
        child: SizedBox(width: double.infinity, child: content),
      ),
    );
  }
}
