import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:touchfish_client/l10n/app_localizations.dart';
import 'package:touchfish_client/screens/theme_editor_screen.dart';
import 'package:touchfish_client/services/api/tf_api_client.dart';

void main() {
  testWidgets('theme editor shows permission notice for non-root users', (
    tester,
  ) async {
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: const ThemeEditorScreen(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(l10n.adminThemeNoPermission), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('deep server field paths map onto a field the editor can show', () {
    expect(
      tfCanonicalThemeEditorErrorField('theme.brand.app_name'),
      'brand.app_name',
    );
    expect(
      tfCanonicalThemeEditorErrorField('theme.motion.lottie.layers[0]'),
      'motion.lottie',
    );
    expect(
      tfCanonicalThemeEditorErrorField('theme.motion.lottie.assets[0].p'),
      'motion.lottie',
    );
    expect(
      tfCanonicalThemeEditorErrorField('theme.colors.primary'),
      'colors.primary',
    );
    // 不是编辑器内联字段的原样保留，由页面顶部错误区展示
    expect(
      tfCanonicalThemeEditorErrorField('theme.colors.secondary'),
      'colors.secondary',
    );
  });

  test('uploaded background path is stored relative to the server', () {
    expect(
      TfApiClient.filePathForHash('abc/def'),
      '/file/get_file/abc%2Fdef',
    );
  });
}
