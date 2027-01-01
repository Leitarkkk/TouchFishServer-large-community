import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:touchfish_client/l10n/app_localizations.dart';
import 'package:touchfish_client/models/layout_block_specs.dart';
import 'package:touchfish_client/models/layout_config.dart';
import 'package:touchfish_client/models/settings_service.dart';
import 'package:touchfish_client/widgets/layout/block_registry.dart';
import 'package:touchfish_client/widgets/layout/blocks/placeholder_block.dart';

File _manifestFile() {
  final relative = File('../docs/api/layout-blocks.json');
  if (relative.existsSync()) return relative;
  return File(
    r'C:\Users\hafox\.gemini\antigravity\scratch\touchfish-forum-lab\server\docs\api\layout-blocks.json',
  );
}

Map<String, dynamic> _manifestBlocks() {
  final decoded =
      jsonDecode(_manifestFile().readAsStringSync()) as Map<String, dynamic>;
  return Map<String, dynamic>.from(decoded['blocks'] as Map);
}

Widget _harness(Widget child) {
  return MaterialApp(
    locale: const Locale('en'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );
}

const _scope = TfLayoutBlockContext(
  page: 'forum',
  size: TfLayoutSize.expanded,
  config: TfLayoutConfig.builtIn,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SettingsService.instance.debugReset();
  });

  test('registry types match the manifest and block specs', () {
    final manifestBlocks = _manifestBlocks();
    expect(manifestBlocks.length, 31);
    expect(kLayoutBlocks.keys.toSet(), manifestBlocks.keys.toSet());
    expect(TfLayoutBlockRegistry.types.toSet(), manifestBlocks.keys.toSet());
    expect(TfLayoutBlockRegistry.types.toSet(), kLayoutBlocks.keys.toSet());
    for (final type in manifestBlocks.keys) {
      expect(
        TfLayoutBlockRegistry.builderFor(type),
        isNotNull,
        reason: 'missing builder for $type',
      );
    }
  });

  test('every block referenced by page slots resolves to a builder', () {
    for (final page in kLayoutPages.values) {
      for (final slot in page.slots.values) {
        for (final type in slot.blocks) {
          expect(
            TfLayoutBlockRegistry.builderFor(type),
            isNotNull,
            reason: '${page.page}/${slot.name} references unregistered $type',
          );
        }
      }
    }
  });

  testWidgets('every registered block type builds without throwing', (
    tester,
  ) async {
    for (final entry in kLayoutBlocks.entries) {
      final spec = entry.value;
      final block = TfLayoutBlock(
        id: 'block-${entry.key}',
        type: entry.key,
        variant: spec.variants.isEmpty ? '' : spec.variants.first,
      );
      await tester.pumpWidget(
        _harness(
          Builder(
            builder: (context) =>
                TfLayoutBlockRegistry.build(context, block, _scope),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull, reason: entry.key);
      expect(find.byType(ErrorWidget), findsNothing, reason: entry.key);
    }
  });

  testWidgets('generic blocks build for every supported variant', (
    tester,
  ) async {
    const genericTypes = [
      'masthead',
      'custom_note',
      'search_bar',
      'invite_card',
      'community_pulse',
    ];
    for (final type in genericTypes) {
      final spec = kLayoutBlocks[type]!;
      final variants = spec.variants.isEmpty ? [''] : spec.variants;
      for (final variant in variants) {
        final block = TfLayoutBlock(
          id: '$type-$variant',
          type: type,
          variant: variant,
          params: type == 'custom_note'
              ? const {'body': '**Hello** layout note'}
              : const {},
        );
        await tester.pumpWidget(
          _harness(
            Builder(
              builder: (context) =>
                  TfLayoutBlockRegistry.build(context, block, _scope),
            ),
          ),
        );
        await tester.pump();
        expect(
          tester.takeException(),
          isNull,
          reason: '$type/$variant',
        );
        expect(find.byType(ErrorWidget), findsNothing, reason: '$type/$variant');
      }
    }
  });

  testWidgets('unknown block type renders a placeholder without throwing', (
    tester,
  ) async {
    const block = TfLayoutBlock(
      id: 'unknown-1',
      type: 'not_a_real_block',
      title: 'Mystery block',
    );
    await tester.pumpWidget(
      _harness(
        Builder(
          builder: (context) => TfLayoutBlockRegistry.build(context, block, _scope),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byType(TfLayoutPlaceholderBlock), findsOneWidget);
    expect(find.text('Mystery block'), findsOneWidget);
    expect(find.text('not_a_real_block'), findsOneWidget);
    expect(find.text("This block isn't available yet"), findsOneWidget);
  });

  testWidgets('register and resetForTest restore the default registry', (
    tester,
  ) async {
    addTearDown(TfLayoutBlockRegistry.resetForTest);
    TfLayoutBlockRegistry.register(
      'custom_test_block',
      (context, block, scope) => const Text('custom-block'),
    );
    expect(TfLayoutBlockRegistry.types, contains('custom_test_block'));
    await tester.pumpWidget(
      _harness(
        Builder(
          builder: (context) => TfLayoutBlockRegistry.build(
            context,
            const TfLayoutBlock(id: 'c', type: 'custom_test_block'),
            _scope,
          ),
        ),
      ),
    );
    expect(find.text('custom-block'), findsOneWidget);

    TfLayoutBlockRegistry.resetForTest();
    expect(TfLayoutBlockRegistry.builderFor('custom_test_block'), isNull);
    expect(TfLayoutBlockRegistry.types.toSet(), kLayoutBlocks.keys.toSet());
  });
}
