import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../../constants/app_constants.dart';
import '../../../l10n/app_localizations.dart';
import '../../../models/app_state.dart';
import '../../../models/layout_config.dart';
import '../../../models/user_profile.dart';
import '../../../routes/app_routes.dart';
import '../../../screens/debug/debug_options_screen.dart';
import '../../../screens/storage_management_screen.dart';
import '../../../services/api/tf_api_client.dart';
import '../../../services/auth_state.dart';
import '../../../services/lock_service.dart';
import '../../../services/notification_service.dart';
import '../../../services/snackbar_service.dart';
import '../../../services/ticket_inbox_service.dart';
import '../../../theme/tokens.dart';
import '../../account/account_friends_section.dart';
import '../../account/account_name.dart';
import '../../account/inbox_summary_card.dart';
import '../../account/profile_picture.dart';
import '../../account/signature_editor.dart';
import '../../reports.dart';
import '../../server_selector.dart';
import '../block_registry.dart';

void registerAccountLayoutBlocks() {
  TfLayoutBlockRegistry.register('profile_card', buildProfileCardBlock);
  TfLayoutBlockRegistry.register('quick_actions', buildQuickActionsBlock);
  TfLayoutBlockRegistry.register('settings_entries', buildSettingsEntriesBlock);
  TfLayoutBlockRegistry.register('about_card', buildAboutCardBlock);
}

Widget buildProfileCardBlock(
  BuildContext context,
  TfLayoutBlock block,
  TfLayoutBlockContext scope,
) => ProfileCardBlock(block: block, scope: scope);

Widget buildQuickActionsBlock(
  BuildContext context,
  TfLayoutBlock block,
  TfLayoutBlockContext scope,
) => QuickActionsBlock(block: block, scope: scope);

Widget buildSettingsEntriesBlock(
  BuildContext context,
  TfLayoutBlock block,
  TfLayoutBlockContext scope,
) => SettingsEntriesBlock(block: block, scope: scope);

Widget buildAboutCardBlock(
  BuildContext context,
  TfLayoutBlock block,
  TfLayoutBlockContext scope,
) => AboutCardBlock(block: block, scope: scope);

const List<String> kTfAccountLockedEntryKeys = [
  'change_password',
  'session_devices',
];

const List<String> kTfAccountDefaultEntryOrder = [
  'update_profile',
  'app_settings',
  'my_reports',
  'feedback',
  'session_devices',
  'change_password',
  'lock_now',
  'storage',
  'sticker_market',
  'my_stickers',
  'admin',
  'notifications',
];

List<String> _stringList(dynamic raw) {
  if (raw is! List) return const [];
  return [
    for (final item in raw)
      if (item is String && item.isNotEmpty) item,
  ];
}

List<String> tfResolveAccountEntryKeys({
  List<String> order = const [],
  List<String> hidden = const [],
  bool hasAdminAccess = false,
}) {
  final locked = kTfAccountLockedEntryKeys.toSet();
  final hiddenSet = hidden.toSet();
  final known = kTfAccountDefaultEntryOrder.toSet();
  final resolved = <String>[];
  for (final key in order) {
    if (!known.contains(key) || resolved.contains(key)) continue;
    resolved.add(key);
  }
  for (final key in kTfAccountDefaultEntryOrder) {
    if (resolved.contains(key)) continue;
    resolved.add(key);
  }
  resolved.removeWhere(
    (key) => hiddenSet.contains(key) && !locked.contains(key),
  );
  for (final key in kTfAccountLockedEntryKeys) {
    if (resolved.contains(key)) continue;
    final lockNowIndex = resolved.indexOf('lock_now');
    if (lockNowIndex >= 0) {
      resolved.insert(lockNowIndex, key);
    } else {
      resolved.add(key);
    }
  }
  if (!hasAdminAccess) {
    resolved.remove('admin');
  }
  return resolved;
}

class TfAccountEntry {
  final String key;
  final String label;
  final String? subtitle;
  final IconData icon;
  final bool enabled;
  final bool locked;
  final int badgeCount;
  final bool dividerBefore;

  const TfAccountEntry({
    required this.key,
    required this.label,
    required this.icon,
    this.subtitle,
    this.enabled = true,
    this.locked = false,
    this.badgeCount = 0,
    this.dividerBefore = false,
  });
}

List<TfAccountEntry> tfBuildAccountEntries({
  required AppLocalizations l10n,
  List<String> order = const [],
  List<String> hidden = const [],
  bool hasAdminAccess = false,
  bool lockEnabled = false,
  int ticketUnread = 0,
  int notificationUnread = 0,
}) {
  final keys = tfResolveAccountEntryKeys(
    order: order,
    hidden: hidden,
    hasAdminAccess: hasAdminAccess,
  );
  final locked = kTfAccountLockedEntryKeys.toSet();
  return [
    for (final key in keys)
      switch (key) {
        'update_profile' => TfAccountEntry(
          key: key,
          label: l10n.accountUpdateYourProfile,
          icon: Symbols.person_edit,
          locked: locked.contains(key),
        ),
        'app_settings' => TfAccountEntry(
          key: key,
          label: l10n.accountAppSettings,
          icon: Symbols.settings,
          locked: locked.contains(key),
        ),
        'my_reports' => TfAccountEntry(
          key: key,
          label: l10n.reportMine,
          icon: Icons.flag_outlined,
          locked: locked.contains(key),
        ),
        'feedback' => TfAccountEntry(
          key: key,
          label: l10n.ticketFeedback,
          subtitle: ticketUnread > 0
              ? l10n.ticketUnreadReplies(ticketUnread)
              : null,
          icon: Symbols.support_agent,
          locked: locked.contains(key),
        ),
        'change_password' => TfAccountEntry(
          key: key,
          label: l10n.changePasswordTitle,
          icon: Symbols.password,
          locked: locked.contains(key),
        ),
        'session_devices' => TfAccountEntry(
          key: key,
          label: l10n.accountSessionDevices,
          icon: Symbols.devices,
          locked: locked.contains(key),
        ),
        'lock_now' => TfAccountEntry(
          key: key,
          label: l10n.accountLockNow,
          icon: Symbols.lock,
          enabled: lockEnabled,
          locked: locked.contains(key),
        ),
        'storage' => TfAccountEntry(
          key: key,
          label: l10n.storageTitle,
          icon: Symbols.cloud,
          locked: locked.contains(key),
        ),
        'sticker_market' => TfAccountEntry(
          key: key,
          label: l10n.stickerMarketTitle,
          icon: Symbols.storefront,
          locked: locked.contains(key),
        ),
        'my_stickers' => TfAccountEntry(
          key: key,
          label: l10n.stickerMyPacks,
          icon: Symbols.sticky_note_2,
          locked: locked.contains(key),
        ),
        'admin' => TfAccountEntry(
          key: key,
          label: l10n.navAdmin,
          icon: Icons.admin_panel_settings_outlined,
          locked: locked.contains(key),
        ),
        'notifications' => TfAccountEntry(
          key: key,
          label: l10n.accountNotifications,
          icon: Symbols.notifications,
          badgeCount: notificationUnread,
          locked: locked.contains(key),
          dividerBefore: true,
        ),
        _ => TfAccountEntry(
          key: key,
          label: key,
          icon: Symbols.widgets,
          locked: locked.contains(key),
        ),
      },
  ];
}

class TfAccountRoleBadge extends StatelessWidget {
  final UserProfile user;

  const TfAccountRoleBadge({super.key, required this.user});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final stat = user.normalizedStat;

    late final Color backgroundColor;
    late final Color foregroundColor;
    late final IconData icon;

    switch (stat) {
      case 'root':
        backgroundColor = colorScheme.errorContainer;
        foregroundColor = colorScheme.onErrorContainer;
        icon = Icons.shield_rounded;
        break;
      case 'admin':
        backgroundColor = colorScheme.primaryContainer;
        foregroundColor = colorScheme.onPrimaryContainer;
        icon = Icons.admin_panel_settings_rounded;
        break;
      case 'banned':
        backgroundColor = colorScheme.surfaceContainerHighest;
        foregroundColor = colorScheme.onSurfaceVariant;
        icon = Icons.block_rounded;
        break;
      default:
        backgroundColor = colorScheme.secondaryContainer;
        foregroundColor = colorScheme.onSecondaryContainer;
        icon = Icons.person_rounded;
        break;
    }

    return Container(
      key: ValueKey('tf-role-badge-$stat'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: foregroundColor),
          const SizedBox(width: 4),
          Text(
            stat,
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: foregroundColor,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class ProfileCardBlock extends StatelessWidget {
  final TfLayoutBlock block;
  final TfLayoutBlockContext scope;
  final UserProfile? user;

  const ProfileCardBlock({
    super.key,
    required this.block,
    required this.scope,
    this.user,
  });

  Future<void> _updateSignature(BuildContext context, String newSign) async {
    final uid = AuthState.instance.uid;
    final password = AuthState.instance.password;
    if (uid == null || password == null) return;

    final ok = await TfApiClient.instance.changeSign(uid, password, newSign);
    if (!context.mounted) return;
    if (ok) {
      await AuthState.instance.refreshProfile();
    } else {
      final l10n = AppLocalizations.of(context);
      if (l10n != null) {
        TouchFishSnackbarService.instance.show(l10n.profileEditSaveFailed);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final injected = user;
    if (injected != null) {
      return _buildVariant(context, injected);
    }
    return ListenableBuilder(
      listenable: AuthState.instance,
      builder: (context, _) {
        final current = AuthState.instance.currentUser;
        if (current == null) return const SizedBox.shrink();
        return _buildVariant(context, current);
      },
    );
  }

  Widget _buildVariant(BuildContext context, UserProfile current) {
    return switch (block.variant) {
      'compact' => _buildCompact(context, current),
      'centered' => _buildCentered(context, current),
      _ => _buildBanner(context, current),
    };
  }

  Widget _buildAvatarTap(
    BuildContext context,
    UserProfile current,
    double radius,
  ) {
    return GestureDetector(
      onTap: () => context.push('/user/${current.uid}'),
      child: ProfilePictureWidget(
        avatarUrl: current.avatar,
        radius: radius,
        fallbackText: current.username,
      ),
    );
  }

  Widget _buildBanner(BuildContext context, UserProfile current) {
    return Padding(
      key: const ValueKey('tf-profile-card-banner'),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Card(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (current.avatar != null)
              Stack(
                clipBehavior: Clip.none,
                children: [
                  ClipRRect(
                    borderRadius: const BorderRadius.only(
                      topLeft: Radius.circular(8),
                      topRight: Radius.circular(8),
                    ),
                    child: SizedBox(
                      height: 88,
                      width: double.infinity,
                      child: Container(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [
                              Theme.of(context).colorScheme.primaryContainer,
                              Theme.of(context).colorScheme.secondaryContainer,
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    bottom: -24,
                    left: 16,
                    child: _buildAvatarTap(context, current, 32),
                  ),
                ],
              ),
            Padding(
              padding: EdgeInsets.only(
                left: 16,
                right: 16,
                top: 16 + (current.avatar != null ? 16 : 0),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                spacing: current.avatar != null ? 0 : 16,
                children: [
                  if (current.avatar == null)
                    _buildAvatarTap(context, current, 24),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        AccountNameWidget(
                          account: current,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              '@${current.username}',
                              style: const TextStyle(fontSize: 11),
                            ),
                            TfAccountRoleBadge(user: current),
                          ],
                        ),
                        const SizedBox(height: 8),
                        SignatureEditorWidget(
                          currentSignature: current.personalSign,
                          onUpdate: (newSign) =>
                              _updateSignature(context, newSign),
                        ),
                        const SizedBox(height: 12),
                      ],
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

  Widget _buildCompact(BuildContext context, UserProfile current) {
    return Padding(
      key: const ValueKey('tf-profile-card-compact'),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  _buildAvatarTap(context, current, 20),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        AccountNameWidget(
                          account: current,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              '@${current.username}',
                              style: const TextStyle(fontSize: 11),
                            ),
                            TfAccountRoleBadge(user: current),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              SignatureEditorWidget(
                currentSignature: current.personalSign,
                onUpdate: (newSign) => _updateSignature(context, newSign),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCentered(BuildContext context, UserProfile current) {
    return Padding(
      key: const ValueKey('tf-profile-card-centered'),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              _buildAvatarTap(context, current, 32),
              const SizedBox(height: 10),
              Center(
                child: AccountNameWidget(
                  account: current,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    '@${current.username}',
                    style: const TextStyle(fontSize: 11),
                  ),
                  TfAccountRoleBadge(user: current),
                ],
              ),
              const SizedBox(height: 6),
              SignatureEditorWidget(
                currentSignature: current.personalSign,
                onUpdate: (newSign) => _updateSignature(context, newSign),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class QuickActionsBlock extends StatelessWidget {
  final TfLayoutBlock block;
  final TfLayoutBlockContext scope;
  final Widget? serverSelectorOverride;
  final Widget? inboxOverride;
  final Widget? friendsOverride;

  const QuickActionsBlock({
    super.key,
    required this.block,
    required this.scope,
    this.serverSelectorOverride,
    this.inboxOverride,
    this.friendsOverride,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Column(
      key: const ValueKey('tf-quick-actions'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Card(
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.all(TFSpace.md),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: TFSpace.sm,
                    runSpacing: TFSpace.sm,
                    children: [
                      FilledButton.tonalIcon(
                        onPressed: () => context.push(AppRoutes.profileEdit),
                        icon: const Icon(Symbols.person_edit),
                        label: Text(l10n.accountEditProfile),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => context.push(AppRoutes.settings),
                        icon: const Icon(Symbols.settings),
                        label: Text(l10n.accountSettings),
                      ),
                    ],
                  ),
                  const SizedBox(height: TFSpace.sm),
                  serverSelectorOverride ?? const ServerSelector(),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 4),
        inboxOverride ?? const InboxSummaryCard(),
        friendsOverride ?? const AccountFriendsSection(),
      ],
    );
  }
}

class SettingsEntriesBlock extends StatefulWidget {
  final TfLayoutBlock block;
  final TfLayoutBlockContext scope;
  final UserProfile? user;
  final int? ticketUnreadOverride;
  final int? notificationUnreadOverride;
  final bool? lockEnabledOverride;

  const SettingsEntriesBlock({
    super.key,
    required this.block,
    required this.scope,
    this.user,
    this.ticketUnreadOverride,
    this.notificationUnreadOverride,
    this.lockEnabledOverride,
  });

  @override
  State<SettingsEntriesBlock> createState() => _SettingsEntriesBlockState();
}

class _SettingsEntriesBlockState extends State<SettingsEntriesBlock> {
  final _notificationService = NotificationService.instance;
  int _ticketUnread = 0;

  @override
  void initState() {
    super.initState();
    _notificationService.addListener(_onChanged);
    TicketInboxService.instance.addListener(_onChanged);
    LockService.instance.addListener(_onChanged);
    AuthState.instance.addListener(_onChanged);
    _refreshTicketUnread();
  }

  @override
  void dispose() {
    _notificationService.removeListener(_onChanged);
    TicketInboxService.instance.removeListener(_onChanged);
    LockService.instance.removeListener(_onChanged);
    AuthState.instance.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _refreshTicketUnread() async {
    if (widget.ticketUnreadOverride != null) return;
    final uid = AuthState.instance.uid;
    final password = AuthState.instance.password;
    if (uid == null || password == null) return;
    final unread = await TfApiClient.instance.getTicketUnreadCount(
      uid,
      password,
    );
    if (!mounted) return;
    setState(() => _ticketUnread = unread);
  }

  int get _notificationUnread {
    final local =
        _notificationService.announcementUnreadCount +
        _notificationService.inviteUnreadCount +
        _notificationService.forumUnreadCount;
    final remote = _notificationService.unreadCount;
    return remote > local ? remote : local;
  }

  Future<void> _handleEntryTap(BuildContext context, String key) async {
    switch (key) {
      case 'update_profile':
        context.push(AppRoutes.profileEdit);
      case 'app_settings':
        context.push(AppRoutes.settings);
      case 'my_reports':
        showMyReports(context);
      case 'feedback':
        await context.push(AppRoutes.tickets);
        if (mounted) await _refreshTicketUnread();
      case 'change_password':
        context.push(AppRoutes.changePassword);
      case 'session_devices':
        context.push(AppRoutes.sessionDevices);
      case 'lock_now':
        unawaited(LockService.instance.lock());
      case 'storage':
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const StorageManagementScreen()),
        );
      case 'sticker_market':
        context.push(AppRoutes.stickerMarket);
      case 'my_stickers':
        context.push(AppRoutes.myStickers);
      case 'admin':
        context.push(AppRoutes.admin);
      case 'notifications':
        context.push(AppRoutes.notifications);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final user = widget.user ?? AuthState.instance.currentUser;
    final compact = tfIsCompactShellWidth(MediaQuery.sizeOf(context).width);
    final hasAdminAccess = (user?.hasAdminAccess ?? false) && !compact;
    final lockEnabled =
        widget.lockEnabledOverride ?? LockService.instance.isEnabled;
    final ticketUnread = widget.ticketUnreadOverride ?? _ticketUnread;
    final notificationUnread =
        widget.notificationUnreadOverride ?? _notificationUnread;
    final rawParams = widget.block.params;
    final entries = tfBuildAccountEntries(
      l10n: l10n,
      order: _stringList(rawParams['order']),
      hidden: _stringList(rawParams['hidden']),
      hasAdminAccess: hasAdminAccess,
      lockEnabled: lockEnabled,
      ticketUnread: ticketUnread,
      notificationUnread: notificationUnread,
    );
    final rows = <Widget>[];
    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      if (entry.dividerBefore && i > 0) {
        rows.add(
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Divider(height: 1),
          ),
        );
      }
      rows.add(_buildEntryTile(context, entry));
    }
    final column = Column(children: rows);
    if (!AppState.instance.hasBackgroundImage) return column;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Card(clipBehavior: Clip.antiAlias, child: column),
    );
  }

  Widget _buildEntryTile(BuildContext context, TfAccountEntry entry) {
    final theme = Theme.of(context);
    final isFeedback = entry.key == 'feedback';
    final badgeCount = entry.key == 'notifications' ? entry.badgeCount : 0;
    final leadingIcon = Icon(entry.icon, size: 24);
    return ListTile(
      key: ValueKey('tf-account-entry-${entry.key}'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 24),
      trailing: const Icon(Symbols.chevron_right),
      dense: true,
      enabled: entry.enabled,
      leading: badgeCount > 0
          ? Badge(
              label: Text(
                badgeCount > 99 ? '99+' : '$badgeCount',
                style: const TextStyle(fontSize: 10),
              ),
              child: leadingIcon,
            )
          : leadingIcon,
      title: Text(entry.label),
      subtitle: entry.subtitle == null
          ? null
          : Text(
              entry.subtitle!,
              style: isFeedback
                  ? theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.primary,
                    )
                  : null,
            ),
      onTap: entry.enabled ? () => _handleEntryTap(context, entry.key) : null,
    );
  }
}

class AboutCardBlock extends StatelessWidget {
  final TfLayoutBlock block;
  final TfLayoutBlockContext scope;

  const AboutCardBlock({super.key, required this.block, required this.scope});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    return Padding(
      key: const ValueKey('tf-about-card'),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 12),
              child: Row(
                children: [
                  Icon(
                    Symbols.info,
                    size: TFSize.iconMd,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: TFSpace.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          AppConstants.appName,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          l10n.aboutVersionInfo(
                            AppConstants.defaultVersion,
                            AppConstants.defaultBuildNumber,
                          ),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              trailing: const Icon(Symbols.chevron_right),
              dense: true,
              leading: const Icon(Symbols.info),
              title: Text(l10n.accountAbout),
              onTap: () => context.push(AppRoutes.about),
            ),
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              trailing: const Icon(Symbols.chevron_right),
              dense: true,
              leading: const Icon(Symbols.bug_report),
              title: Text(l10n.accountDebugOptions),
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const DebugOptionsScreen()),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
