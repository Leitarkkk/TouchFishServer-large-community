import 'package:flutter/material.dart';

import '../models/layout_config.dart';

const double kShellCompactBreakpoint = 600;

const String tfShellBranchChat = 'chat';
const String tfShellBranchAnnouncement = 'announcement';
const String tfShellBranchForum = 'forum';
const String tfShellBranchAccount = 'account';
const String tfShellBranchAdmin = 'admin';

bool tfIsCompactShellWidth(double width) =>
    width < kShellCompactBreakpoint;

String tfShellBranchRoute(String branch) => switch (branch) {
  tfShellBranchAnnouncement => '/announcement',
  tfShellBranchForum => '/forum',
  tfShellBranchAccount => '/account',
  _ => '/chat',
};

String tfShellHomeBranch(
  TfShellConfig shell, {
  required bool announcementEnabled,
  required bool forumEnabled,
}) {
  switch (shell.home) {
    case tfShellBranchAnnouncement:
      return announcementEnabled ? tfShellBranchAnnouncement : tfShellBranchChat;
    case tfShellBranchForum:
      return forumEnabled ? tfShellBranchForum : tfShellBranchChat;
    case tfShellBranchAccount:
      return tfShellBranchAccount;
    case tfShellBranchChat:
    default:
      return tfShellBranchChat;
  }
}

/// Maps a branch name or a [TfShellConfig] (using the same feature-flag
/// fallback as [tfShellHomeBranch]) to its shell route path.
String tfShellHomeRoute(
  Object shellOrBranch, {
  bool announcementEnabled = true,
  bool forumEnabled = true,
}) {
  if (shellOrBranch is String) return tfShellBranchRoute(shellOrBranch);
  if (shellOrBranch is TfShellConfig) {
    return tfShellBranchRoute(
      tfShellHomeBranch(
        shellOrBranch,
        announcementEnabled: announcementEnabled,
        forumEnabled: forumEnabled,
      ),
    );
  }
  return '/chat';
}

List<String> tfOrderShellNavNames(
  Iterable<String> visibleNames,
  TfNavConfig nav, {
  bool compact = false,
}) {
  final hidden = nav.hidden.toSet();
  final visible = <String>[];
  for (final name in visibleNames) {
    if (hidden.contains(name)) continue;
    if (compact && name == tfShellBranchAdmin) continue;
    if (visible.contains(name)) continue;
    visible.add(name);
  }
  final ordered = <String>[];
  for (final name in nav.order) {
    if (visible.contains(name) && !ordered.contains(name)) {
      ordered.add(name);
    }
  }
  for (final name in visible) {
    if (!ordered.contains(name)) ordered.add(name);
  }
  return ordered;
}

List<T> tfOrderShellNav<T>(
  Iterable<T> visible,
  TfNavConfig nav, {
  required String Function(T) branchName,
  bool compact = false,
}) {
  final items = visible.toList(growable: false);
  final byName = <String, T>{for (final item in items) branchName(item): item};
  final orderedNames = tfOrderShellNavNames(
    items.map(branchName),
    nav,
    compact: compact,
  );
  return [
    for (final name in orderedNames)
      if (byName[name] != null) byName[name] as T,
  ];
}

NavigationDestinationLabelBehavior tfNavigationBarLabelBehavior(String mode) =>
    switch (mode) {
      'always' => NavigationDestinationLabelBehavior.alwaysShow,
      'never' => NavigationDestinationLabelBehavior.alwaysHide,
      _ => NavigationDestinationLabelBehavior.onlyShowSelected,
    };

NavigationRailLabelType tfNavigationRailLabelType(String mode) =>
    switch (mode) {
      'always' => NavigationRailLabelType.all,
      'never' => NavigationRailLabelType.none,
      _ => NavigationRailLabelType.selected,
    };

List<String> tfEffectiveShellAppBarItems(TfAppBarConfig config) =>
    config.effectiveItems;

double tfShellAppBarHeight(String height) => switch (height) {
  'compact' => 48,
  'tall' => 72,
  _ => 56,
};

double tfShellAppBarOpacityAlpha(int opacity) =>
    opacity.clamp(20, 100).toDouble() / 100;

double tfShellAppBarBlurSigma(int blur) => blur.clamp(0, 36).toDouble();
