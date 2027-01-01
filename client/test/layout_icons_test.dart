import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:touchfish_client/models/layout_config.dart';
import 'package:touchfish_client/services/layout_image_loader.dart';
import 'package:touchfish_client/widgets/layout/tf_layout_icon.dart';

void main() {
  test('kLayoutIconSlots matches server layout-blocks.json icon_slots', () {
    final manifest = File('../docs/api/layout-blocks.json');
    final decoded =
        jsonDecode(manifest.readAsStringSync()) as Map<String, dynamic>;
    final slots = List<String>.from(decoded['icon_slots'] as List);
    expect(kLayoutIconSlots.toSet(), slots.toSet());
  });

  test('TfLayoutConfig parses valid bitmap icons and drops invalid ones', () {
    final cfg = TfLayoutConfig.fromJson({
      'icons': {
        'nav.forum': '/res/icons/miku-forum.png',
        'nav.forum.selected': 'https://cdn.example.com/miku-forum-sel.png',
        'nav.chat': '/res/icons/evil.svg',
        'unknown.slot': '/res/icons/x.png',
      },
    });
    expect(cfg.iconUrlFor('nav.forum'), '/res/icons/miku-forum.png');
    expect(
      cfg.iconUrlFor('nav.forum', selected: true),
      'https://cdn.example.com/miku-forum-sel.png',
    );
    expect(cfg.iconUrlFor('nav.chat'), isEmpty);
    expect(cfg.icons.containsKey('unknown.slot'), isFalse);
  });

  testWidgets('TfLayoutIcon falls back to Icon when URL fails or is empty', (
    tester,
  ) async {
    final failing = LayoutImageLoader(
      client: MockClient((_) async => http.Response('nope', 404)),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TfLayoutIcon(
            slot: 'nav.forum',
            fallback: Icons.forum_outlined,
            urlOverride: 'https://cdn.example.com/missing.png',
            loader: failing,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 11));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.forum_outlined), findsOneWidget);
  });
}
