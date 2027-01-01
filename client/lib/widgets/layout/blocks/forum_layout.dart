import 'package:flutter/material.dart';

import '../../../models/layout_config.dart';
import '../../../theme/tokens.dart';
import '../page_layout_renderer.dart';
import '../slot_renderer.dart';

class ForumLayoutScope extends InheritedWidget {
  final bool isAside;

  const ForumLayoutScope({
    super.key,
    required this.isAside,
    required super.child,
  });

  static ForumLayoutScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ForumLayoutScope>();

  @override
  bool updateShouldNotify(ForumLayoutScope oldWidget) =>
      oldWidget.isAside != isAside;
}

class ForumLayoutView extends StatelessWidget {
  final TfLayoutConfig config;
  final TfLayoutSize size;
  final Future<void> Function()? onRefresh;
  final WidgetBuilder? fallbackBuilder;
  final bool stacked;
  final bool isAside;
  final EdgeInsetsGeometry padding;
  final double asideWidth;
  final double slotSpacing;

  const ForumLayoutView({
    super.key,
    required this.config,
    required this.size,
    this.onRefresh,
    this.fallbackBuilder,
    this.stacked = false,
    this.isAside = false,
    this.padding = const EdgeInsets.all(TFSpace.lg),
    this.asideWidth = 320,
    this.slotSpacing = TFSpace.lg,
  });

  @override
  Widget build(BuildContext context) {
    final layout = config.pageLayout('forum', size);
    if (layout == null || layout.slots.isEmpty) {
      return (fallbackBuilder ?? (_) => const SizedBox.shrink())(context);
    }

    final asideSlot = layout.slots['aside'];
    final hasAside = asideSlot != null && asideSlot.blocks.isNotEmpty;
    final useRow = !stacked && size == TfLayoutSize.expanded && hasAside;
    final useCompactSlots = size != TfLayoutSize.expanded || stacked;

    final content = TfPageLayoutRenderer(
      page: 'forum',
      size: size,
      config: config,
      fallbackBuilder: fallbackBuilder ?? (_) => const SizedBox.shrink(),
      slotOrder: const ['header', 'main', 'aside'],
      slotSpacing: 0,
      slotLayoutBuilder: (context, slotName, slot, slotWidget) {
        var slotContent = slotWidget;
        if (useCompactSlots && size != TfLayoutSize.compact) {
          slotContent = TfSlotRenderer(
            slot: slot,
            page: 'forum',
            size: TfLayoutSize.compact,
            config: config,
          );
        }
        if (useRow && slotName == 'main') {
          final asideWidget = TfSlotRenderer(
            slot: asideSlot,
            page: 'forum',
            size: size,
            config: config,
          );
          return Padding(
            padding: EdgeInsets.only(bottom: slotSpacing),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 3, child: slotContent),
                const SizedBox(width: TFSpace.lg),
                SizedBox(width: asideWidth, child: asideWidget),
              ],
            ),
          );
        }
        if (useRow && slotName == 'aside') {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: EdgeInsets.only(bottom: slotSpacing),
          child: slotContent,
        );
      },
    );

    Widget scroll = SingleChildScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: padding,
      child: content,
    );
    if (onRefresh != null) {
      scroll = RefreshIndicator(onRefresh: onRefresh!, child: scroll);
    }
    return ForumLayoutScope(isAside: isAside, child: scroll);
  }
}
