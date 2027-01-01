import 'package:flutter/widgets.dart';

import '../../models/layout_block_specs.dart';
import '../../models/layout_config.dart';
import 'blocks/community_pulse_block.dart';
import 'blocks/custom_note_block.dart';
import 'blocks/invite_card_block.dart';
import 'blocks/masthead_block.dart';
import 'blocks/placeholder_block.dart';
import 'blocks/search_bar_block.dart';

class TfLayoutBlockContext {
  final String page;
  final TfLayoutSize size;
  final TfLayoutConfig config;

  const TfLayoutBlockContext({
    required this.page,
    required this.size,
    required this.config,
  });
}

typedef TfLayoutBlockBuilder =
    Widget Function(
      BuildContext context,
      TfLayoutBlock block,
      TfLayoutBlockContext scope,
    );

Widget _buildPlaceholderBlock(
  BuildContext context,
  TfLayoutBlock block,
  TfLayoutBlockContext scope,
) => TfLayoutPlaceholderBlock(block: block);

class TfLayoutBlockRegistry {
  static final Map<String, TfLayoutBlockBuilder> _builders =
      _createDefaultBuilders();

  static Map<String, TfLayoutBlockBuilder> _createDefaultBuilders() {
    final builders = <String, TfLayoutBlockBuilder>{
      'masthead': buildMastheadBlock,
      'custom_note': buildCustomNoteBlock,
      'search_bar': buildSearchBarBlock,
      'invite_card': buildInviteCardBlock,
      'community_pulse': buildCommunityPulseBlock,
    };
    for (final type in kLayoutBlocks.keys) {
      builders.putIfAbsent(type, () => _buildPlaceholderBlock);
    }
    return builders;
  }

  static void register(String type, TfLayoutBlockBuilder builder) {
    _builders[type] = builder;
  }

  static TfLayoutBlockBuilder? builderFor(String type) => _builders[type];

  static List<String> get types => List.unmodifiable(_builders.keys);

  static Widget build(
    BuildContext context,
    TfLayoutBlock block,
    TfLayoutBlockContext scope,
  ) {
    final builder = builderFor(block.type);
    if (builder == null) return TfLayoutPlaceholderBlock(block: block);
    return builder(context, block, scope);
  }

  @visibleForTesting
  static void resetForTest() {
    _builders
      ..clear()
      ..addAll(_createDefaultBuilders());
  }
}
