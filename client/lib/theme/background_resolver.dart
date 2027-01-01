import '../models/layout_config.dart';
import '../models/theme_config.dart';

/// Where the app-wide background comes from.
enum TfBackgroundSource { none, localFile, serverUrl }

/// Resolved background settings consumed by `main.dart` and transparency checks.
class TfEffectiveBackground {
  final TfBackgroundSource source;
  final String location;
  final String fit;

  /// Blur sigma in logical pixels (`ImageFilter.blur`).
  final double blurSigma;

  /// Surface-color overlay opacity, 0..1.
  final double dimAlpha;

  /// Scale multiplier around the background image.
  final double scale;
  final bool isServer;

  const TfEffectiveBackground({
    required this.source,
    required this.location,
    required this.fit,
    required this.blurSigma,
    required this.dimAlpha,
    required this.scale,
    required this.isServer,
  });
}

const String _kDefaultFit = 'cover';

String _validatedFit(String fit) {
  switch (fit) {
    case 'cover':
    case 'contain':
    case 'repeat':
      return fit;
    default:
      return _kDefaultFit;
  }
}

/// Priority: user local background > server default background > none.
///
/// Local values keep their existing settings semantics (blur as sigma, scale as
/// multiplier, dim clamped to the 0..0.9 range offered by settings). Server
/// values are mapped from the layout protocol units (dim/scale percentages).
TfEffectiveBackground tfResolveEffectiveBackground({
  required String localPath,
  required double localBlur,
  required double localScale,
  required double localDim,
  required TfLayoutBackground server,
}) {
  if (localPath.isNotEmpty) {
    return TfEffectiveBackground(
      source: TfBackgroundSource.localFile,
      location: localPath,
      fit: _kDefaultFit,
      blurSigma: localBlur,
      dimAlpha: localDim.clamp(0.0, 0.9).toDouble(),
      scale: localScale,
      isServer: false,
    );
  }

  final serverUrl = server.imageUrl.trim();
  if (serverUrl.isNotEmpty && isValidThemeUrl(serverUrl)) {
    return TfEffectiveBackground(
      source: TfBackgroundSource.serverUrl,
      location: serverUrl,
      fit: _validatedFit(server.fit),
      blurSigma: server.blur.toDouble(),
      dimAlpha: (server.dim / 100).clamp(0.0, 1.0).toDouble(),
      scale: (server.scale / 100).clamp(0.1, 4.0).toDouble(),
      isServer: true,
    );
  }

  return const TfEffectiveBackground(
    source: TfBackgroundSource.none,
    location: '',
    fit: _kDefaultFit,
    blurSigma: 0,
    dimAlpha: 0,
    scale: 1,
    isServer: false,
  );
}
