import 'dart:math' as math;
import 'dart:ui' as ui show Image;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../models/layout_config.dart';
import '../models/theme_config.dart';
import 'tokens.dart';

/// Largest opacity allowed for large surfaces while a page background image is
/// active.
const double kLayoutBackgroundImageMaxOpacity = 0.75;

/// Maximum blur sigma accepted by layout styles.
const double kLayoutMaxBlurSigma = 36;

/// Maximum corner radius accepted by layout styles.
const double kLayoutMaxRadius = kThemeCornerRadiusMax * 1.0;

/// Resolved, render-ready values for a layout card style.
class TfResolvedCardStyle {
  final String styleId;
  final Color? backgroundColor;
  final Color? accentColor;
  final double opacity;
  final double blurSigma;
  final double? radius;
  final Border? border;
  final List<BoxShadow> shadows;
  final TfLayoutFrame? frame;
  final bool borderless;

  const TfResolvedCardStyle({
    this.styleId = '',
    this.backgroundColor,
    this.accentColor,
    this.opacity = 1.0,
    this.blurSigma = 0,
    this.radius,
    this.border,
    this.shadows = const [],
    this.frame,
    this.borderless = false,
  });
}

/// Converts a [TfLayoutBorder] into a Flutter [Border].
///
/// Returns null when [borderless] is true or no border is configured.
Border? tfLayoutBorderToBorder(
  TfLayoutBorder? border, {
  bool borderless = false,
}) {
  if (borderless || border == null) return null;
  final color = parseThemeHexColor(border.color) ?? const Color(0xFFFFFFFF);
  final opacity = (border.opacity.clamp(0, 100)) / 100.0;
  final width = border.width.clamp(0.0, 4.0).toDouble();
  return Border.all(
    color: color.withValues(alpha: opacity),
    width: width,
  );
}

/// Builds the shadow list for a [TfCardShadow] preset.
List<BoxShadow> tfLayoutCardShadows(
  TfCardShadow shadow, {
  ColorScheme? colorScheme,
}) {
  final base = colorScheme?.shadow ?? Colors.black;
  switch (shadow) {
    case TfCardShadow.none:
      return const [];
    case TfCardShadow.soft:
      return [
        BoxShadow(
          color: base.withValues(alpha: 0.12),
          blurRadius: 12,
          offset: const Offset(0, 4),
        ),
      ];
    case TfCardShadow.lifted:
      return [
        BoxShadow(
          color: base.withValues(alpha: 0.22),
          blurRadius: 24,
          offset: const Offset(0, 10),
        ),
        BoxShadow(
          color: base.withValues(alpha: 0.10),
          blurRadius: 6,
          offset: const Offset(0, 2),
        ),
      ];
  }
}

/// Resolves the effective card style from configured styles and block-level
/// overrides.
TfResolvedCardStyle tfResolveCardStyle({
  required List<TfCardStyle> styles,
  String? styleId,
  String? accent,
  String? bg,
  int? opacity,
  int? blur,
  bool borderless = false,
  double? defaultRadius,
  bool backgroundImageMode = false,
  bool reduceTransparency = false,
  ColorScheme? colorScheme,
}) {
  TfCardStyle? style;
  if (styleId != null && styleId.isNotEmpty) {
    for (final candidate in styles) {
      if (candidate.id == styleId) {
        style = candidate;
        break;
      }
    }
  }

  final accentOverride = parseThemeHexColor(accent);
  final bgOverride = parseThemeHexColor(bg);

  final backgroundColor = bgOverride ?? parseThemeHexColor(style?.bg);
  final accentColor = accentOverride ?? parseThemeHexColor(style?.accent);

  var finalOpacity = ((opacity ?? style?.opacity ?? 100) / 100).clamp(0.0, 1.0);
  if (backgroundImageMode && finalOpacity > kLayoutBackgroundImageMaxOpacity) {
    finalOpacity = kLayoutBackgroundImageMaxOpacity;
  }

  var finalBlur = ((blur ?? style?.blur ?? 0)).toDouble().clamp(
    0.0,
    kLayoutMaxBlurSigma,
  );
  if (reduceTransparency) {
    finalOpacity = 1.0;
    finalBlur = 0.0;
  }

  final rawRadius = style?.radius?.toDouble() ?? defaultRadius;
  final radius = rawRadius?.clamp(0.0, kLayoutMaxRadius).toDouble();

  final border = tfLayoutBorderToBorder(style?.border, borderless: borderless);

  final shadows = tfLayoutCardShadows(
    style?.shadow ?? TfCardShadow.none,
    colorScheme: colorScheme,
  );

  return TfResolvedCardStyle(
    styleId: style?.id ?? '',
    backgroundColor: backgroundColor,
    accentColor: accentColor,
    opacity: finalOpacity,
    blurSigma: finalBlur,
    radius: radius,
    border: border,
    shadows: shadows,
    frame: style?.frame,
    borderless: borderless,
  );
}

/// Maps a resolved style to a [BoxDecoration] for the surface background.
BoxDecoration tfResolvedBoxDecoration(
  TfResolvedCardStyle style, {
  Color? fallbackColor,
}) {
  final background = style.backgroundColor;
  final color = background != null
      ? background.withValues(alpha: style.opacity)
      : fallbackColor;
  final radius = style.radius;
  return BoxDecoration(
    color: color,
    borderRadius: radius == null ? null : BorderRadius.circular(radius),
    border: style.border,
    boxShadow: style.shadows,
  );
}

/// Computes the nine-slice center rect for [frame] on an image of [imageSize].
///
/// Returns null when the image is too small for the requested slice.
Rect? tfFrameCenterSlice(TfLayoutFrame frame, Size imageSize) {
  final slice = frame.slice.toDouble();
  if (!slice.isFinite || slice <= 0) return null;
  if (!imageSize.width.isFinite || !imageSize.height.isFinite) return null;
  if (imageSize.width <= slice * 2 || imageSize.height <= slice * 2) {
    return null;
  }
  return Rect.fromLTRB(
    slice,
    slice,
    math.max(slice, imageSize.width - slice),
    math.max(slice, imageSize.height - slice),
  );
}

bool _isBitmapFrameUrl(String url) {
  final trimmed = url.trim();
  if (trimmed.isEmpty) return false;
  final uri = Uri.tryParse(trimmed);
  final path = (uri?.path ?? trimmed).toLowerCase();
  return !path.endsWith('.svg');
}

/// Builds a nine-sliced foreground image for a frame.
///
/// Returns null when no frame/provider is given, the frame URL is not a bitmap,
/// or the supplied image size cannot be sliced.
DecorationImage? tfFrameDecorationImage(
  TfLayoutFrame? frame,
  ImageProvider? provider, {
  required Size imageSize,
}) {
  if (frame == null || provider == null) return null;
  if (!_isBitmapFrameUrl(frame.imageUrl)) return null;
  final centerSlice = tfFrameCenterSlice(frame, imageSize);
  if (centerSlice == null) return null;
  return DecorationImage(
    image: provider,
    centerSlice: centerSlice,
    fit: BoxFit.fill,
  );
}

/// Builds a backdrop blur filter, returning null for non-positive sigmas.
ImageFilter? tfBackdropFilter(double blurSigma) {
  if (!blurSigma.isFinite || blurSigma <= 0) return null;
  return ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma);
}

/// Renders [child] on a card surface resolved from a layout style.
///
/// Adds a backdrop blur only when the resolved blur is positive and falls back
/// to a plain border when the frame image is unavailable or failed to load.
/// Never overrides ambient text or scaffold colors.
class TfLayoutSurface extends StatelessWidget {
  final Widget child;
  final TfResolvedCardStyle style;
  final ImageProvider? frameImageProvider;
  final ui.Image? frameImage;
  final Size? frameImageSize;
  final bool frameFailed;
  final EdgeInsetsGeometry? padding;
  final Color? fallbackColor;

  const TfLayoutSurface({
    super.key,
    required this.child,
    required this.style,
    this.frameImageProvider,
    this.frameImage,
    this.frameImageSize,
    this.frameFailed = false,
    this.padding,
    this.fallbackColor,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = style.radius;
    final borderRadius = BorderRadius.circular(radius ?? 0);

    final frame = style.frame;
    final ui.Image? rawFrameImg = (!frameFailed && frame != null)
        ? frameImage
        : null;
    final Rect? rawSlice = (frame != null && rawFrameImg != null)
        ? tfFrameCenterSlice(
            frame,
            Size(rawFrameImg.width.toDouble(), rawFrameImg.height.toDouble()),
          )
        : null;

    DecorationImage? frameDecoration;
    if (rawFrameImg == null &&
        frame != null &&
        !frameFailed &&
        frameImageProvider != null) {
      final imageSize = frameImageSize;
      if (imageSize != null) {
        frameDecoration = tfFrameDecorationImage(
          frame,
          frameImageProvider,
          imageSize: imageSize,
        );
      }
    }
    final hasFramePaint =
        (rawFrameImg != null && rawSlice != null) || frameDecoration != null;
    final needsFrameFallback = frame != null && (frameFailed || !hasFramePaint);

    final resolvedFallback =
        fallbackColor ??
        (style.backgroundColor == null
            ? scheme.surfaceContainerLow.withValues(alpha: style.opacity)
            : null);

    var decoration = tfResolvedBoxDecoration(
      style,
      fallbackColor: resolvedFallback,
    );
    if (needsFrameFallback) {
      final fallbackBorder =
          style.border ??
          Border.all(
            color: style.accentColor ?? scheme.outline,
            width: TFSize.divider,
          );
      decoration = decoration.copyWith(border: fallbackBorder);
    }

    Widget content = child;
    if (padding != null) {
      content = Padding(padding: padding!, child: content);
    }
    if (rawFrameImg != null && rawSlice != null && frame != null) {
      content = CustomPaint(
        foregroundPainter: _TfNineSliceFramePainter(
          image: rawFrameImg,
          centerSlice: rawSlice,
          borderWidth: frame.width.toDouble(),
        ),
        child: content,
      );
    } else if (frameDecoration != null) {
      content = DecoratedBox(
        decoration: BoxDecoration(image: frameDecoration),
        position: DecorationPosition.foreground,
        child: content,
      );
    }

    Widget surface = DecoratedBox(decoration: decoration, child: content);
    final filter = tfBackdropFilter(style.blurSigma);
    if (filter != null) {
      surface = BackdropFilter(filter: filter, child: surface);
    }

    return ClipRRect(
      borderRadius: borderRadius,
      clipBehavior: Clip.antiAlias,
      child: surface,
    );
  }
}

/// Scales the coordinate space so `drawImageNine` always pins the four corner
/// slices cleanly to the card edges — even when an `@2x`/`@3x` bitmap is taller
/// or wider than the card itself.
class _TfNineSliceFramePainter extends CustomPainter {
  final ui.Image image;
  final Rect centerSlice;
  final double borderWidth;

  const _TfNineSliceFramePainter({
    required this.image,
    required this.centerSlice,
    required this.borderWidth,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final imgW = image.width.toDouble();
    final imgH = image.height.toDouble();
    final borderPx = math.max(1.0, centerSlice.left);
    final desiredScale = borderWidth > 0 ? borderWidth / borderPx : 1.0;
    final maxFitScale = math.min(
      size.width / (borderPx * 2.1),
      size.height / (borderPx * 2.1),
    );
    final scale = math.max(0.05, math.min(desiredScale, maxFitScale));
    final dst = Rect.fromLTWH(0, 0, size.width / scale, size.height / scale);
    // Guard against degenerate slices on tiny boxes.
    final safeSlice = Rect.fromLTRB(
      centerSlice.left.clamp(0.0, imgW / 2 - 1),
      centerSlice.top.clamp(0.0, imgH / 2 - 1),
      centerSlice.right.clamp(imgW / 2, imgW),
      centerSlice.bottom.clamp(imgH / 2, imgH),
    );
    canvas.save();
    canvas.scale(scale, scale);
    canvas.drawImageNine(
      image,
      safeSlice,
      dst,
      Paint()..filterQuality = FilterQuality.medium,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _TfNineSliceFramePainter oldDelegate) =>
      !identical(oldDelegate.image, image) ||
      oldDelegate.centerSlice != centerSlice ||
      oldDelegate.borderWidth != borderWidth;
}
