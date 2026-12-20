import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart' show Color;

/// 服务端主题配置模型（M2：主题与欢迎页）。
///
/// 解析采取"逐字段宽容、非法值回落内置默认"策略，保证服务端配置缺失、
/// 被删除或损坏时客户端仍可启动并渲染内置主题。

const int kThemeLottieMaxBytes = 512 * 1024;
const int kThemeCornerRadiusMin = 0;
const int kThemeCornerRadiusMax = 40;

final RegExp _themeHexColorPattern = RegExp(r'^#[0-9A-Fa-f]{6}$');
final RegExp _themeLottieEmbeddedRasterPattern = RegExp(
  r'^data:image/(?:png|jpeg|jpg|webp|gif);base64,[A-Za-z0-9+/=\r\n]+$',
);
const List<String> _externalUrlMarkers = [
  'http://',
  'https://',
  'file:',
  'ftp:',
  'javascript:',
  'data:',
];

enum TfWelcomeLayout { hero, split, minimal }

enum TfMotionMode { full, reduce }

bool isValidThemeHexColor(String value) =>
    _themeHexColorPattern.hasMatch(value);

Color? parseThemeHexColor(String? value) {
  if (value == null || !isValidThemeHexColor(value)) return null;
  final argb = int.parse(value.substring(1), radix: 16) | 0xFF000000;
  return Color(argb);
}

String formatThemeHexColor(Color color) {
  final value = color.toARGB32() & 0x00FFFFFF;
  return '#${value.toRadixString(16).padLeft(6, '0').toUpperCase()}';
}

bool isValidThemeUrl(String value) {
  if (value.isEmpty) return true;
  for (final rune in value.runes) {
    if (rune <= 0x20 || rune == 0x7f) return false;
  }
  if (value.contains('"') ||
      value.contains("'") ||
      value.contains('<') ||
      value.contains('>') ||
      value.contains('`') ||
      value.contains(r'\')) {
    return false;
  }
  if (value.startsWith('/')) {
    if (value.startsWith('//')) return false;
    if (value.split('/').contains('..')) return false;
    return true;
  }
  final uri = Uri.tryParse(value);
  if (uri == null || !uri.hasScheme || !uri.hasAuthority) return false;
  if (uri.scheme != 'http' && uri.scheme != 'https') return false;
  if (uri.authority.contains('@')) return false;
  final host = uri.host;
  if (host.isEmpty) return false;
  if (host.contains('@') || host.contains('/') || host.contains(' ')) {
    return false;
  }
  return true;
}

String _readText(
  dynamic raw,
  String fallback,
  int maxLength, {
  bool allowNewlines = false,
}) {
  if (raw is! String) return fallback;
  var value = raw;
  if (allowNewlines) {
    // 与服务端一致：Windows 的 CRLF/CR 统一为 LF
    value = value.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  }
  value = value.trim();
  // Python 的 len(str) 按码点计数，不能把一个表情的代理对算两次。
  var length = 0;
  for (final code in value.runes) {
    if (++length > maxLength || (code >= 0xd800 && code <= 0xdfff)) {
      return fallback;
    }
    final allowedNewline = allowNewlines && (code == 0x0a || code == 0x09);
    if (code == 0x7f || (code < 0x20 && !allowedNewline)) return fallback;
  }
  return value;
}

String _readUrl(dynamic raw, String fallback) {
  final value = _readText(raw, fallback, 512);
  return isValidThemeUrl(value) ? value : fallback;
}

Map<String, dynamic> _readMap(dynamic raw) => raw is Map
    ? raw.map((key, value) => MapEntry(key.toString(), value))
    : const <String, dynamic>{};

class TfThemeBrand {
  final String appName;
  final String logoUrl;

  const TfThemeBrand({this.appName = '', this.logoUrl = ''});

  factory TfThemeBrand.fromJson(dynamic raw) {
    final json = _readMap(raw);
    return TfThemeBrand(
      appName: _readText(json['app_name'], '', 40),
      logoUrl: _readUrl(json['logo_url'], ''),
    );
  }

  Map<String, dynamic> toJson() => {'app_name': appName, 'logo_url': logoUrl};
}

class TfThemeWelcome {
  final TfWelcomeLayout layout;
  final String title;
  final String subtitle;
  final String description;
  final String buttonText;
  final String backgroundImageUrl;

  const TfThemeWelcome({
    this.layout = TfWelcomeLayout.hero,
    this.title = '',
    this.subtitle = '',
    this.description = '',
    this.buttonText = '',
    this.backgroundImageUrl = '',
  });

  static TfWelcomeLayout _parseLayout(dynamic raw) {
    return switch (raw) {
      'split' => TfWelcomeLayout.split,
      'minimal' => TfWelcomeLayout.minimal,
      'hero' => TfWelcomeLayout.hero,
      _ => TfWelcomeLayout.hero,
    };
  }

  factory TfThemeWelcome.fromJson(dynamic raw) {
    final json = _readMap(raw);
    return TfThemeWelcome(
      layout: _parseLayout(json['layout']),
      title: _readText(json['title'], '', 80),
      subtitle: _readText(json['subtitle'], '', 160),
      description: _readText(json['description'], '', 600, allowNewlines: true),
      buttonText: _readText(json['button_text'], '', 32),
      backgroundImageUrl: _readUrl(json['background_image_url'], ''),
    );
  }

  Map<String, dynamic> toJson() => {
    'layout': layout.name,
    'title': title,
    'subtitle': subtitle,
    'description': description,
    'button_text': buttonText,
    'background_image_url': backgroundImageUrl,
  };
}

class TfThemeColors {
  final String primary;
  final String secondary;
  final String tertiary;
  final String darkPrimary;
  final String darkSecondary;
  final String darkTertiary;

  const TfThemeColors({
    this.primary = '#6750A4',
    this.secondary = '#625B71',
    this.tertiary = '#7D5260',
    this.darkPrimary = '#D0BCFF',
    this.darkSecondary = '#CCC2DC',
    this.darkTertiary = '#EFB8C8',
  });

  static String _readColor(dynamic raw, String fallback) {
    return raw is String && isValidThemeHexColor(raw) ? raw : fallback;
  }

  factory TfThemeColors.fromJson(dynamic raw) {
    final json = _readMap(raw);
    const defaults = TfThemeColors();
    return TfThemeColors(
      primary: _readColor(json['primary'], defaults.primary),
      secondary: _readColor(json['secondary'], defaults.secondary),
      tertiary: _readColor(json['tertiary'], defaults.tertiary),
      darkPrimary: _readColor(json['dark_primary'], defaults.darkPrimary),
      darkSecondary: _readColor(json['dark_secondary'], defaults.darkSecondary),
      darkTertiary: _readColor(json['dark_tertiary'], defaults.darkTertiary),
    );
  }

  Map<String, dynamic> toJson() => {
    'primary': primary,
    'secondary': secondary,
    'tertiary': tertiary,
    'dark_primary': darkPrimary,
    'dark_secondary': darkSecondary,
    'dark_tertiary': darkTertiary,
  };
}

class TfThemeShape {
  final int cornerRadius;

  const TfThemeShape({this.cornerRadius = 20});

  factory TfThemeShape.fromJson(dynamic raw) {
    final json = _readMap(raw);
    final value = json['corner_radius'];
    if (value is int &&
        value >= kThemeCornerRadiusMin &&
        value <= kThemeCornerRadiusMax) {
      return TfThemeShape(cornerRadius: value);
    }
    return const TfThemeShape();
  }

  Map<String, dynamic> toJson() => {'corner_radius': cornerRadius};
}

class TfThemeTypography {
  final String fontFamily;

  const TfThemeTypography({this.fontFamily = ''});

  factory TfThemeTypography.fromJson(dynamic raw) {
    final json = _readMap(raw);
    return TfThemeTypography(
      fontFamily: _readText(json['font_family'], '', 64),
    );
  }

  Map<String, dynamic> toJson() => {'font_family': fontFamily};
}

class TfLottieValidation {
  final Map<String, dynamic>? lottie;
  final String? errorField;

  const TfLottieValidation({this.lottie, this.errorField});

  bool get isValid => errorField == null;
}

bool _lottieHasExternalRefs(dynamic node) {
  if (node is Map) {
    for (final entry in node.entries) {
      final key = entry.key.toString();
      final value = entry.value;
      if (key == 'u' && value is String && value.trim().isNotEmpty) {
        return true;
      }
      if (key == 'p' && value is String) {
        final stripped = value.trim();
        if (stripped.isEmpty) continue;
        // 与服务端一致：p 只允许非空的内嵌位图 data URI，
        // 裸文件名/路径/SVG 都指向了 Lottie 之外，拒绝。
        if (_themeLottieEmbeddedRasterPattern.hasMatch(stripped)) {
          continue;
        }
        return true;
      }
      if (_lottieHasExternalRefs(value)) return true;
    }
    return false;
  }
  if (node is List) {
    for (final item in node) {
      if (_lottieHasExternalRefs(item)) return true;
    }
    return false;
  }
  if (node is String) {
    final lower = node.trim().toLowerCase();
    return lower.startsWith('//') || _externalUrlMarkers.any(lower.contains);
  }
  return false;
}

final Expando<Uint8List> _themeLottieBytesCache = Expando<Uint8List>(
  'theme-lottie-bytes',
);

/// 把已校验的 Lottie 文档编码为 UTF-8 JSON 字节。
///
/// 以 Map 对象身份做缓存：编辑器每次输入触发 rebuild 时 `_lottie` 对象不变，
/// 因此不会反复 jsonEncode；配置变化时会得到新的 Map，自然重新编码。
Uint8List? tfThemeLottieBytes(Map<String, dynamic>? lottie) {
  if (lottie == null) return null;
  final cached = _themeLottieBytesCache[lottie];
  if (cached != null) return cached;
  final bytes = Uint8List.fromList(utf8.encode(jsonEncode(lottie)));
  _themeLottieBytesCache[lottie] = bytes;
  return bytes;
}

/// 从上传的 .json 字节解析并校验 Lottie；任何解码/校验失败都返回非法结果。
///
/// 大小按紧凑 JSON 计算（与服务端一致），不能按带缩进的原始文件字节数提前拒绝。
TfLottieValidation parseThemeLottieBytes(List<int> bytes) {
  try {
    return validateThemeLottie(jsonDecode(utf8.decode(bytes)));
  } catch (_) {
    return const TfLottieValidation(errorField: 'motion.lottie');
  }
}

/// 校验 Lottie 文档：结构合法、≤512KB、无外部资源引用。
/// 非法时返回带字段路径的错误，供客户端回退静态图与管理端定位。
TfLottieValidation validateThemeLottie(dynamic raw) {
  const field = 'motion.lottie';
  if (raw == null) return const TfLottieValidation(lottie: null);
  if (raw is! Map) {
    return const TfLottieValidation(errorField: field);
  }
  final map = raw.map((key, value) => MapEntry(key.toString(), value));
  for (final key in const ['v', 'fr', 'ip', 'op', 'w', 'h', 'layers']) {
    if (!map.containsKey(key)) {
      return TfLottieValidation(errorField: '$field.$key');
    }
  }
  final version = map['v'];
  if (version is! String || version.trim().isEmpty) {
    return const TfLottieValidation(errorField: '$field.v');
  }
  num? readNumber(String key) {
    final value = map[key];
    if (value is num && value.isFinite && value >= 0) return value;
    return null;
  }

  for (final key in const ['fr', 'ip', 'op', 'w', 'h']) {
    if (readNumber(key) == null) {
      return TfLottieValidation(errorField: '$field.$key');
    }
  }
  if (readNumber('fr')! <= 0 ||
      readNumber('w')! <= 0 ||
      readNumber('h')! <= 0 ||
      readNumber('op')! <= readNumber('ip')!) {
    return const TfLottieValidation(errorField: field);
  }
  final layers = map['layers'];
  if (layers is! List || layers.isEmpty) {
    return const TfLottieValidation(errorField: '$field.layers');
  }
  for (var i = 0; i < layers.length; i++) {
    if (layers[i] is! Map) {
      return TfLottieValidation(errorField: '$field.layers[$i]');
    }
  }
  if (_lottieHasExternalRefs(map)) {
    return const TfLottieValidation(errorField: field);
  }
  try {
    final size = utf8.encode(jsonEncode(map)).length;
    if (size > kThemeLottieMaxBytes) {
      return const TfLottieValidation(errorField: field);
    }
  } catch (_) {
    return const TfLottieValidation(errorField: field);
  }
  return TfLottieValidation(lottie: map);
}

class TfThemeMotion {
  final TfMotionMode mode;
  final Map<String, dynamic>? lottie;

  const TfThemeMotion({this.mode = TfMotionMode.full, this.lottie});

  factory TfThemeMotion.fromJson(dynamic raw) {
    final json = _readMap(raw);
    final parsedLottie = validateThemeLottie(json['lottie']);
    return TfThemeMotion(
      mode: json['mode'] == 'reduce' ? TfMotionMode.reduce : TfMotionMode.full,
      lottie: parsedLottie.lottie,
    );
  }

  Map<String, dynamic> toJson() => {'mode': mode.name, 'lottie': lottie};
}

class TfThemeConfig {
  final TfThemeBrand brand;
  final TfThemeWelcome welcome;
  final TfThemeColors colors;
  final TfThemeShape shape;
  final TfThemeTypography typography;
  final TfThemeMotion motion;

  const TfThemeConfig({
    this.brand = const TfThemeBrand(),
    this.welcome = const TfThemeWelcome(),
    this.colors = const TfThemeColors(),
    this.shape = const TfThemeShape(),
    this.typography = const TfThemeTypography(),
    this.motion = const TfThemeMotion(),
  });

  static const builtIn = TfThemeConfig();

  factory TfThemeConfig.fromJson(dynamic raw) {
    final json = _readMap(raw);
    return TfThemeConfig(
      brand: TfThemeBrand.fromJson(json['brand']),
      welcome: TfThemeWelcome.fromJson(json['welcome']),
      colors: TfThemeColors.fromJson(json['colors']),
      shape: TfThemeShape.fromJson(json['shape']),
      typography: TfThemeTypography.fromJson(json['typography']),
      motion: TfThemeMotion.fromJson(json['motion']),
    );
  }

  Map<String, dynamic> toJson() => {
    'brand': brand.toJson(),
    'welcome': welcome.toJson(),
    'colors': colors.toJson(),
    'shape': shape.toJson(),
    'typography': typography.toJson(),
    'motion': motion.toJson(),
  };

  TfThemeConfig copyWith({
    TfThemeBrand? brand,
    TfThemeWelcome? welcome,
    TfThemeColors? colors,
    TfThemeShape? shape,
    TfThemeTypography? typography,
    TfThemeMotion? motion,
  }) {
    return TfThemeConfig(
      brand: brand ?? this.brand,
      welcome: welcome ?? this.welcome,
      colors: colors ?? this.colors,
      shape: shape ?? this.shape,
      typography: typography ?? this.typography,
      motion: motion ?? this.motion,
    );
  }
}

/// 客户端内置的 4~6 套预设，供管理端一键套用。
class TfThemePreset {
  final String id;
  final TfThemeConfig config;

  const TfThemePreset({required this.id, required this.config});
}

List<TfThemePreset> buildTfThemePresets() {
  const baseWelcome = TfThemeWelcome(
    layout: TfWelcomeLayout.hero,
    description: '',
  );
  return [
    TfThemePreset(
      id: 'default',
      config: const TfThemeConfig(welcome: baseWelcome),
    ),
    TfThemePreset(
      id: 'ocean',
      config: const TfThemeConfig(
        welcome: baseWelcome,
        colors: TfThemeColors(
          primary: '#1565C0',
          secondary: '#00838F',
          tertiary: '#0277BD',
          darkPrimary: '#90CAF9',
          darkSecondary: '#80DEEA',
          darkTertiary: '#81D4FA',
        ),
      ),
    ),
    TfThemePreset(
      id: 'forest',
      config: TfThemeConfig(
        welcome: baseWelcome,
        colors: const TfThemeColors(
          primary: '#2E7D32',
          secondary: '#00695C',
          tertiary: '#558B2F',
          darkPrimary: '#A5D6A7',
          darkSecondary: '#80CBC4',
          darkTertiary: '#C5E1A5',
        ),
        shape: const TfThemeShape(cornerRadius: 12),
      ),
    ),
    TfThemePreset(
      id: 'sunset',
      config: TfThemeConfig(
        welcome: baseWelcome,
        colors: const TfThemeColors(
          primary: '#E65100',
          secondary: '#AD1457',
          tertiary: '#F9A825',
          darkPrimary: '#FFCC80',
          darkSecondary: '#F48FB1',
          darkTertiary: '#FFE082',
        ),
        shape: const TfThemeShape(cornerRadius: 24),
      ),
    ),
    TfThemePreset(
      id: 'sakura',
      config: TfThemeConfig(
        welcome: baseWelcome,
        colors: const TfThemeColors(
          primary: '#C2185B',
          secondary: '#7B1FA2',
          tertiary: '#D81B60',
          darkPrimary: '#F48FB1',
          darkSecondary: '#CE93D8',
          darkTertiary: '#F8BBD0',
        ),
        shape: const TfThemeShape(cornerRadius: 28),
      ),
    ),
    TfThemePreset(
      id: 'mono',
      config: TfThemeConfig(
        welcome: baseWelcome,
        colors: const TfThemeColors(
          primary: '#37474F',
          secondary: '#546E7A',
          tertiary: '#455A64',
          darkPrimary: '#B0BEC5',
          darkSecondary: '#90A4AE',
          darkTertiary: '#CFD8DC',
        ),
        shape: const TfThemeShape(cornerRadius: 8),
      ),
    ),
  ];
}
