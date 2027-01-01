import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:touchfish_client/models/layout_config.dart';
import 'package:touchfish_client/services/api/tf_api_client.dart';
import 'package:touchfish_client/services/auth_state.dart';
import 'package:touchfish_client/services/layout_compat_service.dart';
import 'package:touchfish_client/services/layout_config_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LayoutCompatService.instance.resetForTest();
  });

  tearDown(() {
    LayoutCompatService.instance.resetForTest();
  });

  test('persists tri-state display mode per community across reloads', () async {
    const siteA = 'https://a.example:443';
    const siteB = 'https://b.example:443';
    const siteC = 'https://c.example:443';

    final compat = LayoutCompatService.instance;
    await compat.init();
    expect(compat.modeFor(siteA), TfCommunityDisplayMode.auto);
    expect(compat.isCompatActiveFor(siteA), isFalse);

    await compat.setMode(siteA, TfCommunityDisplayMode.compat);
    await compat.setMode(siteB, TfCommunityDisplayMode.site);

    expect(compat.modeFor(siteA), TfCommunityDisplayMode.compat);
    expect(compat.modeFor(siteB), TfCommunityDisplayMode.site);
    expect(compat.modeFor(siteC), TfCommunityDisplayMode.auto);
    expect(compat.isCompatActiveFor(siteA), isTrue);
    expect(compat.isCompatActiveFor(siteB), isFalse);
    expect(compat.isCompatActiveFor(siteC), isFalse);

    final prefs = await SharedPreferences.getInstance();
    final saved = jsonDecode(prefs.getString(kLayoutDisplayModePrefsKey)!)
        as Map<String, dynamic>;
    expect(saved[siteA], 'compat');
    expect(saved[siteB], 'site');

    // Simulate reload after account change / restart.
    compat.resetForTest();
    await compat.init();
    expect(compat.modeFor(siteA), TfCommunityDisplayMode.compat);
    expect(compat.modeFor(siteB), TfCommunityDisplayMode.site);
    expect(compat.modeFor(siteC), TfCommunityDisplayMode.auto);
  });

  test('corrupted persisted prefs safely fall back to auto mode', () async {
    SharedPreferences.setMockInitialValues({
      kLayoutDisplayModePrefsKey: '{not valid json',
    });
    final compat = LayoutCompatService.instance;
    await compat.init();
    expect(compat.initialized, isTrue);
    expect(compat.modeFor('https://a.example:443'), TfCommunityDisplayMode.auto);
  });

  test('persisted display mode survives session clear and layout reset', () async {
    const site = 'https://persist.example:443';
    final compat = LayoutCompatService.instance;
    await compat.init();
    await compat.setMode(site, TfCommunityDisplayMode.compat);

    compat.clearSessionOverrides();
    LayoutConfigService.instance.clearToBuiltIn();

    expect(compat.modeFor(site), TfCommunityDisplayMode.compat);
    expect(compat.isCompatActiveFor(site), isTrue);
  });

  test('session choices apply only in auto mode and can be cleared', () async {
    const autoSite = 'https://auto.example:443';
    const siteForced = 'https://site.example:443';
    const compatForced = 'https://compat.example:443';

    final compat = LayoutCompatService.instance;
    await compat.init();
    await compat.setMode(siteForced, TfCommunityDisplayMode.site);
    await compat.setMode(compatForced, TfCommunityDisplayMode.compat);

    compat.setSessionChoice(autoSite, useCompat: true);
    compat.setSessionChoice(siteForced, useCompat: true);
    compat.setSessionChoice(compatForced, useCompat: false);

    expect(compat.isCompatActiveFor(autoSite), isTrue);
    expect(compat.isCompatActiveFor(siteForced), isFalse);
    expect(compat.isCompatActiveFor(compatForced), isTrue);

    compat.clearSessionOverrides();
    expect(compat.isCompatActiveFor(autoSite), isFalse);
    expect(compat.isCompatActiveFor(compatForced), isTrue);
  });

  test('prompt dedup tracks community key and layout version pairs', () {
    const siteA = 'https://a.example:443';
    const siteB = 'https://b.example:443';
    final compat = LayoutCompatService.instance;

    expect(compat.hasPrompted(siteA, 1), isFalse);
    compat.markPrompted(siteA, 1);

    expect(compat.hasPrompted(siteA, 1), isTrue);
    expect(compat.hasPrompted(siteA, 2), isFalse);
    expect(compat.hasPrompted(siteB, 1), isFalse);
  });

  test(
    'tfBuildCompatLayoutConfig preserves styling/nav/home and strips pages/appBar mode',
    () {
      final raw = TfLayoutConfig.fromJson({
        'schema': 1,
        'shell': {
          'home': 'forum',
          'nav': {
            'order': ['forum', 'chat', 'announcement', 'account', 'admin'],
            'hidden': ['announcement'],
            'compact_style': 'bar',
            'label_mode': 'always',
            'expanded_style': 'drawer',
          },
          'app_bar': {
            'mode': 'hidden',
            'height': 'tall',
            'opacity': 65,
            'blur': 20,
            'border': false,
            'items': ['title', 'account'],
            'hidden_items': ['search'],
          },
        },
        'background': {
          'image_url': 'https://cdn.example/bg.png',
          'fit': 'contain',
          'dim': 30,
          'blur': 8,
          'scale': 120,
        },
        'styles': [
          {
            'id': 'glass',
            'name': 'Glass',
            'bg': '#112233',
            'accent': '#445566',
            'opacity': 70,
            'blur': 12,
            'radius': 16,
            'shadow': 'soft',
          },
        ],
        'icons': {'nav.chat': 'https://cdn.example/chat.png'},
        'pages': {
          'forum': {
            'expanded': {
              'slots': {
                'main': [
                  {'id': 'feed-1', 'type': 'forum_feed', 'span': 12},
                ],
              },
            },
          },
        },
      });

      final compatConfig = tfBuildCompatLayoutConfig(raw);

      expect(compatConfig.schema, raw.schema);
      expect(compatConfig.background.toJson(), raw.background.toJson());
      expect(
        compatConfig.styles.map((s) => s.toJson()).toList(),
        raw.styles.map((s) => s.toJson()).toList(),
      );
      expect(compatConfig.icons, raw.icons);
      expect(compatConfig.shell.home, 'forum');
      expect(compatConfig.shell.nav.toJson(), raw.shell.nav.toJson());

      // AppBar mode forced to pinned; other fields preserved.
      expect(compatConfig.shell.appBar.mode, 'pinned');
      expect(compatConfig.shell.appBar.height, 'tall');
      expect(compatConfig.shell.appBar.opacity, 65);
      expect(compatConfig.shell.appBar.blur, 20);
      expect(compatConfig.shell.appBar.border, isFalse);
      expect(compatConfig.shell.appBar.items, ['title', 'account']);
      expect(compatConfig.shell.appBar.hiddenItems, ['search']);

      // Custom pages stripped so built-in layout is used.
      expect(compatConfig.pages, isEmpty);
      expect(compatConfig.pageLayout('forum', TfLayoutSize.expanded), isNull);
    },
  );

  test(
    'resolveEffectiveConfig applies compat transformation only when active',
    () async {
      const site = 'https://resolve.example:443';
      final raw = TfLayoutConfig.fromJson({
        'shell': {
          'app_bar': {'mode': 'floating'},
        },
      });

      final compat = LayoutCompatService.instance;
      await compat.init();
      expect(
        identical(compat.resolveEffectiveConfig(raw, communityKey: site), raw),
        isTrue,
      );

      await compat.setMode(site, TfCommunityDisplayMode.compat);
      final effective = compat.resolveEffectiveConfig(raw, communityKey: site);
      expect(effective.shell.appBar.mode, 'pinned');
      expect(effective.pages, isEmpty);
    },
  );

  test(
    'tfExtractMessagePanelBlock extracts message_panel from chat_detail main slot',
    () {
      final raw = TfLayoutConfig.fromJson({
        'pages': {
          'chat_detail': {
            'compact': {
              'slots': {
                'main': [
                  {
                    'id': 'msg-1',
                    'type': 'message_panel',
                    'variant': 'flat',
                    'style': 'bubble',
                  },
                ],
              },
            },
          },
        },
      });

      final compactBlock = tfExtractMessagePanelBlock(raw, TfLayoutSize.compact);
      expect(compactBlock, isNotNull);
      expect(compactBlock!.type, 'message_panel');
      expect(compactBlock.id, 'msg-1');

      // Medium falls back to compact for chat_detail.
      final mediumBlock = tfExtractMessagePanelBlock(raw, TfLayoutSize.medium);
      expect(mediumBlock, isNotNull);
      expect(mediumBlock!.id, 'msg-1');

      expect(
        tfExtractMessagePanelBlock(TfLayoutConfig.builtIn, TfLayoutSize.compact),
        isNull,
      );
    },
  );

  test(
    'draft preview switches config via injected loader and clears on disable/reset/switch',
    () async {
      final service = LayoutConfigService(
        cacheKey: 'draft_test_cache',
        fetcher: (_) async => const TfClientLayoutResponse(),
      );
      await service.init();
      expect(service.draftPreviewEnabled, isFalse);
      expect(service.draftConfig, isNull);
      expect(service.publishedConfig.shell.home, 'chat');
      expect(service.config.shell.home, 'chat');

      final enabled = await service.enableDraftPreview(
        loader: () async => {
          'schema': 1,
          'shell': {'home': 'forum'},
        },
      );
      expect(enabled, isTrue);
      expect(service.draftPreviewEnabled, isTrue);
      expect(service.draftConfig, isNotNull);
      expect(service.config.shell.home, 'forum');
      expect(service.publishedConfig.shell.home, 'chat');

      service.disableDraftPreview();
      expect(service.draftPreviewEnabled, isFalse);
      expect(service.draftConfig, isNull);
      expect(service.config.shell.home, 'chat');

      // Empty or null draft keeps preview disabled without throwing.
      expect(await service.enableDraftPreview(loader: () async => null), isFalse);
      expect(await service.enableDraftPreview(loader: () async => {}), isFalse);
      expect(
        await service.enableDraftPreview(
          loader: () async => throw Exception('boom'),
        ),
        isFalse,
      );
      expect(service.draftPreviewEnabled, isFalse);

      // clearToBuiltIn clears draft preview.
      await service.enableDraftPreview(
        loader: () async => {
          'shell': {'home': 'account'},
        },
      );
      expect(service.draftPreviewEnabled, isTrue);
      service.clearToBuiltIn();
      expect(service.draftPreviewEnabled, isFalse);
      expect(service.draftConfig, isNull);

      // switchServer clears draft preview.
      await service.enableDraftPreview(
        loader: () async => {
          'shell': {'home': 'forum'},
        },
      );
      expect(service.draftPreviewEnabled, isTrue);
      await service.switchServer();
      expect(service.draftPreviewEnabled, isFalse);
      expect(service.draftConfig, isNull);
    },
  );

  test(
    'default draft preview loader refuses non-root or logged-out users',
    () async {
      // AuthState has no logged-in root user in test environment.
      expect(AuthState.instance.currentUser?.isRoot, isNot(isTrue));
      final service = LayoutConfigService(
        cacheKey: 'draft_gate_cache',
        fetcher: (_) async => const TfClientLayoutResponse(),
      );
      final enabled = await service.enableDraftPreview();
      expect(enabled, isFalse);
      expect(service.draftPreviewEnabled, isFalse);
      expect(service.draftConfig, isNull);
    },
  );
}
