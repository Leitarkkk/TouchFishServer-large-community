import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:touchfish_client/models/layout_config.dart';
import 'package:touchfish_client/routes/app_routes.dart';

class _Dest {
  final String name;
  final int branchIndex;
  final String route;

  const _Dest(this.name, this.branchIndex, this.route);
}

const _visibleDefault = [
  _Dest('chat', 0, '/chat'),
  _Dest('announcement', 1, '/announcement'),
  _Dest('forum', 2, '/forum'),
  _Dest('account', 3, '/account'),
  _Dest('admin', 4, '/admin'),
];

void main() {
  group('shell home resolution', () {
    test('falls back to chat for admin and invalid home values', () {
      expect(
        tfShellHomeBranch(
          const TfShellConfig(home: 'admin'),
          announcementEnabled: true,
          forumEnabled: true,
        ),
        'chat',
      );
      expect(
        tfShellHomeBranch(
          const TfShellConfig(home: 'bogus'),
          announcementEnabled: true,
          forumEnabled: true,
        ),
        'chat',
      );
    });

    test('disabled feature targets fall back to chat', () {
      expect(
        tfShellHomeBranch(
          const TfShellConfig(home: 'announcement'),
          announcementEnabled: false,
          forumEnabled: true,
        ),
        'chat',
      );
      expect(
        tfShellHomeBranch(
          const TfShellConfig(home: 'forum'),
          announcementEnabled: true,
          forumEnabled: false,
        ),
        'chat',
      );
    });

    test('enabled targets resolve to their branch and route', () {
      const forum = TfShellConfig(home: 'forum');
      expect(
        tfShellHomeBranch(
          forum,
          announcementEnabled: true,
          forumEnabled: true,
        ),
        'forum',
      );
      expect(
        tfShellHomeRoute(
          forum,
          announcementEnabled: true,
          forumEnabled: true,
        ),
        '/forum',
      );
      expect(tfShellHomeRoute('announcement'), '/announcement');
      expect(tfShellHomeRoute('account'), '/account');
      expect(tfShellHomeRoute('chat'), '/chat');
      expect(tfShellHomeRoute('admin'), '/chat');
    });
  });

  group('shell nav ordering and filtering', () {
    test('layout order maps display index to fixed branch index', () {
      const nav = TfNavConfig(
        order: ['forum', 'chat', 'announcement', 'account', 'admin'],
      );
      final ordered = tfOrderShellNav<_Dest>(
        _visibleDefault,
        nav,
        branchName: (d) => d.name,
      );
      expect(ordered.map((d) => d.name).toList(), [
        'forum',
        'chat',
        'announcement',
        'account',
        'admin',
      ]);
      expect(ordered.map((d) => d.branchIndex).toList(), [2, 0, 1, 3, 4]);
      // Display position 0 must still navigate to branch 2 (forum).
      expect(ordered[0].branchIndex, 2);
      expect(ordered[0].route, '/forum');
    });

    test('hidden branches are removed after visibility filtering', () {
      const nav = TfNavConfig(
        order: ['chat', 'announcement', 'forum', 'account', 'admin'],
        hidden: ['announcement', 'admin'],
      );
      final ordered = tfOrderShellNav<_Dest>(
        _visibleDefault,
        nav,
        branchName: (d) => d.name,
      );
      expect(ordered.map((d) => d.name).toList(), ['chat', 'forum', 'account']);
      expect(ordered.map((d) => d.branchIndex).toList(), [0, 2, 3]);
    });

    test('visible branches missing from order are appended in default order', () {
      final ordered = tfOrderShellNav<_Dest>(
        _visibleDefault,
        const TfNavConfig(order: ['forum']),
        branchName: (d) => d.name,
      );
      expect(ordered.map((d) => d.name).toList(), [
        'forum',
        'chat',
        'announcement',
        'account',
        'admin',
      ]);
    });

    test('missing branches stay hidden when not visible in the input', () {
      const visible = [
        _Dest('chat', 0, '/chat'),
        _Dest('forum', 2, '/forum'),
      ];
      final ordered = tfOrderShellNav<_Dest>(
        visible,
        const TfNavConfig(order: ['forum', 'chat']),
        branchName: (d) => d.name,
      );
      expect(ordered.map((d) => d.name).toList(), ['forum', 'chat']);
    });

    test('compact always hides admin and never appends it back', () {
      const nav = TfNavConfig(
        order: ['admin', 'forum', 'chat', 'announcement', 'account'],
      );
      final ordered = tfOrderShellNav<_Dest>(
        _visibleDefault,
        nav,
        branchName: (d) => d.name,
        compact: true,
      );
      expect(ordered.map((d) => d.name).toList(), [
        'forum',
        'chat',
        'announcement',
        'account',
      ]);
      expect(ordered.any((d) => d.name == 'admin'), isFalse);
    });

    test('visibility and admin permission filtering happens before ordering', () {
      const visible = [
        _Dest('chat', 0, '/chat'),
        _Dest('account', 3, '/account'),
      ];
      final ordered = tfOrderShellNav<_Dest>(
        visible,
        const TfNavConfig(order: ['forum', 'account', 'chat']),
        branchName: (d) => d.name,
      );
      // forum is not visible (disabled), so it must not be added.
      expect(ordered.map((d) => d.name).toList(), ['account', 'chat']);
    });
  });

  group('mapping helpers', () {
    test('label_mode maps to NavigationBar label behavior', () {
      expect(
        tfNavigationBarLabelBehavior('always'),
        NavigationDestinationLabelBehavior.alwaysShow,
      );
      expect(
        tfNavigationBarLabelBehavior('selected'),
        NavigationDestinationLabelBehavior.onlyShowSelected,
      );
      expect(
        tfNavigationBarLabelBehavior('never'),
        NavigationDestinationLabelBehavior.alwaysHide,
      );
      expect(
        tfNavigationBarLabelBehavior('invalid'),
        NavigationDestinationLabelBehavior.onlyShowSelected,
      );
    });

    test('label_mode maps to NavigationRail label type', () {
      expect(tfNavigationRailLabelType('always'), NavigationRailLabelType.all);
      expect(
        tfNavigationRailLabelType('selected'),
        NavigationRailLabelType.selected,
      );
      expect(tfNavigationRailLabelType('never'), NavigationRailLabelType.none);
      expect(
        tfNavigationRailLabelType('invalid'),
        NavigationRailLabelType.selected,
      );
    });

    test('app bar effective items respect hidden_items and order', () {
      const config = TfAppBarConfig(
        items: ['title', 'search', 'brand', 'account'],
        hiddenItems: ['brand'],
      );
      expect(config.effectiveItems, ['title', 'search', 'account']);
      expect(tfEffectiveShellAppBarItems(config), ['title', 'search', 'account']);
    });

    test('compact width helper follows the 600px contract', () {
      expect(tfIsCompactShellWidth(599.9), isTrue);
      expect(tfIsCompactShellWidth(600), isFalse);
      expect(tfIsCompactShellWidth(900), isFalse);
    });

    test('app bar metric helpers clamp and map values', () {
      expect(tfShellAppBarHeight('compact'), 48);
      expect(tfShellAppBarHeight('normal'), 56);
      expect(tfShellAppBarHeight('tall'), 72);
      expect(tfShellAppBarOpacityAlpha(50), 0.5);
      expect(tfShellAppBarOpacityAlpha(0), 0.2);
      expect(tfShellAppBarOpacityAlpha(150), 1.0);
      expect(tfShellAppBarBlurSigma(20), 20);
      expect(tfShellAppBarBlurSigma(-1), 0);
      expect(tfShellAppBarBlurSigma(50), 36);
    });
  });

  group('router redirect helpers', () {
    test('compact admin paths redirect to the resolved home route', () {
      expect(
        AppRoutes.compactAdminRedirect(
          path: '/admin',
          width: 599,
          homeRoute: '/forum',
        ),
        '/forum',
      );
      expect(
        AppRoutes.compactAdminRedirect(
          path: '/admin/tickets',
          width: 400,
          homeRoute: '/account',
        ),
        '/account',
      );
    });

    test('compact admin guard skips non-admin, wide and unknown widths', () {
      expect(
        AppRoutes.compactAdminRedirect(
          path: '/chat',
          width: 400,
          homeRoute: '/forum',
        ),
        isNull,
      );
      expect(
        AppRoutes.compactAdminRedirect(
          path: '/admin',
          width: 600,
          homeRoute: '/forum',
        ),
        isNull,
      );
      expect(
        AppRoutes.compactAdminRedirect(
          path: '/admin',
          width: null,
          homeRoute: '/forum',
        ),
        isNull,
      );
    });
  });
}
