import 'package:flutter/material.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/announcement_model.dart';
import '../../../models/layout_config.dart';
import '../../../models/settings_service.dart';
import '../../../models/user_profile.dart';
import '../../../services/api/tf_api_client.dart';
import '../../../services/auth_state.dart';
import '../../../services/snackbar_service.dart';
import '../../../theme/tokens.dart';
import '../../../utils/format.dart';
import '../../../utils/talker.dart';
import '../../admin_ui.dart';
import '../../markdown_renderer.dart';
import '../../text_entry_dialog.dart';
import '../../ui/skeleton.dart';
import '../block_registry.dart';

typedef AnnouncementLoader = Future<List<Announcement>> Function();

/// Broadcasts a refresh request from the announcement screen to blocks that
/// loaded their own data (pull-to-refresh on the configured layout page).
class AnnouncementRefreshSignal extends ChangeNotifier {
  void trigger() => notifyListeners();
}

/// Shares loader / refresh / admin overrides with blocks rendered through the
/// registry, which only receives a [BuildContext].
class AnnouncementBlockScope extends InheritedWidget {
  final AnnouncementLoader? loader;
  final Listenable? refresh;
  final bool? isAdminOverride;

  const AnnouncementBlockScope({
    super.key,
    this.loader,
    this.refresh,
    this.isAdminOverride,
    required super.child,
  });

  static AnnouncementBlockScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AnnouncementBlockScope>();

  @override
  bool updateShouldNotify(AnnouncementBlockScope oldWidget) =>
      loader != oldWidget.loader ||
      refresh != oldWidget.refresh ||
      isAdminOverride != oldWidget.isAdminOverride;
}

Future<List<Announcement>> defaultAnnouncementLoader() async {
  final list = await TfApiClient.instance.getAnnouncements();
  return resolveAnnouncementSenderNames(list);
}

Future<List<Announcement>> resolveAnnouncementSenderNames(
  List<Announcement> list, {
  Future<UserProfile?> Function(int uid)? fetchUserByUid,
}) async {
  if (list.isEmpty) return const <Announcement>[];
  final fetch =
      fetchUserByUid ?? (uid) => TfApiClient.instance.getUserByUid(uid);
  final uids = list.map((a) => a.sender).toSet().toList();
  final nameMap = <int, String>{};
  const batchSize = 5;
  for (var i = 0; i < uids.length; i += batchSize) {
    final batch = uids.skip(i).take(batchSize);
    final profiles = await Future.wait(batch.map(fetch));
    for (final profile in profiles) {
      if (profile == null) continue;
      final id = int.tryParse(profile.uid);
      if (id != null) nameMap[id] = profile.username;
    }
  }
  final resolved = <Announcement>[];
  for (final item in list) {
    final name = nameMap[item.sender];
    resolved.add(name == null ? item : item.copyWith(senderName: name));
  }
  return resolved;
}

int announcementPageSize(TfLayoutBlock block) {
  final raw = block.params['page_size'];
  final value = raw is int ? raw : 20;
  if (value < 5) return 5;
  if (value > 50) return 50;
  return value;
}

// ---- Admin dialog helpers shared by the screen and blocks ----

Future<bool> createAnnouncementWithDialog(BuildContext context) async {
  final l10n = AppLocalizations.of(context)!;
  final content = await showDialog<String>(
    context: context,
    builder: (_) => TextEntryDialog(
      title: l10n.announcementCreate,
      hintText: l10n.announcementCreateHint,
      cancelLabel: l10n.cancel,
      confirmLabel: l10n.confirm,
      icon: Icons.campaign,
      maxLines: 5,
      allowEmpty: true,
    ),
  );
  if (content == null || !context.mounted) return false;
  if (content.isEmpty) {
    TouchFishSnackbarService.instance.show(l10n.announcementCreateEmpty);
    return false;
  }
  final uid = AuthState.instance.uid;
  final password = AuthState.instance.password;
  if (uid == null || password == null) return false;
  final success = await TfApiClient.instance.createAnnouncement(
    uid,
    password,
    content,
  );
  if (!context.mounted) return success;
  TouchFishSnackbarService.instance.show(
    success ? l10n.announcementCreateSuccess : l10n.announcementCreateFailed,
  );
  return success;
}

Future<bool> editAnnouncementWithDialog(
  BuildContext context,
  Announcement announcement,
) async {
  final l10n = AppLocalizations.of(context)!;
  final content = await showDialog<String>(
    context: context,
    builder: (_) => TextEntryDialog(
      title: l10n.announcementEdit,
      hintText: l10n.announcementEditHint,
      cancelLabel: l10n.cancel,
      confirmLabel: l10n.confirm,
      icon: Icons.edit,
      initialValue: announcement.content,
      maxLines: 5,
      allowEmpty: true,
    ),
  );
  if (content == null || !context.mounted) return false;
  if (content.isEmpty) {
    TouchFishSnackbarService.instance.show(l10n.announcementEditEmpty);
    return false;
  }
  final uid = AuthState.instance.uid;
  final password = AuthState.instance.password;
  if (uid == null || password == null) return false;
  final success = await TfApiClient.instance.editAnnouncement(
    uid,
    password,
    announcement.timeStamp,
    content,
  );
  if (!context.mounted) return success;
  TouchFishSnackbarService.instance.show(
    success ? l10n.announcementEditSuccess : l10n.announcementEditFailed,
  );
  return success;
}

Future<bool> deleteAnnouncementWithConfirm(
  BuildContext context,
  Announcement announcement,
) async {
  final l10n = AppLocalizations.of(context)!;
  final theme = Theme.of(context);
  final confirmed = await showAdminConfirmDialog(
    context,
    title: l10n.announcementDelete,
    message: l10n.announcementDeleteConfirm,
    content: Text(
      announcement.content,
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.bodyMedium?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    ),
    confirmLabel: l10n.confirm,
    icon: Icons.delete_outline,
    destructive: true,
  );
  if (!confirmed) return false;

  final uid = AuthState.instance.uid;
  final password = AuthState.instance.password;
  if (uid == null || password == null) return false;
  final success = await TfApiClient.instance.deleteAnnouncement(
    uid,
    password,
    announcement.timeStamp,
  );
  if (!context.mounted) return success;
  TouchFishSnackbarService.instance.show(
    success ? l10n.announcementDeleteSuccess : l10n.announcementDeleteFailed,
  );
  return success;
}

// ---- Registration ----

Widget buildAnnouncementFeedBlock(
  BuildContext context,
  TfLayoutBlock block,
  TfLayoutBlockContext scope,
) => AnnouncementFeedBlock(block: block, scope: scope);

Widget buildPinnedAnnouncementBlock(
  BuildContext context,
  TfLayoutBlock block,
  TfLayoutBlockContext scope,
) => PinnedAnnouncementBlock(block: block, scope: scope);

void registerAnnouncementLayoutBlocks() {
  TfLayoutBlockRegistry.register(
    'announcement_feed',
    buildAnnouncementFeedBlock,
  );
  TfLayoutBlockRegistry.register(
    'pinned_announcement',
    buildPinnedAnnouncementBlock,
  );
}

// ---- Shared formatting helpers ----

String _senderLabel(AppLocalizations l10n, Announcement announcement) =>
    announcement.senderName ??
    l10n.announcementSenderFallback('${announcement.sender}');

String _timeLabel(Announcement announcement) =>
    formatDateTime(announcement.dateTime);

bool _isMarkdownEnabled() =>
    SettingsService.instance.getValue<bool>('enableMarkdownRendering', true);

// ---- announcement_feed ----

class AnnouncementFeedBlock extends StatefulWidget {
  final TfLayoutBlock block;
  final TfLayoutBlockContext scope;
  final AnnouncementLoader? loader;
  final Listenable? refreshListenable;
  final bool? isAdmin;

  const AnnouncementFeedBlock({
    super.key,
    required this.block,
    required this.scope,
    this.loader,
    this.refreshListenable,
    this.isAdmin,
  });

  @override
  State<AnnouncementFeedBlock> createState() => _AnnouncementFeedBlockState();
}

class _AnnouncementFeedBlockState extends State<AnnouncementFeedBlock> {
  List<Announcement>? _items;
  bool _isLoading = true;
  bool _failed = false;
  bool _started = false;
  int _generation = 0;

  AnnouncementLoader? _scopeLoader;
  bool? _scopeIsAdmin;
  Listenable? _scopeRefresh;
  Listenable? _subscribedRefresh;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = AnnouncementBlockScope.maybeOf(context);
    final loaderChanged =
        _scopeLoader != scope?.loader ||
        _scopeIsAdmin != scope?.isAdminOverride;
    _scopeLoader = scope?.loader;
    _scopeIsAdmin = scope?.isAdminOverride;
    _scopeRefresh = scope?.refresh;
    _syncRefreshSubscription();
    if (!_started) {
      _started = true;
      _load(showLoading: false);
    } else if (loaderChanged) {
      _load(showLoading: _items == null);
    }
  }

  @override
  void didUpdateWidget(covariant AnnouncementFeedBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshListenable != widget.refreshListenable) {
      _syncRefreshSubscription();
    }
    if (oldWidget.loader != widget.loader && _started) {
      _load(showLoading: _items == null);
    }
  }

  @override
  void dispose() {
    _subscribedRefresh?.removeListener(_onExternalRefresh);
    _subscribedRefresh = null;
    super.dispose();
  }

  void _syncRefreshSubscription() {
    final next = widget.refreshListenable ?? _scopeRefresh;
    if (identical(next, _subscribedRefresh)) return;
    _subscribedRefresh?.removeListener(_onExternalRefresh);
    _subscribedRefresh = next;
    _subscribedRefresh?.addListener(_onExternalRefresh);
  }

  void _onExternalRefresh() {
    if (!mounted || !_started) return;
    _load(showLoading: false);
  }

  AnnouncementLoader get _effectiveLoader =>
      widget.loader ?? _scopeLoader ?? defaultAnnouncementLoader;

  bool get _effectiveIsAdmin =>
      widget.isAdmin ??
      _scopeIsAdmin ??
      (AuthState.instance.currentUser?.hasAdminAccess ?? false);

  Future<void> _load({bool showLoading = true}) async {
    final generation = ++_generation;
    if (showLoading && mounted) {
      setState(() {
        _isLoading = true;
        _failed = false;
      });
    }
    try {
      final list = await _effectiveLoader();
      if (!mounted || generation != _generation) return;
      setState(() {
        _items = List<Announcement>.unmodifiable(list);
        _isLoading = false;
        _failed = false;
      });
    } catch (e) {
      talker.error('AnnouncementFeedBlock: load failed', e);
      if (!mounted || generation != _generation) return;
      setState(() {
        _isLoading = false;
        if (_items == null) _failed = true;
      });
    }
  }

  Future<void> _handleEdit(Announcement announcement) async {
    final success = await editAnnouncementWithDialog(context, announcement);
    if (!mounted) return;
    if (success) await _load(showLoading: false);
  }

  Future<void> _handleDelete(Announcement announcement) async {
    final success = await deleteAnnouncementWithConfirm(context, announcement);
    if (!mounted) return;
    if (success) await _load(showLoading: false);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final title = widget.block.title.trim();
    final pageSize = announcementPageSize(widget.block);
    final isAdmin = _effectiveIsAdmin;

    if (_isLoading && _items == null) {
      return _wrapWithTitle(
        title,
        const _AnnouncementFeedSkeleton(
          key: ValueKey('announcement-feed-loading'),
        ),
      );
    }
    if (_failed && _items == null) {
      return _wrapWithTitle(
        title,
        _AnnouncementFeedError(
          key: const ValueKey('announcement-feed-error'),
          message: l10n.announcementLoadFailed,
          onRetry: _load,
        ),
      );
    }

    final all = _items ?? const <Announcement>[];
    final pageLayout = widget.scope.config.pageLayout(
      widget.scope.page,
      widget.scope.size,
    );
    final hasPinnedBlock = pageLayout?.slots.values.any(
          (slot) => slot.blocks.any((b) => b.type == 'pinned_announcement'),
        ) ??
        false;
    final visible = (hasPinnedBlock && all.length > 1) ? all.skip(1) : all;
    final items = visible.take(pageSize).toList(growable: false);
    if (items.isEmpty) {
      return _wrapWithTitle(
        title,
        _AnnouncementFeedEmpty(
          key: const ValueKey('announcement-feed-empty'),
          message: l10n.announcementNoAnnouncements,
        ),
      );
    }

    final Widget content;
    switch (widget.block.variant) {
      case 'card':
        content = _buildCardList(items, isAdmin);
      case 'timeline':
        content = _buildTimeline(items, isAdmin);
      case 'list':
      default:
        content = _buildList(items, isAdmin);
    }
    return _wrapWithTitle(title, content);
  }

  Widget _wrapWithTitle(String title, Widget content) {
    if (title.isEmpty) return content;
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(
            left: TFSpace.xs,
            right: TFSpace.xs,
            bottom: TFSpace.sm,
          ),
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleMedium?.copyWith(
              color: theme.colorScheme.onSurface,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        content,
      ],
    );
  }

  Widget _buildCardList(List<Announcement> items, bool isAdmin) {
    return Column(
      key: const ValueKey('announcement-feed-card'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < items.length; i++)
          AnnouncementCard(
            key: ValueKey('announcement-card-${items[i].timeStamp}-$i'),
            announcement: items[i],
            isAdmin: isAdmin,
            onEdit: () => _handleEdit(items[i]),
            onDelete: () => _handleDelete(items[i]),
          ),
      ],
    );
  }

  Widget _buildList(List<Announcement> items, bool isAdmin) {
    return Column(
      key: const ValueKey('announcement-feed-list'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < items.length; i++)
          AnnouncementListRow(
            key: ValueKey('announcement-row-${items[i].timeStamp}-$i'),
            announcement: items[i],
            isAdmin: isAdmin,
            onEdit: () => _handleEdit(items[i]),
            onDelete: () => _handleDelete(items[i]),
          ),
      ],
    );
  }

  Widget _buildTimeline(List<Announcement> items, bool isAdmin) {
    return Column(
      key: const ValueKey('announcement-feed-timeline'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < items.length; i++)
          AnnouncementTimelineItem(
            key: ValueKey('announcement-timeline-${items[i].timeStamp}-$i'),
            announcement: items[i],
            isAdmin: isAdmin,
            isFirst: i == 0,
            isLast: i == items.length - 1,
            onEdit: () => _handleEdit(items[i]),
            onDelete: () => _handleDelete(items[i]),
          ),
      ],
    );
  }
}

class _AnnouncementFeedSkeleton extends StatelessWidget {
  const _AnnouncementFeedSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    return const SizedBox(height: 360, child: ListSkeleton(itemCount: 5));
  }
}

class _AnnouncementFeedError extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;

  const _AnnouncementFeedError({
    super.key,
    required this.message,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(TFSpace.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Icon(
              Icons.error_outline_rounded,
              size: TFSize.iconXl,
              color: theme.colorScheme.outline,
            ),
            const SizedBox(height: TFSpace.sm),
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: TFSpace.md),
            FilledButton.tonalIcon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded),
              label: Text(l10n.retry),
            ),
          ],
        ),
      ),
    );
  }
}

class _AnnouncementFeedEmpty extends StatelessWidget {
  final String message;

  const _AnnouncementFeedEmpty({super.key, required this.message});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(TFSpace.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.campaign_outlined,
              size: TFSize.iconXl,
              color: theme.colorScheme.outline,
            ),
            const SizedBox(height: TFSpace.sm),
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Legacy announcement card visual (moved from the announcement screen so the
/// screen and layout blocks share the same design).
class AnnouncementCard extends StatelessWidget {
  final Announcement announcement;
  final bool isAdmin;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;
  final EdgeInsetsGeometry margin;

  const AnnouncementCard({
    super.key,
    required this.announcement,
    required this.isAdmin,
    this.onEdit,
    this.onDelete,
    this.margin = const EdgeInsets.symmetric(vertical: 6),
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    final senderLabel = _senderLabel(l10n, announcement);
    final timeLabel = _timeLabel(announcement);

    return Card(
      margin: margin,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.campaign_outlined,
                  size: 24,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        senderLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        timeLabel,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (isAdmin) ...[
                  IconButton(
                    icon: const Icon(Icons.edit_outlined),
                    tooltip: l10n.announcementEdit,
                    iconSize: 18,
                    onPressed: onEdit,
                  ),
                  IconButton(
                    icon: Icon(
                      Icons.delete_outline,
                      color: theme.colorScheme.error,
                    ),
                    tooltip: l10n.announcementDelete,
                    iconSize: 18,
                    onPressed: onDelete,
                  ),
                ],
              ],
            ),
            const SizedBox(height: 12),
            if (_isMarkdownEnabled())
              MarkdownRenderer(data: announcement.content, selectable: true)
            else
              SelectableText(announcement.content),
          ],
        ),
      ),
    );
  }
}

/// Compact list-style row used by the `list` feed variant.
class AnnouncementListRow extends StatelessWidget {
  final Announcement announcement;
  final bool isAdmin;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  const AnnouncementListRow({
    super.key,
    required this.announcement,
    required this.isAdmin,
    this.onEdit,
    this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final senderLabel = _senderLabel(l10n, announcement);
    final timeLabel = _timeLabel(announcement);

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: TFSpace.lg,
          vertical: TFSpace.md,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(
                Icons.campaign_outlined,
                size: TFSize.iconSm,
                color: scheme.primary,
              ),
            ),
            const SizedBox(width: TFSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          senderLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: scheme.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: TFSpace.sm),
                      Text(
                        timeLabel,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      if (isAdmin) ...[
                        IconButton(
                          icon: const Icon(Icons.edit_outlined),
                          tooltip: l10n.announcementEdit,
                          iconSize: 18,
                          padding: EdgeInsets.zero,
                          visualDensity: VisualDensity.compact,
                          constraints: const BoxConstraints(
                            minWidth: 32,
                            minHeight: 32,
                          ),
                          onPressed: onEdit,
                        ),
                        IconButton(
                          icon: Icon(Icons.delete_outline, color: scheme.error),
                          tooltip: l10n.announcementDelete,
                          iconSize: 18,
                          padding: EdgeInsets.zero,
                          visualDensity: VisualDensity.compact,
                          constraints: const BoxConstraints(
                            minWidth: 32,
                            minHeight: 32,
                          ),
                          onPressed: onDelete,
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: TFSpace.xs),
                  if (_isMarkdownEnabled())
                    MarkdownRenderer(
                      data: announcement.content,
                      selectable: true,
                      allowImages: false,
                    )
                  else
                    SelectableText(announcement.content, maxLines: 4),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Timeline entry used by the `timeline` feed variant: left timestamp,
/// vertical line + dot, and a content card.
class AnnouncementTimelineItem extends StatelessWidget {
  final Announcement announcement;
  final bool isAdmin;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;
  final bool isFirst;
  final bool isLast;

  const AnnouncementTimelineItem({
    super.key,
    required this.announcement,
    required this.isAdmin,
    this.onEdit,
    this.onDelete,
    this.isFirst = false,
    this.isLast = false,
  });

  static const double _timeWidth = 84;
  static const double _railWidth = 24;
  static const double _dotSize = 10;
  static const double _dotTop = 12;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final timeLabel = _timeLabel(announcement);
    final railLeft = _timeWidth + (_railWidth - 2) / 2;
    final dotCenterY = _dotTop + _dotSize / 2;
    final showLine = !(isFirst && isLast);

    return Stack(
      children: [
        if (showLine)
          Positioned(
            left: railLeft,
            top: isFirst ? dotCenterY : 0,
            bottom: isLast ? null : 0,
            height: isLast ? dotCenterY : null,
            child: Container(width: 2, color: scheme.outlineVariant),
          ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: _timeWidth,
              child: Padding(
                padding: const EdgeInsets.only(top: _dotTop, right: TFSpace.sm),
                child: Text(
                  timeLabel,
                  textAlign: TextAlign.right,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
            SizedBox(
              width: _railWidth,
              child: Padding(
                padding: const EdgeInsets.only(top: _dotTop),
                child: Center(
                  child: Container(
                    width: _dotSize,
                    height: _dotSize,
                    decoration: BoxDecoration(
                      color: scheme.primary,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: TFSpace.sm),
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(bottom: isLast ? 0 : TFSpace.md),
                child: AnnouncementCard(
                  announcement: announcement,
                  isAdmin: isAdmin,
                  onEdit: onEdit,
                  onDelete: onDelete,
                  margin: EdgeInsets.zero,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

// ---- pinned_announcement ----

class PinnedAnnouncementBlock extends StatefulWidget {
  final TfLayoutBlock block;
  final TfLayoutBlockContext scope;
  final AnnouncementLoader? loader;
  final Listenable? refreshListenable;

  const PinnedAnnouncementBlock({
    super.key,
    required this.block,
    required this.scope,
    this.loader,
    this.refreshListenable,
  });

  @override
  State<PinnedAnnouncementBlock> createState() =>
      _PinnedAnnouncementBlockState();
}

class _PinnedAnnouncementBlockState extends State<PinnedAnnouncementBlock> {
  Announcement? _item;
  bool _isLoading = true;
  bool _failed = false;
  bool _started = false;
  int _generation = 0;

  AnnouncementLoader? _scopeLoader;
  Listenable? _scopeRefresh;
  Listenable? _subscribedRefresh;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = AnnouncementBlockScope.maybeOf(context);
    final loaderChanged = _scopeLoader != scope?.loader;
    _scopeLoader = scope?.loader;
    _scopeRefresh = scope?.refresh;
    _syncRefreshSubscription();
    if (!_started) {
      _started = true;
      _load(showLoading: false);
    } else if (loaderChanged) {
      _load(showLoading: _item == null);
    }
  }

  @override
  void didUpdateWidget(covariant PinnedAnnouncementBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.refreshListenable != widget.refreshListenable) {
      _syncRefreshSubscription();
    }
    if (oldWidget.loader != widget.loader && _started) {
      _load(showLoading: _item == null);
    }
  }

  @override
  void dispose() {
    _subscribedRefresh?.removeListener(_onExternalRefresh);
    _subscribedRefresh = null;
    super.dispose();
  }

  void _syncRefreshSubscription() {
    final next = widget.refreshListenable ?? _scopeRefresh;
    if (identical(next, _subscribedRefresh)) return;
    _subscribedRefresh?.removeListener(_onExternalRefresh);
    _subscribedRefresh = next;
    _subscribedRefresh?.addListener(_onExternalRefresh);
  }

  void _onExternalRefresh() {
    if (!mounted || !_started) return;
    _load(showLoading: false);
  }

  AnnouncementLoader get _effectiveLoader =>
      widget.loader ?? _scopeLoader ?? defaultAnnouncementLoader;

  Announcement? _pickNewest(List<Announcement> list) {
    if (list.isEmpty) return null;
    var newest = list.first;
    for (var i = 1; i < list.length; i++) {
      if (list[i].dateTime.isAfter(newest.dateTime)) newest = list[i];
    }
    return newest;
  }

  Future<void> _load({bool showLoading = true}) async {
    final generation = ++_generation;
    if (showLoading && mounted) {
      setState(() {
        _isLoading = true;
        _failed = false;
      });
    }
    try {
      final list = await _effectiveLoader();
      if (!mounted || generation != _generation) return;
      setState(() {
        _item = _pickNewest(list);
        _isLoading = false;
        _failed = false;
      });
    } catch (e) {
      talker.error('PinnedAnnouncementBlock: load failed', e);
      if (!mounted || generation != _generation) return;
      setState(() {
        _isLoading = false;
        if (_item == null) _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    if (_isLoading && _item == null) {
      return const _PinnedAnnouncementSkeleton(
        key: ValueKey('pinned-announcement-loading'),
      );
    }
    if (_failed && _item == null) {
      return _PinnedAnnouncementError(
        key: const ValueKey('pinned-announcement-error'),
        message: l10n.announcementLoadFailed,
        onRetry: _load,
      );
    }
    final item = _item;
    if (item == null) return const SizedBox.shrink();
    return _buildPinnedCard(context, l10n, item);
  }

  Widget _buildPinnedCard(
    BuildContext context,
    AppLocalizations l10n,
    Announcement announcement,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final title = widget.block.title.trim().isNotEmpty
        ? widget.block.title.trim()
        : l10n.pinnedMessageLabel;
    final senderLabel = _senderLabel(l10n, announcement);
    final timeLabel = _timeLabel(announcement);
    final excerpt = previewMarkdown(announcement.content, limit: 320);

    return Card(
      key: const ValueKey('pinned-announcement-card'),
      clipBehavior: Clip.antiAlias,
      child: Container(
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: scheme.primary, width: 4)),
        ),
        padding: const EdgeInsets.all(TFSpace.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.push_pin,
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
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: TFSpace.md),
            Row(
              children: [
                Icon(
                  Icons.campaign_outlined,
                  size: TFSize.iconSm,
                  color: scheme.primary,
                ),
                const SizedBox(width: TFSpace.sm),
                Expanded(
                  child: Text(
                    senderLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: TFSpace.sm),
                Text(
                  timeLabel,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: TFSpace.sm),
            if (_isMarkdownEnabled())
              MarkdownRenderer(
                data: excerpt,
                selectable: true,
                allowImages: false,
              )
            else
              SelectableText(excerpt, maxLines: 5),
          ],
        ),
      ),
    );
  }
}

class _PinnedAnnouncementSkeleton extends StatelessWidget {
  const _PinnedAnnouncementSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    return const SizedBox(height: 160, child: ListSkeleton(itemCount: 2));
  }
}

class _PinnedAnnouncementError extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;

  const _PinnedAnnouncementError({
    super.key,
    required this.message,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(TFSpace.lg),
        child: Row(
          children: [
            Icon(
              Icons.error_outline_rounded,
              size: TFSize.iconSm,
              color: theme.colorScheme.outline,
            ),
            const SizedBox(width: TFSpace.sm),
            Expanded(
              child: Text(
                message,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            TextButton(onPressed: onRetry, child: Text(l10n.retry)),
          ],
        ),
      ),
    );
  }
}
