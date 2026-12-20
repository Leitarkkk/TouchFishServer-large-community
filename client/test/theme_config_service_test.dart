import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:touchfish_client/models/theme_config.dart';
import 'package:touchfish_client/services/api/tf_api_client.dart';
import 'package:touchfish_client/services/theme_config_service.dart';

const _cacheKey = 'test_theme_cache';

Map<String, dynamic> _payload({
  required int version,
  Map<String, dynamic>? theme,
  bool includeTheme = true,
}) => {
  'version': version,
  if (includeTheme) 'theme': theme ?? TfThemeConfig.builtIn.toJson(),
};

TfClientThemeResponse _ok(Map<String, dynamic> payload, {String? etag}) =>
    TfClientThemeResponse(statusCode: 200, etag: etag, payload: payload);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'cache-first: restores cached theme during init without network',
    () async {
      SharedPreferences.setMockInitialValues({
        _cacheKey: jsonEncode({
          'version': 3,
          'etag': '"e3"',
          'theme': {
            'brand': {'app_name': 'CachedFish'},
            'welcome': {'layout': 'minimal', 'title': 'Hi'},
            'colors': {'primary': '#102030'},
          },
        }),
      });
      var fetchCalls = 0;
      final service = ThemeConfigService(
        cacheKey: _cacheKey,
        fetcher: (etag) async {
          fetchCalls++;
          return const TfClientThemeResponse(
            statusCode: 304,
            notModified: true,
          );
        },
      );

      await service.init();

      expect(fetchCalls, 0);
      expect(service.initialized, isTrue);
      expect(service.version, 3);
      expect(service.etag, '"e3"');
      expect(service.config.brand.appName, 'CachedFish');
      expect(service.config.welcome.layout, TfWelcomeLayout.minimal);
      expect(service.config.colors.primary, '#102030');
      expect(
        service.config.colors.secondary,
        TfThemeConfig.builtIn.colors.secondary,
      );
    },
  );

  test('refresh sends cached ETag and applies newer version', () async {
    SharedPreferences.setMockInitialValues({
      _cacheKey: jsonEncode({
        'version': 2,
        'etag': '"e2"',
        'theme': TfThemeConfig.builtIn.toJson(),
      }),
    });
    final seenEtags = <String?>[];
    var notifications = 0;
    final service = ThemeConfigService(
      cacheKey: _cacheKey,
      fetcher: (etag) async {
        seenEtags.add(etag);
        if (etag == '"e2"') {
          return _ok(
            _payload(
              version: 3,
              theme: {
                'brand': {'app_name': 'FreshFish'},
                'welcome': {'layout': 'split', 'title': 'New'},
                'colors': {'primary': '#223344'},
              },
            ),
            etag: '"e3"',
          );
        }
        return const TfClientThemeResponse(
          statusCode: 304,
          notModified: true,
          etag: '"e3"',
        );
      },
    );
    await service.init();
    service.addListener(() => notifications++);

    await service.refresh();
    expect(seenEtags, ['"e2"']);
    expect(service.version, 3);
    expect(service.etag, '"e3"');
    expect(service.config.brand.appName, 'FreshFish');
    expect(service.config.welcome.layout, TfWelcomeLayout.split);
    expect(service.config.colors.primary, '#223344');
    expect(notifications, 1);

    final prefs = await SharedPreferences.getInstance();
    final stored =
        jsonDecode(prefs.getString(_cacheKey)!) as Map<String, dynamic>;
    expect(stored['version'], 3);
    expect(stored['etag'], '"e3"');

    // 304 不改配置，也不重复通知
    await service.refresh();
    expect(seenEtags, ['"e2"', '"e3"']);
    expect(service.config.brand.appName, 'FreshFish');
    expect(notifications, 1);
  });

  test('a 200 without ETag drops the validator of the previous body', () async {
    final sent = <String?>[];
    final service = ThemeConfigService(
      cacheKey: _cacheKey,
      fetcher: (etag) async {
        sent.add(etag);
        return _ok(
          _payload(version: sent.length),
          etag: sent.length == 1 ? '"old"' : null,
        );
      },
    );
    await service.refresh();
    await service.refresh();
    final restored = ThemeConfigService(cacheKey: _cacheKey);
    await restored.init();
    expect(restored.version, 2);
    expect(restored.etag, isNull);
    await service.refresh();
    expect(sent, [null, '"old"', null]);
  });

  test('accepts a lower server version after the server is reset', () async {
    SharedPreferences.setMockInitialValues({
      _cacheKey: jsonEncode({
        'version': 5,
        'etag': '"e5"',
        'theme': {
          'brand': {'app_name': 'Newer'},
        },
      }),
    });
    final service = ThemeConfigService(
      cacheKey: _cacheKey,
      fetcher: (etag) async => _ok(
        _payload(
          version: 1,
          theme: {
            'brand': {'app_name': 'Reset'},
          },
        ),
        etag: '"e1"',
      ),
    );
    await service.init();
    await service.refresh();
    expect(service.version, 1);
    expect(service.etag, '"e1"');
    expect(service.config.brand.appName, 'Reset');
  });

  test('a concurrent 304 cannot hide a change waiting for cache IO', () async {
    final writeStarted = Completer<void>();
    final prefs = Completer<SharedPreferences>();
    final service = ThemeConfigService(
      cacheKey: _cacheKey,
      preferences: () {
        writeStarted.complete();
        return prefs.future;
      },
      fetcher: (etag) async => etag == null
          ? _ok(_payload(version: 2), etag: '"v2"')
          : const TfClientThemeResponse(statusCode: 304, notModified: true),
    );
    final versions = <int>[];
    service.addListener(() => versions.add(service.version));
    final first = service.refresh();
    await writeStarted.future;
    await service.refresh();
    prefs.complete(await SharedPreferences.getInstance());
    await first;
    expect(versions, [2]);
  });

  test('stale concurrent refresh response cannot overwrite the newer one', () async {
    final pending = <Completer<TfClientThemeResponse>>[];
    final service = ThemeConfigService(
      cacheKey: _cacheKey,
      fetcher: (etag) {
        final completer = Completer<TfClientThemeResponse>();
        pending.add(completer);
        return completer.future;
      },
    );
    await service.init();

    final first = service.refresh();
    final second = service.refresh();
    expect(pending, hasLength(2));

    pending[1].complete(
      _ok(
        _payload(version: 4, theme: {'brand': {'app_name': 'Newer'}}),
        etag: '"e4"',
      ),
    );
    await second;
    expect(service.version, 4);
    expect(service.config.brand.appName, 'Newer');

    // 旧请求的迟到响应（版本号更小）必须被丢弃
    pending[0].complete(
      _ok(
        _payload(version: 1, theme: {'brand': {'app_name': 'Stale'}}),
        etag: '"e1"',
      ),
    );
    await first;
    expect(service.version, 4);
    expect(service.config.brand.appName, 'Newer');
    expect(service.etag, '"e4"');
    final prefs = await SharedPreferences.getInstance();
    final stored =
        jsonDecode(prefs.getString(_cacheKey)!) as Map<String, dynamic>;
    expect(stored['version'], 4);
    expect(stored['etag'], '"e4"');
  });

  test('a restart mid-switch never restores another server’s cached theme', () async {
    SharedPreferences.setMockInitialValues({
      'serversV2': [
        jsonEncode({'address': 'one.example', 'apiPort': '7001'}),
        jsonEncode({'address': 'one.example', 'apiPort': '7002'}),
      ],
    });
    final service = ThemeConfigService(
      fetcher: (_) async => _ok(
        _payload(version: 3, theme: {'brand': {'app_name': 'One'}}),
        etag: '"one"',
      ),
    );
    await service.init();
    await service.refresh();
    final same = ThemeConfigService();
    await same.init();
    expect(same.config.brand.appName, 'One');
    expect(same.etag, '"one"');

    // The selection was saved, but the app exited before clearing the cache.
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('selectedServerIndex', 1);
    final other = ThemeConfigService();
    await other.init();
    expect(other.config.brand.appName, isEmpty);
    expect(other.etag, isNull);
    expect(other.hasRemoteTheme, isFalse);
  });

  test('an older switch cannot erase a later successful refresh', () async {
    final firstClear = Completer<SharedPreferences>();
    final prefs = await SharedPreferences.getInstance();
    var reads = 0;
    var requests = 0;
    final service = ThemeConfigService(
      cacheKey: _cacheKey,
      preferences: () => ++reads == 1 ? firstClear.future : Future.value(prefs),
      fetcher: (_) async => ++requests == 1
          ? _ok(_payload(version: 9), etag: '"latest"')
          : const TfClientThemeResponse(),
    );
    final older = service.switchServer();
    await service.switchServer();
    firstClear.complete(prefs);
    await older;

    final restored = ThemeConfigService(cacheKey: _cacheKey);
    await restored.init();
    expect(restored.etag, '"latest"');
    expect(requests, 1);
  });

  test('switchServer clears cached theme and fetches from the new server', () async {
    SharedPreferences.setMockInitialValues({
      _cacheKey: jsonEncode({
        'version': 5,
        'etag': '"old"',
        'theme': {
          'brand': {'app_name': 'OldServer'},
        },
      }),
    });
    final seenEtags = <String?>[];
    final service = ThemeConfigService(
      cacheKey: _cacheKey,
      fetcher: (etag) async {
        seenEtags.add(etag);
        return _ok(
          _payload(version: 1, theme: {'brand': {'app_name': 'NewServer'}}),
          etag: '"new"',
        );
      },
    );
    await service.init();
    expect(service.config.brand.appName, 'OldServer');

    await service.switchServer();
    expect(seenEtags, [null]);
    expect(service.version, 1);
    expect(service.etag, '"new"');
    expect(service.config.brand.appName, 'NewServer');
    final prefs = await SharedPreferences.getInstance();
    final stored =
        jsonDecode(prefs.getString(_cacheKey)!) as Map<String, dynamic>;
    expect(stored['version'], 1);
    expect(stored['etag'], '"new"');
  });

  test('invalid theme fields fall back to built-in defaults', () async {
    final service = ThemeConfigService(
      cacheKey: _cacheKey,
      fetcher: (etag) async => _ok(
        _payload(
          version: 4,
          theme: {
            'brand': {'app_name': 'Valid'},
            'welcome': {'layout': 'grid'},
            'colors': {'primary': 'not-a-color'},
            'shape': {'corner_radius': 500},
            'motion': {
              'lottie': {'v': '1'},
            },
          },
        ),
        etag: '"e4"',
      ),
    );
    await service.init();
    await service.refresh();

    expect(service.version, 4);
    expect(service.config.brand.appName, 'Valid');
    expect(service.config.welcome.layout, TfWelcomeLayout.hero);
    expect(service.config.colors.primary, TfThemeConfig.builtIn.colors.primary);
    expect(service.config.shape.cornerRadius, 20);
    expect(service.config.motion.lottie, isNull);
  });

  test('deleted or missing theme config falls back without crashing', () async {
    SharedPreferences.setMockInitialValues({
      _cacheKey: jsonEncode({
        'version': 1,
        'etag': '"e1"',
        'theme': {
          'brand': {'app_name': 'OldCustom'},
        },
      }),
    });
    final service = ThemeConfigService(
      cacheKey: _cacheKey,
      fetcher: (etag) async => _ok({'version': 6, 'theme': null}, etag: '"e6"'),
    );
    await service.init();
    expect(service.config.brand.appName, 'OldCustom');

    await service.refresh();
    expect(service.config.brand.appName, '');
    expect(service.config.toJson(), TfThemeConfig.builtIn.toJson());
    expect(service.version, 6);
  });

  test('missing theme key in payload also falls back to built-in', () async {
    final service = ThemeConfigService(
      cacheKey: _cacheKey,
      fetcher: (etag) async =>
          _ok(_payload(version: 2, includeTheme: false), etag: '"e2"'),
    );
    await service.init();
    await service.refresh();
    expect(service.config.toJson(), TfThemeConfig.builtIn.toJson());
    expect(service.version, 2);
  });

  test('network failure keeps the cached theme', () async {
    SharedPreferences.setMockInitialValues({
      _cacheKey: jsonEncode({
        'version': 2,
        'etag': '"e2"',
        'theme': {
          'brand': {'app_name': 'Cached'},
        },
      }),
    });
    var fail = false;
    final service = ThemeConfigService(
      cacheKey: _cacheKey,
      fetcher: (etag) async {
        if (fail) return const TfClientThemeResponse();
        return const TfClientThemeResponse(
          statusCode: 304,
          notModified: true,
          etag: '"e2"',
        );
      },
    );
    await service.init();
    fail = true;
    await service.refresh();
    expect(service.config.brand.appName, 'Cached');
    expect(service.version, 2);
  });

  test('fetcher exception keeps the cached theme', () async {
    SharedPreferences.setMockInitialValues({
      _cacheKey: jsonEncode({
        'version': 2,
        'etag': '"e2"',
        'theme': {
          'brand': {'app_name': 'Cached'},
        },
      }),
    });
    final service = ThemeConfigService(
      cacheKey: _cacheKey,
      fetcher: (etag) async => throw Exception('offline'),
    );
    await service.init();
    await service.refresh();
    expect(service.config.brand.appName, 'Cached');
  });

  test(
    'corrupted cache falls back to built-in theme without throwing',
    () async {
      SharedPreferences.setMockInitialValues({_cacheKey: 'not-json{{'});
      final service = ThemeConfigService(
        cacheKey: _cacheKey,
        fetcher: (etag) async => const TfClientThemeResponse(),
      );
      await service.init();
      expect(service.config.toJson(), TfThemeConfig.builtIn.toJson());
      expect(service.version, 0);
      expect(service.hasRemoteTheme, isFalse);
    },
  );

  test(
    'corrupted cached theme fields are scrubbed when reading cache',
    () async {
      SharedPreferences.setMockInitialValues({
        _cacheKey: jsonEncode({
          'version': 2,
          'etag': '"e2"',
          'theme': {
            'brand': {'app_name': 'OK', 'logo_url': 'javascript:alert(1)'},
            'colors': {'primary': 'blue'},
            'shape': {'corner_radius': -5},
          },
        }),
      });
      final service = ThemeConfigService(
        cacheKey: _cacheKey,
        fetcher: (etag) async => const TfClientThemeResponse(),
      );
      await service.init();
      expect(service.config.brand.appName, 'OK');
      expect(service.config.brand.logoUrl, '');
      expect(
        service.config.colors.primary,
        TfThemeConfig.builtIn.colors.primary,
      );
      expect(service.config.shape.cornerRadius, 20);
    },
  );
}
