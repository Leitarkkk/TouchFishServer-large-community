import 'package:flutter/material.dart';

import '../../models/layout_block_specs.dart';
import '../../models/layout_config.dart';
import '../../theme/tokens.dart';
import 'slot_renderer.dart';

typedef TfSlotLayoutBuilder =
    Widget Function(
      BuildContext context,
      String slotName,
      TfSlotLayout slot,
      Widget slotWidget,
    );

/// Renders a configured [TfPageLayout] for a page and size.
///
/// Returns [fallbackBuilder] when no layout is configured for the page/size
/// (including disabled pages), leaving the legacy page untouched. Does not add
/// a Scaffold, background, scrolling or outer padding; the parent screen owns
/// those.
class TfPageLayoutRenderer extends StatelessWidget {
  final String page;
  final TfLayoutSize size;
  final TfLayoutConfig config;
  final WidgetBuilder fallbackBuilder;
  final TfSlotLayoutBuilder? slotLayoutBuilder;
  final List<String>? slotOrder;
  final double slotSpacing;
  final bool applyBlockStyle;
  final double? maxWidth;

  const TfPageLayoutRenderer({
    super.key,
    required this.page,
    required this.size,
    required this.config,
    required this.fallbackBuilder,
    this.slotLayoutBuilder,
    this.slotOrder,
    this.slotSpacing = TFSpace.lg,
    this.applyBlockStyle = true,
    this.maxWidth,
  });

  @override
  Widget build(BuildContext context) {
    final layout = config.pageLayout(page, size);
    if (layout == null || layout.slots.isEmpty) {
      return fallbackBuilder(context);
    }

    final slots = layout.slots;
    final specOrder = kLayoutPages[page]?.slots.keys.toList() ?? const [];
    final order = <String>[];
    final explicitOrder = slotOrder;
    if (explicitOrder != null) {
      for (final name in explicitOrder) {
        if (slots.containsKey(name) && !order.contains(name)) {
          order.add(name);
        }
      }
    } else {
      for (final name in specOrder) {
        if (slots.containsKey(name) && !order.contains(name)) {
          order.add(name);
        }
      }
      for (final name in slots.keys) {
        if (!order.contains(name)) order.add(name);
      }
    }

    final children = <Widget>[];
    for (var i = 0; i < order.length; i++) {
      final name = order[i];
      final slot = slots[name]!;
      if (i > 0) children.add(SizedBox(height: slotSpacing));
      final slotWidget = TfSlotRenderer(
        slot: slot,
        page: page,
        size: size,
        config: config,
        applyBlockStyle: applyBlockStyle,
      );
      if (slotLayoutBuilder != null) {
        children.add(slotLayoutBuilder!(context, name, slot, slotWidget));
      } else {
        children.add(slotWidget);
      }
    }

    Widget content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
    if (maxWidth != null) {
      content = Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth!),
          child: content,
        ),
      );
    }
    return content;
  }
}
