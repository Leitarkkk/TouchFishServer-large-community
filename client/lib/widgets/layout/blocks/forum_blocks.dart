import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/app_state.dart';
import '../../../models/forum_model.dart';
import '../../../models/layout_config.dart';
import '../../../routes/app_routes.dart';
import '../../../services/api/tf_api_client.dart';
import '../../../services/auth_state.dart';
import '../../../services/forum_pending_service.dart';
import '../../../services/snackbar_service.dart';
import '../../../theme/tokens.dart';
import '../../../utils/talker.dart';
import '../../../utils/wide_screen_helper.dart';
import '../../account/profile_picture.dart';
import '../../admin_ui.dart';
import '../../forum_post_card.dart';
import '../../review_reason_field.dart';
import '../../ui/empty_state.dart';
import '../../ui/error_state.dart';
import '../block_registry.dart';
import 'forum_layout.dart';

typedef ForumBoardDirectoryLoader = Future<ForumBoardDirectoryData> Function();

class ForumBoardDirectoryData {
  final List<Forum> forums;
  final Set<String> joinedIds;

  const ForumBoardDirectoryData({
    required this.forums,
    this.joinedIds = const {},
  });

  List<Forum> get orderedForums {
    if (joinedIds.isEmpty) return List<Forum>.unmodifiable(forums);
    final joined = <Forum>[];
    final rest = <Forum>[];
    for (final forum in forums) {
      if (joinedIds.contains(forum.id)) {
        joined.add(forum);
      } else {
        rest.add(forum);
      }
    }
    return [...joined, ...rest];
  }
}

Future<ForumBoardDirectoryData> loadForumBoardDirectoryFromApi() async {
  final api = TfApiClient.instance;
  final uid = AuthState.instance.uid;
  final password = AuthState.instance.password;
  if (AuthState.instance.isLoggedIn && uid != null && password != null) {
    final results = await Future.wait([
      api.getForumList(throwOnError: true),
      api.getMyMemberships(uid, password),
    ]);
    final forums = results[0] as List<Forum>;
    final memberships = results[1] as List<Map<String, int>>;
    return ForumBoardDirectoryData(
      forums: forums,
      joinedIds: memberships.map((m) => m['fid'].toString()).toSet(),
    );
  }
  final forums = await api.getForumList(throwOnError: true);
  return ForumBoardDirectoryData(forums: forums);
}

Widget buildBoardDirectoryBlock(
  BuildContext context,
  TfLayoutBlock block,
  TfLayoutBlockContext scope,
) => ForumBoardDirectoryBlock(block: block, scope: scope);

class ForumBoardDirectoryBlock extends StatefulWidget {
  final TfLayoutBlock block;
  final TfLayoutBlockContext scope;
  final ForumBoardDirectoryLoader? loader;
  final ValueChanged<Forum>? onOpen;

  const ForumBoardDirectoryBlock({
    super.key,
    required this.block,
    required this.scope,
    this.loader,
    this.onOpen,
  });

  @override
  State<ForumBoardDirectoryBlock> createState() =>
      _ForumBoardDirectoryBlockState();
}

class _ForumBoardDirectoryBlockState extends State<ForumBoardDirectoryBlock> {
  ForumBoardDirectoryData? _data;
  bool _isLoading = true;
  bool _hasError = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final data = await (widget.loader ?? loadForumBoardDirectoryFromApi)();
      if (!mounted) return;
      setState(() {
        _data = data;
        _isLoading = false;
        _hasError = false;
      });
    } catch (e) {
      talker.error('ForumBoardDirectoryBlock: load failed', e);
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _hasError = true;
      });
    }
  }

  void _retry() {
    setState(() {
      _isLoading = true;
      _hasError = false;
    });
    _load();
  }

  void _openForum(BuildContext context, Forum forum) {
    final onOpen = widget.onOpen;
    if (onOpen != null) {
      onOpen(forum);
      return;
    }
    final router = GoRouter.maybeOf(context);
    if (router == null) return;
    final path = '${AppRoutes.forum}/${forum.id}';
    final isAside = ForumLayoutScope.maybeOf(context)?.isAside ?? false;
    if (isAside) {
      router.go(path);
    } else {
      router.push(path);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final title = widget.block.title.trim();
    final ordered = _data?.orderedForums ?? const <Forum>[];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.only(bottom: TFSpace.sm),
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        ],
        if (_isLoading)
          const Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: EdgeInsets.all(TFSpace.lg),
              child: Center(
                child: SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            ),
          )
        else if (_hasError)
          ErrorState(
            title: l10n.forumLoadFailed,
            onRetry: _retry,
            retryLabel: l10n.retry,
          )
        else if (ordered.isEmpty)
          EmptyState(
            icon: Icons.forum_outlined,
            title: l10n.searchNoResults,
            compact: true,
          )
        else
          _buildVariant(context, ordered),
      ],
    );
  }

  Widget _buildVariant(BuildContext context, List<Forum> forums) {
    final variant = widget.block.variant.isEmpty
        ? 'index'
        : widget.block.variant;
    return switch (variant) {
      'row' => _buildRow(context, forums),
      'grid' => _buildGrid(context, forums),
      _ => _buildIndex(context, forums),
    };
  }

  Widget _buildRow(BuildContext context, List<Forum> forums) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hasBackground = AppState.instance.hasBackgroundImage;
    return SizedBox(
      height: 96,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(vertical: TFSpace.sm),
        itemCount: forums.length,
        separatorBuilder: (_, _) => const SizedBox(width: TFSpace.xs),
        itemBuilder: (context, index) {
          final forum = forums[index];
          final content = Padding(
            padding: EdgeInsets.symmetric(
              vertical: TFSpace.xs,
              horizontal: hasBackground ? TFSpace.xs : 0,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                ProfilePictureWidget(
                  avatarUrl: forum.avatarUrl,
                  radius: 20,
                  fallbackIcon: Icons.forum,
                ),
                const SizedBox(height: TFSpace.xs),
                Text(
                  forum.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: hasBackground
                      ? theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurface,
                        )
                      : theme.textTheme.labelSmall,
                ),
              ],
            ),
          );
          final tile = InkWell(
            borderRadius: TFRadius.smRadius,
            onTap: () => _openForum(context, forum),
            child: content,
          );
          if (!hasBackground) {
            return SizedBox(width: 72, child: tile);
          }
          return SizedBox(
            width: 72,
            child: Material(
              color: scheme.surface.withValues(alpha: 0.72),
              shape: RoundedRectangleBorder(
                borderRadius: TFRadius.smRadius,
                side: BorderSide(
                  color: scheme.outlineVariant.withValues(alpha: 0.45),
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: tile,
            ),
          );
        },
      ),
    );
  }

  Widget _buildIndex(BuildContext context, List<Forum> forums) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < forums.length; i++) ...[
          if (i > 0) const SizedBox(height: TFSpace.sm),
          _buildIndexTile(context, forums[i]),
        ],
      ],
    );
  }

  Widget _buildIndexTile(BuildContext context, Forum forum) {
    return Card(
      margin: EdgeInsets.zero,
      child: InkWell(
        borderRadius: TFRadius.smRadius,
        onTap: () => _openForum(context, forum),
        child: ListTile(
          shape: const RoundedRectangleBorder(borderRadius: TFRadius.smRadius),
          leading: ProfilePictureWidget(
            avatarUrl: forum.avatarUrl,
            radius: 20,
            fallbackIcon: Icons.forum,
          ),
          title: Text(forum.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            forum.description,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: const Icon(Icons.chevron_right),
        ),
      ),
    );
  }

  Widget _buildGrid(BuildContext context, List<Forum> forums) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final crossAxisCount = constraints.maxWidth < 280 ? 1 : 2;
        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          padding: EdgeInsets.zero,
          itemCount: forums.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossAxisCount,
            mainAxisExtent: 92,
            crossAxisSpacing: TFSpace.sm,
            mainAxisSpacing: TFSpace.sm,
          ),
          itemBuilder: (context, index) {
            final forum = forums[index];
            return Card(
              margin: EdgeInsets.zero,
              child: InkWell(
                borderRadius: TFRadius.smRadius,
                onTap: () => _openForum(context, forum),
                child: Padding(
                  padding: const EdgeInsets.all(TFSpace.md),
                  child: Row(
                    children: [
                      ProfilePictureWidget(
                        avatarUrl: forum.avatarUrl,
                        radius: 20,
                        fallbackIcon: Icons.forum,
                      ),
                      const SizedBox(width: TFSpace.sm),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              forum.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall,
                            ),
                            const SizedBox(height: TFSpace.xxs),
                            Text(
                              forum.description,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

typedef ForumPendingLoader = Future<List<PendingForumApproval>> Function();
typedef ForumPendingApproveAction =
    Future<bool> Function(PendingForumApproval forum);
typedef ForumPendingRejectAction =
    Future<bool> Function(PendingForumApproval forum, String? reason);

enum _PendingForumAction { approve, reject }

Widget buildPendingBoardsBlock(
  BuildContext context,
  TfLayoutBlock block,
  TfLayoutBlockContext scope,
) => ForumPendingBoardsBlock(block: block, scope: scope);

class ForumPendingBoardsBlock extends StatefulWidget {
  final TfLayoutBlock block;
  final TfLayoutBlockContext scope;
  final ForumPendingLoader? loader;
  final ForumPendingApproveAction? approveAction;
  final ForumPendingRejectAction? rejectAction;
  final bool? isAdminOverride;

  const ForumPendingBoardsBlock({
    super.key,
    required this.block,
    required this.scope,
    this.loader,
    this.approveAction,
    this.rejectAction,
    this.isAdminOverride,
  });

  @override
  State<ForumPendingBoardsBlock> createState() =>
      _ForumPendingBoardsBlockState();
}

class _ForumPendingBoardsBlockState extends State<ForumPendingBoardsBlock> {
  List<PendingForumApproval> _forums = const [];
  final Map<int, _PendingForumAction> _processing = {};
  bool _isLoading = false;
  bool _started = false;
  String? _error;

  bool get _isAdmin =>
      widget.isAdminOverride ??
      (AuthState.instance.currentUser?.hasAdminAccess == true);

  @override
  void initState() {
    super.initState();
    if (_isAdmin) {
      _started = true;
      _isLoading = true;
      _load();
    }
  }

  @override
  void didUpdateWidget(covariant ForumPendingBoardsBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_isAdmin && !_started) {
      _started = true;
      _isLoading = true;
      _error = null;
      _load();
    }
  }

  Future<List<PendingForumApproval>> _defaultLoad() async {
    final uid = AuthState.instance.uid;
    final password = AuthState.instance.password;
    if (uid == null || password == null) {
      throw StateError('unauthorized');
    }
    return TfApiClient.instance.getApprovingForumList(uid, password);
  }

  Future<bool> _defaultApprove(PendingForumApproval forum) async {
    final uid = AuthState.instance.uid;
    final password = AuthState.instance.password;
    if (uid == null || password == null) return false;
    return TfApiClient.instance.approveForum(uid, password, forum.queueId);
  }

  Future<bool> _defaultReject(
    PendingForumApproval forum,
    String? reason,
  ) async {
    final uid = AuthState.instance.uid;
    final password = AuthState.instance.password;
    if (uid == null || password == null) return false;
    return TfApiClient.instance.rejectForum(
      uid,
      password,
      forum.queueId,
      reason: reason,
    );
  }

  Future<void> _load({bool showLoading = true}) async {
    if (showLoading && mounted) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }
    try {
      final forums = await (widget.loader ?? _defaultLoad)();
      if (!mounted) return;
      setState(() {
        _forums = forums;
        _isLoading = false;
        _error = null;
      });
    } catch (e) {
      talker.error('ForumPendingBoardsBlock: load failed', e);
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _error = e is StateError ? 'unauthorized' : 'loadFailed';
      });
    }
  }

  Future<void> _approve(PendingForumApproval forum) async {
    final l10n = AppLocalizations.of(context)!;
    final confirmed = await showAdminConfirmDialog(
      context,
      title: l10n.adminApproveForumConfirmTitle,
      message: l10n.adminApproveForumConfirmMessage(forum.forumName),
      confirmLabel: l10n.adminApproveForumAction,
      icon: Icons.verified_outlined,
    );
    if (!confirmed || !mounted) return;
    setState(() {
      _processing[forum.queueId] = _PendingForumAction.approve;
    });
    try {
      final action = widget.approveAction ?? _defaultApprove;
      final success = await action(forum);
      if (!mounted) return;
      if (success) {
        TouchFishSnackbarService.instance.show(
          l10n.adminApproveForumSuccess(forum.forumName),
        );
        await _load(showLoading: false);
        ForumPendingService.instance.refresh();
      } else {
        TouchFishSnackbarService.instance.show(l10n.adminApproveForumFailed);
      }
    } catch (e) {
      talker.error('ForumPendingBoardsBlock: approve failed', e);
      if (mounted) {
        TouchFishSnackbarService.instance.show(l10n.adminApproveForumFailed);
      }
    } finally {
      if (mounted) {
        setState(() => _processing.remove(forum.queueId));
      }
    }
  }

  Future<void> _reject(PendingForumApproval forum) async {
    final l10n = AppLocalizations.of(context)!;
    final reasonController = TextEditingController();
    final confirmed = await showAdminConfirmDialog(
      context,
      title: l10n.adminRejectForumConfirmTitle,
      message: l10n.adminRejectForumConfirmMessage(forum.forumName),
      confirmLabel: l10n.adminRejectForumAction,
      icon: Icons.block_outlined,
      destructive: true,
      content: ReviewReasonField(controller: reasonController),
    );
    final reason = reasonController.text.trim();
    reasonController.dispose();
    if (!confirmed || !mounted) return;
    setState(() {
      _processing[forum.queueId] = _PendingForumAction.reject;
    });
    try {
      final action = widget.rejectAction ?? _defaultReject;
      final success = await action(forum, reason.isEmpty ? null : reason);
      if (!mounted) return;
      if (success) {
        TouchFishSnackbarService.instance.show(
          l10n.adminRejectForumSuccess(forum.forumName),
        );
        await _load(showLoading: false);
        ForumPendingService.instance.refresh();
      } else {
        TouchFishSnackbarService.instance.show(l10n.adminRejectForumFailed);
      }
    } catch (e) {
      talker.error('ForumPendingBoardsBlock: reject failed', e);
      if (mounted) {
        TouchFishSnackbarService.instance.show(l10n.adminRejectForumFailed);
      }
    } finally {
      if (mounted) {
        setState(() => _processing.remove(forum.queueId));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_isAdmin) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final title = widget.block.title.trim().isNotEmpty
        ? widget.block.title.trim()
        : l10n.adminPendingForums;

    if (_isLoading) {
      return Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(TFSpace.lg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _header(theme, title),
              const SizedBox(height: TFSpace.md),
              const Center(
                child: SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (_error != null) {
      final message = _error == 'unauthorized'
          ? l10n.adminAccessDenied
          : l10n.adminPendingForumsLoadFailed;
      return Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(TFSpace.lg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _header(theme, title),
              const SizedBox(height: TFSpace.sm),
              Text(
                message,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: TFSpace.sm),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () => _load(),
                  icon: const Icon(Icons.refresh_rounded, size: TFSize.iconSm),
                  label: Text(l10n.retry),
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (_forums.isEmpty) {
      return Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(TFSpace.lg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _header(theme, title),
              const SizedBox(height: TFSpace.sm),
              Text(
                l10n.adminPendingForumsEmpty,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: TFSpace.sm),
          child: _header(theme, title),
        ),
        for (var i = 0; i < _forums.length; i++) ...[
          if (i > 0) const SizedBox(height: TFSpace.sm),
          _buildForumCard(context, l10n, _forums[i]),
        ],
      ],
    );
  }

  Widget _header(ThemeData theme, String title) {
    return Row(
      children: [
        Icon(
          Icons.pending_actions_outlined,
          size: TFSize.iconSm,
          color: theme.colorScheme.primary,
        ),
        const SizedBox(width: TFSpace.sm),
        Expanded(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildForumCard(
    BuildContext context,
    AppLocalizations l10n,
    PendingForumApproval forum,
  ) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final processingAction = _processing[forum.queueId];
    final isApproving = processingAction == _PendingForumAction.approve;
    final isRejecting = processingAction == _PendingForumAction.reject;
    final isProcessing = processingAction != null;

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(TFSpace.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: TFSpace.md,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    forum.forumName,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (forum.type == 'edit')
                  Chip(
                    label: Text(l10n.adminPendingForumEditBadge),
                    labelStyle: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.onTertiaryContainer,
                    ),
                    backgroundColor: colorScheme.tertiaryContainer,
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                  ),
              ],
            ),
            Text(
              l10n.adminPendingForumQueueId(forum.queueId),
              style: theme.textTheme.labelMedium?.copyWith(
                color: colorScheme.primary,
              ),
            ),
            Text(
              l10n.adminPendingForumCreator(forum.creatorUid),
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            Text(
              forum.introduction.isEmpty
                  ? l10n.adminPendingForumNoIntroduction
                  : forum.introduction,
              style: theme.textTheme.bodyMedium,
            ),
            Align(
              alignment: Alignment.centerRight,
              child: Wrap(
                spacing: TFSpace.sm,
                runSpacing: TFSpace.sm,
                children: [
                  TextButton.icon(
                    onPressed: isProcessing ? null : () => _reject(forum),
                    style: TextButton.styleFrom(
                      foregroundColor: colorScheme.error,
                    ),
                    icon: _buttonIcon(Icons.block_outlined, isRejecting),
                    label: Text(l10n.adminRejectForumAction),
                  ),
                  FilledButton.icon(
                    onPressed: isProcessing ? null : () => _approve(forum),
                    icon: _buttonIcon(Icons.verified_outlined, isApproving),
                    label: Text(l10n.adminApproveForumAction),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buttonIcon(IconData icon, bool loading) {
    if (loading) {
      return const SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    return Icon(icon);
  }
}

typedef ForumTopicLoader = Future<List<ForumPost>> Function(int pageSize);

Future<List<ForumPost>> loadForumTopicStreamFromApi(int pageSize) async {
  final directory = await loadForumBoardDirectoryFromApi();
  final ordered = directory.orderedForums;
  if (ordered.isEmpty) return const [];
  final picked = ordered.take(3).toList();
  final perBoard = (pageSize ~/ picked.length).clamp(5, 50).toInt();
  final futures = <Future<List<ForumPost>>>[];
  var succeeded = 0;
  for (final forum in picked) {
    final fid = int.tryParse(forum.id);
    if (fid == null) continue;
    futures.add(
      TfApiClient.instance
          .getPostList(fid, limit: perBoard)
          .then((result) {
            succeeded++;
            return result.posts;
          })
          .catchError((Object e) {
            talker.error(
              'ForumTopicStreamBlock: getPostList ${forum.id} failed',
              e,
            );
            return const <ForumPost>[];
          }),
    );
  }
  if (futures.isEmpty) throw StateError('No accessible forums');
  final results = await Future.wait(futures);
  if (succeeded == 0) throw StateError('Failed to load topics');
  final seen = <String>{};
  final merged = <ForumPost>[];
  for (final posts in results) {
    for (final post in posts) {
      final key = '${post.forumId}/${post.id}';
      if (seen.add(key)) merged.add(post);
    }
  }
  merged.sort(ForumPost.compareNewestFirst);
  return merged.take(pageSize).toList();
}

Widget buildTopicStreamBlock(
  BuildContext context,
  TfLayoutBlock block,
  TfLayoutBlockContext scope,
) => ForumTopicStreamBlock(block: block, scope: scope);

class ForumTopicStreamBlock extends StatefulWidget {
  final TfLayoutBlock block;
  final TfLayoutBlockContext scope;
  final ForumTopicLoader? loader;
  final ValueChanged<ForumPost>? onOpenPost;

  const ForumTopicStreamBlock({
    super.key,
    required this.block,
    required this.scope,
    this.loader,
    this.onOpenPost,
  });

  @override
  State<ForumTopicStreamBlock> createState() => _ForumTopicStreamBlockState();
}

class _ForumTopicStreamBlockState extends State<ForumTopicStreamBlock> {
  List<ForumPost> _posts = const [];
  bool _isLoading = true;
  bool _hasError = false;

  int get _pageSize {
    final raw = widget.block.params['page_size'];
    final value = raw is int ? raw : 20;
    return value.clamp(5, 50).toInt();
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant ForumTopicStreamBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_pageSize != _oldPageSize(oldWidget)) {
      _isLoading = true;
      _hasError = false;
      _load();
    }
  }

  int _oldPageSize(ForumTopicStreamBlock oldWidget) {
    final raw = oldWidget.block.params['page_size'];
    final value = raw is int ? raw : 20;
    return value.clamp(5, 50).toInt();
  }

  Future<void> _load() async {
    try {
      final loader = widget.loader ?? loadForumTopicStreamFromApi;
      final posts = await loader(_pageSize);
      if (!mounted) return;
      setState(() {
        _posts = posts;
        _isLoading = false;
        _hasError = false;
      });
    } catch (e) {
      talker.error('ForumTopicStreamBlock: load failed', e);
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _hasError = true;
      });
    }
  }

  void _retry() {
    setState(() {
      _isLoading = true;
      _hasError = false;
    });
    _load();
  }

  void _openPost(BuildContext context, ForumPost post) {
    final onOpen = widget.onOpenPost;
    if (onOpen != null) {
      onOpen(post);
      return;
    }
    final router = GoRouter.maybeOf(context);
    if (router == null) return;
    final path = '${AppRoutes.forum}/${post.forumId}/post/${post.id}';
    if (WideScreenHelper.forumTwoPane(context)) {
      router.go(path);
    } else {
      router.push(path);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final title = widget.block.title.trim();
    final Widget body;
    if (_isLoading) {
      body = const Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: EdgeInsets.all(TFSpace.lg),
          child: Center(
            child: SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        ),
      );
    } else if (_hasError) {
      body = Card(
        margin: EdgeInsets.zero,
        child: ErrorState(
          title: l10n.forumLoadFailed,
          onRetry: _retry,
          retryLabel: l10n.retry,
        ),
      );
    } else if (_posts.isEmpty) {
      body = Card(
        margin: EdgeInsets.zero,
        child: EmptyState(
          icon: Icons.forum_outlined,
          title: l10n.forumNoPosts,
          compact: true,
        ),
      );
    } else {
      body = _buildVariant(context);
    }

    if (title.isEmpty) return body;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: TFSpace.sm),
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(
              context,
            ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        body,
      ],
    );
  }

  Widget _buildVariant(BuildContext context) {
    final variant = widget.block.variant.isEmpty
        ? 'editorial'
        : widget.block.variant;
    return switch (variant) {
      'magazine' => _buildMagazine(context),
      'compact' => _buildCompact(context),
      _ => _buildEditorial(context),
    };
  }

  Widget _buildEditorial(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < _posts.length; i++) ...[
          if (i > 0) const SizedBox(height: TFSpace.md),
          ForumPostCard(
            post: _posts[i],
            onTap: () => _openPost(context, _posts[i]),
          ),
        ],
      ],
    );
  }

  Widget _buildMagazine(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 520) return _buildEditorial(context);
        final columnWidth = (constraints.maxWidth - TFSpace.md) / 2;
        return Wrap(
          spacing: TFSpace.md,
          runSpacing: TFSpace.md,
          children: [
            for (final post in _posts)
              SizedBox(
                width: columnWidth,
                child: ForumPostCard(
                  post: post,
                  onTap: () => _openPost(context, post),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildCompact(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < _posts.length; i++) ...[
          if (i > 0) const SizedBox(height: TFSpace.sm),
          _CompactTopicRow(
            post: _posts[i],
            onTap: () => _openPost(context, _posts[i]),
          ),
        ],
      ],
    );
  }
}

class _CompactTopicRow extends StatelessWidget {
  final ForumPost post;
  final VoidCallback onTap;

  const _CompactTopicRow({required this.post, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final title = post.title.trim().isNotEmpty
        ? post.title.trim()
        : post.content;
    final snippet = post.content.replaceAll(RegExp(r'\s+'), ' ').trim();
    return Card(
      margin: EdgeInsets.zero,
      child: InkWell(
        borderRadius: TFRadius.smRadius,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: TFSpace.md,
            vertical: TFSpace.sm,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (post.isPinned) ...[
                    Icon(
                      Icons.push_pin,
                      size: TFSize.iconXs,
                      color: scheme.primary,
                    ),
                    const SizedBox(width: TFSpace.xs),
                  ],
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                ],
              ),
              if (snippet.isNotEmpty && snippet != title) ...[
                const SizedBox(height: TFSpace.xxs),
                Text(
                  snippet,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
              const SizedBox(height: TFSpace.xs),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${_formatDate(post.createdAt)} · UID:${post.authorUid}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.comment_outlined,
                    size: TFSize.iconXs,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: TFSpace.xxs),
                  Text(
                    '${post.commentCount}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _formatDate(DateTime date) {
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return '${date.year}-$month-$day';
  }
}

void registerForumLayoutBlocks() {
  TfLayoutBlockRegistry.register(
    'board_directory',
    (context, block, scope) =>
        ForumBoardDirectoryBlock(block: block, scope: scope),
  );
  TfLayoutBlockRegistry.register(
    'pending_boards',
    (context, block, scope) =>
        ForumPendingBoardsBlock(block: block, scope: scope),
  );
  TfLayoutBlockRegistry.register(
    'topic_stream',
    (context, block, scope) =>
        ForumTopicStreamBlock(block: block, scope: scope),
  );
}
