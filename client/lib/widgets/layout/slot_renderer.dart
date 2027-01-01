import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../../models/app_state.dart';
import '../../models/layout_config.dart';
import '../../services/api/tf_api_client.dart';
import '../../services/layout_image_loader.dart';
import '../../theme/layout_style_mapper.dart';
import '../../theme/tokens.dart';
import 'block_registry.dart';

/// Catches synchronous errors thrown while building a layout block and renders
/// a safe placeholder card instead. This only guards the block's own builder
/// invocation, not arbitrary errors raised later by its descendants.
class TfBlockErrorBoundary extends StatelessWidget {
  final String blockType;
  final String? title;
  final WidgetBuilder builder;

  const TfBlockErrorBoundary({
    super.key,
    required this.blockType,
    this.title,
    required this.builder,
  });

  @override
  Widget build(BuildContext context) {
    try {
      return builder(context);
    } catch (_) {
      return _TfBlockErrorPlaceholder(blockType: blockType, title: title);
    }
  }
}

class _TfBlockErrorPlaceholder extends StatelessWidget {
  final String blockType;
  final String? title;

  const _TfBlockErrorPlaceholder({required this.blockType, this.title});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final message =
        l10n?.layoutBlockPlaceholder ?? "This block isn't available yet";
    final trimmedTitle = title?.trim() ?? '';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(TFSpace.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.error_outline,
                  size: TFSize.iconSm,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: TFSpace.sm),
                Expanded(
                  child: Text(
                    trimmedTitle.isNotEmpty ? trimmedTitle : blockType,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: scheme.onSurface,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: TFSpace.sm),
            Text(
              message,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SlotRowEntry {
  final int span;
  final Widget child;

  const _SlotRowEntry({required this.span, required this.child});
}

/// Renders a single [TfSlotLayout]'s blocks for a page and size.
///
/// Grid slots flow blocks through a 12-column layout using proportional
/// [Expanded] flex. Free-mode slots currently fall back to a vertical stack
/// (P1); free canvas positioning is implemented in P2.3.
class TfSlotRenderer extends StatelessWidget {
  final TfSlotLayout slot;
  final String page;
  final TfLayoutSize size;
  final TfLayoutConfig config;
  final double spacing;
  final Widget Function(BuildContext, TfLayoutBlock, Widget)? blockWrapper;
  final bool applyBlockStyle;

  const TfSlotRenderer({
    super.key,
    required this.slot,
    required this.page,
    required this.size,
    required this.config,
    this.spacing = TFSpace.md,
    this.blockWrapper,
    this.applyBlockStyle = true,
  });

  @override
  Widget build(BuildContext context) {
    if (slot.blocks.isEmpty) return const SizedBox.shrink();
    if (slot.mode == TfLayoutSlotMode.free) {
      return _buildFreeFallback(context);
    }
    return _buildGrid(context);
  }

  Widget _buildFreeFallback(BuildContext context) {
    final children = <Widget>[];
    for (var i = 0; i < slot.blocks.length; i++) {
      if (i > 0) children.add(SizedBox(height: spacing));
      children.add(_buildBlock(context, slot.blocks[i]));
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }

  Widget _buildGrid(BuildContext context) {
    final rows = <Widget>[];
    var current = <_SlotRowEntry>[];
    var used = 0;

    void flushRow() {
      if (current.isEmpty) return;
      final children = <Widget>[];
      for (var i = 0; i < current.length; i++) {
        if (i > 0) children.add(SizedBox(width: spacing));
        children.add(Expanded(flex: current[i].span, child: current[i].child));
      }
      final remaining = 12 - used;
      if (remaining > 0) {
        if (current.isNotEmpty) children.add(SizedBox(width: spacing));
        children.add(Expanded(flex: remaining, child: const SizedBox.shrink()));
      }
      rows.add(
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: children),
      );
      current = <_SlotRowEntry>[];
      used = 0;
    }

    for (final block in slot.blocks) {
      final span = size == TfLayoutSize.compact ? 12 : block.span.clamp(1, 12);
      if (used + span > 12) flushRow();
      current.add(
        _SlotRowEntry(span: span, child: _buildBlock(context, block)),
      );
      used += span;
      if (used >= 12) flushRow();
    }
    flushRow();

    final children = <Widget>[];
    for (var i = 0; i < rows.length; i++) {
      if (i > 0) children.add(SizedBox(height: spacing));
      children.add(rows[i]);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }

  Widget _buildBlock(BuildContext context, TfLayoutBlock block) {
    final scope = TfLayoutBlockContext(page: page, size: size, config: config);
    final child = TfBlockErrorBoundary(
      blockType: block.type,
      title: block.title,
      builder: (ctx) => TfLayoutBlockRegistry.build(ctx, block, scope),
    );

    final Widget wrapped;
    if (blockWrapper != null) {
      wrapped = blockWrapper!(context, block, child);
    } else if (applyBlockStyle && _hasBlockStyleOverride(block)) {
      wrapped = _buildDefaultWrapper(context, block, child);
    } else {
      wrapped = child;
    }
    return KeyedSubtree(key: ValueKey('tf-block-${block.id}'), child: wrapped);
  }

  bool _hasBlockStyleOverride(TfLayoutBlock block) {
    return block.style.isNotEmpty ||
        block.accent.isNotEmpty ||
        block.bg.isNotEmpty ||
        block.opacity != null ||
        block.blur != null ||
        block.borderless;
  }

  Widget _buildDefaultWrapper(
    BuildContext context,
    TfLayoutBlock block,
    Widget child,
  ) {
    final theme = Theme.of(context);
    final resolved = tfResolveCardStyle(
      styles: config.styles,
      styleId: block.style,
      accent: block.accent,
      bg: block.bg,
      opacity: block.opacity,
      blur: block.blur,
      borderless: block.borderless,
      defaultRadius: _defaultCardRadius(theme),
      backgroundImageMode: AppState.instance.hasBackgroundImage,
      reduceTransparency: MediaQuery.highContrastOf(context),
      colorScheme: theme.colorScheme,
    );
    final frame = resolved.frame;
    if (frame == null || frame.imageUrl.trim().isEmpty) {
      return TfLayoutSurface(
        style: resolved,
        child: Padding(padding: const EdgeInsets.all(TFSpace.md), child: child),
      );
    }
    return _TfFrameLayoutSurface(style: resolved, frame: frame, child: child);
  }

  double _defaultCardRadius(ThemeData theme) {
    final shape = theme.cardTheme.shape;
    if (shape is RoundedRectangleBorder) {
      final radius = shape.borderRadius;
      if (radius is BorderRadius) return radius.topLeft.x;
    }
    return TFRadius.sm;
  }
}

class _DecodedFrameImage {
  final ui.Image image;
  final Size size;

  const _DecodedFrameImage({required this.image, required this.size});
}

/// Asynchronously loads nine-slice frame bitmaps via [LayoutImageLoader] and
/// decodes their intrinsic pixel dimensions so [TfLayoutSurface] can paint
/// `centerSlice` decorations instead of always falling back to a plain border.
class _TfFrameLayoutSurface extends StatefulWidget {
  final TfResolvedCardStyle style;
  final TfLayoutFrame frame;
  final Widget child;

  const _TfFrameLayoutSurface({
    required this.style,
    required this.frame,
    required this.child,
  });

  @override
  State<_TfFrameLayoutSurface> createState() => _TfFrameLayoutSurfaceState();
}

class _TfFrameLayoutSurfaceState extends State<_TfFrameLayoutSurface> {
  static final Map<String, _DecodedFrameImage> _decodedCache =
      <String, _DecodedFrameImage>{};

  _DecodedFrameImage? _decoded;
  bool _failed = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _startLoad();
  }

  @override
  void didUpdateWidget(covariant _TfFrameLayoutSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.frame.imageUrl != widget.frame.imageUrl) {
      _startLoad();
    }
  }

  Future<void> _startLoad() async {
    final rawUrl = widget.frame.imageUrl.trim();
    if (rawUrl.isEmpty) {
      if (mounted) setState(() => _failed = true);
      return;
    }
    final gen = ++_generation;
    _failed = false;
    try {
      String? baseUrl;
      if (rawUrl.startsWith('/')) {
        try {
          baseUrl = await TfApiClient.instance.getBaseUrl();
        } catch (_) {
          baseUrl = null;
        }
      }
      final cacheKey = '${baseUrl ?? ''}|$rawUrl';
      final cached = _decodedCache[cacheKey];
      if (cached != null) {
        if (mounted && gen == _generation) {
          setState(() {
            _decoded = cached;
            _failed = false;
          });
        }
        return;
      }
      final bytes = await LayoutImageLoader.instance.load(
        rawUrl,
        baseUrl: baseUrl,
      );
      if (!mounted || gen != _generation) return;
      if (bytes == null || bytes.isEmpty) {
        setState(() => _failed = true);
        return;
      }
      final image = await _decodeImage(bytes);
      if (!mounted || gen != _generation) {
        image?.dispose();
        return;
      }
      if (image == null) {
        setState(() => _failed = true);
        return;
      }
      final entry = _DecodedFrameImage(
        image: image,
        size: Size(image.width.toDouble(), image.height.toDouble()),
      );
      _decodedCache[cacheKey] = entry;
      setState(() {
        _decoded = entry;
        _failed = false;
      });
    } catch (_) {
      if (mounted && gen == _generation) {
        setState(() => _failed = true);
      }
    }
  }

  Future<ui.Image?> _decodeImage(Uint8List bytes) {
    final completer = Completer<ui.Image?>();
    ui.decodeImageFromList(bytes, (ui.Image img) {
      if (!completer.isCompleted) {
        completer.complete(img);
      } else {
        img.dispose();
      }
    });
    return completer.future.timeout(
      const Duration(seconds: 5),
      onTimeout: () => null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final framePad = math.max(TFSpace.md, widget.frame.width.toDouble() * 0.9);
    return TfLayoutSurface(
      style: widget.style,
      frameImage: _decoded?.image,
      frameImageSize: _decoded?.size,
      frameFailed: _failed,
      child: Padding(padding: EdgeInsets.all(framePad), child: widget.child),
    );
  }
}
