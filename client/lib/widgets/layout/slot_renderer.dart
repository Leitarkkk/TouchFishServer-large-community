import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../../models/app_state.dart';
import '../../models/layout_block_specs.dart';
import '../../models/layout_config.dart';
import '../../services/api/tf_api_client.dart';
import '../../services/auth_state.dart';
import '../../services/layout_image_loader.dart';
import '../../theme/layout_style_mapper.dart';
import '../../theme/tokens.dart';
import 'block_registry.dart';

/// Metadata attached via [MetaData] around every rendered layout block so
/// decoupled compatibility checkers can inspect rendered bounds, overlap
/// permissions, and minimum constraints without importing renderer internals.
class TfRenderedBlockMeta {
  final String blockId;
  final String blockType;
  final bool allowOverlap;
  final bool isFixedHeight;
  final double minWidth;
  final double minHeight;
  final bool isInteractive;

  const TfRenderedBlockMeta({
    required this.blockId,
    required this.blockType,
    required this.allowOverlap,
    required this.isFixedHeight,
    required this.minWidth,
    required this.minHeight,
    required this.isInteractive,
  });

  Map<String, dynamic> toMap() => {
    'tf_layout_block': true,
    'id': blockId,
    'type': blockType,
    'overlap': allowOverlap,
    'fixed_height': isFixedHeight,
    'min_w': minWidth,
    'min_h': minHeight,
    'interactive': isInteractive,
  };
}

/// Tracks layout block IDs that recently threw during synchronous build so
/// runtime compatibility checkers can flag broken blocks.
class TfBlockErrorReporter {
  const TfBlockErrorReporter._();

  static final ValueNotifier<Set<String>> recentErrorBlockIds =
      ValueNotifier<Set<String>>(const <String>{});

  static void report(String blockId) {
    if (blockId.isEmpty) return;
    final current = recentErrorBlockIds.value;
    if (current.contains(blockId)) return;
    recentErrorBlockIds.value = Set<String>.unmodifiable({
      ...current,
      blockId,
    });
  }

  static void clear(String blockId) {
    if (blockId.isEmpty) return;
    final current = recentErrorBlockIds.value;
    if (!current.contains(blockId)) return;
    final next = Set<String>.from(current)..remove(blockId);
    recentErrorBlockIds.value = next.isEmpty
        ? const <String>{}
        : Set<String>.unmodifiable(next);
  }

  static void reset() {
    if (recentErrorBlockIds.value.isEmpty) return;
    recentErrorBlockIds.value = const <String>{};
  }
}

/// Catches synchronous errors thrown while building a layout block and renders
/// a safe placeholder card instead. This only guards the block's own builder
/// invocation, not arbitrary errors raised later by its descendants.
class TfBlockErrorBoundary extends StatelessWidget {
  final String? blockId;
  final String blockType;
  final String? title;
  final WidgetBuilder builder;

  const TfBlockErrorBoundary({
    super.key,
    this.blockId,
    required this.blockType,
    this.title,
    required this.builder,
  });

  @override
  Widget build(BuildContext context) {
    final id = blockId;
    try {
      final built = builder(context);
      if (id != null &&
          TfBlockErrorReporter.recentErrorBlockIds.value.contains(id)) {
        TfBlockErrorReporter.clear(id);
      }
      return built;
    } catch (_) {
      if (id != null) {
        TfBlockErrorReporter.report(id);
      }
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
/// [Expanded] flex. Free-mode slots position blocks on a scaled canvas sorted
/// by [TfLayoutBlock.z] with fixed frame heights and clipped overflow.
const int kMaxDecodedFrameCacheEntries = 24;

class TfSlotRenderer extends StatelessWidget {
  /// Disposes and drops all decoded nine-slice frame bitmaps (e.g. on
  /// community switch or logout).
  static void clearFrameCache() => _TfFrameLayoutSurfaceState.clearCache();

  static const Set<String> _selfScrollingBlockTypes = {
    'message_panel',
    'conversation_list',
    'topic_stream',
    'announcement_feed',
    'member_list',
    'shared_files',
  };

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

  bool _isVisibleToCurrentUser(TfLayoutBlock block) {
    final auth = AuthState.instance;
    return switch (block.visibleTo) {
      'all' => true,
      'member' => auth.isLoggedIn,
      'admin' => auth.isAdmin,
      'root' => auth.currentUser?.isRoot == true,
      _ => false,
    };
  }

  @override
  Widget build(BuildContext context) {
    final visibleBlocks = slot.blocks.where(_isVisibleToCurrentUser).toList();
    if (visibleBlocks.isEmpty) return const SizedBox.shrink();
    if (slot.mode == TfLayoutSlotMode.free) {
      return _buildFreeCanvas(context, visibleBlocks);
    }
    return _buildGrid(context, visibleBlocks);
  }

  Widget _buildFreeCanvas(
    BuildContext context,
    List<TfLayoutBlock> visibleBlocks,
  ) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final designWidth = slot.designWidth > 0
            ? slot.designWidth.toDouble()
            : 390.0;
        final rawWidth = constraints.maxWidth;
        final actualWidth = rawWidth.isFinite && rawWidth > 0
            ? rawWidth
            : designWidth;
        final scale = actualWidth / designWidth;
        final maxCanvasHeight = kLayoutMaxFreeCanvasHeight * scale;

        final indexed = <({int index, TfLayoutBlock block})>[
          for (var i = 0; i < visibleBlocks.length; i++)
            (index: i, block: visibleBlocks[i]),
        ];
        indexed.sort((a, b) {
          final cmp = a.block.z.compareTo(b.block.z);
          return cmp != 0 ? cmp : a.index.compareTo(b.index);
        });

        var canvasHeight = 0.0;
        final positioned = <Widget>[];
        for (final entry in indexed) {
          final block = entry.block;
          final spec = kLayoutBlocks[block.type];
          final forceFullWidth =
              size == TfLayoutSize.compact &&
              (spec?.fullWidthOnCompact ?? false);

          final left = forceFullWidth
              ? 0.0
              : ((block.x ?? 0).toDouble() / 100.0) * actualWidth;
          final width = forceFullWidth
              ? actualWidth
              : (((block.w ?? 100).toDouble() / 100.0) * actualWidth).clamp(
                  1.0,
                  actualWidth,
                );
          final top = (block.y ?? 0).toDouble() * scale;
          final height =
              ((block.h ?? (spec?.defaultHeight ?? 180)).toDouble() * scale)
                  .clamp(1.0, maxCanvasHeight);
          canvasHeight = math.max(canvasHeight, top + height);

          final builtBlock = _buildBlockContent(context, block);
          final Widget scrollWrapped =
              _selfScrollingBlockTypes.contains(block.type)
              ? builtBlock
              : SingleChildScrollView(child: builtBlock);

          Widget item = MetaData(
            metaData: _buildMeta(block, isFixedHeight: true).toMap(),
            behavior: HitTestBehavior.translucent,
            child: SizedBox(
              width: width,
              height: height,
              child: ClipRect(child: scrollWrapped),
            ),
          );
          if (block.rotate != 0) {
            item = Transform.rotate(
              angle: block.rotate.toDouble() * math.pi / 180.0,
              alignment: Alignment.center,
              child: item,
            );
          }
          positioned.add(
            Positioned(
              left: left,
              top: top,
              width: width,
              height: height,
              child: KeyedSubtree(
                key: ValueKey('tf-block-${block.id}'),
                child: item,
              ),
            ),
          );
        }

        final clampedCanvasHeight = canvasHeight.clamp(0.0, maxCanvasHeight);
        return ClipRect(
          child: SizedBox(
            width: actualWidth,
            height: clampedCanvasHeight,
            child: Stack(clipBehavior: Clip.none, children: positioned),
          ),
        );
      },
    );
  }

  Widget _buildGrid(BuildContext context, List<TfLayoutBlock> visibleBlocks) {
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

    for (final block in visibleBlocks) {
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

  TfRenderedBlockMeta _buildMeta(
    TfLayoutBlock block, {
    required bool isFixedHeight,
  }) {
    final spec = kLayoutBlocks[block.type];
    return TfRenderedBlockMeta(
      blockId: block.id,
      blockType: block.type,
      allowOverlap: block.overlap,
      isFixedHeight: isFixedHeight,
      minWidth: (spec?.minWidth ?? 0).toDouble(),
      minHeight: (spec?.minHeight ?? 0).toDouble(),
      isInteractive: block.type != 'custom_note' && block.type != 'masthead',
    );
  }

  Widget _buildBlock(BuildContext context, TfLayoutBlock block) {
    return KeyedSubtree(
      key: ValueKey('tf-block-${block.id}'),
      child: MetaData(
        metaData: _buildMeta(block, isFixedHeight: false).toMap(),
        behavior: HitTestBehavior.translucent,
        child: _buildBlockContent(context, block),
      ),
    );
  }

  Widget _buildBlockContent(BuildContext context, TfLayoutBlock block) {
    final scope = TfLayoutBlockContext(page: page, size: size, config: config);
    final child = TfBlockErrorBoundary(
      blockId: block.id,
      blockType: block.type,
      title: block.title,
      builder: (ctx) => TfLayoutBlockRegistry.build(ctx, block, scope),
    );

    final styledChild = (applyBlockStyle && _hasBlockStyleOverride(block))
        ? _buildDefaultWrapper(context, block, child)
        : child;
    if (blockWrapper != null) {
      return blockWrapper!(context, block, styledChild);
    }
    return styledChild;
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
  static final LinkedHashMap<String, _DecodedFrameImage> _decodedCache =
      LinkedHashMap<String, _DecodedFrameImage>();

  static void clearCache() {
    for (final entry in _decodedCache.values) {
      entry.image.dispose();
    }
    _decodedCache.clear();
  }

  static _DecodedFrameImage? _cacheGet(String key) {
    final value = _decodedCache.remove(key);
    if (value != null) _decodedCache[key] = value;
    return value;
  }

  static void _cachePut(String key, _DecodedFrameImage entry) {
    final existing = _decodedCache.remove(key);
    if (existing != null && !identical(existing.image, entry.image)) {
      existing.image.dispose();
    }
    _decodedCache[key] = entry;
    while (_decodedCache.length > kMaxDecodedFrameCacheEntries) {
      final evicted = _decodedCache.remove(_decodedCache.keys.first);
      evicted?.image.dispose();
    }
  }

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
      final cached = _cacheGet(cacheKey);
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
      _cachePut(cacheKey, entry);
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
