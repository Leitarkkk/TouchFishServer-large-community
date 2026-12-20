import 'package:flutter/material.dart';

import '../models/theme_config.dart';
import 'app_theme.dart';
import 'seed_paper.dart';

/// 设计令牌 → Material ColorScheme / ThemeData 映射（TOU-35）。
///
/// 复用 [TFTheme.build] 与 [tfSeedPaper]，亮/暗两套分别使用服务端下发的
/// primary/dark_primary 等色值，并按 WCAG 对比度选择可读前景色。

/// WCAG 相对亮度辅助（公开给测试验证对比度）。
double tfRelativeLuminance(Color color) => color.computeLuminance();

/// WCAG 对比度，范围 1.0 ~ 21.0。
double tfContrastRatio(Color a, Color b) {
  final la = tfRelativeLuminance(a);
  final lb = tfRelativeLuminance(b);
  final lighter = la > lb ? la : lb;
  final darker = la > lb ? lb : la;
  return (lighter + 0.05) / (darker + 0.05);
}

/// 在纯白与纯黑中挑选与背景对比度更高者，保证文字可读。
Color tfReadableOnColor(Color background) {
  const white = Color(0xFFFFFFFF);
  const black = Color(0xFF000000);
  return tfContrastRatio(background, white) >=
          tfContrastRatio(background, black)
      ? white
      : black;
}

ColorScheme tfColorSchemeFromTheme(
  TfThemeColors colors,
  Brightness brightness,
) {
  final isDark = brightness == Brightness.dark;
  const defaults = TfThemeColors();
  final primary =
      parseThemeHexColor(isDark ? colors.darkPrimary : colors.primary) ??
      parseThemeHexColor(isDark ? defaults.darkPrimary : defaults.primary)!;
  final secondary =
      parseThemeHexColor(isDark ? colors.darkSecondary : colors.secondary) ??
      parseThemeHexColor(
        isDark ? defaults.darkSecondary : defaults.secondary,
      )!;
  final tertiary =
      parseThemeHexColor(isDark ? colors.darkTertiary : colors.tertiary) ??
      parseThemeHexColor(
        isDark ? defaults.darkTertiary : defaults.tertiary,
      )!;

  var scheme = tfSeedPaper(
    ColorScheme.fromSeed(seedColor: primary, brightness: brightness),
    primary,
    brightness,
  );

  scheme = scheme.copyWith(
    primary: primary,
    onPrimary: tfReadableOnColor(primary),
    secondary: secondary,
    onSecondary: tfReadableOnColor(secondary),
    tertiary: tertiary,
    onTertiary: tfReadableOnColor(tertiary),
  );
  return scheme;
}

String? tfResolvedFontFamily(TfThemeConfig config, String? localFontFamily) {
  final serverFont = config.typography.fontFamily.trim();
  if (serverFont.isNotEmpty) return serverFont;
  return localFontFamily;
}

/// 仅默认配色（blue）跟随服务端主题；用户显式选择的本地配色
/// （red/green/purple/orange/custom）继续以本地种子色为基础。
bool tfThemeFollowsServer(String themeColorKey) => themeColorKey == 'blue';

ThemeData tfBuildThemeData(
  TfThemeConfig config, {
  required Brightness brightness,
  String? fontFamily,
  double cardOpacity = 1.0,
  bool transparentSurfaces = false,
  bool applyCornerRadius = true,
}) {
  return TFTheme.build(
    scheme: tfColorSchemeFromTheme(config.colors, brightness),
    fontFamily: tfResolvedFontFamily(config, fontFamily),
    cardOpacity: cardOpacity,
    transparentSurfaces: transparentSurfaces,
    cornerRadius: applyCornerRadius
        ? config.shape.cornerRadius.toDouble()
        : null,
  );
}

/// 把服务端下发的相对资源路径（/file/get_file/...）拼成可加载的绝对 URL。
String tfResolveThemeAssetUrl(String url, String? baseUrl) {
  final trimmed = url.trim();
  if (trimmed.isEmpty) return '';
  if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
    return trimmed;
  }
  if (baseUrl == null || baseUrl.isEmpty) return trimmed;
  final normalizedBase = baseUrl.endsWith('/')
      ? baseUrl.substring(0, baseUrl.length - 1)
      : baseUrl;
  if (trimmed.startsWith('/')) return '$normalizedBase$trimmed';
  return '$normalizedBase/$trimmed';
}
