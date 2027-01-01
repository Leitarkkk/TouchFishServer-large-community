import 'dart:collection';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../services/api/tf_api_client.dart';
import '../../services/layout_config_service.dart';
import '../../services/layout_image_loader.dart';

/// Renders a server-configurable icon slot from `layout.icons` with safe
/// fallback to the built-in Material [fallback] icon while loading or on error.
const int kMaxLayoutIconCacheEntries = 64;

class TfLayoutIcon extends StatefulWidget {
  /// Drops all in-memory layout icon images (e.g. on community switch/logout).
  static void clearCache() => _TfLayoutIconState.clearCache();

  final String slot;
  final IconData fallback;
  final bool selected;
  final double? size;
  final Color? color;
  final String? urlOverride;
  final LayoutImageLoader? loader;

  const TfLayoutIcon({
    super.key,
    required this.slot,
    required this.fallback,
    this.selected = false,
    this.size,
    this.color,
    this.urlOverride,
    this.loader,
  });

  @override
  State<TfLayoutIcon> createState() => _TfLayoutIconState();
}

class _TfLayoutIconState extends State<TfLayoutIcon> {
  static final LinkedHashMap<String, MemoryImage> _cache =
      LinkedHashMap<String, MemoryImage>();

  static void clearCache() {
    _cache.clear();
  }

  static MemoryImage? _cacheGet(String key) {
    final value = _cache.remove(key);
    if (value != null) _cache[key] = value;
    return value;
  }

  static void _cachePut(String key, MemoryImage image) {
    _cache.remove(key);
    _cache[key] = image;
    while (_cache.length > kMaxLayoutIconCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
  }

  MemoryImage? _image;
  String _activeUrl = '';
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    LayoutConfigService.instance.addListener(_onConfigChanged);
    _syncAndLoad();
  }

  @override
  void didUpdateWidget(covariant TfLayoutIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.slot != widget.slot ||
        oldWidget.selected != widget.selected ||
        oldWidget.urlOverride != widget.urlOverride ||
        oldWidget.loader != widget.loader) {
      _syncAndLoad();
    }
  }

  @override
  void dispose() {
    LayoutConfigService.instance.removeListener(_onConfigChanged);
    super.dispose();
  }

  void _onConfigChanged() {
    if (!mounted) return;
    _syncAndLoad();
  }

  String _resolveUrl() {
    final override = widget.urlOverride;
    if (override != null) return override.trim();
    return LayoutConfigService.instance.config.iconUrlFor(
      widget.slot,
      selected: widget.selected,
    );
  }

  Future<void> _syncAndLoad() async {
    final url = _resolveUrl();
    if (url == _activeUrl && (url.isEmpty || _image != null)) return;
    _activeUrl = url;
    final gen = ++_generation;
    if (url.isEmpty) {
      if (mounted && _image != null) setState(() => _image = null);
      return;
    }
    try {
      String? baseUrl;
      if (url.startsWith('/')) {
        try {
          baseUrl = await TfApiClient.instance.getBaseUrl();
        } catch (_) {
          baseUrl = null;
        }
      }
      final cacheKey = '${baseUrl ?? ''}|$url';
      final cached = _cacheGet(cacheKey);
      if (cached != null) {
        if (mounted && gen == _generation) setState(() => _image = cached);
        return;
      }
      final Uint8List? bytes = await (widget.loader ?? LayoutImageLoader.instance)
          .load(url, baseUrl: baseUrl);
      if (!mounted || gen != _generation) return;
      if (bytes == null || bytes.isEmpty) {
        setState(() => _image = null);
        return;
      }
      final img = MemoryImage(bytes);
      _cachePut(cacheKey, img);
      setState(() => _image = img);
    } catch (_) {
      if (mounted && gen == _generation) setState(() => _image = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final iconTheme = IconTheme.of(context);
    final effectiveSize = widget.size ?? iconTheme.size ?? 24;
    final img = _image;
    if (img == null) {
      return Icon(widget.fallback, size: widget.size, color: widget.color);
    }
    final opacity =
        widget.selected ||
            LayoutConfigService.instance.config.icons.containsKey(
              '${widget.slot}.selected',
            )
        ? 1.0
        : 0.88;
    Widget rendered = Image(
      image: img,
      width: effectiveSize,
      height: effectiveSize,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.medium,
      gaplessPlayback: true,
      errorBuilder: (context, error, stackTrace) =>
          Icon(widget.fallback, size: widget.size, color: widget.color),
    );
    if (opacity < 1.0) {
      rendered = Opacity(opacity: opacity, child: rendered);
    }
    return SizedBox(
      width: effectiveSize,
      height: effectiveSize,
      child: Center(child: rendered),
    );
  }
}
