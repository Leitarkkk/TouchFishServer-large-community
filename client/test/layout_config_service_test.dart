import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:touchfish_client/models/layout_config.dart';
import 'package:touchfish_client/services/api/tf_api_client.dart';
import 'package:touchfish_client/services/layout_config_service.dart';

const _cacheKey = 'test_layout_cache';

Map<String, dynamic> _layoutHome(String home) =>
    TfLayoutConfig.fromJson({
      'shell': {'home': home},
    }).toJson();

Map<String, dynamic> _payload({
  int? version = 1,
  dynamic layout,
  bool includeLayout = true,
  int? schema = 1,
}) => {
  'schema': ?schema,
  'version': ?version,
  if (includeLayout) 'layout': layout ?? TfLayoutConfig.builtIn.toJson(),
};

TfClientLayoutResponse _ok(
  Map<String, dynamic> payload, {
  String? etag,
}) => TfClientLayoutResponse(statusCode: 200, etag: etag, payload: payload);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'cache-first: restores cached layout during init without network',
    () async {
      SharedPreferences.setMockInitialValues({
        _cacheKey: jsonEncode({
          'version': 3,
          'etag': '"e3"',
          'layout': _layoutHome('forum'),
        }),
      });
      var fetchCalls = 0;
      final service = LayoutConfigService(
        cacheKey: _cacheKey,
        fetcher: (etag) async {
          fetchCalls++;
          return const TfClientLayoutResponse(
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
      expect(service.hasRemoteLayout, isTrue);
      expect(service.config.shell.home, 'forum');
      expect(service.config.toJson()['shell'], _layoutHome('forum')['shell']);
    },
  );

  test('defaults to built-in layout when cache is empty', () async {
    final service = LayoutConfigService(
      cacheKey: _cacheKey,
      fetcher: (etag) async => const TfClientLayoutResponse(),
    );
    await service.init();
    expect(service.initialized, isTrue);
    expect(service.version, 0);
    expect(service.etag, isNull);
    expect(service.hasRemoteLayout, isFalse);
    expect(service.config.toJson(), TfLayoutConfig.builtIn.toJson());
  });

  test('refresh sends cached ETag and applies newer layout', () async {
    SharedPreferences.setMockInitialValues({
      _cacheKey: jsonEncode({
        'version': 2,
        'etag': '"e2"',
        'layout': TfLayoutConfig.builtIn.toJson(),
      }),
    });
    final seenEtags = <String?>[];
    var notifications = 0;
    final service = LayoutConfigService(
      cacheKey: _cacheKey,
      fetcher: (etag) async {
        seenEtags.add(etag);
        if (etag == '"e2"') {
          return _ok(
            _payload(version: 3, layout: _layoutHome('account')),
            etag: '"e3"',
          );
        }
        return const TfClientLayoutResponse(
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
    expect(service.config.shell.home, 'account');
    expect(notifications, 1);

    final prefs = await SharedPreferences.getInstance();
    final stored =
        jsonDecode(prefs.getString(_cacheKey)!) as Map<String, dynamic>;
    expect(stored['version'], 3);
    expect(stored['etag'], '"e3"');

    // 304 不改配置，也不重复通知
    await service.refresh();
    expect(seenEtags, ['"e2"', '"e3"']);
    expect(service.config.shell.home, 'account');
    expect(notifications, 1);
  });

  test('304 updates ETag without notifying and persists it', () async {
    SharedPreferences.setMockInitialValues({
      _cacheKey: jsonEncode({
        'version': 2,
        'etag': '"e2"',
        'layout': _layoutHome('forum'),
      }),
    });
    var notifications = 0;
    final service = LayoutConfigService(
      cacheKey: _cacheKey,
      fetcher: (etag) async => const TfClientLayoutResponse(
        statusCode: 304,
        notModified: true,
        etag: '"e2-refreshed"',
      ),
    );
    await service.init();
    service.addListener(() => notifications++);

    await service.refresh();
    expect(notifications, 0);
    expect(service.version, 2);
    expect(service.etag, '"e2-refreshed"');
    expect(service.config.shell.home, 'forum');
    final prefs = await SharedPreferences.getInstance();
    final stored =
        jsonDecode(prefs.getString(_cacheKey)!) as Map<String, dynamic>;
    expect(stored['etag'], '"e2-refreshed"');
    expect(stored['version'], 2);
  });

  test('a 200 without ETag drops the validator of the previous body', () async {
    final sent = <String?>[];
    final service = LayoutConfigService(
      cacheKey: _cacheKey,
      fetcher: (etag) async {
        sent.add(etag);
        return _ok(
          _payload(version: sent.length, layout: _layoutHome('forum')),
          etag: sent.length == 1 ? '"old"' : null,
        );
      },
    );
    await service.refresh();
    await service.refresh();
    final restored = LayoutConfigService(cacheKey: _cacheKey);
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
        'layout': _layoutHome('account'),
      }),
    });
    final service = LayoutConfigService(
      cacheKey: _cacheKey,
      fetcher: (etag) async => _ok(
        _payload(version: 1, layout: _layoutHome('forum')),
        etag: '"e1"',
      ),
    );
    await service.init();
    await service.refresh();
    expect(service.version, 1);
    expect(service.etag, '"e1"');
    expect(service.config.shell.home, 'forum');
  });

  test('missing or invalid layout payload falls back to built-in', () async {
    SharedPreferences.setMockInitialValues({
      _cacheKey: jsonEncode({
        'version': 1,
        'etag': '"e1"',
        'layout': _layoutHome('forum'),
      }),
    });
    final responses = <Map<String, dynamic>>[
      {'version': 6, 'layout': null},
      {'version': 7},
      {'version': 8, 'layout': 'broken'},
    ];
    var index = 0;
    final service = LayoutConfigService(
      cacheKey: _cacheKey,
      fetcher: (etag) async =>
          _ok(responses[index++], etag: '"e${index + 5}"'),
    );
    await service.init();
    expect(service.config.shell.home, 'forum');

    for (final version in [6, 7, 8]) {
      await service.refresh();
      expect(service.config.toJson(), TfLayoutConfig.builtIn.toJson());
      expect(service.version, version);
    }
  });

  test('invalid version keeps the previous version or defaults to 1', () async {
    SharedPreferences.setMockInitialValues({
      _cacheKey: jsonEncode({
        'version': 5,
        'etag': '"e5"',
        'layout': _layoutHome('forum'),
      }),
    });
    final service = LayoutConfigService(
      cacheKey: _cacheKey,
      fetcher: (etag) async =>
          _ok(_payload(version: null, layout: _layoutHome('account')), etag: '"e6"'),
    );
    await service.init();
    await service.refresh();
    expect(service.version, 5);
    expect(service.config.shell.home, 'account');

    final fresh = LayoutConfigService(
      cacheKey: _cacheKey,
      fetcher: (etag) async =>
          _ok(_payload(version: null, layout: _layoutHome('forum'))),
    );
    await fresh.refresh();
    expect(fresh.version, 1);
  });

  test('higher schema payload is preserved and marked incompatible', () async {
    final service = LayoutConfigService(
      cacheKey: _cacheKey,
      fetcher: (etag) async => _ok(
        _payload(
          version: 2,
          schema: 2,
          layout: TfLayoutConfig.fromJson({'shell': {'home': 'forum'}}).toJson(),
        ),
        etag: '"e2"',
      ),
    );
    await service.refresh();
    expect(service.version, 2);
    expect(service.config.schema, 2);
    expect(service.config.isSchemaCompatible, isFalse);
    expect(service.schemaCompatible, isFalse);
    expect(service.config.shell.home, 'forum');
  });

  test('a concurrent 304 cannot hide a change waiting for cache IO', () async {
    final writeStarted = Completer<void>();
    final prefs = Completer<SharedPreferences>();
    final service = LayoutConfigService(
      cacheKey: _cacheKey,
      preferences: () {
        writeStarted.complete();
        return prefs.future;
      },
      fetcher: (etag) async => etag == null
          ? _ok(_payload(version: 2, layout: _layoutHome('forum')), etag: '"v2"')
          : const TfClientLayoutResponse(statusCode: 304, notModified: true),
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

  test(
    'stale concurrent refresh response cannot overwrite the newer one',
    () async {
      final pending = <Completer<TfClientLayoutResponse>>[];
      final service = LayoutConfigService(
        cacheKey: _cacheKey,
        fetcher: (etag) {
          final completer = Completer<TfClientLayoutResponse>();
          pending.add(completer);
          return completer.future;
        },
      );
      await service.init();

      final first = service.refresh();
      final second = service.refresh();
      expect(pending, hasLength(2));

      pending[1].complete(
        _ok(_payload(version: 4, layout: _layoutHome('forum')), etag: '"e4"'),
      );
      await second;
      expect(service.version, 4);
      expect(service.config.shell.home, 'forum');

      // 旧请求的迟到响应（版本号更小）必须被丢弃
      pending[0].complete(
        _ok(_payload(version: 1, layout: _layoutHome('account')), etag: '"e1"'),
      );
      await first;
      expect(service.version, 4);
      expect(service.config.shell.home, 'forum');
      expect(service.etag, '"e4"');
      final prefs = await SharedPreferences.getInstance();
      final stored =
          jsonDecode(prefs.getString(_cacheKey)!) as Map<String, dynamic>;
      expect(stored['version'], 4);
      expect(stored['etag'], '"e4"');
    },
  );

  test(
    'a restart mid-switch never restores another server’s cached layout',
    () async {
      SharedPreferences.setMockInitialValues({
        'serversV2': [
          jsonEncode({'address': 'one.example', 'apiPort': '7001'}),
          jsonEncode({'address': 'one.example', 'apiPort': '7002'}),
        ],
      });
      final service = LayoutConfigService(
        fetcher: (_) async => _ok(
          _payload(version: 3, layout: _layoutHome('forum')),
          etag: '"one"',
        ),
      );
      await service.init();
      await service.refresh();
      final same = LayoutConfigService();
      await same.init();
      expect(same.config.shell.home, 'forum');
      expect(same.etag, '"one"');

      // The selection was saved, but the app exited before clearing the cache.
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('selectedServerIndex', 1);
      final other = LayoutConfigService();
      await other.init();
      expect(other.config.toJson(), TfLayoutConfig.builtIn.toJson());
      expect(other.etag, isNull);
      expect(other.hasRemoteLayout, isFalse);
    },
  );

  test('an older switch cannot erase a later successful refresh', () async {
    final firstClear = Completer<SharedPreferences>();
    final prefs = await SharedPreferences.getInstance();
    var reads = 0;
    var requests = 0;
    final service = LayoutConfigService(
      cacheKey: _cacheKey,
      preferences: () => ++reads == 1 ? firstClear.future : Future.value(prefs),
      fetcher: (_) async => ++requests == 1
          ? _ok(
              _payload(version: 9, layout: _layoutHome('forum')),
              etag: '"latest"',
            )
          : const TfClientLayoutResponse(),
    );
    final older = service.switchServer();
    await service.switchServer();
    firstClear.complete(prefs);
    await older;

    final restored = LayoutConfigService(cacheKey: _cacheKey);
    await restored.init();
    expect(restored.etag, '"latest"');
    expect(requests, 1);
  });

  test(
    'switchServer clears cached layout and fetches from the new server',
    () async {
      SharedPreferences.setMockInitialValues({
        _cacheKey: jsonEncode({
          'version': 5,
          'etag': '"old"',
          'layout': _layoutHome('account'),
        }),
      });
      final seenEtags = <String?>[];
      final service = LayoutConfigService(
        cacheKey: _cacheKey,
        fetcher: (etag) async {
          seenEtags.add(etag);
          return _ok(
            _payload(version: 1, layout: _layoutHome('forum')),
            etag: '"new"',
          );
        },
      );
      await service.init();
      expect(service.config.shell.home, 'account');

      await service.switchServer();
      expect(seenEtags, [null]);
      expect(service.version, 1);
      expect(service.etag, '"new"');
      expect(service.config.shell.home, 'forum');
      final prefs = await SharedPreferences.getInstance();
      final stored =
          jsonDecode(prefs.getString(_cacheKey)!) as Map<String, dynamic>;
      expect(stored['version'], 1);
      expect(stored['etag'], '"new"');
    },
  );

  test('network failure keeps the cached layout', () async {
    SharedPreferences.setMockInitialValues({
      _cacheKey: jsonEncode({
        'version': 2,
        'etag': '"e2"',
        'layout': _layoutHome('forum'),
      }),
    });
    var fail = false;
    final service = LayoutConfigService(
      cacheKey: _cacheKey,
      fetcher: (etag) async {
        if (fail) return const TfClientLayoutResponse();
        return const TfClientLayoutResponse(
          statusCode: 304,
          notModified: true,
          etag: '"e2"',
        );
      },
    );
    await service.init();
    fail = true;
    await service.refresh();
    expect(service.config.shell.home, 'forum');
    expect(service.version, 2);
  });

  test('fetcher exception keeps the cached layout', () async {
    SharedPreferences.setMockInitialValues({
      _cacheKey: jsonEncode({
        'version': 2,
        'etag': '"e2"',
        'layout': _layoutHome('forum'),
      }),
    });
    final service = LayoutConfigService(
      cacheKey: _cacheKey,
      fetcher: (etag) async => throw Exception('offline'),
    );
    await service.init();
    await service.refresh();
    expect(service.config.shell.home, 'forum');
  });

  test(
    'corrupted cache falls back to built-in layout without throwing',
    () async {
      SharedPreferences.setMockInitialValues({_cacheKey: 'not-json{{'});
      final service = LayoutConfigService(
        cacheKey: _cacheKey,
        fetcher: (etag) async => const TfClientLayoutResponse(),
      );
      await service.init();
      expect(service.config.toJson(), TfLayoutConfig.builtIn.toJson());
      expect(service.version, 0);
      expect(service.hasRemoteLayout, isFalse);
    },
  );

  test('corrupted cached layout fields are scrubbed when reading cache', () async {
    SharedPreferences.setMockInitialValues({
      _cacheKey: jsonEncode({
        'version': 2,
        'etag': '"e2"',
        'layout': {
          'shell': {
            'home': 'admin',
            'app_bar': {'opacity': 500, 'mode': 'weird'},
          },
          'background': {'dim': -4, 'fit': 'stretch'},
          'styles': [
            {'id': 'bad id!', 'name': 'x'},
          ],
          'pages': {
            'forum': {
              'expanded': {
                'slots': {
                  'main': [
                    {'type': 'unknown'},
                  ],
                },
              },
            },
          },
        },
      }),
    });
    final service = LayoutConfigService(
      cacheKey: _cacheKey,
      fetcher: (etag) async => const TfClientLayoutResponse(),
    );
    await service.init();
    expect(service.config.shell.home, 'chat');
    expect(service.config.shell.appBar.opacity, 92);
    expect(service.config.shell.appBar.mode, 'pinned');
    expect(service.config.background.dim, 14);
    expect(service.config.background.fit, 'cover');
    expect(service.config.styles, isEmpty);
    expect(service.version, 2);
  });
}
