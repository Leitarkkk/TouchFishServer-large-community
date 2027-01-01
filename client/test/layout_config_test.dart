import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:touchfish_client/models/layout_block_specs.dart';
import 'package:touchfish_client/models/layout_config.dart';

File _manifestFile() {
  final relative = File('../docs/api/layout-blocks.json');
  if (relative.existsSync()) return relative;
  return File(
    r'C:\Users\hafox\.gemini\antigravity\scratch\touchfish-forum-lab\server\docs\api\layout-blocks.json',
  );
}

Map<String, dynamic> _gridSlot(List<Map<String, dynamic>> blocks) => {
  'slots': {'main': blocks},
};

void main() {
  group('defaults', () {
    test('built-in config has documented defaults', () {
      const config = TfLayoutConfig.builtIn;
      expect(config.schema, kLayoutSupportedSchema);
      expect(config.isSchemaCompatible, isTrue);
      expect(config.shell.home, 'chat');
      expect(config.shell.nav.order, [
        'chat',
        'announcement',
        'forum',
        'account',
        'admin',
      ]);
      expect(config.shell.nav.hidden, isEmpty);
      expect(config.shell.nav.compactStyle, 'bar');
      expect(config.shell.nav.labelMode, 'selected');
      expect(config.shell.nav.expandedStyle, 'rail');
      expect(config.shell.appBar.mode, 'pinned');
      expect(config.shell.appBar.height, 'normal');
      expect(config.shell.appBar.opacity, 92);
      expect(config.shell.appBar.blur, 14);
      expect(config.shell.appBar.border, isTrue);
      expect(config.shell.appBar.items, [
        'brand',
        'title',
        'search',
        'account',
      ]);
      expect(config.shell.appBar.hiddenItems, isEmpty);
      expect(config.shell.appBar.effectiveItems, [
        'brand',
        'title',
        'search',
        'account',
      ]);
      expect(config.background.imageUrl, '');
      expect(config.background.fit, 'cover');
      expect(config.background.dim, 14);
      expect(config.background.blur, 0);
      expect(config.background.scale, 100);
      expect(config.styles, isEmpty);
      expect(TfLayoutConfig.pageNames, [
        'chat',
        'chat_detail',
        'announcement',
        'forum',
        'account',
        'admin',
      ]);
      for (final page in TfLayoutConfig.pageNames) {
        for (final size in TfLayoutSize.values) {
          expect(config.pages[page]?[size], isNull);
          expect(config.pageLayout(page, size), isNull);
          expect(config.hasPageConfig(page, size), isFalse);
        }
      }
      final json = config.toJson();
      expect(json['schema'], 1);
      expect((json['pages'] as Map).keys, TfLayoutConfig.pageNames);
      for (final page in TfLayoutConfig.pageNames) {
        expect((json['pages'] as Map)[page], {
          'compact': null,
          'medium': null,
          'expanded': null,
        });
      }
    });

    test('garbage input falls back to built-in defaults', () {
      for (final raw in [null, 'broken', 42, <dynamic>[], true]) {
        expect(
          TfLayoutConfig.fromJson(raw).toJson(),
          TfLayoutConfig.builtIn.toJson(),
          reason: '$raw',
        );
      }
      expect(
        TfLayoutConfig.fromJson({}).toJson(),
        TfLayoutConfig.builtIn.toJson(),
      );
      expect(
        TfLayoutConfig.fromJson({
          'unknown': 1,
          'shell': 5,
          'background': 'x',
          'styles': 'nope',
          'pages': 'nope',
        }).toJson(),
        TfLayoutConfig.builtIn.toJson(),
      );
    });

    test('higher schema is preserved and marked incompatible', () {
      final config = TfLayoutConfig.fromJson({'schema': 2});
      expect(config.schema, 2);
      expect(config.isSchemaCompatible, isFalse);
      expect(config.toJson()['schema'], 2);
      expect(TfLayoutConfig.fromJson({'schema': 1}).isSchemaCompatible, isTrue);
      for (final bad in [0, -1, '2', true, 2.5, null]) {
        expect(
          TfLayoutConfig.fromJson({'schema': bad}).schema,
          kLayoutSupportedSchema,
          reason: '$bad',
        );
      }
    });

    test('TfLayoutSize maps widths and strings', () {
      expect(TfLayoutSize.fromWidth(0), TfLayoutSize.compact);
      expect(TfLayoutSize.fromWidth(599.9), TfLayoutSize.compact);
      expect(TfLayoutSize.fromWidth(600), TfLayoutSize.medium);
      expect(TfLayoutSize.fromWidth(839.9), TfLayoutSize.medium);
      expect(TfLayoutSize.fromWidth(840), TfLayoutSize.expanded);
      expect(TfLayoutSize.tryParse('compact'), TfLayoutSize.compact);
      expect(TfLayoutSize.tryParse('medium'), TfLayoutSize.medium);
      expect(TfLayoutSize.tryParse('expanded'), TfLayoutSize.expanded);
      expect(TfLayoutSize.tryParse('large'), isNull);
      expect(TfLayoutSize.tryParse(null), isNull);
      expect(TfLayoutSize.compact.label, 'compact');
      expect(TfLayoutSize.medium.label, 'medium');
      expect(TfLayoutSize.expanded.label, 'expanded');
    });
  });

  group('shell and background', () {
    test('parses valid shell values', () {
      final config = TfLayoutConfig.fromJson({
        'shell': {
          'home': 'forum',
          'nav': {
            'order': ['admin', 'account', 'forum', 'announcement', 'chat'],
            'hidden': ['admin', 'admin', 'nope', 'chat'],
            'compact_style': 'bar',
            'label_mode': 'never',
            'expanded_style': 'drawer',
          },
          'app_bar': {
            'mode': 'floating',
            'height': 'tall',
            'opacity': 55,
            'blur': 5,
            'border': false,
            'items': ['search', 'brand', 'search', 'bogus'],
            'hidden_items': ['brand', 'bogus'],
          },
        },
      });
      expect(config.shell.home, 'forum');
      expect(config.shell.nav.order.first, 'admin');
      expect(config.shell.nav.hidden, ['admin', 'chat']);
      expect(config.shell.nav.labelMode, 'never');
      expect(config.shell.nav.expandedStyle, 'drawer');
      expect(config.shell.appBar.mode, 'floating');
      expect(config.shell.appBar.height, 'tall');
      expect(config.shell.appBar.opacity, 55);
      expect(config.shell.appBar.blur, 5);
      expect(config.shell.appBar.border, isFalse);
      expect(config.shell.appBar.items, ['search', 'brand']);
      expect(config.shell.appBar.hiddenItems, ['brand']);
      expect(config.shell.appBar.effectiveItems, ['search']);
    });

    test('invalid shell fields fall back field by field', () {
      final config = TfLayoutConfig.fromJson({
        'shell': {
          'home': 'admin',
          'nav': {
            'order': ['chat', 'forum'],
            'hidden': 'chat',
            'compact_style': 'floating_bar',
            'label_mode': 'sometimes',
            'expanded_style': 'bottom',
          },
          'app_bar': {
            'mode': 'sticky',
            'height': 'huge',
            'opacity': 10,
            'blur': 99,
            'border': 'yes',
            'items': 'brand',
            'hidden_items': 'title',
          },
        },
      });
      expect(config.shell.home, 'chat');
      expect(config.shell.nav.order, kLayoutBranches);
      expect(config.shell.nav.hidden, isEmpty);
      expect(config.shell.nav.compactStyle, 'bar');
      expect(config.shell.nav.labelMode, 'selected');
      expect(config.shell.nav.expandedStyle, 'rail');
      expect(config.shell.appBar.mode, 'pinned');
      expect(config.shell.appBar.height, 'normal');
      expect(config.shell.appBar.opacity, 92);
      expect(config.shell.appBar.blur, 14);
      expect(config.shell.appBar.border, isTrue);
      expect(config.shell.appBar.items, [
        'brand',
        'title',
        'search',
        'account',
      ]);
      expect(config.shell.appBar.hiddenItems, isEmpty);
    });

    test('nav order requires a full unique permutation', () {
      final duplicate = TfLayoutConfig.fromJson({
        'shell': {
          'nav': {
            'order': ['chat', 'chat', 'forum', 'account', 'admin'],
          },
        },
      });
      expect(duplicate.shell.nav.order, kLayoutBranches);
      final invalid = TfLayoutConfig.fromJson({
        'shell': {
          'nav': {
            'order': ['chat', 'forum', 'account', 'admin', 'other'],
          },
        },
      });
      expect(invalid.shell.nav.order, kLayoutBranches);
      final extra = TfLayoutConfig.fromJson({
        'shell': {
          'nav': {
            'order': ['chat', 'announcement', 'forum', 'account', 'admin'],
          },
        },
      });
      expect(extra.shell.nav.order, kLayoutBranches);
    });

    test('background validates ranges, fit and URL', () {
      final valid = TfLayoutConfig.fromJson({
        'background': {
          'image_url': 'https://cdn.example.com/bg.png',
          'fit': 'contain',
          'dim': 35,
          'blur': 6,
          'scale': 150,
        },
      }).background;
      expect(valid.imageUrl, 'https://cdn.example.com/bg.png');
      expect(valid.fit, 'contain');
      expect(valid.dim, 35);
      expect(valid.blur, 6);
      expect(valid.scale, 150);

      final invalid = TfLayoutConfig.fromJson({
        'background': {
          'image_url': 'javascript:alert(1)',
          'fit': 'stretch',
          'dim': 101,
          'blur': -1,
          'scale': 5,
        },
      }).background;
      expect(invalid.imageUrl, '');
      expect(invalid.fit, 'cover');
      expect(invalid.dim, 14);
      expect(invalid.blur, 0);
      expect(invalid.scale, 100);

      expect(
        TfLayoutBackground.fromJson({'fit': 'repeat', 'scale': 400}).scale,
        400,
      );
      expect(
        TfLayoutBackground.fromJson({'dim': 0, 'blur': 36, 'scale': 10}).dim,
        0,
      );
    });
  });

  group('styles', () {
    test('parses all style fields including border and frame', () {
      final config = TfLayoutConfig.fromJson({
        'styles': [
          {
            'id': 'glass-card',
            'name': 'Glass',
            'bg': '#112233',
            'accent': '#AABBCC',
            'opacity': 60,
            'blur': 12,
            'radius': 18,
            'border': {'color': '#FFAA00', 'width': 2.5, 'opacity': 70},
            'shadow': 'lifted',
            'frame': {
              'image_url': '/res/frames/gilded.png',
              'slice': 24,
              'width': 12,
              'fill': true,
            },
          },
        ],
      });
      expect(config.styles, hasLength(1));
      final style = config.styles.single;
      expect(style.id, 'glass-card');
      expect(style.name, 'Glass');
      expect(style.bg, '#112233');
      expect(style.accent, '#AABBCC');
      expect(style.opacity, 60);
      expect(style.blur, 12);
      expect(style.radius, 18);
      expect(style.border?.color, '#FFAA00');
      expect(style.border?.width, 2.5);
      expect(style.border?.opacity, 70);
      expect(style.shadow, TfCardShadow.lifted);
      expect(style.frame?.imageUrl, '/res/frames/gilded.png');
      expect(style.frame?.slice, 24);
      expect(style.frame?.width, 12);
      expect(style.frame?.fill, isTrue);
      expect(config.styleById('glass-card'), same(style));
      expect(config.styleById('missing'), isNull);
      expect(config.styleById(null), isNull);
      expect(config.styleById(''), isNull);
    });

    test('invalid style fields fall back field by field', () {
      final config = TfLayoutConfig.fromJson({
        'styles': [
          {
            'id': 'broken',
            'name': 'x' * 41,
            'bg': 'red',
            'accent': '#12345',
            'opacity': 9,
            'blur': 37,
            'radius': 41,
            'border': 'nope',
            'shadow': 'hard',
            'frame': {'image_url': '/res/frames/a.svg'},
          },
          {
            'id': 'range',
            'name': 'ok',
            'opacity': '50',
            'blur': true,
            'radius': -1,
            'border': {'color': 'bad', 'width': 9, 'opacity': 101},
            'frame': {'image_url': 'javascript:alert(1)'},
          },
          {'id': 'BAD ID'},
          {'id': 'broken'},
          'not-a-map',
        ],
      });
      expect(config.styles.map((s) => s.id), ['broken', 'range']);
      final broken = config.styles[0];
      expect(broken.name, '');
      expect(broken.bg, '#FFFFFF');
      expect(broken.accent, '#000000');
      expect(broken.opacity, 100);
      expect(broken.blur, 0);
      expect(broken.radius, isNull);
      expect(broken.border, isNull);
      expect(broken.shadow, TfCardShadow.none);
      expect(broken.frame, isNull);

      final range = config.styles[1];
      expect(range.name, 'ok');
      expect(range.opacity, 100);
      expect(range.blur, 0);
      expect(range.radius, isNull);
      expect(range.border?.color, '#FFFFFF');
      expect(range.border?.width, 1);
      expect(range.border?.opacity, 100);
      expect(range.frame, isNull);
    });

    test('style ids are validated, deduplicated and capped at 16', () {
      final many = <Map<String, dynamic>>[
        for (var i = 0; i < 20; i++) {'id': 's$i', 'name': 'Style $i'},
      ];
      many.insert(1, {'id': 'UPPER', 'name': 'Invalid'});
      many.add({'id': 's0', 'name': 'Duplicate'});
      final config = TfLayoutConfig.fromJson({'styles': many});
      expect(config.styles, hasLength(16));
      expect(config.styles.first.id, 's0');
      expect(config.styles.first.name, 'Style 0');
      expect(config.styles.map((s) => s.id).toSet().length, 16);
    });

    test('style fromJson accepts a fallback id', () {
      final fallback = TfCardStyle.fromJson({'name': 'No id'}, 'fallback');
      expect(fallback.id, 'fallback');
      final invalid = TfCardStyle.fromJson({'id': 'BAD ID'}, 'fallback');
      expect(invalid.id, 'fallback');
      final primary = TfCardStyle.fromJson({'id': 'real'}, 'fallback');
      expect(primary.id, 'real');
    });

    test('border and frame helpers validate numeric ranges', () {
      final border = TfLayoutBorder.fromJson({
        'color': '#010203',
        'width': 4,
        'opacity': 0,
      });
      expect(border.color, '#010203');
      expect(border.width, 4);
      expect(border.opacity, 0);
      final borderDefaults = TfLayoutBorder.fromJson({'width': 5});
      expect(borderDefaults.width, 1);
      expect(borderDefaults.color, '#FFFFFF');
      final frame = TfLayoutFrame.fromJson({
        'image_url': '/res/frames/vermilion.png?x=1',
        'slice': 64,
        'width': 0,
        'fill': true,
      });
      expect(frame.imageUrl, '/res/frames/vermilion.png?x=1');
      expect(frame.slice, 64);
      expect(frame.width, 0);
      expect(frame.fill, isTrue);
      final frameDefaults = TfLayoutFrame.fromJson({
        'image_url': 'https://cdn.example.com/a.svg',
        'slice': 0,
        'width': 65,
        'fill': 'yes',
      });
      expect(frameDefaults.imageUrl, '');
      expect(frameDefaults.slice, 28);
      expect(frameDefaults.width, 18);
      expect(frameDefaults.fill, isFalse);
    });
  });

  group('blocks and params', () {
    Map<String, dynamic> pageConfig(
      String page,
      String size,
      Map<String, dynamic> layout,
    ) => {
      'pages': {
        page: {size: layout},
      },
    };

    test('parses block fields, defaults and compact span', () {
      final config = TfLayoutConfig.fromJson({
        ...pageConfig('chat', 'compact', {
          'slots': {
            'list_header': [
              {
                'id': 'note-1',
                'type': 'custom_note',
                'span': 4,
                'variant': 'unknown',
                'style': 'missing',
                'accent': 'bad',
                'bg': '#AABBCC',
                'opacity': 101,
                'blur': 5,
                'borderless': true,
                'visible_to': 'root',
                'title': 'Note',
                'params': {'body': 'hello\r\nworld'},
                'overlap': true,
              },
            ],
          },
        }),
        'styles': [
          {'id': 'known'},
        ],
      });
      final layout = config.pageLayout('chat', TfLayoutSize.compact)!;
      final header = layout.slots['list_header']!;
      expect(header.mode, TfLayoutSlotMode.grid);
      expect(header.blocks, hasLength(1));
      final block = header.blocks.single;
      expect(block.id, 'note-1');
      expect(block.type, 'custom_note');
      expect(block.span, 12);
      expect(block.variant, '');
      expect(block.style, '');
      expect(block.accent, '');
      expect(block.bg, '#AABBCC');
      expect(block.opacity, isNull);
      expect(block.blur, 5);
      expect(block.borderless, isTrue);
      expect(block.visibleTo, 'root');
      expect(block.title, 'Note');
      expect(block.params['body'], 'hello\nworld');
      expect(block.overlap, isFalse);
      expect(block.hasFreeCoordinates, isFalse);
      expect(block.x, isNull);
      expect(block.toJson().containsKey('x'), isFalse);
    });

    test('variant fallback and visible_to default per block spec', () {
      final config = TfLayoutConfig.fromJson({
        ...pageConfig('forum', 'expanded', {
          'slots': {
            'main': [
              {'id': 't1', 'type': 'topic_stream', 'span': 8, 'variant': 'bad'},
            ],
            'aside': [
              {'id': 'p1', 'type': 'pending_boards', 'span': 4},
            ],
          },
        }),
      });
      final layout = config.pageLayout('forum', TfLayoutSize.expanded)!;
      final topic = layout.slots['main']!.blocks.single;
      expect(topic.span, 8);
      expect(topic.variant, 'editorial');
      final pending = layout.slots['aside']!.blocks.single;
      expect(pending.variant, '');
      expect(pending.visibleTo, 'admin');
    });

    test('style references resolve and unknown refs clear to empty', () {
      final config = TfLayoutConfig.fromJson({
        'styles': [
          {'id': 'glass'},
        ],
        ...pageConfig('chat', 'expanded', {
          'slots': {
            'list_header': [
              {'id': 'a', 'type': 'masthead', 'style': 'glass'},
              {'id': 'b', 'type': 'masthead', 'style': 'missing'},
            ],
          },
        }),
      });
      final blocks = config
          .pageLayout('chat', TfLayoutSize.expanded)!
          .slots['list_header']!
          .blocks;
      expect(blocks[0].style, 'glass');
      expect(blocks[1].style, '');
      final styleRefParams = TfLayoutConfig.fromJson({
        'styles': [
          {'id': 'glass'},
        ],
        ...pageConfig('chat_detail', 'expanded', {
          'slots': {
            'main': [
              {
                'id': 'm',
                'type': 'message_panel',
                'params': {
                  'bubble': {'self_style': 'glass', 'other_style': 'missing'},
                  'composer': {'style': 'maybe'},
                },
              },
            ],
          },
        }),
      });
      final panel = styleRefParams
          .pageLayout('chat_detail', TfLayoutSize.expanded)!
          .slots['main']!
          .blocks
          .single;
      final bubble = panel.params['bubble'] as Map;
      expect(bubble['self_style'], 'glass');
      expect(bubble['other_style'], '');
      expect((panel.params['composer'] as Map)['style'], '');
    });

    test('params defaults fill in and invalid values fall back', () {
      final config = TfLayoutConfig.fromJson({
        ...pageConfig('chat_detail', 'expanded', {
          'slots': {
            'main': [
              {
                'id': 'm',
                'type': 'message_panel',
                'params': {
                  'unknown': 1,
                  'density': 'tiny',
                  'show_names': 'yes',
                  'show_avatars': 'never',
                  'composer': {
                    'toolbar': ['emoji', 'emoji'],
                    'send_button': 'text',
                    'extra': true,
                  },
                  'bubble': {'shape': 'pill', 'tail': false, 'unknown': 1},
                },
              },
            ],
          },
        }),
      });
      final panel = config
          .pageLayout('chat_detail', TfLayoutSize.expanded)!
          .slots['main']!
          .blocks
          .single;
      expect(panel.params.containsKey('unknown'), isFalse);
      expect(panel.params['density'], 'normal');
      expect(panel.params['show_names'], isTrue);
      expect(panel.params['show_avatars'], 'never');
      expect(panel.params['time_divider'], 'auto');
      final bubble = panel.params['bubble'] as Map;
      expect(bubble['shape'], 'pill');
      expect(bubble['tail'], isFalse);
      expect(bubble['self_style'], '');
      expect(bubble['other_style'], '');
      expect(bubble.containsKey('unknown'), isFalse);
      final composer = panel.params['composer'] as Map;
      expect(composer['toolbar'], ['emoji', 'file', 'image', 'mention']);
      expect(composer['send_button'], 'text');
      expect(composer['style'], '');
      expect(composer.containsKey('extra'), isFalse);

      final defaultsOnly = TfLayoutConfig.fromJson({
        ...pageConfig('chat_detail', 'expanded', {
          'slots': {
            'main': [
              {'id': 'm', 'type': 'message_panel'},
            ],
          },
        }),
      });
      final defaultPanel = defaultsOnly
          .pageLayout('chat_detail', TfLayoutSize.expanded)!
          .slots['main']!
          .blocks
          .single;
      expect(defaultPanel.params['density'], 'normal');
      expect(defaultPanel.params['composer']['toolbar'], [
        'emoji',
        'file',
        'image',
        'mention',
      ]);
    });

    test('invalid numeric params fall back to defaults', () {
      final config = TfLayoutConfig.fromJson({
        ...pageConfig('forum', 'expanded', {
          'slots': {
            'main': [
              {
                'id': 't',
                'type': 'topic_stream',
                'params': {'page_size': 999},
              },
              {
                'id': 't2',
                'type': 'topic_stream',
                'params': {'page_size': '20'},
              },
              {
                'id': 't3',
                'type': 'topic_stream',
                'params': {'page_size': 10},
              },
            ],
          },
        }),
      });
      final blocks = config
          .pageLayout('forum', TfLayoutSize.expanded)!
          .slots['main']!
          .blocks;
      expect(blocks[0].params['page_size'], 20);
      expect(blocks[1].params['page_size'], 20);
      expect(blocks[2].params['page_size'], 10);
    });

    test('settings_entries filters locked hidden entries defensively', () {
      final config = TfLayoutConfig.fromJson({
        ...pageConfig('account', 'expanded', {
          'slots': {
            'header': [
              {'id': 'p', 'type': 'profile_card'},
            ],
            'main': [
              {
                'id': 's',
                'type': 'settings_entries',
                'params': {
                  'order': ['profile', 'security', 'about'],
                  'hidden': [
                    'change_password',
                    'session_devices',
                    'security',
                  ],
                },
              },
            ],
          },
        }),
      });
      final block = config
          .pageLayout('account', TfLayoutSize.expanded)!
          .slots['main']!
          .blocks
          .single;
      expect(block.params['hidden'], ['security']);
      expect(block.params['order'], ['profile', 'security', 'about']);

      final invalidPattern = TfLayoutConfig.fromJson({
        ...pageConfig('account', 'expanded', {
          'slots': {
            'header': [
              {'id': 'p', 'type': 'profile_card'},
            ],
            'main': [
              {
                'id': 's',
                'type': 'settings_entries',
                'params': {
                  'order': ['Bad Entry'],
                  'hidden': ['change_password', 'bad entry'],
                },
              },
            ],
          },
        }),
      });
      final badBlock = invalidPattern
          .pageLayout('account', TfLayoutSize.expanded)!
          .slots['main']!
          .blocks
          .single;
      expect(badBlock.params['order'], isEmpty);
      expect(badBlock.params['hidden'], isEmpty);
    });

    test('unknown block types, slots, pages and sizes are skipped', () {
      final config = TfLayoutConfig.fromJson({
        'pages': {
          'chat': {
            'compact': {
              'slots': {
                'list_header': [
                  {'id': 'ok', 'type': 'masthead'},
                  {'id': 'bad', 'type': 'does_not_exist'},
                  {'id': 'wrong', 'type': 'message_panel'},
                  'garbage',
                ],
                'ghost_slot': [
                  {'id': 'x', 'type': 'custom_note'},
                ],
              },
            },
            'huge': {
              'slots': {
                'list': [
                  {'id': 'c', 'type': 'conversation_list'},
                ],
              },
            },
          },
          'unknown_page': {'compact': _gridSlot([])},
        },
      });
      expect(config.pages.containsKey('unknown_page'), isFalse);
      final layout = config.pageLayout('chat', TfLayoutSize.compact)!;
      expect(layout.slots.keys, isA<Iterable>());
      expect(layout.slots.containsKey('ghost_slot'), isFalse);
      final headerTypes = layout.slots['list_header']!.blocks.map(
        (b) => b.type,
      );
      expect(headerTypes, ['masthead']);
      expect(layout.slots['list']!.blocks.single.type, 'conversation_list');
    });
  });

  group('required blocks and layout parsing', () {
    test('missing required blocks are auto-added to grid slots', () {
      final config = TfLayoutConfig.fromJson({
        'pages': {
          'chat': {
            'compact': {
              'slots': {
                'list_header': [
                  {'id': 'n1', 'type': 'custom_note', 'span': 4},
                ],
              },
            },
          },
        },
      });
      final layout = config.pageLayout('chat', TfLayoutSize.compact)!;
      expect(layout.slots.keys, containsAll(['list_header', 'list']));
      final listSlot = layout.slots['list']!;
      expect(listSlot.mode, TfLayoutSlotMode.grid);
      expect(listSlot.blocks, hasLength(1));
      final auto = listSlot.blocks.single;
      expect(auto.type, 'conversation_list');
      expect(auto.id, 'auto-conversation_list');
      expect(auto.span, 12);
      expect(auto.variant, 'comfortable');
      expect(auto.visibleTo, 'all');
    });

    test(
      'missing required blocks are auto-added to free slots with coords',
      () {
        final config = TfLayoutConfig.fromJson({
          'pages': {
            'chat_detail': {
              'compact': {
                'slots': {
                  'main': {
                    'mode': 'free',
                    'design_width': 390,
                    'blocks': [
                      {
                        'id': 'n1',
                        'type': 'custom_note',
                        'x': 0,
                        'y': 100,
                        'w': 100,
                        'h': 180,
                      },
                    ],
                  },
                },
              },
            },
          },
        });
        final layout = config.pageLayout('chat_detail', TfLayoutSize.compact)!;
        final top = layout.slots['top']!;
        expect(top.mode, TfLayoutSlotMode.grid);
        expect(top.blocks.single.type, 'chat_header');
        expect(top.blocks.single.id, 'auto-chat_header');
        final main = layout.slots['main']!;
        expect(main.mode, TfLayoutSlotMode.free);
        expect(main.designWidth, 390);
        expect(main.blocks, hasLength(2));
        final auto = main.blocks.last;
        expect(auto.type, 'message_panel');
        expect(auto.id, 'auto-message_panel');
        expect(auto.hasFreeCoordinates, isTrue);
        expect(auto.x, 0);
        expect(auto.y, 280);
        expect(auto.w, 100);
        expect(auto.h, 640);
        expect(auto.span, 12);
      },
    );

    test('auto blocks get unique ids on collisions', () {
      final config = TfLayoutConfig.fromJson({
        'pages': {
          'chat_detail': {
            'compact': {
              'slots': {
                'top': [
                  {'id': 'auto-chat_header', 'type': 'group_notice'},
                ],
              },
            },
          },
        },
      });
      final layout = config.pageLayout('chat_detail', TfLayoutSize.compact)!;
      final ids = layout.slots['top']!.blocks.map((b) => b.id).toList();
      expect(ids, ['auto-chat_header', 'auto-chat_header-2']);
    });

    test('free blocks clamp coordinates and respect min size', () {
      final config = TfLayoutConfig.fromJson({
        'pages': {
          'forum': {
            'expanded': {
              'slots': {
                'main': {
                  'mode': 'free',
                  'design_width': 1280,
                  'blocks': [
                    {
                      'id': 'small',
                      'type': 'topic_stream',
                      'x': 0,
                      'y': 0,
                      'w': 5,
                      'h': 10,
                      'z': 0,
                      'rotate': 999,
                    },
                    {
                      'id': 'overflow',
                      'type': 'topic_stream',
                      'x': 90,
                      'y': 5900,
                      'w': 50,
                      'h': 240,
                    },
                    {
                      'id': 'bad',
                      'type': 'board_directory',
                      'x': 200,
                      'y': -5,
                      'w': 0,
                      'h': -1,
                      'z': 999,
                      'rotate': -30,
                    },
                  ],
                },
              },
            },
          },
        },
      });
      final slot = config
          .pageLayout('forum', TfLayoutSize.expanded)!
          .slots['main']!;
      expect(slot.mode, TfLayoutSlotMode.free);
      expect(slot.designWidth, 1280);
      final small = slot.blocks[0];
      expect(small.w, 25);
      expect(small.h, 240);
      expect(small.z, 1);
      expect(small.rotate, 0);
      final overflow = slot.blocks[1];
      expect(overflow.x, 90);
      expect(overflow.w, 10);
      expect(overflow.y, 0);
      expect(overflow.h, 560);
      final bad = slot.blocks[2];
      expect(bad.x, 0);
      expect(bad.y, 0);
      expect(bad.w, 100);
      expect(bad.h, 260);
      expect(bad.z, 999);
      expect(bad.rotate, -30);
    });

    test('message_panel is full width on compact free slots', () {
      final config = TfLayoutConfig.fromJson({
        'pages': {
          'chat_detail': {
            'compact': {
              'slots': {
                'top': [
                  {'id': 'h', 'type': 'chat_header'},
                ],
                'main': {
                  'mode': 'free',
                  'design_width': 390,
                  'blocks': [
                    {
                      'id': 'm',
                      'type': 'message_panel',
                      'x': 20,
                      'y': 0,
                      'w': 50,
                      'h': 100,
                    },
                  ],
                },
              },
            },
          },
        },
      });
      final panel = config
          .pageLayout('chat_detail', TfLayoutSize.compact)!
          .slots['main']!
          .blocks
          .single;
      expect(panel.x, 0);
      expect(panel.w, 100);
      expect(panel.h, 360);
    });

    test('slot design_width and mode tolerate bad values', () {
      final bareList = TfSlotLayout.fromJson(
        [
          {'id': 'b', 'type': 'board_directory'},
        ],
        page: 'forum',
        slot: 'main',
        size: TfLayoutSize.expanded,
      );
      expect(bareList.mode, TfLayoutSlotMode.grid);
      expect(bareList.designWidth, 1280);
      expect(bareList.blocks.single.id, 'b');

      final freeLow = TfSlotLayout.fromJson(
        {'mode': 'free', 'design_width': 50, 'blocks': []},
        page: 'forum',
        slot: 'main',
        size: TfLayoutSize.expanded,
      );
      expect(freeLow.mode, TfLayoutSlotMode.free);
      expect(freeLow.designWidth, 200);

      final freeHigh = TfSlotLayout.fromJson(
        {'mode': 'free', 'design_width': 99999, 'blocks': []},
        page: 'forum',
        slot: 'main',
        size: TfLayoutSize.expanded,
      );
      expect(freeHigh.designWidth, 4096);

      final freeBadWidth = TfSlotLayout.fromJson(
        {'mode': 'free', 'design_width': 'wide', 'blocks': []},
        page: 'forum',
        slot: 'main',
        size: TfLayoutSize.medium,
      );
      expect(freeBadWidth.designWidth, 768);

      final badMode = TfSlotLayout.fromJson(
        {'mode': 'weird', 'blocks': []},
        page: 'forum',
        slot: 'main',
        size: TfLayoutSize.compact,
      );
      expect(badMode.mode, TfLayoutSlotMode.grid);
      expect(badMode.designWidth, 390);
    });

    test('overlap only allowed in free mode for allow_overlap blocks', () {
      final config = TfLayoutConfig.fromJson({
        'pages': {
          'chat': {
            'expanded': {
              'slots': {
                'list_header': [
                  {'id': 'grid-m', 'type': 'masthead', 'overlap': true},
                ],
                'empty_detail': {
                  'mode': 'free',
                  'design_width': 1280,
                  'blocks': [
                    {
                      'id': 'free-m',
                      'type': 'custom_note',
                      'overlap': true,
                      'x': 0,
                      'y': 0,
                      'w': 100,
                      'h': 120,
                    },
                    {
                      'id': 'free-s',
                      'type': 'welcome_card',
                      'overlap': true,
                      'x': 0,
                      'y': 100,
                      'w': 100,
                      'h': 180,
                    },
                  ],
                },
              },
            },
          },
        },
      });
      final layout = config.pageLayout('chat', TfLayoutSize.expanded)!;
      expect(layout.slots['list_header']!.blocks.single.overlap, isFalse);
      final freeBlocks = layout.slots['empty_detail']!.blocks;
      expect(freeBlocks[0].overlap, isTrue);
      expect(freeBlocks[1].overlap, isFalse);
    });

    test('duplicate and missing block ids are regenerated uniquely', () {
      final config = TfLayoutConfig.fromJson({
        'pages': {
          'chat': {
            'expanded': {
              'slots': {
                'list_header': [
                  {'id': 'dup', 'type': 'masthead'},
                  {'id': 'dup', 'type': 'masthead'},
                  {'type': 'masthead'},
                  {'id': 'BAD ID', 'type': 'masthead'},
                ],
              },
            },
          },
        },
      });
      final blocks = config
          .pageLayout('chat', TfLayoutSize.expanded)!
          .slots['list_header']!
          .blocks;
      final ids = blocks.map((b) => b.id).toList();
      expect(ids.first, 'dup');
      expect(ids.toSet().length, ids.length);
      for (final id in ids) {
        expect(RegExp(r'^[a-z0-9_-]{1,48}$').hasMatch(id), isTrue, reason: id);
      }
      final second = config
          .pageLayout('chat', TfLayoutSize.expanded)!
          .slots['list']!
          .blocks
          .single;
      expect(second.id, 'auto-conversation_list');
    });

    test('blocks are capped at 24 per page and size', () {
      final blocks = <Map<String, dynamic>>[
        for (var i = 0; i < 30; i++)
          {'id': 'n$i', 'type': 'custom_note', 'span': 6},
      ];
      final config = TfLayoutConfig.fromJson({
        'pages': {
          'chat': {
            'expanded': {
              'slots': {
                'list_header': blocks,
                'list': [
                  {'id': 'conv', 'type': 'conversation_list'},
                ],
              },
            },
          },
        },
      });
      final layout = config.pageLayout('chat', TfLayoutSize.expanded)!;
      var total = 0;
      for (final slot in layout.slots.values) {
        total += slot.blocks.length;
      }
      expect(total, 24);
      expect(
        layout.slots['list']!.blocks.map((b) => b.type),
        contains('conversation_list'),
      );
    });
  });

  group('page size fallback', () {
    TfLayoutConfig build() => TfLayoutConfig.fromJson({
      'pages': {
        'chat': {
          'compact': {
            'slots': {
              'list': [
                {'id': 'chat-compact', 'type': 'conversation_list'},
              ],
            },
          },
        },
        'chat_detail': {
          'compact': {
            'slots': {
              'top': [
                {'id': 'detail-top', 'type': 'chat_header'},
              ],
              'main': [
                {'id': 'detail-main', 'type': 'message_panel'},
              ],
            },
          },
          'expanded': {
            'slots': {
              'top': [
                {'id': 'detail-top-exp', 'type': 'chat_header'},
              ],
              'main': [
                {'id': 'detail-main-exp', 'type': 'message_panel'},
              ],
            },
          },
        },
        'forum': {
          'compact': {
            'slots': {
              'main': [
                {'id': 'forum-compact', 'type': 'topic_stream'},
              ],
            },
          },
          'expanded': {
            'slots': {
              'main': [
                {'id': 'forum-expanded', 'type': 'topic_stream'},
              ],
            },
          },
        },
        'admin': {
          'compact': {
            'slots': {
              'main': [
                {'id': 'admin-compact', 'type': 'custom_note'},
              ],
            },
          },
          'expanded': {
            'slots': {
              'main': [
                {'id': 'admin-expanded', 'type': 'custom_note'},
              ],
            },
          },
        },
      },
    });

    test('medium falls back per page and admin compact is ignored', () {
      final config = build();
      final forumMedium = config.pageLayout('forum', TfLayoutSize.medium)!;
      expect(forumMedium.slots['main']!.blocks.single.id, 'forum-expanded');
      final chatMedium = config.pageLayout('chat', TfLayoutSize.medium)!;
      expect(chatMedium.slots['list']!.blocks.single.id, 'chat-compact');
      final detailMedium = config.pageLayout(
        'chat_detail',
        TfLayoutSize.medium,
      )!;
      expect(detailMedium.slots['main']!.blocks.single.id, 'detail-main');
      final adminMedium = config.pageLayout('admin', TfLayoutSize.medium)!;
      expect(adminMedium.slots['main']!.blocks.single.id, 'admin-expanded');
      expect(config.pages['admin']![TfLayoutSize.compact], isNull);
      expect(config.pageLayout('admin', TfLayoutSize.compact), isNull);
      expect(config.hasPageConfig('admin', TfLayoutSize.compact), isFalse);
      expect(config.toJson()['pages']['admin']['compact'], isNull);
      expect(config.hasPageConfig('forum', TfLayoutSize.medium), isTrue);
      expect(config.hasPageConfig('unknown', TfLayoutSize.medium), isFalse);
      expect(config.pageLayout('account', TfLayoutSize.medium), isNull);
      expect(config.pageLayout('forum', TfLayoutSize.compact), isNotNull);
      expect(config.pageLayout('forum', TfLayoutSize.expanded), isNotNull);
    });

    test('fallback returns null when fallback size is unconfigured', () {
      final config = TfLayoutConfig.fromJson({
        'pages': {
          'forum': {
            'compact': {
              'slots': {
                'main': [
                  {'id': 'f', 'type': 'topic_stream'},
                ],
              },
            },
          },
        },
      });
      expect(config.pageLayout('forum', TfLayoutSize.medium), isNull);
      expect(config.hasPageConfig('forum', TfLayoutSize.medium), isFalse);
      final noFallback = TfLayoutConfig.fromJson({
        'pages': {
          'account': {
            'expanded': {
              'slots': {
                'header': [
                  {'id': 'p', 'type': 'profile_card'},
                ],
                'main': [
                  {'id': 's', 'type': 'settings_entries'},
                ],
              },
            },
          },
        },
      });
      expect(noFallback.pageLayout('account', TfLayoutSize.medium), isNull);
      expect(
        noFallback.pageLayout('account', TfLayoutSize.expanded),
        isNotNull,
      );
    });

    test('invalid page-size payloads become null and auto-fill others', () {
      final config = TfLayoutConfig.fromJson({
        'pages': {
          'chat': {'compact': 'broken', 'medium': {}, 'expanded': 5},
          'account': {
            'compact': {'slots': {}},
          },
        },
      });
      expect(config.pages['chat']![TfLayoutSize.compact], isNull);
      final medium = config.pages['chat']![TfLayoutSize.medium]!;
      expect(medium.slots['list']!.blocks.single.type, 'conversation_list');
      expect(config.pages['chat']![TfLayoutSize.expanded], isNull);
      final account = config.pages['account']![TfLayoutSize.compact]!;
      expect(account.slots['header']!.blocks.single.type, 'profile_card');
      expect(account.slots['main']!.blocks.single.type, 'settings_entries');
    });
  });

  group('text, unicode and URLs', () {
    test('title enforces 60 unicode scalars and rejects control chars', () {
      final emojiTitle = '🐟' * 60;
      final config = TfLayoutConfig.fromJson({
        'pages': {
          'chat': {
            'expanded': {
              'slots': {
                'list_header': [
                  {'id': 'a', 'type': 'masthead', 'title': emojiTitle},
                  {'id': 'b', 'type': 'masthead', 'title': '${'🐟' * 61}'},
                  {'id': 'c', 'type': 'masthead', 'title': 'bad\u0001title'},
                  {'id': 'd', 'type': 'masthead', 'title': 'bad\ud800'},
                  {'id': 'e', 'type': 'masthead', 'title': 'bad\rtitle'},
                  {'id': 'f', 'type': 'masthead', 'title': '  spaced  '},
                ],
              },
            },
          },
        },
      });
      final blocks = config
          .pageLayout('chat', TfLayoutSize.expanded)!
          .slots['list_header']!
          .blocks;
      expect(blocks[0].title, emojiTitle);
      expect(blocks[1].title, '');
      expect(blocks[2].title, '');
      expect(blocks[3].title, '');
      expect(blocks[4].title, '');
      expect(blocks[5].title, 'spaced');
    });

    test('multiline params normalize CRLF and enforce scalar limits', () {
      final body = 'a' * 1999 + '🐟';
      final config = TfLayoutConfig.fromJson({
        'pages': {
          'chat': {
            'expanded': {
              'slots': {
                'list_header': [
                  {
                    'id': 'a',
                    'type': 'custom_note',
                    'params': {'body': 'line1\r\nline2\rline3'},
                  },
                  {
                    'id': 'b',
                    'type': 'custom_note',
                    'params': {'body': body},
                  },
                  {
                    'id': 'c',
                    'type': 'custom_note',
                    'params': {'body': 'x' * 2001},
                  },
                  {
                    'id': 'd',
                    'type': 'custom_note',
                    'params': {'body': 'bad\u0001'},
                  },
                ],
              },
            },
          },
        },
      });
      final blocks = config
          .pageLayout('chat', TfLayoutSize.expanded)!
          .slots['list_header']!
          .blocks;
      expect(blocks[0].params['body'], 'line1\nline2\nline3');
      expect(blocks[1].params['body'], body);
      expect(blocks[2].params['body'], '');
      expect(blocks[3].params['body'], '');
    });

    test('style names count unicode scalars and strip CRLF', () {
      final emoji = '🐟' * 40;
      final config = TfLayoutConfig.fromJson({
        'styles': [
          {'id': 'a', 'name': emoji},
          {'id': 'b', 'name': '${'🐟' * 41}'},
          {'id': 'c', 'name': 'bad\u0007name'},
          {'id': 'd', 'name': '  trimmed?  '},
        ],
      });
      expect(config.styles[0].name, emoji);
      expect(config.styles[1].name, '');
      expect(config.styles[2].name, '');
      expect(config.styles[3].name, 'trimmed?');
    });
  });

  group('round-trip', () {
    test('toJson/fromJson preserves a rich configuration', () {
      final source = TfLayoutConfig.fromJson({
        'schema': 1,
        'shell': {
          'home': 'account',
          'nav': {
            'order': ['account', 'chat', 'forum', 'announcement', 'admin'],
            'hidden': ['admin'],
            'compact_style': 'bar',
            'label_mode': 'always',
            'expanded_style': 'drawer',
          },
          'app_bar': {
            'mode': 'static',
            'height': 'compact',
            'opacity': 65,
            'blur': 18,
            'border': false,
            'items': ['title', 'search'],
            'hidden_items': ['search'],
          },
        },
        'background': {
          'image_url': 'https://cdn.example.com/bg.png',
          'fit': 'contain',
          'dim': 30,
          'blur': 4,
          'scale': 150,
        },
        'styles': [
          {
            'id': 'glass',
            'name': 'Glass',
            'bg': '#112233',
            'accent': '#AABBCC',
            'opacity': 70,
            'blur': 10,
            'radius': 16,
            'border': {'color': '#FFFFFF', 'width': 1.5, 'opacity': 80},
            'shadow': 'soft',
            'frame': {
              'image_url': '/res/frames/gilded.png',
              'slice': 20,
              'width': 10,
              'fill': true,
            },
          },
        ],
        'pages': {
          'chat': {
            'expanded': {
              'slots': {
                'list_header': [
                  {
                    'id': 'm1',
                    'type': 'masthead',
                    'span': 6,
                    'variant': 'center',
                    'style': 'glass',
                    'accent': '#112233',
                    'bg': '#445566',
                    'opacity': 50,
                    'blur': 8,
                    'borderless': true,
                    'visible_to': 'member',
                    'title': 'Hello',
                  },
                ],
                'list': [
                  {'id': 'c1', 'type': 'conversation_list', 'variant': 'card'},
                ],
                'empty_detail': {
                  'mode': 'free',
                  'design_width': 1000,
                  'blocks': [
                    {
                      'id': 'w1',
                      'type': 'welcome_card',
                      'x': 10,
                      'y': 20,
                      'w': 50,
                      'h': 200,
                      'z': 3,
                      'rotate': -15,
                      'overlap': true,
                    },
                    {
                      'id': 'n1',
                      'type': 'custom_note',
                      'x': 0,
                      'y': 300,
                      'w': 100,
                      'h': 180,
                      'overlap': true,
                      'params': {'body': 'Hi\r\nthere'},
                    },
                  ],
                },
              },
            },
          },
          'chat_detail': {
            'expanded': {
              'slots': {
                'top': [
                  {'id': 'h1', 'type': 'chat_header'},
                ],
                'main': [
                  {
                    'id': 'p1',
                    'type': 'message_panel',
                    'variant': 'flat',
                    'params': {
                      'bubble': {
                        'shape': 'pill',
                        'tail': false,
                        'self_style': 'glass',
                      },
                      'density': 'compact',
                      'composer': {
                        'style': 'glass',
                        'toolbar': ['emoji', 'image'],
                        'send_button': 'text',
                      },
                    },
                  },
                ],
              },
            },
          },
        },
      });
      final encoded = jsonDecode(jsonEncode(source.toJson()));
      final round = TfLayoutConfig.fromJson(encoded);
      expect(round.toJson(), source.toJson());
      expect(round.shell.appBar.effectiveItems, ['title']);
      final free = round
          .pageLayout('chat', TfLayoutSize.expanded)!
          .slots['empty_detail']!;
      expect(free.mode, TfLayoutSlotMode.free);
      expect(free.designWidth, 1000);
      expect(free.blocks[0].x, 10);
      expect(free.blocks[0].y, 20);
      expect(free.blocks[0].w, 50);
      expect(free.blocks[0].h, 200);
      expect(free.blocks[0].z, 3);
      expect(free.blocks[0].rotate, -15);
      expect(free.blocks[0].overlap, isFalse);
      expect(free.blocks[1].overlap, isTrue);
      expect(free.blocks[1].params['body'], 'Hi\nthere');
      final panel = round
          .pageLayout('chat_detail', TfLayoutSize.expanded)!
          .slots['main']!
          .blocks
          .single;
      expect(panel.variant, 'flat');
      expect(panel.params['density'], 'compact');
      expect((panel.params['bubble'] as Map)['self_style'], 'glass');
    });

    test('copyWith replaces selected sections', () {
      const base = TfLayoutConfig.builtIn;
      final copy = base.copyWith(
        schema: 2,
        shell: const TfShellConfig(home: 'forum'),
        background: const TfLayoutBackground(dim: 50),
      );
      expect(copy.schema, 2);
      expect(copy.shell.home, 'forum');
      expect(copy.background.dim, 50);
      expect(copy.styles, base.styles);
      expect(copy.pages, base.pages);
      expect(base.schema, 1);
    });
  });

  group('block spec metadata', () {
    late Map<String, dynamic> manifest;

    setUpAll(() {
      final file = _manifestFile();
      expect(
        file.existsSync(),
        isTrue,
        reason: 'layout-blocks.json not found at ${file.path}',
      );
      manifest = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    });

    test('block specs match the server manifest', () {
      final blocks = manifest['blocks'] as Map<String, dynamic>;
      expect(kLayoutBlocks.length, blocks.length);
      expect(kLayoutBlocks.keys.toSet(), blocks.keys.toSet());

      for (final entry in blocks.entries) {
        final type = entry.key;
        final json = entry.value as Map<String, dynamic>;
        final spec = kLayoutBlocks[type]!;
        expect(spec.type, type);
        expect(spec.label, json['label'], reason: '$type.label');
        expect(spec.variants, json['variants'], reason: '$type.variants');
        expect(
          spec.defaultSpan,
          json['default_span'],
          reason: '$type.default_span',
        );
        final minSize = json['min_size'] as Map<String, dynamic>;
        expect(spec.minWidth, minSize['w'], reason: '$type.min_size.w');
        expect(spec.minHeight, minSize['h'], reason: '$type.min_size.h');
        expect(
          spec.defaultHeight,
          json['default_height'],
          reason: '$type.default_height',
        );
        expect(
          spec.allowOverlap,
          json['allow_overlap'],
          reason: '$type.allow_overlap',
        );
        expect(
          spec.defaultVisibleTo,
          json['default_visible_to'],
          reason: '$type.default_visible_to',
        );
        expect(
          spec.fullWidthOnCompact,
          json['full_width_on_compact'] ?? false,
          reason: '$type.full_width_on_compact',
        );
        expect(
          spec.lockedEntries,
          json['locked_entries'] ?? <String>[],
          reason: '$type.locked_entries',
        );
        expect(
          spec.params,
          json['params'] ?? <String, dynamic>{},
          reason: '$type.params',
        );
      }
    });

    test('page, slot and required metadata match the server manifest', () {
      final pages = manifest['pages'] as Map<String, dynamic>;
      expect(kLayoutPages.keys.toSet(), pages.keys.toSet());
      expect(kLayoutPages.keys.toSet(), TfLayoutConfig.pageNames.toSet());
      for (final entry in pages.entries) {
        final page = entry.key;
        final json = entry.value as Map<String, dynamic>;
        final spec = kLayoutPages[page]!;
        expect(spec.page, page);
        expect(spec.sizes, json['sizes'], reason: '$page.sizes');
        expect(
          spec.reservedSizes,
          json['reserved_sizes'] ?? <String>[],
          reason: '$page.reserved_sizes',
        );
        expect(
          spec.mediumFallback,
          json['medium_fallback'],
          reason: '$page.medium_fallback',
        );
        final slots = json['slots'] as Map<String, dynamic>;
        expect(
          spec.slots.keys.toSet(),
          slots.keys.toSet(),
          reason: '$page.slots',
        );
        for (final slotEntry in slots.entries) {
          final slotName = slotEntry.key;
          final slotJson = slotEntry.value as Map<String, dynamic>;
          final slotSpec = spec.slots[slotName]!;
          expect(slotSpec.name, slotName);
          expect(
            slotSpec.sizes,
            slotJson['sizes'],
            reason: '$page.$slotName.sizes',
          );
          expect(
            slotSpec.blocks,
            slotJson['blocks'],
            reason: '$page.$slotName.blocks',
          );
          expect(
            slotSpec.required,
            slotJson['required'] ?? <String>[],
            reason: '$page.$slotName.required',
          );
          for (final type in slotSpec.blocks) {
            expect(
              kLayoutBlocks.containsKey(type),
              isTrue,
              reason: '$page.$slotName references unknown block $type',
            );
          }
          for (final type in slotSpec.required) {
            expect(
              slotSpec.blocks.contains(type),
              isTrue,
              reason: '$page.$slotName requires unlisted block $type',
            );
          }
        }
      }
    });

    test('manifest defaults match built-in shell and background', () {
      final defaults = manifest['defaults'] as Map<String, dynamic>;
      expect(TfLayoutConfig.builtIn.shell.toJson(), defaults['shell']);
      expect(
        TfLayoutConfig.builtIn.background.toJson(),
        defaults['background'],
      );
      expect(manifest['schema'], kLayoutSupportedSchema);
      final limits = manifest['limits'] as Map<String, dynamic>;
      expect(limits['max_blocks_per_page_size'], kLayoutMaxBlocksPerPageSize);
      expect(limits['max_styles'], kLayoutMaxStyles);
      expect(limits['max_free_canvas_height'], kLayoutMaxFreeCanvasHeight);
      expect(limits['max_title'], kLayoutMaxTitle);
      expect(limits['max_custom_note_body'], kLayoutMaxCustomNoteBody);
      expect(limits['max_style_id'], kLayoutMaxStyleId);
      expect(limits['max_styles_name'], kLayoutMaxStyleName);
      expect(limits['min_free_design_width'], kLayoutMinFreeDesignWidth);
      expect(limits['max_free_design_width'], kLayoutMaxFreeDesignWidth);
      expect(limits['max_url'], kLayoutMaxUrl);
      expect(manifest['branches'], kLayoutBranches);
    });

    test('manifest design widths match Dart defaults', () {
      final sizes = manifest['sizes'] as Map<String, dynamic>;
      for (final size in TfLayoutSize.values) {
        final info = sizes[size.name] as Map<String, dynamic>;
        expect(
          kDefaultDesignWidthForSizeName(size.name),
          info['default_design_width'],
          reason: size.name,
        );
        expect(TfLayoutSize.values.length, kLayoutSizeNames.length);
      }
    });
  });
}
