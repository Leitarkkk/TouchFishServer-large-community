import 'package:flutter/foundation.dart' show immutable, listEquals;

import 'layout_config.dart';

/// Configuration model parsed from a `message_panel` [TfLayoutBlock].
@immutable
class TfMessagePanelConfig {
  static const List<String> allowedVariants = ['bubbles', 'flat', 'cards'];
  static const List<String> allowedBubbleShapes = ['rounded', 'square', 'pill'];
  static const List<String> allowedDensities = [
    'compact',
    'normal',
    'comfortable',
  ];
  static const List<String> allowedShowAvatars = [
    'always',
    'group_only',
    'never',
  ];
  static const List<String> allowedTimeDividers = ['auto', 'always', 'never'];
  static const List<String> allowedComposerToolbar = [
    'emoji',
    'file',
    'image',
    'mention',
  ];
  static const List<String> allowedSendButtons = ['icon', 'text', 'hidden'];

  final String variant;
  final String bubbleShape;
  final bool bubbleTail;
  final String selfStyleId;
  final String otherStyleId;
  final String density;
  final String showAvatars;
  final bool showNames;
  final String timeDivider;
  final String composerStyleId;
  final List<String> composerToolbar;
  final String sendButton;

  const TfMessagePanelConfig({
    this.variant = 'bubbles',
    this.bubbleShape = 'rounded',
    this.bubbleTail = true,
    this.selfStyleId = '',
    this.otherStyleId = '',
    this.density = 'normal',
    this.showAvatars = 'group_only',
    this.showNames = true,
    this.timeDivider = 'auto',
    this.composerStyleId = '',
    this.composerToolbar = allowedComposerToolbar,
    this.sendButton = 'icon',
  });

  /// Parses [block.variant] and [block.params] leniently, falling back to
  /// defaults for missing or invalid entries.
  factory TfMessagePanelConfig.fromBlock(TfLayoutBlock block) {
    final params = block.params;
    final bubble = params['bubble'] is Map
        ? Map<String, dynamic>.from(params['bubble'] as Map)
        : const <String, dynamic>{};
    final composer = params['composer'] is Map
        ? Map<String, dynamic>.from(params['composer'] as Map)
        : const <String, dynamic>{};

    return TfMessagePanelConfig(
      variant: _pickEnum(block.variant, allowedVariants, 'bubbles'),
      bubbleShape: _pickEnum(bubble['shape'], allowedBubbleShapes, 'rounded'),
      bubbleTail: bubble['tail'] is bool ? bubble['tail'] as bool : true,
      selfStyleId: _readStyleId(bubble['self_style']),
      otherStyleId: _readStyleId(bubble['other_style']),
      density: _pickEnum(params['density'], allowedDensities, 'normal'),
      showAvatars: _pickEnum(
        params['show_avatars'],
        allowedShowAvatars,
        'group_only',
      ),
      showNames: params['show_names'] is bool
          ? params['show_names'] as bool
          : true,
      timeDivider: _pickEnum(
        params['time_divider'],
        allowedTimeDividers,
        'auto',
      ),
      composerStyleId: _readStyleId(composer['style']),
      composerToolbar: _parseToolbar(composer['toolbar']),
      sendButton: _pickEnum(
        composer['send_button'],
        allowedSendButtons,
        'icon',
      ),
    );
  }

  static String _pickEnum(
    dynamic raw,
    List<String> allowed,
    String fallback,
  ) {
    if (raw is String && allowed.contains(raw)) return raw;
    return fallback;
  }

  static String _readStyleId(dynamic raw) {
    if (raw is! String) return '';
    return raw.trim();
  }

  static List<String> _parseToolbar(dynamic raw) {
    if (raw is! List) return allowedComposerToolbar;
    final out = <String>[];
    for (final item in raw) {
      if (item is! String) continue;
      if (!allowedComposerToolbar.contains(item)) continue;
      if (out.contains(item)) continue;
      out.add(item);
      if (out.length >= allowedComposerToolbar.length) break;
    }
    return List<String>.unmodifiable(out);
  }

  TfMessagePanelConfig copyWith({
    String? variant,
    String? bubbleShape,
    bool? bubbleTail,
    String? selfStyleId,
    String? otherStyleId,
    String? density,
    String? showAvatars,
    bool? showNames,
    String? timeDivider,
    String? composerStyleId,
    List<String>? composerToolbar,
    String? sendButton,
  }) {
    return TfMessagePanelConfig(
      variant: variant ?? this.variant,
      bubbleShape: bubbleShape ?? this.bubbleShape,
      bubbleTail: bubbleTail ?? this.bubbleTail,
      selfStyleId: selfStyleId ?? this.selfStyleId,
      otherStyleId: otherStyleId ?? this.otherStyleId,
      density: density ?? this.density,
      showAvatars: showAvatars ?? this.showAvatars,
      showNames: showNames ?? this.showNames,
      timeDivider: timeDivider ?? this.timeDivider,
      composerStyleId: composerStyleId ?? this.composerStyleId,
      composerToolbar: composerToolbar ?? this.composerToolbar,
      sendButton: sendButton ?? this.sendButton,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is TfMessagePanelConfig &&
            other.variant == variant &&
            other.bubbleShape == bubbleShape &&
            other.bubbleTail == bubbleTail &&
            other.selfStyleId == selfStyleId &&
            other.otherStyleId == otherStyleId &&
            other.density == density &&
            other.showAvatars == showAvatars &&
            other.showNames == showNames &&
            other.timeDivider == timeDivider &&
            other.composerStyleId == composerStyleId &&
            listEquals(other.composerToolbar, composerToolbar) &&
            other.sendButton == sendButton);
  }

  @override
  int get hashCode => Object.hash(
    variant,
    bubbleShape,
    bubbleTail,
    selfStyleId,
    otherStyleId,
    density,
    showAvatars,
    showNames,
    timeDivider,
    composerStyleId,
    Object.hashAll(composerToolbar),
    sendButton,
  );
}
