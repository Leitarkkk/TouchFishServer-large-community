import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:touchfish_client/constants/app_constants.dart';
import 'package:touchfish_client/l10n/app_localizations.dart';
import 'package:touchfish_client/models/layout_config.dart';
import 'package:touchfish_client/models/settings_service.dart';
import 'package:touchfish_client/models/user_profile.dart';
import 'package:touchfish_client/routes/app_routes.dart';
import 'package:touchfish_client/screens/account_screen.dart';
import 'package:touchfish_client/services/lock_service.dart';
import 'package:touchfish_client/widgets/account/signature_editor.dart';
import 'package:touchfish_client/widgets/layout/block_registry.dart';
import 'package:touchfish_client/widgets/layout/blocks/account_blocks.dart';
import 'package:touchfish_client/widgets/layout/page_layout_renderer.dart';

const _scope = TfLayoutBlockContext(
  page: 'account',
  size: TfLayoutSize.compact,
  config: TfLayoutConfig.builtIn,
);

final _l10n = lookupAppLocalizations(const Locale('en'));

UserProfile _user({String stat = 'user', String? sign}) => UserProfile(
  uid: '1',
  username: 'alice',
  email: 'alice@example.com',
  stat: stat,
  createTime: '0',
  personalSign: sign,
);

Widget _harness(Widget child) => MaterialApp(
  locale: const Locale('en'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

TfLayoutBlock _settingsBlock({Map<String, dynamic> params = const {}}) =>
    TfLayoutBlock(id: 'settings', type: 'settings_entries', params: params);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SettingsService.instance.debugReset();
    LockService.resetForTest();
    TfLayoutBlockRegistry.resetForTest();
    registerAccountLayoutBlocks();
  });

  tearDown(() {
    TfLayoutBlockRegistry.resetForTest();
    LockService.resetForTest();
  });

  group('registration', () {
    test('registers all account block builders', () {
      expect(TfLayoutBlockRegistry.builderFor('profile_card'), isNotNull);
      expect(TfLayoutBlockRegistry.builderFor('quick_actions'), isNotNull);
      expect(TfLayoutBlockRegistry.builderFor('settings_entries'), isNotNull);
      expect(TfLayoutBlockRegistry.builderFor('about_card'), isNotNull);
      expect(TfLayoutBlockRegistry.builderFor('invite_card'), isNotNull);
      expect(TfLayoutBlockRegistry.builderFor('custom_note'), isNotNull);
    });

    testWidgets('registry builds account blocks through TfPageLayoutRenderer', (
      tester,
    ) async {
      final config = TfLayoutConfig.fromJson({
        'pages': {
          'account': {
            'compact': {
              'slots': {
                'header': [
                  {'id': 'p', 'type': 'profile_card', 'variant': 'compact'},
                ],
                'main': [
                  {'id': 's', 'type': 'settings_entries'},
                ],
              },
            },
          },
        },
      });
      await tester.pumpWidget(
        _harness(
          TfPageLayoutRenderer(
            page: 'account',
            size: TfLayoutSize.compact,
            config: config,
            fallbackBuilder: (_) => const Text('legacy-fallback'),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('legacy-fallback'), findsNothing);
      expect(find.byKey(const ValueKey('tf-block-p')), findsOneWidget);
      expect(find.byKey(const ValueKey('tf-block-s')), findsOneWidget);
      expect(find.byType(SettingsEntriesBlock), findsOneWidget);
      expect(
        find.byKey(const ValueKey('tf-account-entry-update_profile')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('settings_entries ordering', () {
    test('default order contains all entries and hides admin for members', () {
      final keys = tfResolveAccountEntryKeys();
      expect(keys, [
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
        'notifications',
      ]);
      expect(keys, isNot(contains('admin')));
      expect(keys.toSet().length, keys.length);
    });

    test('admin entry appears before notifications for admins', () {
      final keys = tfResolveAccountEntryKeys(hasAdminAccess: true);
      expect(keys, contains('admin'));
      expect(keys.indexOf('admin'), lessThan(keys.indexOf('notifications')));
      expect(keys.length, 12);
    });

    test(
      'order moves listed keys first and appends remaining default order',
      () {
        final keys = tfResolveAccountEntryKeys(
          order: const ['notifications', 'storage', 'unknown', 'notifications'],
          hasAdminAccess: true,
        );
        expect(keys.take(2).toList(), ['notifications', 'storage']);
        expect(keys.toSet().length, keys.length);
        expect(keys, containsAll(kTfAccountDefaultEntryOrder));
      },
    );

    test('hidden filters non-locked entries only', () {
      final keys = tfResolveAccountEntryKeys(
        hidden: const ['my_reports', 'notifications', 'admin', 'unknown'],
        hasAdminAccess: true,
      );
      expect(keys, isNot(contains('my_reports')));
      expect(keys, isNot(contains('notifications')));
      expect(keys, isNot(contains('admin')));
      expect(keys, contains('storage'));
    });

    test('locked security entries are always present despite hidden/order', () {
      final hiddenKeys = tfResolveAccountEntryKeys(
        hidden: kTfAccountLockedEntryKeys,
      );
      for (final key in kTfAccountLockedEntryKeys) {
        expect(hiddenKeys, contains(key), reason: key);
      }

      final orderedKeys = tfResolveAccountEntryKeys(
        order: const ['storage'],
        hidden: kTfAccountLockedEntryKeys,
      );
      expect(orderedKeys.first, 'storage');
      for (final key in kTfAccountLockedEntryKeys) {
        expect(orderedKeys, contains(key), reason: key);
      }
      expect(orderedKeys.toSet().length, orderedKeys.length);
    });
  });

  group('settings_entries model', () {
    test('builds localized entries with icons, badges and subtitles', () {
      final entries = tfBuildAccountEntries(
        l10n: _l10n,
        hasAdminAccess: true,
        lockEnabled: true,
        ticketUnread: 3,
        notificationUnread: 120,
      );
      final byKey = {for (final entry in entries) entry.key: entry};
      expect(entries.map((e) => e.key).toList().first, 'update_profile');
      expect(byKey['update_profile']!.label, _l10n.accountUpdateYourProfile);
      expect(byKey['app_settings']!.label, _l10n.accountAppSettings);
      expect(byKey['my_reports']!.label, _l10n.reportMine);
      expect(byKey['feedback']!.label, _l10n.ticketFeedback);
      expect(byKey['feedback']!.subtitle, _l10n.ticketUnreadReplies(3));
      expect(byKey['change_password']!.label, _l10n.changePasswordTitle);
      expect(byKey['session_devices']!.label, _l10n.accountSessionDevices);
      expect(byKey['lock_now']!.label, _l10n.accountLockNow);
      expect(byKey['storage']!.label, _l10n.storageTitle);
      expect(byKey['sticker_market']!.label, _l10n.stickerMarketTitle);
      expect(byKey['my_stickers']!.label, _l10n.stickerMyPacks);
      expect(byKey['admin']!.label, _l10n.navAdmin);
      expect(byKey['notifications']!.label, _l10n.accountNotifications);
      expect(byKey['notifications']!.badgeCount, 120);
      expect(byKey['notifications']!.dividerBefore, isTrue);
      expect(byKey['lock_now']!.enabled, isTrue);
      for (final key in kTfAccountLockedEntryKeys) {
        expect(byKey[key]!.locked, isTrue, reason: key);
      }
      for (final entry in entries) {
        expect(entry.icon, isNotNull, reason: entry.key);
      }
    });

    test('honors lock state, unread zero and non-admin visibility', () {
      final entries = tfBuildAccountEntries(
        l10n: _l10n,
        hidden: const ['change_password', 'session_devices'],
      );
      final byKey = {for (final entry in entries) entry.key: entry};
      expect(byKey['lock_now']!.enabled, isFalse);
      expect(byKey['feedback']!.subtitle, isNull);
      expect(byKey['notifications']!.badgeCount, 0);
      expect(byKey.containsKey('admin'), isFalse);
      for (final key in kTfAccountLockedEntryKeys) {
        expect(byKey.containsKey(key), isTrue, reason: key);
      }
    });

    test('applies params order and hidden lists', () {
      final entries = tfBuildAccountEntries(
        l10n: _l10n,
        order: const ['my_stickers', 'app_settings'],
        hidden: const ['storage', 'notifications'],
        hasAdminAccess: false,
      );
      expect(entries.take(2).map((e) => e.key).toList(), [
        'my_stickers',
        'app_settings',
      ]);
      final keys = entries.map((e) => e.key).toList();
      expect(keys, isNot(contains('storage')));
      expect(keys, isNot(contains('notifications')));
      expect(keys, containsAll(kTfAccountLockedEntryKeys));
    });
  });

  group('profile_card', () {
    testWidgets('renders all variants with injected user data', (tester) async {
      final user = _user(stat: 'root', sign: 'hello sign');
      for (final variant in const ['banner', 'compact', 'centered']) {
        await tester.pumpWidget(
          _harness(
            ProfileCardBlock(
              block: TfLayoutBlock(
                id: 'p',
                type: 'profile_card',
                variant: variant,
              ),
              scope: _scope,
              user: user,
            ),
          ),
        );
        await tester.pump();
        expect(
          find.byKey(ValueKey('tf-profile-card-$variant')),
          findsOneWidget,
          reason: variant,
        );
        expect(find.text('alice'), findsOneWidget, reason: variant);
        expect(find.text('@alice'), findsOneWidget, reason: variant);
        expect(find.text('root'), findsOneWidget, reason: variant);
        expect(
          find.byIcon(Icons.shield_rounded),
          findsOneWidget,
          reason: variant,
        );
        expect(
          find.byType(SignatureEditorWidget),
          findsOneWidget,
          reason: variant,
        );
        expect(find.text('hello sign'), findsOneWidget, reason: variant);
        expect(tester.takeException(), isNull, reason: variant);
      }
    });

    testWidgets('maps root, admin, banned and default role badges', (
      tester,
    ) async {
      const cases = {
        'root': Icons.shield_rounded,
        'admin': Icons.admin_panel_settings_rounded,
        'banned': Icons.block_rounded,
        'user': Icons.person_rounded,
      };
      for (final entry in cases.entries) {
        final stat = entry.key;
        await tester.pumpWidget(
          _harness(TfAccountRoleBadge(user: _user(stat: stat))),
        );
        expect(find.byKey(ValueKey('tf-role-badge-$stat')), findsOneWidget);
        expect(find.text(stat), findsOneWidget);
        expect(find.byIcon(entry.value), findsOneWidget, reason: stat);
      }
    });
  });

  group('quick_actions', () {
    testWidgets('renders quick buttons and existing service widgets', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          QuickActionsBlock(
            block: const TfLayoutBlock(id: 'q', type: 'quick_actions'),
            scope: _scope,
            serverSelectorOverride: const Text('server-selector-stub'),
            inboxOverride: const Text('inbox-stub'),
            friendsOverride: const Text('friends-stub'),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('tf-quick-actions')), findsOneWidget);
      expect(find.text(_l10n.accountEditProfile), findsOneWidget);
      expect(find.text(_l10n.accountSettings), findsOneWidget);
      expect(find.text('server-selector-stub'), findsOneWidget);
      expect(find.text('inbox-stub'), findsOneWidget);
      expect(find.text('friends-stub'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('about_card', () {
    testWidgets('renders app info and about/debug rows', (tester) async {
      await tester.pumpWidget(
        _harness(
          const AboutCardBlock(
            block: TfLayoutBlock(id: 'a', type: 'about_card'),
            scope: _scope,
          ),
        ),
      );
      expect(find.byKey(const ValueKey('tf-about-card')), findsOneWidget);
      expect(find.text(AppConstants.appName), findsOneWidget);
      expect(
        find.text(
          _l10n.aboutVersionInfo(
            AppConstants.defaultVersion,
            AppConstants.defaultBuildNumber,
          ),
        ),
        findsOneWidget,
      );
      expect(find.text(_l10n.accountAbout), findsOneWidget);
      expect(find.text(_l10n.accountDebugOptions), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('settings_entries widget', () {
    testWidgets('renders rows, labels, locked entries and badges', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          SettingsEntriesBlock(
            block: _settingsBlock(),
            scope: _scope,
            user: _user(stat: 'admin'),
            ticketUnreadOverride: 2,
            notificationUnreadOverride: 7,
            lockEnabledOverride: true,
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey('tf-account-entry-update_profile')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('tf-account-entry-notifications')),
        findsOneWidget,
      );
      expect(find.text(_l10n.accountUpdateYourProfile), findsOneWidget);
      expect(find.text(_l10n.changePasswordTitle), findsOneWidget);
      expect(find.text(_l10n.accountSessionDevices), findsOneWidget);
      expect(find.text(_l10n.navAdmin), findsOneWidget);
      expect(find.text(_l10n.ticketUnreadReplies(2)), findsOneWidget);
      expect(find.text('7'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('hides admin for members and keeps locked entries on hidden', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          SettingsEntriesBlock(
            block: _settingsBlock(
              params: const {
                'hidden': [
                  'storage',
                  'change_password',
                  'session_devices',
                  'notifications',
                ],
              },
            ),
            scope: _scope,
            user: _user(stat: 'user'),
          ),
        ),
      );
      expect(
        find.byKey(const ValueKey('tf-account-entry-admin')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('tf-account-entry-storage')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('tf-account-entry-notifications')),
        findsNothing,
      );
      for (final key in kTfAccountLockedEntryKeys) {
        expect(
          find.byKey(ValueKey('tf-account-entry-$key')),
          findsOneWidget,
          reason: key,
        );
      }
    });

    testWidgets('update profile row navigates to profile edit route', (
      tester,
    ) async {
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => Scaffold(
              body: SingleChildScrollView(
                child: SettingsEntriesBlock(
                  block: _settingsBlock(),
                  scope: _scope,
                  user: _user(),
                  ticketUnreadOverride: 0,
                  notificationUnreadOverride: 0,
                  lockEnabledOverride: false,
                ),
              ),
            ),
          ),
          GoRoute(
            path: AppRoutes.profileEdit,
            builder: (context, state) =>
                const Scaffold(body: Text('profile-edit-page')),
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp.router(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          routerConfig: router,
        ),
      );
      await tester.tap(
        find.byKey(const ValueKey('tf-account-entry-update_profile')),
      );
      await tester.pumpAndSettle();
      expect(find.text('profile-edit-page'), findsOneWidget);
    });
  });

  testWidgets('account screen keeps unauthorized fallback', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: AccountScreen(),
      ),
    );
    expect(find.text(_l10n.accountCreateAccount), findsOneWidget);
    expect(find.text(_l10n.accountLogin), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
