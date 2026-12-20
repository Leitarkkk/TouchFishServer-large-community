import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:touchfish_client/l10n/app_localizations.dart';
import 'package:touchfish_client/models/user_profile.dart';
import 'package:touchfish_client/screens/theme_editor_screen.dart';
import 'package:touchfish_client/services/api/tf_api_client.dart';
import 'package:touchfish_client/services/auth_state.dart';
import 'package:touchfish_client/services/snackbar_service.dart';

class _Picker extends FilePicker {
  final selection = Completer<FilePickerResult?>();

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 30,
    bool allowCompression = true,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) => selection.future;
}

class _Root extends Fake implements AuthState {
  @override
  UserProfile get currentUser =>
      UserProfile.fromJson({'uid': 1, 'username': 'root', 'stat': 'root'});

  @override
  int get uid => 1;

  @override
  String get password => '';
}

class _SettingsApi extends Fake implements TfApiClient {
  TfServerConfig? settings;

  @override
  Future<TfServerConfig?> queryServerSettings(
    int uid,
    String? password,
  ) async => settings;
}

Widget _editor(_SettingsApi api) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  locale: const Locale('en'),
  home: ThemeEditorScreen(auth: _Root(), api: api),
);

void main() {
  for (final image in [true, false]) {
    testWidgets('${image ? 'image' : 'Lottie'} picker failure unlocks save', (
      tester,
    ) async {
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      final api = _SettingsApi()
        ..settings = TfServerConfig.fromJson({'theme_version': 2, 'theme': {}});
      final picker = _Picker();
      FilePicker.platform = picker;
      await tester.pumpWidget(_editor(api));
      await tester.pumpAndSettle();
      final upload = find.text(
        image ? l10n.adminThemeUploadImage : l10n.adminThemeUploadLottie,
      );
      await tester.ensureVisible(upload);
      await tester.pumpAndSettle();
      await tester.tap(upload);
      await tester.pump();
      final save = find.ancestor(
        of: find.text(l10n.adminThemeSave),
        matching: find.bySubtype<FilledButton>(),
      );
      expect(tester.widget<FilledButton>(save.first).onPressed, isNull);
      picker.selection.completeError(Exception('unavailable'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.widget<FilledButton>(save.first).onPressed, isNotNull);
      expect(
        TouchFishSnackbarService.instance.message,
        l10n.adminThemeUploadFailed,
      );
      TouchFishSnackbarService.instance.clear();
    });
  }

  testWidgets('failed load cannot overwrite the current theme with defaults', (
    tester,
  ) async {
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    final api = _SettingsApi();
    await tester.pumpWidget(_editor(api));
    await tester.pump(const Duration(seconds: 4));
    expect(find.text(l10n.adminThemeSave), findsNothing);
    expect(find.text(l10n.adminThemeLoadFailed), findsOneWidget);

    api.settings = TfServerConfig.fromJson({
      'theme_version': 7,
      'theme': {
        'brand': {'app_name': 'Current name'},
      },
    });
    await tester.tap(find.text(l10n.retry));
    await tester.pumpAndSettle();
    expect(find.text(l10n.adminThemeSavedVersion(7)), findsOneWidget);
    expect(find.text('Current name'), findsWidgets);
    expect(find.text(l10n.adminThemeSave), findsWidgets);
  });

  testWidgets('a settings error envelope is not an editable theme', (
    tester,
  ) async {
    final api = _SettingsApi()
      ..settings = TfServerConfig.fromJson({
        'success': false,
        'error': 'RESOURCE_UNAVAILABLE',
      });
    await tester.pumpWidget(_editor(api));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.byIcon(Icons.refresh_rounded), findsOneWidget);
  });

  testWidgets('upload actions fit on a narrow phone', (tester) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = _SettingsApi()
      ..settings = TfServerConfig.fromJson({'theme_version': 1, 'theme': {}});
    await tester.pumpWidget(_editor(api));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.upload_file_outlined), findsOneWidget);
    expect(find.byIcon(Icons.animation_outlined), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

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
    expect(TfApiClient.filePathForHash('abc/def'), '/file/get_file/abc%2Fdef');
  });
}
