import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/announcement_model.dart';
import '../../../models/chat_model.dart';
import '../../../models/layout_config.dart';
import '../../../routes/app_routes.dart';
import '../../../services/chat_data_service.dart';
import '../../../services/feature_flags.dart';
import '../../../services/layout_config_service.dart';
import '../../../services/theme_config_service.dart';
import '../../../theme/tokens.dart';
import '../../../utils/talker.dart';
import '../../chat_list_widget.dart';
import '../../markdown_renderer.dart';
import '../../optimized_image.dart';
import '../block_registry.dart';
import '../slot_renderer.dart';
import 'announcement_blocks.dart';

/// Optional test/host overrides for chat layout blocks rendered through
/// [TfLayoutBlockRegistry].
class ChatBlockScope extends InheritedWidget {
  final AnnouncementLoader? announcementLoader;
  final List<ChatRoom>? roomsOverride;

  const ChatBlockScope({
    super.key,
    this.announcementLoader,
    this.roomsOverride,
    required super.child,
  });

  static ChatBlockScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ChatBlockScope>();

  @override
  bool updateShouldNotify(ChatBlockScope oldWidget) =>
      announcementLoader != oldWidget.announcementLoader ||
      roomsOverride != oldWidget.roomsOverride;
}

Widget buildChatAnnouncementTickerBlock(
  BuildContext context,
  TfLayoutBlock block,
  TfLayoutBlockContext scope,
) => ChatAnnouncementTickerBlock(block: block, scope: scope);

Widget buildChatPinnedChatsBlock(
  BuildContext context,
  TfLayoutBlock block,
  TfLayoutBlockContext scope,
) => ChatPinnedChatsBlock(block: block, scope: scope);

Widget buildChatConversationListBlock(
  BuildContext context,
  TfLayoutBlock block,
  TfLayoutBlockContext scope,
) => ChatConversationListBlock(block: block, scope: scope);

Widget buildChatWelcomeCardBlock(
  BuildContext context,
  TfLayoutBlock block,
  TfLayoutBlockContext scope,
) => ChatWelcomeCardBlock(block: block, scope: scope);

void registerChatLayoutBlocks() {
  TfLayoutBlockRegistry.register(
    'announcement_ticker',
    buildChatAnnouncementTickerBlock,
  );
  TfLayoutBlockRegistry.register('pinned_chats', buildChatPinnedChatsBlock);
  TfLayoutBlockRegistry.register(
    'conversation_list',
    buildChatConversationListBlock,
  );
  TfLayoutBlockRegistry.register('welcome_card', buildChatWelcomeCardBlock);
}

int _pinnedChatsMaxItems(TfLayoutBlock block) {
  final raw = block.params['max_items'];
  final value = raw is int ? raw : 5;
  if (value < 1) return 1;
  if (value > 20) return 20;
  return value;
}

// ---- announcement_ticker ----

class ChatAnnouncementTickerBlock extends StatefulWidget {
  final TfLayoutBlock block;
  final TfLayoutBlockContext scope;
  final AnnouncementLoader? loader;

  const ChatAnnouncementTickerBlock({
    super.key,
    required this.block,
    required this.scope,
    this.loader,
  });

  @override
  State<ChatAnnouncementTickerBlock> createState() =>
      _ChatAnnouncementTickerBlockState();
}

class _ChatAnnouncementTickerBlockState
    extends State<ChatAnnouncementTickerBlock> {
  Announcement? _latest;
  bool _started = false;
  int _generation = 0;

  AnnouncementLoader? _scopeLoader;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextScopeLoader =
        ChatBlockScope.maybeOf(context)?.announcementLoader ??
        AnnouncementBlockScope.maybeOf(context)?.loader;
    final loaderChanged = _scopeLoader != nextScopeLoader;
    _scopeLoader = nextScopeLoader;
    if (!_started) {
      _started = true;
      _load();
    } else if (loaderChanged) {
      _load();
    }
  }

  @override
  void didUpdateWidget(covariant ChatAnnouncementTickerBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.loader != widget.loader && _started) {
      _load();
    }
  }

  AnnouncementLoader get _effectiveLoader =>
      widget.loader ?? _scopeLoader ?? defaultAnnouncementLoader;

  Future<void> _load() async {
    final generation = ++_generation;
    try {
      final list = await _effectiveLoader();
      if (!mounted || generation != _generation) return;
      setState(() {
        _latest = list.isEmpty ? null : list.first;
      });
    } catch (e) {
      talker.warning('ChatAnnouncementTickerBlock: load failed', e);
      if (!mounted || generation != _generation) return;
      setState(() {
        _latest = null;
      });
    }
  }

  String _tickerText(AppLocalizations l10n) {
    final latest = _latest;
    if (latest == null) return l10n.announcementNoAnnouncements;
    final preview = previewMarkdown(latest.content, limit: 120)
        .replaceAll(RegExp(r'[*_`#>\[\]~]'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (preview.isNotEmpty) return preview;
    final raw = latest.content.replaceAll(RegExp(r'\s+'), ' ').trim();
    return raw.isEmpty ? l10n.announcementNoAnnouncements : raw;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final hasAnnouncement = _latest != null;
    final text = _tickerText(l10n);

    return Card(
      key: const ValueKey('chat-announcement-ticker'),
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => GoRouter.maybeOf(context)?.go(AppRoutes.announcement),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: TFSpace.md,
              vertical: TFSpace.sm,
            ),
            child: Row(
              children: [
                Icon(
                  Icons.campaign_outlined,
                  size: TFSize.iconSm,
                  color: hasAnnouncement
                      ? scheme.primary
                      : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: TFSpace.sm),
                Expanded(
                  child: Text(
                    text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: hasAnnouncement
                          ? scheme.onSurface
                          : scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(width: TFSpace.xs),
                Icon(
                  Icons.chevron_right_rounded,
                  size: TFSize.iconSm,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---- pinned_chats ----

class ChatPinnedChatsBlock extends StatelessWidget {
  final TfLayoutBlock block;
  final TfLayoutBlockContext scope;
  final List<ChatRoom>? roomsOverride;

  const ChatPinnedChatsBlock({
    super.key,
    required this.block,
    required this.scope,
    this.roomsOverride,
  });

  @override
  Widget build(BuildContext context) {
    final override =
        roomsOverride ?? ChatBlockScope.maybeOf(context)?.roomsOverride;
    if (override != null) {
      return _buildContent(context, override);
    }
    return ListenableBuilder(
      listenable: ChatDataService.instance,
      builder: (context, _) =>
          _buildContent(context, ChatDataService.instance.rooms),
    );
  }

  Widget _buildContent(BuildContext context, List<ChatRoom> rooms) {
    final maxItems = _pinnedChatsMaxItems(block);
    final pinned = rooms
        .where((room) => room.isPinned)
        .take(maxItems)
        .toList(growable: false);
    if (pinned.isEmpty) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final title = block.title.trim();

    return Column(
      key: const ValueKey('chat-pinned-chats'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(
              left: TFSpace.xs,
              right: TFSpace.xs,
              bottom: TFSpace.xs,
            ),
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        SizedBox(
          height: 44,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: pinned.length,
            separatorBuilder: (_, _) => const SizedBox(width: TFSpace.sm),
            itemBuilder: (context, index) => _PinnedChatChip(room: pinned[index]),
          ),
        ),
      ],
    );
  }
}

class _PinnedChatChip extends StatelessWidget {
  final ChatRoom room;

  const _PinnedChatChip({required this.room});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dpr = MediaQuery.of(context).devicePixelRatio;

    return Card(
      key: ValueKey('chat-pinned-chip-${room.id}'),
      margin: EdgeInsets.zero,
      shape: const RoundedRectangleBorder(borderRadius: TFRadius.pillRadius),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        borderRadius: TFRadius.pillRadius,
        onTap: () => GoRouter.maybeOf(context)?.go('/chat/${room.id}'),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 168),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: TFSpace.sm,
              vertical: TFSpace.xs,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Badge.count(
                  count: room.unreadCount,
                  isLabelVisible: room.unreadCount > 0,
                  child: CircleAvatar(
                    radius: 14,
                    backgroundColor: scheme.primaryContainer,
                    backgroundImage: room.avatar != null
                        ? resizedImageProvider(
                            NetworkImage(room.avatar!),
                            dpr,
                            width: 28,
                            height: 28,
                          )
                        : null,
                    child: room.avatar == null
                        ? Icon(
                            room.type == ChatType.direct
                                ? Icons.person
                                : Icons.group,
                            size: 16,
                            color: scheme.onPrimaryContainer,
                          )
                        : null,
                  ),
                ),
                const SizedBox(width: TFSpace.sm),
                Flexible(
                  child: Text(
                    room.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: scheme.onSurface,
                      fontWeight: room.unreadCount > 0
                          ? FontWeight.w700
                          : FontWeight.w500,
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

// ---- conversation_list ----

class ChatConversationListBlock extends StatelessWidget {
  final TfLayoutBlock block;
  final TfLayoutBlockContext scope;
  final List<ChatRoom>? roomsOverride;
  final bool isLoading;

  const ChatConversationListBlock({
    super.key,
    required this.block,
    required this.scope,
    this.roomsOverride,
    this.isLoading = false,
  });

  @override
  Widget build(BuildContext context) {
    final variant = block.variant.isEmpty ? 'comfortable' : block.variant;
    final rooms =
        roomsOverride ?? ChatBlockScope.maybeOf(context)?.roomsOverride;
    return ChatListWidget(
      variant: variant,
      chatRooms: rooms,
      isLoading: isLoading,
    );
  }
}

// ---- welcome_card ----

class ChatWelcomeCardBlock extends StatelessWidget {
  final TfLayoutBlock block;
  final TfLayoutBlockContext scope;

  const ChatWelcomeCardBlock({
    super.key,
    required this.block,
    required this.scope,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final eyebrow = block.title.trim();

    return ListenableBuilder(
      listenable: Listenable.merge([
        ThemeConfigService.instance,
        FeatureFlags.instance,
      ]),
      builder: (context, _) {
        final themeConfig = ThemeConfigService.instance.config;
        final flags = FeatureFlags.instance;
        final brandName = themeConfig.brand.appName.trim().isNotEmpty
            ? themeConfig.brand.appName.trim()
            : l10n.appName;
        final subtitle = themeConfig.welcome.subtitle.trim().isNotEmpty
            ? themeConfig.welcome.subtitle.trim()
            : l10n.chatSelectPlaceholder;

        return Card(
          key: const ValueKey('chat-welcome-card'),
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(TFSpace.xxl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(
                  Icons.chat_bubble_outline_rounded,
                  size: TFSize.iconXl,
                  color: scheme.primary,
                ),
                const SizedBox(height: TFSpace.md),
                if (eyebrow.isNotEmpty) ...[
                  Text(
                    eyebrow,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: TFSpace.xs),
                ],
                Text(
                  brandName,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    color: scheme.onSurface,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: TFSpace.sm),
                Text(
                  subtitle,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                if (flags.forum || flags.announcement) ...[
                  const SizedBox(height: TFSpace.xl),
                  Wrap(
                    spacing: TFSpace.sm,
                    runSpacing: TFSpace.sm,
                    alignment: WrapAlignment.center,
                    children: [
                      if (flags.forum)
                        FilledButton.tonalIcon(
                          key: const ValueKey('chat-welcome-forum-action'),
                          onPressed: () =>
                              GoRouter.maybeOf(context)?.go(AppRoutes.forum),
                          icon: const Icon(Icons.forum_outlined),
                          label: Text(l10n.navForum),
                        ),
                      if (flags.announcement)
                        OutlinedButton.icon(
                          key: const ValueKey(
                            'chat-welcome-announcement-action',
                          ),
                          onPressed: () => GoRouter.maybeOf(
                            context,
                          )?.go(AppRoutes.announcement),
                          icon: const Icon(Icons.campaign_outlined),
                          label: Text(l10n.navAnnouncement),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

// ---- empty_detail view ----

/// Renders the configured `chat.empty_detail` slot when available, falling back
/// to the legacy centered placeholder text.
class TfChatEmptyDetailView extends StatelessWidget {
  final TfLayoutConfig? layoutConfigOverride;

  const TfChatEmptyDetailView({super.key, this.layoutConfigOverride});

  @override
  Widget build(BuildContext context) {
    final override = layoutConfigOverride;
    if (override != null) return _buildForConfig(context, override);
    return ListenableBuilder(
      listenable: LayoutConfigService.instance,
      builder: (context, _) =>
          _buildForConfig(context, LayoutConfigService.instance.config),
    );
  }

  Widget _buildForConfig(BuildContext context, TfLayoutConfig config) {
    final size = TfLayoutSize.fromWidth(MediaQuery.sizeOf(context).width);
    final slot = config.pageLayout('chat', size)?.slots['empty_detail'];
    final bgColor = Theme.of(context).scaffoldBackgroundColor;

    if (slot != null && slot.blocks.isNotEmpty) {
      return Container(
        key: const ValueKey('chat-empty-detail-configured'),
        color: bgColor,
        alignment: Alignment.center,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(TFSpace.xxl),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: TfSlotRenderer(
                slot: slot,
                page: 'chat',
                size: size,
                config: config,
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      key: const ValueKey('chat-empty-detail-fallback'),
      color: bgColor,
      child: Center(
        child: Text(
          AppLocalizations.of(context)!.chatSelectPlaceholder,
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
