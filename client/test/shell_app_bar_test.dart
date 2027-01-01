import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:touchfish_client/models/layout_config.dart';
import 'package:touchfish_client/widgets/layout/tf_shell_app_bar.dart';

Future<void> _pumpBar(
  WidgetTester tester,
  TfAppBarConfig config, {
  String title = 'Chat',
  VoidCallback? onBrandTap,
  VoidCallback? onSearchTap,
  VoidCallback? onAccountTap,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            TFShellAppBar(
              config: config,
              title: title,
              onBrandTap: onBrandTap,
              onSearchTap: onSearchTap,
              onAccountTap: onAccountTap,
            ),
            const Expanded(child: SizedBox.shrink()),
          ],
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('hidden mode renders nothing', (tester) async {
    await _pumpBar(tester, const TfAppBarConfig(mode: 'hidden'));
    expect(find.byKey(TFShellAppBar.surfaceKey), findsNothing);
    expect(find.text('Chat'), findsNothing);
    expect(find.byType(BackdropFilter), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('pinned, static and floating modes compose', (tester) async {
    for (final mode in ['pinned', 'static', 'floating']) {
      await _pumpBar(tester, TfAppBarConfig(mode: mode, blur: 0));
      expect(find.byKey(TFShellAppBar.surfaceKey), findsOneWidget);
      expect(find.text('Chat'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('items keep config order and hidden_items are filtered', (
    tester,
  ) async {
    await _pumpBar(
      tester,
      const TfAppBarConfig(
        blur: 0,
        items: ['title', 'search', 'brand', 'account'],
        hiddenItems: ['brand'],
      ),
    );

    expect(find.byKey(const ValueKey('tf-shell-appbar-item-brand')), findsNothing);
    final title = find.byKey(const ValueKey('tf-shell-appbar-item-title'));
    final search = find.byKey(const ValueKey('tf-shell-appbar-item-search'));
    final account = find.byKey(const ValueKey('tf-shell-appbar-item-account'));
    expect(title, findsOneWidget);
    expect(search, findsOneWidget);
    expect(account, findsOneWidget);

    expect(tester.getCenter(title).dx, lessThan(tester.getCenter(search).dx));
    expect(tester.getCenter(search).dx, lessThan(tester.getCenter(account).dx));
  });

  testWidgets('custom item order changes rendered positions', (tester) async {
    await _pumpBar(
      tester,
      const TfAppBarConfig(blur: 0, items: ['account', 'title', 'search']),
    );
    final account = find.byKey(const ValueKey('tf-shell-appbar-item-account'));
    final title = find.byKey(const ValueKey('tf-shell-appbar-item-title'));
    final search = find.byKey(const ValueKey('tf-shell-appbar-item-search'));
    expect(tester.getCenter(account).dx, lessThan(tester.getCenter(title).dx));
    expect(tester.getCenter(title).dx, lessThan(tester.getCenter(search).dx));
  });

  testWidgets('title, search and account interactions are available', (
    tester,
  ) async {
    var brandTapped = 0;
    var searchTapped = 0;
    var accountTapped = 0;
    await _pumpBar(
      tester,
      const TfAppBarConfig(blur: 0),
      title: 'Forum',
      onBrandTap: () => brandTapped++,
      onSearchTap: () => searchTapped++,
      onAccountTap: () => accountTapped++,
    );

    expect(find.text('Forum'), findsOneWidget);
    expect(find.byIcon(Icons.search), findsOneWidget);
    expect(find.byIcon(Icons.account_circle_outlined), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('tf-shell-appbar-item-brand')));
    await tester.tap(find.byKey(const ValueKey('tf-shell-appbar-item-search')));
    await tester.tap(find.byKey(const ValueKey('tf-shell-appbar-item-account')));
    expect(brandTapped, 1);
    expect(searchTapped, 1);
    expect(accountTapped, 1);
  });

  testWidgets('default search/account actions do not throw without a router', (
    tester,
  ) async {
    await _pumpBar(tester, const TfAppBarConfig(blur: 0));
    await tester.tap(find.byKey(const ValueKey('tf-shell-appbar-item-search')));
    await tester.tap(find.byKey(const ValueKey('tf-shell-appbar-item-account')));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('blur controls BackdropFilter presence', (tester) async {
    await _pumpBar(tester, const TfAppBarConfig(blur: 0));
    expect(
      find.descendant(
        of: find.byType(TFShellAppBar),
        matching: find.byType(BackdropFilter),
      ),
      findsNothing,
    );

    await _pumpBar(tester, const TfAppBarConfig(blur: 20));
    expect(
      find.descendant(
        of: find.byType(TFShellAppBar),
        matching: find.byType(BackdropFilter),
      ),
      findsOneWidget,
    );
  });

  testWidgets('opacity maps to tint alpha', (tester) async {
    await _pumpBar(tester, const TfAppBarConfig(blur: 0, opacity: 50));
    final box = tester.widget<DecoratedBox>(
      find.byKey(TFShellAppBar.surfaceKey),
    );
    final decoration = box.decoration as BoxDecoration;
    final context = tester.element(find.byType(TFShellAppBar));
    final expected = Theme.of(
      context,
    ).colorScheme.surface.withValues(alpha: 0.5);
    expect(decoration.color, expected);
  });

  testWidgets('height variants map to logical heights', (tester) async {
    const expected = {'compact': 48.0, 'normal': 56.0, 'tall': 72.0};
    for (final entry in expected.entries) {
      await _pumpBar(
        tester,
        TfAppBarConfig(height: entry.key, blur: 0),
      );
      final size = tester.getSize(find.byKey(TFShellAppBar.surfaceKey));
      expect(size.height, entry.value, reason: entry.key);
    }
  });

  testWidgets('border flag toggles surface border', (tester) async {
    await _pumpBar(tester, const TfAppBarConfig(blur: 0, border: true));
    var decoration =
        tester
                .widget<DecoratedBox>(find.byKey(TFShellAppBar.surfaceKey))
                .decoration
            as BoxDecoration;
    expect(decoration.border, isNotNull);

    await _pumpBar(tester, const TfAppBarConfig(blur: 0, border: false));
    decoration =
        tester
                .widget<DecoratedBox>(find.byKey(TFShellAppBar.surfaceKey))
                .decoration
            as BoxDecoration;
    expect(decoration.border, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('TfShellChromeScope exposes hasShellAppBar', (tester) async {
    bool? seen;
    await tester.pumpWidget(
      MaterialApp(
        home: TfShellChromeScope(
          hasShellAppBar: true,
          child: Builder(
            builder: (context) {
              seen = TfShellChromeScope.hasShellAppBarOf(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    expect(seen, isTrue);
    expect(TfShellChromeScope.of(tester.element(find.byType(SizedBox))).hasShellAppBar, isTrue);
  });
}
