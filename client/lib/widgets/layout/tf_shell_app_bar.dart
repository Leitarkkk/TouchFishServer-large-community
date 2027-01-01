import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../l10n/app_localizations.dart';
import '../../models/layout_config.dart';
import '../../routes/app_routes.dart';
import '../../services/community_service.dart';
import '../../services/layout_compat_service.dart';
import '../../services/theme_config_service.dart';
import '../../theme/tokens.dart';
import 'tf_layout_icon.dart';

/// Exposes whether the shell currently renders its own app bar so branch
/// screens can later suppress their page-level app bars.
class TfShellChromeScope extends InheritedWidget {
  final bool hasShellAppBar;

  const TfShellChromeScope({
    super.key,
    required this.hasShellAppBar,
    required super.child,
  });

  static TfShellChromeScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TfShellChromeScope>();

  static TfShellChromeScope of(BuildContext context) {
    final scope = maybeOf(context);
    assert(scope != null, 'TfShellChromeScope not found in context');
    return scope!;
  }

  static bool hasShellAppBarOf(BuildContext context) =>
      maybeOf(context)?.hasShellAppBar ?? false;

  @override
  bool updateShouldNotify(TfShellChromeScope oldWidget) =>
      oldWidget.hasShellAppBar != hasShellAppBar;
}

class TFShellAppBar extends StatelessWidget {
  static const ValueKey<String> surfaceKey = ValueKey(
    'tf-shell-appbar-surface',
  );

  final TfAppBarConfig config;
  final String title;
  final Widget? leading;
  final VoidCallback? onBrandTap;
  final VoidCallback? onSearchTap;
  final VoidCallback? onAccountTap;
  final bool showDisplayModeMenu;

  const TFShellAppBar({
    super.key,
    required this.config,
    required this.title,
    this.leading,
    this.onBrandTap,
    this.onSearchTap,
    this.onAccountTap,
    this.showDisplayModeMenu = false,
  });

  @override
  Widget build(BuildContext context) {
    if (config.mode == 'hidden') return const SizedBox.shrink();

    final scheme = Theme.of(context).colorScheme;
    final highContrast = MediaQuery.highContrastOf(context);
    final height = tfShellAppBarHeight(config.height);
    final tintAlpha = highContrast
        ? 1.0
        : tfShellAppBarOpacityAlpha(config.opacity);
    final blurSigma = highContrast
        ? 0.0
        : tfShellAppBarBlurSigma(config.blur);
    final items = tfEffectiveShellAppBarItems(config);

    final isFloating = config.mode == 'floating';
    final borderRadius = isFloating
        ? BorderRadius.circular(TFRadius.md)
        : BorderRadius.zero;
    final surface = Material(
      type: MaterialType.transparency,
      child: SizedBox(
        height: height,
        child: DecoratedBox(
          key: surfaceKey,
          decoration: BoxDecoration(
            color: scheme.surface.withValues(alpha: tintAlpha),
            borderRadius: isFloating ? borderRadius : null,
            border: config.border
                ? (isFloating
                      ? Border.all(
                          color: scheme.outlineVariant.withValues(
                            alpha: TFAlpha.hairline,
                          ),
                          width: 1,
                        )
                      : Border(
                          bottom: BorderSide(
                            color: scheme.outlineVariant.withValues(
                              alpha: TFAlpha.hairline,
                            ),
                            width: 1,
                          ),
                        ))
                : null,
            boxShadow: isFloating
                ? [
                    BoxShadow(
                      color: scheme.shadow.withValues(alpha: 0.08),
                      blurRadius: 14,
                      offset: const Offset(0, 4),
                    ),
                  ]
                : null,
          ),
          child: Padding(
            padding: EdgeInsets.only(
              left: leading != null ? TFSpace.xs : TFSpace.md,
              right: TFSpace.md,
            ),
            child: Row(
              children: [
                ?leading,
                for (final item in items) _buildItem(context, item),
                if (showDisplayModeMenu) _buildDisplayModeMenu(context),
              ],
            ),
          ),
        ),
      ),
    );

    if (blurSigma <= 0) return surface;
    return ClipRRect(
      borderRadius: borderRadius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
        child: surface,
      ),
    );
  }

  Widget _buildItem(BuildContext context, String item) {
    return switch (item) {
      'brand' => _buildBrand(context),
      'title' => _buildTitle(context),
      'search' => _buildSearch(context),
      'account' => _buildAccount(context),
      _ => const SizedBox.shrink(),
    };
  }

  Widget _buildBrand(BuildContext context) {
    final brand = ThemeConfigService.instance.config.brand;
    final fallback = AppLocalizations.of(context)?.appName ?? 'TouchFish';
    final label = brand.appName.isNotEmpty
        ? brand.appName
        : (fallback.isEmpty ? 'TouchFish' : fallback);
    return InkWell(
      key: const ValueKey('tf-shell-appbar-item-brand'),
      onTap: onBrandTap,
      borderRadius: const BorderRadius.all(Radius.circular(TFRadius.sm)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: TFSpace.sm),
        child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    );
  }

  Widget _buildTitle(BuildContext context) {
    return Expanded(
      child: Padding(
        key: const ValueKey('tf-shell-appbar-item-title'),
        padding: const EdgeInsets.symmetric(horizontal: TFSpace.sm),
        child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    );
  }

  Widget _buildSearch(BuildContext context) {
    return IconButton(
      key: const ValueKey('tf-shell-appbar-item-search'),
      tooltip: AppLocalizations.of(context)?.searchTitle ?? 'Search',
      icon: const TfLayoutIcon(
        slot: 'appbar.search',
        fallback: Icons.search,
        size: 22,
      ),
      onPressed: () {
        if (onSearchTap != null) {
          onSearchTap!();
          return;
        }
        GoRouter.maybeOf(context)?.push(AppRoutes.universalSearch);
      },
    );
  }

  Widget _buildDisplayModeMenu(BuildContext context) {
    final compat = LayoutCompatService.instance;
    final l10n = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: compat,
      builder: (context, _) {
        final communityKey = CommunityService.instance.activeKey;
        final mode = communityKey == null
            ? TfCommunityDisplayMode.auto
            : compat.modeFor(communityKey);
        return PopupMenuButton<TfCommunityDisplayMode>(
          key: const ValueKey('tf-shell-appbar-item-display-mode'),
          tooltip: l10n?.layoutDisplayModeTooltip ?? 'Display mode',
          icon: Icon(
            mode == TfCommunityDisplayMode.compat
                ? Icons.layers_clear_outlined
                : Icons.display_settings_outlined,
            size: 20,
          ),
          onSelected: (selected) {
            if (communityKey == null) return;
            compat.setMode(communityKey, selected);
          },
          itemBuilder: (_) => [
            PopupMenuItem<TfCommunityDisplayMode>(
              enabled: false,
              height: 28,
              child: Text(
                l10n?.layoutDisplayModeHeader ??
                    'Display mode (saved per community)',
                style: const TextStyle(fontSize: 11),
              ),
            ),
            CheckedPopupMenuItem<TfCommunityDisplayMode>(
              value: TfCommunityDisplayMode.auto,
              checked: mode == TfCommunityDisplayMode.auto,
              child: Text(l10n?.layoutDisplayModeAuto ?? 'Auto (default)'),
            ),
            CheckedPopupMenuItem<TfCommunityDisplayMode>(
              value: TfCommunityDisplayMode.compat,
              checked: mode == TfCommunityDisplayMode.compat,
              child: Text(
                l10n?.layoutDisplayModeCompat ??
                    'Always use compatibility mode',
              ),
            ),
            CheckedPopupMenuItem<TfCommunityDisplayMode>(
              value: TfCommunityDisplayMode.site,
              checked: mode == TfCommunityDisplayMode.site,
              child: Text(
                l10n?.layoutDisplayModeSite ?? 'Always use site layout',
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildAccount(BuildContext context) {
    return IconButton(
      key: const ValueKey('tf-shell-appbar-item-account'),
      tooltip: AppLocalizations.of(context)?.navAccount ?? 'Account',
      icon: const TfLayoutIcon(
        slot: 'appbar.account',
        fallback: Icons.account_circle_outlined,
        size: 24,
      ),
      onPressed: () {
        if (onAccountTap != null) {
          onAccountTap!();
          return;
        }
        GoRouter.maybeOf(context)?.push(AppRoutes.account);
      },
    );
  }
}
