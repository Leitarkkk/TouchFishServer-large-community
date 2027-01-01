import 'dart:typed_data';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../services/api/tf_api_client.dart';
import '../services/layout_image_loader.dart';
import 'theme_mapper.dart';

/// Renders the server-provided default background.
///
/// Loads bytes through [LayoutImageLoader] (validated URL, magic bytes,
/// size/timeout limits, credential-free HTTP, in-memory cache). While loading
/// or when loading fails, renders an opaque theme surface so content stays
/// readable even though the app is in transparent-surface mode.
class TfServerBackgroundImage extends StatefulWidget {
  final String url;
  final String fit;
  final double blurSigma;
  final double dimAlpha;
  final double scale;
  final String? baseUrl;
  final LayoutImageLoader? loader;
  final Future<String> Function()? baseUrlResolver;

  const TfServerBackgroundImage({
    super.key,
    required this.url,
    this.fit = 'cover',
    this.blurSigma = 0,
    this.dimAlpha = 0,
    this.scale = 1,
    this.baseUrl,
    this.loader,
    this.baseUrlResolver,
  });

  @override
  State<TfServerBackgroundImage> createState() =>
      _TfServerBackgroundImageState();
}

class _TfServerBackgroundImageState extends State<TfServerBackgroundImage> {
  Future<Uint8List?>? _future;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  @override
  void didUpdateWidget(covariant TfServerBackgroundImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url ||
        oldWidget.baseUrl != widget.baseUrl ||
        oldWidget.loader != widget.loader) {
      _future = _load();
    }
  }

  Future<Uint8List?> _load() async {
    try {
      final trimmed = widget.url.trim();
      if (trimmed.isEmpty) return null;
      var base = widget.baseUrl;
      if (trimmed.startsWith('/') && (base == null || base.isEmpty)) {
        try {
          base = await (widget.baseUrlResolver ??
              TfApiClient.instance.getBaseUrl)();
        } catch (_) {
          base = null;
        }
      }
      final resolved = tfResolveThemeAssetUrl(trimmed, base);
      if (resolved.isEmpty) return null;
      // Pass the original URL when it is a relative same-origin path so
      // LayoutImageLoader can distinguish it from an external loopback URL.
      final loadUrl = trimmed.startsWith('/') ? trimmed : resolved;
      return await (widget.loader ?? LayoutImageLoader.instance).load(
        loadUrl,
        baseUrl: base,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final surface = Theme.of(context).colorScheme.surface;
    return FutureBuilder<Uint8List?>(
      future: _future,
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        if (bytes == null || bytes.isEmpty) {
          return ColoredBox(color: surface);
        }
        final isRepeat = widget.fit == 'repeat';
        final boxFit = switch (widget.fit) {
          'contain' => BoxFit.contain,
          'repeat' => BoxFit.none,
          _ => BoxFit.cover,
        };
        Widget image = Image.memory(
          bytes,
          fit: boxFit,
          repeat: isRepeat ? ImageRepeat.repeat : ImageRepeat.noRepeat,
          alignment: isRepeat ? Alignment.topLeft : Alignment.center,
          filterQuality: FilterQuality.medium,
          gaplessPlayback: true,
          errorBuilder: (context, error, stackTrace) =>
              ColoredBox(color: surface),
        );
        if (widget.scale != 1.0) {
          image = Transform.scale(scale: widget.scale, child: image);
        }
        if (widget.blurSigma > 0) {
          image = ImageFiltered(
            imageFilter: ImageFilter.blur(
              sigmaX: widget.blurSigma,
              sigmaY: widget.blurSigma,
            ),
            child: image,
          );
        }
        return Stack(
          fit: StackFit.expand,
          children: [
            image,
            if (widget.dimAlpha > 0)
              ColoredBox(
                color: surface.withValues(alpha: widget.dimAlpha),
              ),
          ],
        );
      },
    );
  }
}
