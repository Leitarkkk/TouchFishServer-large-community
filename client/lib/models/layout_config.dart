import 'layout_block_specs.dart';
import 'theme_config.dart';

const int kLayoutSupportedSchema = 1;

const List<String> kLayoutPageNames = [
  'chat',
  'chat_detail',
  'announcement',
  'forum',
  'account',
  'admin',
];

final RegExp _layoutIdPattern = RegExp(r'^[a-z0-9_-]{1,48}$');

enum TfLayoutSize {
  compact,
  medium,
  expanded;

  String get label => name;

  static TfLayoutSize fromWidth(double width) {
    if (width < 600) return TfLayoutSize.compact;
    if (width < 840) return TfLayoutSize.medium;
    return TfLayoutSize.expanded;
  }

  static TfLayoutSize? tryParse(String? value) {
    return switch (value) {
      'compact' => TfLayoutSize.compact,
      'medium' => TfLayoutSize.medium,
      'expanded' => TfLayoutSize.expanded,
      _ => null,
    };
  }
}

enum TfCardShadow { none, soft, lifted }

enum TfLayoutSlotMode { grid, free }

int _defaultDesignWidth(TfLayoutSize size) =>
    kDefaultDesignWidthForSizeName(size.name);

Map<String, dynamic> _readMap(dynamic raw) => raw is Map
    ? raw.map((key, value) => MapEntry(key.toString(), value))
    : const <String, dynamic>{};

bool _isNumber(dynamic value) => value is num && value.isFinite;


dynamic _deepCopy(dynamic value) {
  if (value is Map) {
    return <String, dynamic>{
      for (final entry in value.entries)
        entry.key.toString(): _deepCopy(entry.value),
    };
  }
  if (value is List) {
    return <dynamic>[for (final item in value) _deepCopy(item)];
  }
  return value;
}

String? _sanitizeText(
  dynamic raw,
  int maxLength, {
  bool allowNewlines = false,
}) {
  if (raw is! String) return null;
  var value = raw;
  if (allowNewlines) {
    value = value.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  }
  value = value.trim();
  var length = 0;
  for (final code in value.runes) {
    if (++length > maxLength || (code >= 0xd800 && code <= 0xdfff)) {
      return null;
    }
    final allowedNewline = allowNewlines && (code == 0x0a || code == 0x09);
    if (code == 0x7f || (code < 0x20 && !allowedNewline)) return null;
  }
  return value;
}

String _readText(dynamic raw, String fallback, int maxLength) =>
    _sanitizeText(raw, maxLength) ?? fallback;

String _readUrl(dynamic raw, String fallback) {
  final value = _readText(raw, fallback, kLayoutMaxUrl);
  return isValidThemeUrl(value) ? value : fallback;
}

bool _isBitmapUrl(String url) {
  if (url.isEmpty) return false;
  if (!isValidThemeUrl(url)) return false;
  final uri = Uri.tryParse(url);
  final path = (uri?.path ?? url).toLowerCase();
  return !path.endsWith('.svg');
}

String _readHexColor(dynamic raw, String fallback) =>
    raw is String && isValidThemeHexColor(raw) ? raw : fallback;

String _readOptionalHexColor(dynamic raw) =>
    raw is String && (raw.isEmpty || isValidThemeHexColor(raw)) ? raw : '';

int _readClampedInt(dynamic raw, int min, int max, int fallback) {
  if (raw is! int) return fallback;
  if (raw < min || raw > max) return fallback;
  return raw;
}

int? _readNullableClampedInt(dynamic raw, int min, int max) {
  if (raw is! int) return null;
  if (raw < min || raw > max) return null;
  return raw;
}

String _uniqueId(String base, Set<String> seen, int maxLength) {
  var candidate = base.length > maxLength ? base.substring(0, maxLength) : base;
  if (!seen.contains(candidate)) return candidate;
  var suffix = 2;
  while (true) {
    final tail = '-$suffix';
    final prefixLength = maxLength - tail.length;
    final prefix = base.length > prefixLength
        ? base.substring(0, prefixLength)
        : base;
    final next = '$prefix$tail';
    if (!seen.contains(next)) return next;
    suffix++;
  }
}

// ---- Parameter schema normalization ----

class _ParamError implements Exception {
  const _ParamError();
}

dynamic _defaultParamValue(Map<String, dynamic> schema) {
  final type = schema['type'];
  switch (type) {
    case 'string':
      return schema['default'] is String ? schema['default'] : '';
    case 'int':
      final value = schema['default'] ?? schema['min'] ?? 0;
      return value is int ? value : 0;
    case 'bool':
      return schema['default'] is bool ? schema['default'] : false;
    case 'enum':
      final values = schema['values'];
      if (schema.containsKey('default')) return schema['default'];
      if (values is List && values.isNotEmpty) return values.first;
      return '';
    case 'style_ref':
      return schema['default'] is String ? schema['default'] : '';
    case 'array':
      final value = schema['default'];
      return value is List ? _deepCopy(value) : <dynamic>[];
    case 'object':
      final fieldsRaw = schema['fields'];
      final fields = fieldsRaw is Map
          ? _readMap(fieldsRaw)
          : const <String, dynamic>{};
      return <String, dynamic>{
        for (final entry in fields.entries)
          entry.key: _defaultParamValue(_readMap(entry.value)),
      };
  }
  return null;
}

dynamic _validateParamValue(
  Map<String, dynamic> schema,
  dynamic value,
  Set<String> styleIds,
) {
  final type = schema['type'];
  switch (type) {
    case 'string':
      if (value is! String) throw const _ParamError();
      var text = value;
      final maxLength = schema['max_length'];
      if (maxLength is int) {
        final sanitized = _sanitizeText(
          value,
          maxLength,
          allowNewlines: schema['multiline'] == true,
        );
        if (sanitized == null) throw const _ParamError();
        text = sanitized;
      }
      final pattern = schema['pattern'];
      if (pattern is String && pattern.isNotEmpty) {
        if (!RegExp(pattern).hasMatch(text)) throw const _ParamError();
      }
      return text;
    case 'int':
      if (value is! int) throw const _ParamError();
      final min = schema['min'];
      final max = schema['max'];
      if (min is int && value < min) throw const _ParamError();
      if (max is int && value > max) throw const _ParamError();
      return value;
    case 'bool':
      if (value is! bool) throw const _ParamError();
      return value;
    case 'enum':
      final values = schema['values'];
      if (values is List && values.contains(value)) return value;
      throw const _ParamError();
    case 'style_ref':
      if (value is! String) throw const _ParamError();
      if (value == '') return '';
      if (styleIds.contains(value)) return value;
      throw const _ParamError();
    case 'array':
      if (value is! List) throw const _ParamError();
      final maxItems = schema['max_items'];
      final limit = maxItems is int ? maxItems : 64;
      if (value.length > limit) throw const _ParamError();
      final itemSchemaRaw = schema['items'];
      if (itemSchemaRaw is! Map) throw const _ParamError();
      final itemSchema = _readMap(itemSchemaRaw);
      final unique = schema['unique'] == true;
      final out = <dynamic>[];
      for (final item in value) {
        final normalized = _validateParamValue(itemSchema, item, styleIds);
        if (unique && out.contains(normalized)) throw const _ParamError();
        out.add(normalized);
      }
      return out;
    case 'object':
      if (value is! Map) throw const _ParamError();
      final fieldsRaw = schema['fields'];
      final fields = fieldsRaw is Map
          ? _readMap(fieldsRaw)
          : const <String, dynamic>{};
      final rawMap = _readMap(value);
      final out = <String, dynamic>{
        for (final entry in fields.entries)
          entry.key: _defaultParamValue(_readMap(entry.value)),
      };
      for (final entry in rawMap.entries) {
        if (!fields.containsKey(entry.key)) throw const _ParamError();
        out[entry.key] = _validateParamValue(
          _readMap(fields[entry.key]),
          entry.value,
          styleIds,
        );
      }
      return out;
  }
  throw const _ParamError();
}

dynamic _normalizeParamValue(
  Map<String, dynamic> schema,
  dynamic value,
  Set<String> styleIds,
) {
  if (schema['type'] == 'object') {
    final fieldsRaw = schema['fields'];
    final fields = fieldsRaw is Map
        ? _readMap(fieldsRaw)
        : const <String, dynamic>{};
    final out = <String, dynamic>{
      for (final entry in fields.entries)
        entry.key: _defaultParamValue(_readMap(entry.value)),
    };
    if (value is! Map) return out;
    final rawMap = _readMap(value);
    for (final entry in rawMap.entries) {
      if (!fields.containsKey(entry.key)) continue;
      out[entry.key] = _normalizeParamValue(
        _readMap(fields[entry.key]),
        entry.value,
        styleIds,
      );
    }
    return out;
  }
  try {
    return _validateParamValue(schema, value, styleIds);
  } on _ParamError {
    return _defaultParamValue(schema);
  }
}

Map<String, dynamic> _normalizeParams(
  Map<String, dynamic> schema,
  dynamic raw,
  Set<String> styleIds, {
  List<String> lockedEntries = const [],
}) {
  final out = <String, dynamic>{
    for (final entry in schema.entries)
      entry.key: _defaultParamValue(_readMap(entry.value)),
  };
  if (raw is Map) {
    final rawMap = _readMap(raw);
    for (final entry in rawMap.entries) {
      if (!schema.containsKey(entry.key)) continue;
      out[entry.key] = _normalizeParamValue(
        _readMap(schema[entry.key]),
        entry.value,
        styleIds,
      );
    }
  }
  if (lockedEntries.isNotEmpty && out['hidden'] is List) {
    final hidden = out['hidden'] as List;
    out['hidden'] = [
      for (final item in hidden)
        if (item is String && !lockedEntries.contains(item)) item,
    ];
  }
  return out;
}

// ---- Styles ----

class TfLayoutBorder {
  final String color;
  final double width;
  final int opacity;

  const TfLayoutBorder({
    this.color = '#FFFFFF',
    this.width = 1,
    this.opacity = 100,
  });

  factory TfLayoutBorder.fromJson(dynamic raw) {
    final json = _readMap(raw);
    final widthRaw = json['width'];
    final width = _isNumber(widthRaw) && widthRaw >= 0 && widthRaw <= 4
        ? widthRaw.toDouble()
        : 1.0;
    return TfLayoutBorder(
      color: _readHexColor(json['color'], '#FFFFFF'),
      width: width,
      opacity: _readClampedInt(json['opacity'], 0, 100, 100),
    );
  }

  Map<String, dynamic> toJson() => {
    'color': color,
    'width': width,
    'opacity': opacity,
  };
}

class TfLayoutFrame {
  final String imageUrl;
  final int slice;
  final int width;
  final bool fill;

  const TfLayoutFrame({
    this.imageUrl = '',
    this.slice = 28,
    this.width = 18,
    this.fill = false,
  });

  factory TfLayoutFrame.fromJson(dynamic raw) {
    final json = _readMap(raw);
    final urlText = _sanitizeText(json['image_url'], kLayoutMaxUrl);
    final url = urlText != null && _isBitmapUrl(urlText) ? urlText : '';
    return TfLayoutFrame(
      imageUrl: url,
      slice: _readClampedInt(json['slice'], 1, 64, 28),
      width: _readClampedInt(json['width'], 0, 64, 18),
      fill: json['fill'] is bool ? json['fill'] as bool : false,
    );
  }

  Map<String, dynamic> toJson() => {
    'image_url': imageUrl,
    'slice': slice,
    'width': width,
    'fill': fill,
  };
}

class TfCardStyle {
  final String id;
  final String name;
  final String bg;
  final String accent;
  final int opacity;
  final int blur;
  final int? radius;
  final TfLayoutBorder? border;
  final TfCardShadow shadow;
  final TfLayoutFrame? frame;

  const TfCardStyle({
    this.id = '',
    this.name = '',
    this.bg = '#FFFFFF',
    this.accent = '#000000',
    this.opacity = 100,
    this.blur = 0,
    this.radius,
    this.border,
    this.shadow = TfCardShadow.none,
    this.frame,
  });

  static TfCardShadow _parseShadow(dynamic raw) {
    return switch (raw) {
      'soft' => TfCardShadow.soft,
      'lifted' => TfCardShadow.lifted,
      _ => TfCardShadow.none,
    };
  }

  factory TfCardStyle.fromJson(dynamic raw, [String? fallbackId]) {
    final json = _readMap(raw);
    final rawId = json['id'];
    String id;
    if (rawId is String && _layoutIdPattern.hasMatch(rawId)) {
      id = rawId;
    } else if (fallbackId != null && _layoutIdPattern.hasMatch(fallbackId)) {
      id = fallbackId;
    } else {
      id = '';
    }
    final radiusRaw = json['radius'];
    final radius = radiusRaw is int && radiusRaw >= 0 && radiusRaw <= 40
        ? radiusRaw
        : null;
    final borderRaw = json['border'];
    final border = borderRaw is Map ? TfLayoutBorder.fromJson(borderRaw) : null;
    final frameRaw = json['frame'];
    TfLayoutFrame? frame;
    if (frameRaw is Map) {
      final parsed = TfLayoutFrame.fromJson(frameRaw);
      if (parsed.imageUrl.isNotEmpty) frame = parsed;
    }
    return TfCardStyle(
      id: id,
      name: _readText(json['name'], '', kLayoutMaxStyleName),
      bg: _readHexColor(json['bg'], '#FFFFFF'),
      accent: _readHexColor(json['accent'], '#000000'),
      opacity: _readClampedInt(json['opacity'], 10, 100, 100),
      blur: _readClampedInt(json['blur'], 0, 36, 0),
      radius: radius,
      border: border,
      shadow: _parseShadow(json['shadow']),
      frame: frame,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'bg': bg,
    'accent': accent,
    'opacity': opacity,
    'blur': blur,
    'radius': radius,
    'border': border?.toJson(),
    'shadow': shadow.name,
    'frame': frame?.toJson(),
  };
}

// ---- Shell / background ----

class TfLayoutBackground {
  final String imageUrl;
  final String fit;
  final int dim;
  final int blur;
  final int scale;

  const TfLayoutBackground({
    this.imageUrl = '',
    this.fit = 'cover',
    this.dim = 14,
    this.blur = 0,
    this.scale = 100,
  });

  factory TfLayoutBackground.fromJson(dynamic raw) {
    final json = _readMap(raw);
    final fitRaw = json['fit'];
    return TfLayoutBackground(
      imageUrl: _readUrl(json['image_url'], ''),
      fit: fitRaw == 'cover' || fitRaw == 'contain' || fitRaw == 'repeat'
          ? fitRaw as String
          : 'cover',
      dim: _readClampedInt(json['dim'], 0, 100, 14),
      blur: _readClampedInt(json['blur'], 0, 36, 0),
      scale: _readClampedInt(json['scale'], 10, 400, 100),
    );
  }

  Map<String, dynamic> toJson() => {
    'image_url': imageUrl,
    'fit': fit,
    'dim': dim,
    'blur': blur,
    'scale': scale,
  };
}

List<String> _parseBranchOrder(dynamic raw) {
  if (raw is! List) return kLayoutBranches;
  final out = <String>[];
  for (final item in raw) {
    if (item is! String || !kLayoutBranches.contains(item)) {
      return kLayoutBranches;
    }
    if (out.contains(item)) return kLayoutBranches;
    out.add(item);
  }
  if (out.length != kLayoutBranches.length) return kLayoutBranches;
  return out;
}

List<String> _parseBranchSubset(dynamic raw) {
  if (raw is! List) return const [];
  final out = <String>[];
  for (final item in raw) {
    if (item is! String || !kLayoutBranches.contains(item)) continue;
    if (out.contains(item)) continue;
    out.add(item);
  }
  return out;
}

class TfNavConfig {
  final List<String> order;
  final List<String> hidden;
  final String compactStyle;
  final String labelMode;
  final String expandedStyle;

  const TfNavConfig({
    this.order = kLayoutBranches,
    this.hidden = const [],
    this.compactStyle = 'bar',
    this.labelMode = 'selected',
    this.expandedStyle = 'rail',
  });

  factory TfNavConfig.fromJson(dynamic raw) {
    final json = _readMap(raw);
    final compactRaw = json['compact_style'];
    final labelRaw = json['label_mode'];
    final expandedRaw = json['expanded_style'];
    return TfNavConfig(
      order: _parseBranchOrder(json['order']),
      hidden: _parseBranchSubset(json['hidden']),
      compactStyle: compactRaw == 'bar' ? 'bar' : 'bar',
      labelMode:
          labelRaw == 'always' || labelRaw == 'selected' || labelRaw == 'never'
          ? labelRaw as String
          : 'selected',
      expandedStyle: expandedRaw == 'rail' || expandedRaw == 'drawer'
          ? expandedRaw as String
          : 'rail',
    );
  }

  Map<String, dynamic> toJson() => {
    'order': order,
    'hidden': hidden,
    'compact_style': compactStyle,
    'label_mode': labelMode,
    'expanded_style': expandedStyle,
  };
}

List<String> _parseAppBarItems(dynamic raw, List<String> fallback) {
  if (raw is! List) return fallback;
  final out = <String>[];
  for (final item in raw) {
    if (item is! String || !kLayoutAppBarItems.contains(item)) continue;
    if (out.contains(item)) continue;
    out.add(item);
  }
  return out;
}

class TfAppBarConfig {
  final String mode;
  final String height;
  final int opacity;
  final int blur;
  final bool border;
  final List<String> items;
  final List<String> hiddenItems;

  const TfAppBarConfig({
    this.mode = 'pinned',
    this.height = 'normal',
    this.opacity = 92,
    this.blur = 14,
    this.border = true,
    this.items = const ['brand', 'title', 'search', 'account'],
    this.hiddenItems = const [],
  });

  static const List<String> _defaultItems = [
    'brand',
    'title',
    'search',
    'account',
  ];

  factory TfAppBarConfig.fromJson(dynamic raw) {
    final json = _readMap(raw);
    final modeRaw = json['mode'];
    final heightRaw = json['height'];
    return TfAppBarConfig(
      mode:
          modeRaw == 'pinned' ||
              modeRaw == 'floating' ||
              modeRaw == 'static' ||
              modeRaw == 'hidden'
          ? modeRaw as String
          : 'pinned',
      height:
          heightRaw == 'compact' || heightRaw == 'normal' || heightRaw == 'tall'
          ? heightRaw as String
          : 'normal',
      opacity: _readClampedInt(json['opacity'], 20, 100, 92),
      blur: _readClampedInt(json['blur'], 0, 36, 14),
      border: json['border'] is bool ? json['border'] as bool : true,
      items: _parseAppBarItems(json['items'], _defaultItems),
      hiddenItems: _parseAppBarItems(json['hidden_items'], const []),
    );
  }

  List<String> get effectiveItems {
    final hidden = hiddenItems.toSet();
    final out = <String>[];
    for (final item in items) {
      if (hidden.contains(item)) continue;
      if (out.contains(item)) continue;
      out.add(item);
    }
    return out;
  }

  Map<String, dynamic> toJson() => {
    'mode': mode,
    'height': height,
    'opacity': opacity,
    'blur': blur,
    'border': border,
    'items': items,
    'hidden_items': hiddenItems,
  };
}

class TfShellConfig {
  final String home;
  final TfNavConfig nav;
  final TfAppBarConfig appBar;

  const TfShellConfig({
    this.home = 'chat',
    this.nav = const TfNavConfig(),
    this.appBar = const TfAppBarConfig(),
  });

  factory TfShellConfig.fromJson(dynamic raw) {
    final json = _readMap(raw);
    final homeRaw = json['home'];
    return TfShellConfig(
      home: homeRaw is String && kLayoutHomeValues.contains(homeRaw)
          ? homeRaw
          : 'chat',
      nav: TfNavConfig.fromJson(json['nav']),
      appBar: TfAppBarConfig.fromJson(json['app_bar']),
    );
  }

  Map<String, dynamic> toJson() => {
    'home': home,
    'nav': nav.toJson(),
    'app_bar': appBar.toJson(),
  };
}

// ---- Blocks ----

class TfLayoutBlock {
  final String id;
  final String type;
  final int span;
  final String variant;
  final String style;
  final String accent;
  final String bg;
  final int? opacity;
  final int? blur;
  final bool borderless;
  final String visibleTo;
  final String title;
  final Map<String, dynamic> params;
  final bool overlap;
  final num? x;
  final num? y;
  final num? w;
  final num? h;
  final int z;
  final num rotate;

  const TfLayoutBlock({
    required this.id,
    required this.type,
    this.span = 12,
    this.variant = '',
    this.style = '',
    this.accent = '',
    this.bg = '',
    this.opacity,
    this.blur,
    this.borderless = false,
    this.visibleTo = 'all',
    this.title = '',
    this.params = const {},
    this.overlap = false,
    this.x,
    this.y,
    this.w,
    this.h,
    this.z = 1,
    this.rotate = 0,
  });

  bool get hasFreeCoordinates =>
      x != null && y != null && w != null && h != null;

  factory TfLayoutBlock.fromJson(
    dynamic raw, {
    required String type,
    TfLayoutSize size = TfLayoutSize.expanded,
    TfLayoutSlotMode mode = TfLayoutSlotMode.grid,
    int? designWidth,
    Set<String> styleIds = const {},
    Set<String>? seenIds,
    int index = 0,
  }) {
    final spec = kLayoutBlocks[type];
    if (spec == null) throw ArgumentError.value(type, 'type');
    final json = _readMap(raw);
    final seen = seenIds ?? <String>{};
    final rawId = json['id'];
    String blockId;
    if (rawId is String &&
        _layoutIdPattern.hasMatch(rawId) &&
        !seen.contains(rawId)) {
      blockId = rawId;
    } else {
      blockId = _uniqueId('$type-$index', seen, 48);
    }
    seen.add(blockId);

    var span = _readClampedInt(json['span'], 1, 12, spec.defaultSpan);
    if (size == TfLayoutSize.compact) span = 12;

    String variant;
    if (spec.variants.isEmpty) {
      variant = '';
    } else {
      final rawVariant = json['variant'];
      variant = rawVariant is String && spec.variants.contains(rawVariant)
          ? rawVariant
          : spec.variants.first;
    }

    final styleRaw = json['style'];
    final style = styleRaw is String && styleIds.contains(styleRaw)
        ? styleRaw
        : '';

    final accent = _readOptionalHexColor(json['accent']);
    final bg = _readOptionalHexColor(json['bg']);
    final opacity = _readNullableClampedInt(json['opacity'], 10, 100);
    final blur = _readNullableClampedInt(json['blur'], 0, 36);
    final borderless = json['borderless'] is bool
        ? json['borderless'] as bool
        : false;
    final visibleRaw = json['visible_to'];
    final visibleTo =
        visibleRaw is String && kLayoutVisibleTo.contains(visibleRaw)
        ? visibleRaw
        : spec.defaultVisibleTo;
    final title = _readText(json['title'], '', kLayoutMaxTitle);
    final params = _normalizeParams(
      spec.params,
      json['params'],
      styleIds,
      lockedEntries: spec.lockedEntries,
    );
    var overlap = json['overlap'] is bool ? json['overlap'] as bool : false;
    if (overlap && (mode != TfLayoutSlotMode.free || !spec.allowOverlap)) {
      overlap = false;
    }

    num? x;
    num? y;
    num? w;
    num? h;
    var z = 1;
    num rotate = 0;
    if (mode == TfLayoutSlotMode.free) {
      final dw = designWidth ?? _defaultDesignWidth(size);
      final minW = spec.minWidth;
      final minH = spec.minHeight;
      final defaultH = spec.defaultHeight > 0
          ? spec.defaultHeight
          : (minH > 120 ? minH : 120);
      final rawX = json['x'];
      final rawY = json['y'];
      final rawW = json['w'];
      final rawH = json['h'];
      x = _isNumber(rawX) && rawX >= 0 && rawX <= 100 ? rawX as num : 0;
      y = _isNumber(rawY) && rawY >= 0 ? rawY as num : 0;
      w = _isNumber(rawW) && rawW > 0 && rawW <= 100 ? rawW as num : 100;
      h = _isNumber(rawH) && rawH > 0 ? rawH as num : defaultH;
      if (h < minH) h = minH;
      final neededW = dw > 0 ? minW * 100.0 / dw : 0.0;
      if (w < neededW) w = neededW > 100 ? 100 : neededW;
      if (size == TfLayoutSize.compact && spec.fullWidthOnCompact) {
        x = 0;
        w = 100;
      }
      if (x + w > 100 + 1e-9) {
        final remaining = 100 - x;
        w = remaining < 0.01 ? 0.01 : remaining;
      }
      const maxH = kLayoutMaxFreeCanvasHeight;
      if (y + h > maxH + 1e-9) {
        final remaining = maxH - y;
        h = remaining > minH ? remaining : minH;
        if (y + h > maxH) {
          y = 0;
          final capped = defaultH > minH ? defaultH : minH;
          h = capped > maxH ? maxH : capped;
        }
      }
      final rawZ = json['z'];
      z = rawZ is int && rawZ >= 1 && rawZ <= 999 ? rawZ : 1;
      final rawRotate = json['rotate'];
      rotate = _isNumber(rawRotate) && rawRotate >= -180 && rawRotate <= 180
          ? rawRotate as num
          : 0;
    }

    return TfLayoutBlock(
      id: blockId,
      type: type,
      span: span,
      variant: variant,
      style: style,
      accent: accent,
      bg: bg,
      opacity: opacity,
      blur: blur,
      borderless: borderless,
      visibleTo: visibleTo,
      title: title,
      params: params,
      overlap: overlap,
      x: x,
      y: y,
      w: w,
      h: h,
      z: z,
      rotate: rotate,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'type': type,
    'span': span,
    'variant': variant,
    'style': style,
    'accent': accent,
    'bg': bg,
    'opacity': opacity,
    'blur': blur,
    'borderless': borderless,
    'visible_to': visibleTo,
    'title': title,
    'params': _deepCopy(params),
    'overlap': overlap,
    if (hasFreeCoordinates) ...{
      'x': x,
      'y': y,
      'w': w,
      'h': h,
      'z': z,
      'rotate': rotate,
    },
  };
}

class TfSlotLayout {
  final TfLayoutSlotMode mode;
  final int designWidth;
  final List<TfLayoutBlock> blocks;

  const TfSlotLayout({
    this.mode = TfLayoutSlotMode.grid,
    this.designWidth = 390,
    this.blocks = const [],
  });

  factory TfSlotLayout.fromJson(
    dynamic raw, {
    required String page,
    required String slot,
    required TfLayoutSize size,
    Set<String> styleIds = const {},
    Set<String>? seenIds,
    int maxBlocks = kLayoutMaxBlocksPerPageSize,
  }) {
    final pageSpec = kLayoutPages[page];
    final slotSpec = pageSpec?.slots[slot];
    final defaultWidth = _defaultDesignWidth(size);
    var mode = TfLayoutSlotMode.grid;
    var designWidth = defaultWidth;
    dynamic blocksRaw;
    if (raw is List) {
      blocksRaw = raw;
    } else if (raw is Map) {
      final json = _readMap(raw);
      mode = json['mode'] == 'free'
          ? TfLayoutSlotMode.free
          : TfLayoutSlotMode.grid;
      if (mode == TfLayoutSlotMode.free) {
        final rawWidth = json['design_width'];
        designWidth = rawWidth is int
            ? rawWidth
                  .clamp(kLayoutMinFreeDesignWidth, kLayoutMaxFreeDesignWidth)
                  .toInt()
            : defaultWidth;
      }
      blocksRaw = json['blocks'];
    } else {
      blocksRaw = const [];
    }
    final allowed = slotSpec?.blocks ?? const <String>[];
    final seen = seenIds ?? <String>{};
    final blocks = <TfLayoutBlock>[];
    final limit = maxBlocks < 0 ? 0 : maxBlocks;
    if (blocksRaw is List && slotSpec != null) {
      for (var i = 0; i < blocksRaw.length && blocks.length < limit; i++) {
        final item = blocksRaw[i];
        if (item is! Map) continue;
        final map = _readMap(item);
        final typeRaw = map['type'];
        if (typeRaw is! String) continue;
        if (!kLayoutBlocks.containsKey(typeRaw)) continue;
        if (!allowed.contains(typeRaw)) continue;
        blocks.add(
          TfLayoutBlock.fromJson(
            map,
            type: typeRaw,
            size: size,
            mode: mode,
            designWidth: designWidth,
            styleIds: styleIds,
            seenIds: seen,
            index: i,
          ),
        );
      }
    }
    return TfSlotLayout(
      mode: mode,
      designWidth: designWidth,
      blocks: List.unmodifiable(blocks),
    );
  }

  Map<String, dynamic> toJson() => {
    'mode': mode.name,
    if (mode == TfLayoutSlotMode.free) 'design_width': designWidth,
    'blocks': [for (final block in blocks) block.toJson()],
  };
}

TfLayoutBlock _buildAutoBlock(
  String type, {
  required TfLayoutSize size,
  required TfLayoutSlotMode mode,
  required int designWidth,
  required Set<String> seenIds,
  num startY = 0,
}) {
  final spec = kLayoutBlocks[type]!;
  final id = _uniqueId('auto-$type', seenIds, 48);
  seenIds.add(id);
  final span = size == TfLayoutSize.compact ? 12 : spec.defaultSpan;
  num? x;
  num? y;
  num? w;
  num? h;
  if (mode == TfLayoutSlotMode.free) {
    final minH = spec.minHeight;
    final defaultH = spec.defaultHeight > 0
        ? spec.defaultHeight
        : (minH > 120 ? minH : 120);
    x = 0;
    y = startY;
    w = 100;
    h = defaultH > minH ? defaultH : minH;
    if (size == TfLayoutSize.compact && spec.fullWidthOnCompact) {
      x = 0;
      w = 100;
    }
    const maxH = kLayoutMaxFreeCanvasHeight;
    if (y + h > maxH + 1e-9) {
      final remaining = maxH - y;
      h = remaining > minH ? remaining : minH;
      if (y + h > maxH) {
        y = 0;
        final capped = defaultH > minH ? defaultH : minH;
        h = capped > maxH ? maxH : capped;
      }
    }
  }
  return TfLayoutBlock(
    id: id,
    type: type,
    span: span,
    variant: spec.variants.isEmpty ? '' : spec.variants.first,
    visibleTo: spec.defaultVisibleTo,
    params: _normalizeParams(spec.params, const {}, const {}),
    x: x,
    y: y,
    w: w,
    h: h,
  );
}

bool _dropOneOptionalBlock(Map<String, TfSlotLayout> out, TfPageSpec pageSpec) {
  final slotNames = out.keys.toList().reversed;
  for (final slotName in slotNames) {
    final slot = out[slotName]!;
    final required = pageSpec.slots[slotName]?.required ?? const <String>[];
    for (var i = slot.blocks.length - 1; i >= 0; i--) {
      if (required.contains(slot.blocks[i].type)) continue;
      final next = [...slot.blocks]..removeAt(i);
      out[slotName] = TfSlotLayout(
        mode: slot.mode,
        designWidth: slot.designWidth,
        blocks: List.unmodifiable(next),
      );
      return true;
    }
  }
  return false;
}

class TfPageLayout {
  final Map<String, TfSlotLayout> slots;

  const TfPageLayout({this.slots = const {}});

  factory TfPageLayout.fromJson(
    dynamic raw, {
    required String page,
    required TfLayoutSize size,
    Set<String> styleIds = const {},
  }) {
    final pageSpec = kLayoutPages[page];
    if (pageSpec == null || (page == 'admin' && size == TfLayoutSize.compact)) {
      return const TfPageLayout();
    }
    final rawJson = raw is Map ? _readMap(raw) : const <String, dynamic>{};
    final rawSlotsValue = rawJson['slots'];
    final rawSlots = rawSlotsValue is Map
        ? rawSlotsValue.map((key, value) => MapEntry(key.toString(), value))
        : const <String, dynamic>{};

    final out = <String, TfSlotLayout>{};
    final seen = <String>{};
    var total = 0;
    for (final entry in pageSpec.slots.entries) {
      final slotName = entry.key;
      final slotSpec = entry.value;
      if (!slotSpec.sizes.contains(size.name)) continue;
      if (!rawSlots.containsKey(slotName)) continue;
      final remaining = kLayoutMaxBlocksPerPageSize - total;
      final parsed = TfSlotLayout.fromJson(
        rawSlots[slotName],
        page: page,
        slot: slotName,
        size: size,
        styleIds: styleIds,
        seenIds: seen,
        maxBlocks: remaining < 0 ? 0 : remaining,
      );
      out[slotName] = parsed;
      total += parsed.blocks.length;
    }

    for (final entry in pageSpec.slots.entries) {
      final slotName = entry.key;
      final slotSpec = entry.value;
      if (!slotSpec.sizes.contains(size.name)) continue;
      for (final requiredType in slotSpec.required) {
        final existing = out[slotName];
        final hasRequired =
            existing != null &&
            existing.blocks.any((block) => block.type == requiredType);
        if (hasRequired) continue;
        if (total >= kLayoutMaxBlocksPerPageSize) {
          if (_dropOneOptionalBlock(out, pageSpec)) total--;
        }
        final current = out[slotName];
        final mode = current?.mode ?? TfLayoutSlotMode.grid;
        final designWidth = current?.designWidth ?? _defaultDesignWidth(size);
        num startY = 0;
        if (current != null && mode == TfLayoutSlotMode.free) {
          for (final block in current.blocks) {
            if (block.hasFreeCoordinates) {
              final bottom = block.y! + block.h!;
              if (bottom > startY) startY = bottom;
            }
          }
        }
        final autoBlock = _buildAutoBlock(
          requiredType,
          size: size,
          mode: mode,
          designWidth: designWidth,
          seenIds: seen,
          startY: startY,
        );
        final blocks = <TfLayoutBlock>[...?current?.blocks, autoBlock];
        out[slotName] = TfSlotLayout(
          mode: mode,
          designWidth: designWidth,
          blocks: List.unmodifiable(blocks),
        );
        total += 1;
      }
    }

    return TfPageLayout(slots: Map<String, TfSlotLayout>.unmodifiable(out));
  }

  Map<String, dynamic> toJson() => {
    'slots': {
      for (final entry in slots.entries) entry.key: entry.value.toJson(),
    },
  };
}

const Map<String, Map<TfLayoutSize, TfPageLayout?>> kDefaultLayoutPages = {
  'chat': {
    TfLayoutSize.compact: null,
    TfLayoutSize.medium: null,
    TfLayoutSize.expanded: null,
  },
  'chat_detail': {
    TfLayoutSize.compact: null,
    TfLayoutSize.medium: null,
    TfLayoutSize.expanded: null,
  },
  'announcement': {
    TfLayoutSize.compact: null,
    TfLayoutSize.medium: null,
    TfLayoutSize.expanded: null,
  },
  'forum': {
    TfLayoutSize.compact: null,
    TfLayoutSize.medium: null,
    TfLayoutSize.expanded: null,
  },
  'account': {
    TfLayoutSize.compact: null,
    TfLayoutSize.medium: null,
    TfLayoutSize.expanded: null,
  },
  'admin': {
    TfLayoutSize.compact: null,
    TfLayoutSize.medium: null,
    TfLayoutSize.expanded: null,
  },
};

List<TfCardStyle> _parseStyles(dynamic raw) {
  if (raw is! List) return const [];
  final out = <TfCardStyle>[];
  final seen = <String>{};
  const limit = kLayoutMaxStyles;
  for (var i = 0; i < raw.length && out.length < limit && i < limit * 4; i++) {
    final item = raw[i];
    if (item is! Map) continue;
    final map = _readMap(item);
    final id = map['id'];
    if (id is! String || !_layoutIdPattern.hasMatch(id) || seen.contains(id)) {
      continue;
    }
    seen.add(id);
    out.add(TfCardStyle.fromJson(map, id));
  }
  return List.unmodifiable(out);
}

const List<String> kLayoutIconSlots = [
  'nav.chat',
  'nav.chat.selected',
  'nav.announcement',
  'nav.announcement.selected',
  'nav.forum',
  'nav.forum.selected',
  'nav.account',
  'nav.account.selected',
  'nav.admin',
  'nav.admin.selected',
  'appbar.search',
  'appbar.account',
  'block.search',
  'block.pulse',
];

Map<String, String> _parseIcons(dynamic raw) {
  if (raw is! Map) return const {};
  final allowed = kLayoutIconSlots.toSet();
  final out = <String, String>{};
  for (final entry in raw.entries) {
    final key = entry.key.toString();
    if (!allowed.contains(key)) continue;
    final val = entry.value;
    if (val is! String) continue;
    final trimmed = val.trim();
    if (trimmed.isEmpty || trimmed.length > kLayoutMaxUrl) continue;
    if (!_isBitmapUrl(trimmed)) continue;
    out[key] = trimmed;
  }
  return Map<String, String>.unmodifiable(out);
}

class TfLayoutConfig {
  final int schema;
  final TfShellConfig shell;
  final TfLayoutBackground background;
  final List<TfCardStyle> styles;
  final Map<String, String> icons;
  final Map<String, Map<TfLayoutSize, TfPageLayout?>> pages;

  const TfLayoutConfig({
    this.schema = kLayoutSupportedSchema,
    this.shell = const TfShellConfig(),
    this.background = const TfLayoutBackground(),
    this.styles = const [],
    this.icons = const {},
    this.pages = kDefaultLayoutPages,
  });

  static const TfLayoutConfig builtIn = TfLayoutConfig();

  static const List<String> pageNames = kLayoutPageNames;

  bool get isSchemaCompatible => schema <= kLayoutSupportedSchema;

  factory TfLayoutConfig.fromJson(dynamic raw) {
    final json = _readMap(raw);
    var schema = kLayoutSupportedSchema;
    final rawSchema = json['schema'];
    if (rawSchema is int && rawSchema >= 1 && rawSchema <= (1 << 62)) {
      schema = rawSchema;
    }
    final shell = TfShellConfig.fromJson(json['shell']);
    final background = TfLayoutBackground.fromJson(json['background']);
    final styles = _parseStyles(json['styles']);
    final icons = _parseIcons(json['icons']);
    final styleIds = {for (final style in styles) style.id};

    final rawPagesValue = json['pages'];
    final rawPages = rawPagesValue is Map
        ? rawPagesValue.map((key, value) => MapEntry(key.toString(), value))
        : const <String, dynamic>{};
    final pages = <String, Map<TfLayoutSize, TfPageLayout?>>{};
    for (final page in kLayoutPageNames) {
      final pageSpec = kLayoutPages[page]!;
      final allowedSizes = pageSpec.allSizes.toSet();
      final rawPageValue = rawPages[page];
      final rawPage = rawPageValue is Map
          ? rawPageValue.map((key, value) => MapEntry(key.toString(), value))
          : const <String, dynamic>{};
      final bySize = <TfLayoutSize, TfPageLayout?>{};
      for (final size in TfLayoutSize.values) {
        bySize[size] = null;
        if (!allowedSizes.contains(size.name)) continue;
        if (page == 'admin' && size == TfLayoutSize.compact) continue;
        final rawLayout = rawPage[size.name];
        if (rawLayout is! Map) continue;
        final parsed = TfPageLayout.fromJson(
          rawLayout,
          page: page,
          size: size,
          styleIds: styleIds,
        );
        if (parsed.slots.isEmpty) continue;
        bySize[size] = parsed;
      }
      pages[page] = Map<TfLayoutSize, TfPageLayout?>.unmodifiable(bySize);
    }

    return TfLayoutConfig(
      schema: schema,
      shell: shell,
      background: background,
      styles: styles,
      icons: icons,
      pages: Map<String, Map<TfLayoutSize, TfPageLayout?>>.unmodifiable(pages),
    );
  }

  Map<String, dynamic> toJson() => {
    'schema': schema,
    'shell': shell.toJson(),
    'background': background.toJson(),
    'styles': [for (final style in styles) style.toJson()],
    'icons': icons,
    'pages': {
      for (final page in kLayoutPageNames)
        page: {
          for (final size in TfLayoutSize.values)
            size.name: pages[page]?[size]?.toJson(),
        },
    },
  };

  TfPageLayout? pageLayout(String page, TfLayoutSize size) {
    if (!kLayoutPageNames.contains(page)) return null;
    if (page == 'admin' && size == TfLayoutSize.compact) return null;
    final bySize = pages[page];
    final direct = bySize?[size];
    if (direct != null) return direct;
    if (size != TfLayoutSize.medium) return null;
    final fallbackSize = (page == 'forum' || page == 'admin')
        ? TfLayoutSize.expanded
        : TfLayoutSize.compact;
    return bySize?[fallbackSize];
  }

  bool hasPageConfig(String page, TfLayoutSize size) =>
      pageLayout(page, size) != null;

  TfCardStyle? styleById(String? id) {
    if (id == null || id.isEmpty) return null;
    for (final style in styles) {
      if (style.id == id) return style;
    }
    return null;
  }

  String iconUrlFor(String slot, {bool selected = false}) {
    if (selected) {
      final sel = icons['$slot.selected'];
      if (sel != null && sel.isNotEmpty) return sel;
    }
    return icons[slot] ?? '';
  }

  TfLayoutConfig copyWith({
    int? schema,
    TfShellConfig? shell,
    TfLayoutBackground? background,
    List<TfCardStyle>? styles,
    Map<String, String>? icons,
    Map<String, Map<TfLayoutSize, TfPageLayout?>>? pages,
  }) {
    return TfLayoutConfig(
      schema: schema ?? this.schema,
      shell: shell ?? this.shell,
      background: background ?? this.background,
      styles: styles ?? this.styles,
      icons: icons ?? this.icons,
      pages: pages ?? this.pages,
    );
  }
}
