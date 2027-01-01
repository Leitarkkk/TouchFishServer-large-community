import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../../l10n/app_localizations.dart';
import '../../../models/chat_model.dart';
import '../../../models/layout_config.dart';
import '../../../models/message_model.dart';
import '../../../models/message_panel_config.dart';
import '../../../theme/tokens.dart';
import '../../account/profile_picture.dart';
import '../../mention_text_field.dart';
import '../block_registry.dart';
import 'placeholder_block.dart';

/// Inherited scope exposing the active conversation's widgets, callbacks, and
/// sidebar data to `chat_detail` layout blocks.
class TfChatDetailScope extends InheritedWidget {
  final ChatRoom? room;
  final WidgetBuilder? headerBuilder;
  final Widget? noticeWidget;
  final Widget? pinnedEssenceWidget;
  final Widget Function(BuildContext context, TfMessagePanelConfig config)?
  messagePanelBuilder;
  final List<MentionUser> groupMembers;
  final int? groupMemberCount;
  final String? groupDescription;
  final List<ChatMessage> sharedFiles;
  final WidgetBuilder? sharedFilesBuilder;
  final VoidCallback? onOpenGroupProfile;
  final ValueChanged<int>? onOpenUser;
  final ValueChanged<ChatMessage>? onOpenSharedFile;

  const TfChatDetailScope({
    super.key,
    this.room,
    this.headerBuilder,
    this.noticeWidget,
    this.pinnedEssenceWidget,
    this.messagePanelBuilder,
    this.groupMembers = const [],
    this.groupMemberCount,
    this.groupDescription,
    this.sharedFiles = const [],
    this.sharedFilesBuilder,
    this.onOpenGroupProfile,
    this.onOpenUser,
    this.onOpenSharedFile,
    required super.child,
  });

  static TfChatDetailScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TfChatDetailScope>();

  @override
  bool updateShouldNotify(TfChatDetailScope oldWidget) {
    return oldWidget.room != room ||
        oldWidget.headerBuilder != headerBuilder ||
        oldWidget.noticeWidget != noticeWidget ||
        oldWidget.pinnedEssenceWidget != pinnedEssenceWidget ||
        oldWidget.messagePanelBuilder != messagePanelBuilder ||
        !listEquals(oldWidget.groupMembers, groupMembers) ||
        oldWidget.groupMemberCount != groupMemberCount ||
        oldWidget.groupDescription != groupDescription ||
        !listEquals(oldWidget.sharedFiles, sharedFiles) ||
        oldWidget.sharedFilesBuilder != sharedFilesBuilder ||
        oldWidget.onOpenGroupProfile != onOpenGroupProfile ||
        oldWidget.onOpenUser != onOpenUser ||
        oldWidget.onOpenSharedFile != onOpenSharedFile;
  }
}

/// Registers all 7 `chat_detail` layout blocks with [TfLayoutBlockRegistry].
void registerChatDetailLayoutBlocks() {
  TfLayoutBlockRegistry.register('chat_header', buildChatHeaderBlock);
  TfLayoutBlockRegistry.register('group_notice', buildGroupNoticeBlock);
  TfLayoutBlockRegistry.register('pinned_essence', buildPinnedEssenceBlock);
  TfLayoutBlockRegistry.register('message_panel', buildMessagePanelBlock);
  TfLayoutBlockRegistry.register('member_list', buildMemberListBlock);
  TfLayoutBlockRegistry.register(
    'group_profile_card',
    buildGroupProfileCardBlock,
  );
  TfLayoutBlockRegistry.register('shared_files', buildSharedFilesBlock);
}

Widget buildChatHeaderBlock(
  BuildContext context,
  TfLayoutBlock block,
  TfLayoutBlockContext scope,
) {
  final detail = TfChatDetailScope.maybeOf(context);
  if (detail?.headerBuilder != null) {
    return detail!.headerBuilder!(context);
  }
  return TfLayoutPlaceholderBlock(block: block);
}

Widget buildGroupNoticeBlock(
  BuildContext context,
  TfLayoutBlock block,
  TfLayoutBlockContext scope,
) {
  final detail = TfChatDetailScope.maybeOf(context);
  if (detail == null) {
    return TfLayoutPlaceholderBlock(block: block);
  }
  return detail.noticeWidget ?? const SizedBox.shrink();
}

Widget buildPinnedEssenceBlock(
  BuildContext context,
  TfLayoutBlock block,
  TfLayoutBlockContext scope,
) {
  final detail = TfChatDetailScope.maybeOf(context);
  if (detail == null) {
    return TfLayoutPlaceholderBlock(block: block);
  }
  return detail.pinnedEssenceWidget ?? const SizedBox.shrink();
}

Widget buildMessagePanelBlock(
  BuildContext context,
  TfLayoutBlock block,
  TfLayoutBlockContext scope,
) {
  final detail = TfChatDetailScope.maybeOf(context);
  final panelConfig = TfMessagePanelConfig.fromBlock(block);
  if (detail?.messagePanelBuilder != null) {
    return detail!.messagePanelBuilder!(context, panelConfig);
  }
  return TfLayoutPlaceholderBlock(block: block);
}

Widget buildMemberListBlock(
  BuildContext context,
  TfLayoutBlock block,
  TfLayoutBlockContext scope,
) {
  final detail = TfChatDetailScope.maybeOf(context);
  if (detail == null) {
    return TfLayoutPlaceholderBlock(block: block);
  }
  return _MemberListBlock(block: block, detail: detail);
}

Widget buildGroupProfileCardBlock(
  BuildContext context,
  TfLayoutBlock block,
  TfLayoutBlockContext scope,
) {
  final detail = TfChatDetailScope.maybeOf(context);
  if (detail == null || detail.room == null) {
    return TfLayoutPlaceholderBlock(block: block);
  }
  return _GroupProfileCardBlock(block: block, detail: detail);
}

Widget buildSharedFilesBlock(
  BuildContext context,
  TfLayoutBlock block,
  TfLayoutBlockContext scope,
) {
  final detail = TfChatDetailScope.maybeOf(context);
  if (detail == null) {
    return TfLayoutPlaceholderBlock(block: block);
  }
  if (detail.sharedFilesBuilder != null) {
    return detail.sharedFilesBuilder!(context);
  }
  return TfSharedFilesCard(
    title: block.title.trim(),
    files: detail.sharedFiles,
    onOpenFile: detail.onOpenSharedFile,
  );
}

class _MemberListBlock extends StatelessWidget {
  final TfLayoutBlock block;
  final TfChatDetailScope detail;

  const _MemberListBlock({required this.block, required this.detail});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final title = block.title.trim().isNotEmpty
        ? block.title.trim()
        : (l10n?.groupMembersSection ?? 'Members');
    final members = detail.groupMembers;
    final count = detail.groupMemberCount ?? members.length;

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(TFSpace.md),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  Symbols.group,
                  size: TFSize.iconSm,
                  color: scheme.primary,
                ),
                const SizedBox(width: TFSpace.xs),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (count > 0)
                  Text(
                    '$count',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: TFSpace.sm),
            if (members.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: TFSpace.sm),
                child: Text(
                  l10n?.layoutCustomNoteEmpty ?? 'No content',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              )
            else
              for (final member in members)
                _MemberTile(
                  member: member,
                  onTap: () {
                    final uid = int.tryParse(member.id);
                    if (uid == null) return;
                    if (detail.onOpenUser != null) {
                      detail.onOpenUser!(uid);
                    } else {
                      GoRouter.maybeOf(context)?.push('/user/$uid');
                    }
                  },
                ),
          ],
        ),
      ),
    );
  }
}

class _MemberTile extends StatelessWidget {
  final MentionUser member;
  final VoidCallback onTap;

  const _MemberTile({required this.member, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      borderRadius: TFRadius.smRadius,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: TFSpace.xs,
          vertical: TFSpace.xs,
        ),
        child: Row(
          children: [
            ProfilePictureWidget(
              avatarUrl: member.avatarUrl,
              radius: 14,
              fallbackIcon: Icons.person,
            ),
            const SizedBox(width: TFSpace.sm),
            Expanded(
              child: Text(
                member.username,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GroupProfileCardBlock extends StatelessWidget {
  final TfLayoutBlock block;
  final TfChatDetailScope detail;

  const _GroupProfileCardBlock({required this.block, required this.detail});

  @override
  Widget build(BuildContext context) {
    final room = detail.room!;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final description = detail.groupDescription?.trim() ?? '';
    final memberCount =
        detail.groupMemberCount ??
        (detail.groupMembers.isNotEmpty ? detail.groupMembers.length : null);
    final actionLabel = l10n?.groupProfileTitle ?? 'Group Profile';

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(TFSpace.md),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (block.title.trim().isNotEmpty) ...[
              Text(
                block.title.trim(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: TFSpace.sm),
            ],
            Row(
              children: [
                ProfilePictureWidget(
                  avatarUrl: room.avatar,
                  radius: 22,
                  fallbackIcon: room.type == ChatType.group
                      ? Icons.group
                      : Icons.person,
                ),
                const SizedBox(width: TFSpace.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        room.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (memberCount != null && room.type == ChatType.group)
                        Text(
                          l10n?.groupProfileMembers(memberCount) ??
                              'Members: $memberCount',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            if (description.isNotEmpty) ...[
              const SizedBox(height: TFSpace.sm),
              Text(
                description,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
            if (detail.onOpenGroupProfile != null) ...[
              const SizedBox(height: TFSpace.sm),
              OutlinedButton.icon(
                onPressed: detail.onOpenGroupProfile,
                icon: const Icon(Symbols.info, size: 16),
                label: Text(actionLabel),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Reusable card displaying recent shared media/file messages for the active
/// conversation.
class TfSharedFilesCard extends StatelessWidget {
  final String title;
  final List<ChatMessage> files;
  final ValueChanged<ChatMessage>? onOpenFile;
  final int maxItems;

  const TfSharedFilesCard({
    super.key,
    this.title = '',
    required this.files,
    this.onOpenFile,
    this.maxItems = 8,
  });

  static final DateFormat _shortDate = DateFormat('MM-dd HH:mm');

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final heading = title.isNotEmpty
        ? title
        : (l10n?.chatFunctionTabFiles ?? 'Files');
    final visible = files.length > maxItems ? files.sublist(0, maxItems) : files;

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(TFSpace.md),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  Symbols.folder_open,
                  size: TFSize.iconSm,
                  color: scheme.primary,
                ),
                const SizedBox(width: TFSpace.xs),
                Expanded(
                  child: Text(
                    heading,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (files.isNotEmpty)
                  Text(
                    '${files.length}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: TFSpace.sm),
            if (visible.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: TFSpace.sm),
                child: Text(
                  l10n?.layoutCustomNoteEmpty ?? 'No content',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              )
            else
              for (final msg in visible)
                _SharedFileTile(
                  message: msg,
                  dateFormat: _shortDate,
                  onTap: onOpenFile == null ? null : () => onOpenFile!(msg),
                ),
          ],
        ),
      ),
    );
  }
}

class _SharedFileTile extends StatelessWidget {
  final ChatMessage message;
  final DateFormat dateFormat;
  final VoidCallback? onTap;

  const _SharedFileTile({
    required this.message,
    required this.dateFormat,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final media = message.media;
    final label = (media?.fileName?.trim().isNotEmpty == true)
        ? media!.fileName!.trim()
        : (media?.fileHash?.trim().isNotEmpty == true
              ? media!.fileHash!.trim()
              : message.type.name);
    final icon = switch (message.type) {
      MessageType.image => Symbols.image,
      MessageType.video => Symbols.videocam,
      MessageType.audio => Symbols.audiotrack,
      _ => Symbols.description,
    };
    final sizeText = _formatFileSize(media?.fileSize);
    final meta = [
      ?sizeText,
      dateFormat.format(message.timestamp),
    ].join(' · ');

    return InkWell(
      borderRadius: TFRadius.smRadius,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: TFSpace.xs,
          vertical: TFSpace.xs,
        ),
        child: Row(
          children: [
            Icon(icon, size: 18, color: scheme.onSurfaceVariant),
            const SizedBox(width: TFSpace.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  Text(
                    meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String? _formatFileSize(int? bytes) {
    if (bytes == null || bytes < 0) return null;
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}
