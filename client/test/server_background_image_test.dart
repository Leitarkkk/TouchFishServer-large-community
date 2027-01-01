import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:touchfish_client/services/layout_image_loader.dart';
import 'package:touchfish_client/theme/server_background_image.dart';

class _FailingLoader extends LayoutImageLoader {
  @override
  Future<Uint8List?> load(String url, {String? baseUrl}) async => null;
}

void main() {
  testWidgets('falls back to surface color when server background load fails', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(colorScheme: const ColorScheme.light()),
        home: SizedBox(
          width: 200,
          height: 200,
          child: TfServerBackgroundImage(
            url: 'https://example.com/bg.png',
            fit: 'cover',
            dimAlpha: 0.2,
            scale: 1.1,
            loader: _FailingLoader(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final colorBoxes = tester.widgetList<ColoredBox>(find.byType(ColoredBox));
    expect(
      colorBoxes.any((box) => box.color == const ColorScheme.light().surface),
      isTrue,
    );
  });
}
