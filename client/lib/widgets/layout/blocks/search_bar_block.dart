import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/layout_config.dart';
import '../../../routes/app_routes.dart';
import '../../../theme/tokens.dart';
import '../block_registry.dart';
import '../tf_layout_icon.dart';

Widget buildSearchBarBlock(
  BuildContext context,
  TfLayoutBlock block,
  TfLayoutBlockContext scope,
) => SearchBarBlock(block: block, scope: scope);

class SearchBarBlock extends StatelessWidget {
  final TfLayoutBlock block;
  final TfLayoutBlockContext scope;

  const SearchBarBlock({super.key, required this.block, required this.scope});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final rawPlaceholder = block.params['placeholder'];
    var placeholder = rawPlaceholder is String ? rawPlaceholder.trim() : '';
    if (placeholder.isEmpty) {
      placeholder = scope.page == 'forum'
          ? l10n.forumSearchHint
          : l10n.searchHint;
    }
    final target = scope.page == 'forum'
        ? '${AppRoutes.forum}/search'
        : AppRoutes.universalSearch;

    return Semantics(
      button: true,
      label: placeholder,
      child: Material(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.82),
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: () => context.push(target),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: TFSpace.lg,
              vertical: TFSpace.md,
            ),
            child: Row(
              children: [
                TfLayoutIcon(
                  slot: 'block.search',
                  fallback: Icons.search,
                  size: TFSize.iconMd,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: TFSpace.sm),
                Expanded(
                  child: Text(
                    placeholder,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
