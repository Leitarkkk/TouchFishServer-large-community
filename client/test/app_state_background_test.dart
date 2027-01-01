import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:touchfish_client/models/app_state.dart';
import 'package:touchfish_client/models/settings_service.dart';
import 'package:touchfish_client/theme/background_resolver.dart';

Future<void> _prepareSettings(Map<String, Object> values) async {
  SharedPreferences.setMockInitialValues(values);
  SettingsService.instance.debugReset();
  await SettingsService.instance.init();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('local background wins over default server background', () async {
    await _prepareSettings({
      'backgroundImagePath': 'C:/tmp/wall.png',
      'backgroundImageBlur': 4.5,
      'backgroundImageScale': 1.2,
      'backgroundImageDim': 0.3,
    });
    final state = AppState.instance;
    final effective = state.effectiveBackground;
    expect(effective.source, TfBackgroundSource.localFile);
    expect(effective.location, 'C:/tmp/wall.png');
    expect(effective.blurSigma, 4.5);
    expect(effective.scale, 1.2);
    expect(effective.dimAlpha, 0.3);
    expect(state.hasLocalBackground, isTrue);
    expect(state.hasBackgroundImage, isTrue);
    expect(state.effectiveBackgroundBlur, 4.5);
    expect(state.effectiveBackgroundScale, 1.2);
    expect(state.effectiveBackgroundDim, 0.3);
  });

  test('no local background and no server background means none', () async {
    await _prepareSettings({});
    final state = AppState.instance;
    final effective = state.effectiveBackground;
    expect(effective.source, TfBackgroundSource.none);
    expect(state.hasLocalBackground, isFalse);
    expect(state.hasBackgroundImage, isFalse);
    expect(state.effectiveBackgroundBlur, 0);
    expect(state.effectiveBackgroundScale, 1);
    expect(state.effectiveBackgroundDim, 0);
  });

  test('clearing local background re-evaluates effective background', () async {
    await _prepareSettings({'backgroundImagePath': 'C:/tmp/wall.png'});
    final state = AppState.instance;
    expect(state.effectiveBackground.source, TfBackgroundSource.localFile);

    await SettingsService.instance.remove('backgroundImagePath');
    expect(state.hasLocalBackground, isFalse);
    expect(state.effectiveBackground.source, TfBackgroundSource.none);
    expect(state.hasBackgroundImage, isFalse);
  });

  test('notifies listeners when local background settings change', () async {
    await _prepareSettings({});
    final state = AppState.instance;
    var notifications = 0;
    void listener() => notifications++;
    state.addListener(listener);
    addTearDown(() => state.removeListener(listener));

    await SettingsService.instance.setValue(
      'backgroundImagePath',
      'C:/tmp/new.png',
    );
    expect(notifications, greaterThan(0));
    expect(state.effectiveBackground.source, TfBackgroundSource.localFile);
  });
}
