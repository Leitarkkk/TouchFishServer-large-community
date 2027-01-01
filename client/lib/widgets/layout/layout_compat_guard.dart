import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../l10n/app_localizations.dart';
import '../../models/layout_config.dart';
import '../../services/community_service.dart';
import '../../services/layout_compat_service.dart';
import '../../services/layout_config_service.dart';
import '../../theme/tokens.dart';
import '../../utils/talker.dart';
import 'slot_renderer.dart';

enum TfCompatIssueKind {
  schemaIncompatible,
  interactiveOverlap,
  largeFontFixedHeight,
  blockTooSmallOrOverflow,
  renderError,
}

class TfCompatIssue {
  final TfCompatIssueKind kind;
  final String description;
  final String? blockId;

  const TfCompatIssue({
    required this.kind,
    required this.description,
    this.blockId,
  });
}

class TfMeasuredBlockRect {
  final String blockId;
  final String blockType;
  final Rect rect;
  final bool allowOverlap;
  final bool isFixedHeight;
  final double minWidth;
  final double minHeight;
  final bool isInteractive;
  final bool hasError;

  const TfMeasuredBlockRect({
    required this.blockId,
    required this.blockType,
    required this.rect,
    required this.allowOverlap,
    required this.isFixedHeight,
    required this.minWidth,
    required this.minHeight,
    this.isInteractive = true,
    this.hasError = false,
  });
}

/// 纯函数：根据布局配置、字体缩放比例与测量到的区块矩形评估兼容性问题。
List<TfCompatIssue> tfEvaluateCompatIssues({
  required TfLayoutConfig config,
  required double textScaleFactor,
  required List<TfMeasuredBlockRect> blocks,
}) {
  final issues = <TfCompatIssue>[];

  if (!config.isSchemaCompatible) {
    issues.add(
      TfCompatIssue(
        kind: TfCompatIssueKind.schemaIncompatible,
        description:
            '布局版本（schema ${config.schema}）高于当前客户端支持的版本（$kLayoutSupportedSchema）',
      ),
    );
  }

  for (var i = 0; i < blocks.length; i++) {
    final a = blocks[i];
    for (var j = i + 1; j < blocks.length; j++) {
      final b = blocks[j];
      if (a.allowOverlap || b.allowOverlap || !a.isInteractive || !b.isInteractive) continue;
      final intersection = a.rect.intersect(b.rect);
      if (intersection.width > 0 &&
          intersection.height > 0 &&
          intersection.width * intersection.height > 4.0) {
        issues.add(
          TfCompatIssue(
            kind: TfCompatIssueKind.interactiveOverlap,
            description:
                '区块 ${a.blockId} 与 ${b.blockId} 存在重叠（${intersection.width.round()}×${intersection.height.round()}）',
            blockId: a.blockId,
          ),
        );
      }
    }
  }

  if (textScaleFactor >= 1.5) {
    for (final block in blocks) {
      if (block.isFixedHeight) {
        issues.add(
          TfCompatIssue(
            kind: TfCompatIssueKind.largeFontFixedHeight,
            description:
                '系统字体已放大至 ${textScaleFactor.toStringAsFixed(1)}×，固定高度区块可能裁切内容（如 ${block.blockId}）',
            blockId: block.blockId,
          ),
        );
        break;
      }
    }
  }

  for (final block in blocks) {
    final tooNarrow = block.rect.width < block.minWidth - 1;
    // Grid blocks auto-size vertically (e.g. showing a short spinner before
    // async data loads); only enforce minHeight on fixed-height freeform blocks.
    final tooShort =
        block.isFixedHeight && block.rect.height < block.minHeight - 1;
    if (tooNarrow || tooShort) {
      issues.add(
        TfCompatIssue(
          kind: TfCompatIssueKind.blockTooSmallOrOverflow,
          description:
              '区块 ${block.blockId} 尺寸过小（${block.rect.width.round()}×${block.rect.height.round()}，建议至少 ${block.minWidth.round()}×${block.minHeight.round()}）',
          blockId: block.blockId,
        ),
      );
    }
  }

  for (final block in blocks) {
    if (block.hasError) {
      issues.add(
        TfCompatIssue(
          kind: TfCompatIssueKind.renderError,
          description: '区块 ${block.blockId} 渲染出错',
          blockId: block.blockId,
        ),
      );
    }
  }

  return issues;
}

/// 布局兼容性自动检测守护组件（P2.5 底层 + P2.6 预览诊断角标）：
/// - 帧后遍历子树 RenderMetaData（零跨文件耦合）测量布局区块几何与错误状态
/// - 发现异常时仅记录本地日志（talker.warning），不向服务端上报
/// - 自动模式下按“社区 + 布局版本”去重弹出非强制切换弹窗
/// - 草稿预览模式下在角落叠放紧凑诊断胶囊条与“退出预览”按钮
class TfLayoutCompatGuard extends StatefulWidget {
  const TfLayoutCompatGuard({
    super.key,
    required this.child,
    this.rawConfigOverride,
    this.communityKeyOverride,
    this.layoutVersionOverride,
    this.draftPreviewOverride,
    this.onExitDraftPreview,
  });

  final Widget child;
  final TfLayoutConfig? rawConfigOverride;
  final String? communityKeyOverride;
  final int? layoutVersionOverride;
  final bool? draftPreviewOverride;
  final VoidCallback? onExitDraftPreview;

  @override
  State<TfLayoutCompatGuard> createState() => _TfLayoutCompatGuardState();
}

class _TfLayoutCompatGuardState extends State<TfLayoutCompatGuard> {
  final GlobalKey _childKey = GlobalKey();
  bool _checkScheduled = false;
  bool _dialogShowing = false;
  List<TfCompatIssue> _issues = const [];
  String _lastIssueDigest = '';
  String _lastDepsSignature = '';

  TfLayoutConfig get _rawConfig =>
      widget.rawConfigOverride ?? LayoutConfigService.instance.config;

  String get _communityKey =>
      widget.communityKeyOverride ?? CommunityService.instance.activeKey ?? '';

  int get _layoutVersion =>
      widget.layoutVersionOverride ?? LayoutConfigService.instance.version;

  bool get _isDraftPreview =>
      widget.draftPreviewOverride ??
      LayoutConfigService.instance.draftPreviewEnabled;

  @override
  void initState() {
    super.initState();
    LayoutConfigService.instance.addListener(_onServiceChanged);
    LayoutCompatService.instance.addListener(_onServiceChanged);
    TfBlockErrorReporter.recentErrorBlockIds.addListener(_onServiceChanged);
    _scheduleCheck();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final mq = MediaQuery.maybeOf(context);
    final size = mq?.size ?? Size.zero;
    final scale = mq?.textScaler.scale(1.0) ?? 1.0;
    final sig = '${size.width.round()}x${size.height.round()}|${scale.toStringAsFixed(2)}';
    if (sig != _lastDepsSignature) {
      _lastDepsSignature = sig;
      _scheduleCheck();
    }
  }

  @override
  void didUpdateWidget(covariant TfLayoutCompatGuard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.rawConfigOverride != widget.rawConfigOverride ||
        oldWidget.communityKeyOverride != widget.communityKeyOverride ||
        oldWidget.layoutVersionOverride != widget.layoutVersionOverride ||
        oldWidget.draftPreviewOverride != widget.draftPreviewOverride) {
      _scheduleCheck();
    }
  }

  @override
  void dispose() {
    LayoutConfigService.instance.removeListener(_onServiceChanged);
    LayoutCompatService.instance.removeListener(_onServiceChanged);
    TfBlockErrorReporter.recentErrorBlockIds.removeListener(_onServiceChanged);
    super.dispose();
  }

  void _onServiceChanged() {
    if (!mounted) return;
    _scheduleCheck();
    setState(() {});
  }

  void _scheduleCheck() {
    if (_checkScheduled) return;
    _checkScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkScheduled = false;
      if (!mounted) return;
      _runCheck();
    });
  }

  List<TfMeasuredBlockRect> _collectMeasuredBlocks() {
    final rootObject = _childKey.currentContext?.findRenderObject();
    if (rootObject is! RenderBox ||
        !rootObject.hasSize ||
        !rootObject.attached) {
      return const [];
    }
    final measured = <TfMeasuredBlockRect>[];
    final errorIds = TfBlockErrorReporter.recentErrorBlockIds.value;
    void visit(RenderObject node) {
      if (node is RenderMetaData) {
        final meta = node.metaData;
        if (meta is Map &&
            meta['tf_layout_block'] == true &&
            node.hasSize &&
            node.attached) {
          final topLeft = node.localToGlobal(
            Offset.zero,
            ancestor: rootObject,
          );
          final rect = topLeft & node.size;
          measured.add(
            TfMeasuredBlockRect(
              blockId: (meta['id'] ?? '').toString(),
              blockType: (meta['type'] ?? '').toString(),
              rect: rect,
              allowOverlap: meta['overlap'] == true,
              isFixedHeight: meta['fixed_height'] == true,
              minWidth: meta['min_w'] is num
                  ? (meta['min_w'] as num).toDouble()
                  : 0.0,
              minHeight: meta['min_h'] is num
                  ? (meta['min_h'] as num).toDouble()
                  : 0.0,
              isInteractive: meta['interactive'] != false,
              hasError:
                  meta['has_error'] == true ||
                  errorIds.contains((meta['id'] ?? '').toString()),
            ),
          );
        }
      }
      node.visitChildren(visit);
    }

    visit(rootObject);
    return measured;
  }

  String _digestIssues(List<TfCompatIssue> issues) => issues
      .map((i) => '${i.kind.name}:${i.blockId ?? ''}:${i.description}')
      .join('|');

  void _runCheck() {
    final rawConfig = _rawConfig;
    final communityKey = _communityKey;
    final version = _layoutVersion;
    final isDraft = _isDraftPreview;
    final compatService = LayoutCompatService.instance;
    final mode = compatService.modeFor(communityKey);
    final isCompat = compatService.isCompatActiveFor(communityKey);
    final textScale = MediaQuery.maybeTextScalerOf(context)?.scale(1.0) ?? 1.0;

    final blocks = _collectMeasuredBlocks();
    final issues = tfEvaluateCompatIssues(
      config: rawConfig,
      textScaleFactor: textScale,
      blocks: blocks,
    );

    final digest = _digestIssues(issues);
    final changed = digest != _lastIssueDigest;
    _lastIssueDigest = digest;

    if (issues.isNotEmpty && changed) {
      talker.warning(
        'TfLayoutCompatGuard detected ${issues.length} issue(s) '
        '(community=$communityKey, version=$version, draft=$isDraft): '
        '${issues.map((e) => e.description).join('; ')}',
      );
    }

    if (changed && mounted) {
      setState(() => _issues = issues);
    } else {
      _issues = issues;
    }

    if (issues.isNotEmpty &&
        !isDraft &&
        !isCompat &&
        mode == TfCommunityDisplayMode.auto &&
        communityKey.isNotEmpty &&
        !compatService.hasPrompted(communityKey, version) &&
        !_dialogShowing) {
      compatService.markPrompted(communityKey, version);
      unawaited(_showCompatDialog(communityKey, issues));
    }
  }

  Future<void> _showCompatDialog(
    String communityKey,
    List<TfCompatIssue> issues,
  ) async {
    if (!mounted || _dialogShowing) return;
    _dialogShowing = true;
    var remember = false;
    final compatService = LayoutCompatService.instance;
    try {
      final useCompat = await showDialog<bool>(
        context: context,
        barrierDismissible: true,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) {
            final scheme = Theme.of(context).colorScheme;
            final l10n = AppLocalizations.of(context);
            return AlertDialog(
              title: Text(
                l10n?.layoutCompatDialogTitle ??
                    'Layout display issue detected',
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final issue in issues)
                      Padding(
                        padding: const EdgeInsets.only(bottom: TFSpace.xs),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.warning_amber_rounded,
                              size: 16,
                              color: scheme.error,
                            ),
                            const SizedBox(width: TFSpace.xs),
                            Expanded(child: Text(issue.description)),
                          ],
                        ),
                      ),
                    const SizedBox(height: TFSpace.sm),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: Text(
                        l10n?.layoutCompatRememberChoice ??
                            'Remember choice for this community',
                      ),
                      value: remember,
                      onChanged: (value) {
                        setDialogState(() => remember = value ?? false);
                      },
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(false),
                  child: Text(l10n?.layoutCompatKeepAsIs ?? 'Keep as is'),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(dialogContext).pop(true),
                  child: Text(
                    l10n?.layoutCompatOpenInCompat ??
                        'Open in compatibility mode',
                  ),
                ),
              ],
            );
          },
        ),
      );

      if (useCompat == null) return;
      if (remember) {
        await compatService.setMode(
          communityKey,
          useCompat
              ? TfCommunityDisplayMode.compat
              : TfCommunityDisplayMode.site,
        );
      } else {
        compatService.setSessionChoice(communityKey, useCompat: useCompat);
      }
    } finally {
      _dialogShowing = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDraft = _isDraftPreview;
    return Stack(
      children: [
        KeyedSubtree(key: _childKey, child: widget.child),
        if (isDraft)
          Positioned(
            top: TFSpace.sm,
            right: TFSpace.sm,
            child: SafeArea(
              bottom: false,
              child: _DraftPreviewBadge(
                issues: _issues,
                onExit:
                    widget.onExitDraftPreview ??
                    LayoutConfigService.instance.disableDraftPreview,
              ),
            ),
          ),
      ],
    );
  }
}

class _DraftPreviewBadge extends StatelessWidget {
  const _DraftPreviewBadge({
    required this.issues,
    required this.onExit,
  });

  final List<TfCompatIssue> issues;
  final VoidCallback onExit;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context);
    final hasIssues = issues.isNotEmpty;
    final bgColor = hasIssues
        ? scheme.errorContainer
        : scheme.surfaceContainerLowest;
    final fgColor = hasIssues ? scheme.onErrorContainer : scheme.onSurface;
    final statusText = hasIssues
        ? (l10n?.layoutDraftPreviewIssues(
                issues.length,
                issues.first.description,
              ) ??
              'Draft preview · ${issues.length} issue(s) (${issues.first.description})')
        : (l10n?.layoutDraftPreviewOk ??
              'Draft preview · compatibility checks passed');

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 380),
      child: Material(
        color: bgColor,
        elevation: 3,
        shape: StadiumBorder(
          side: BorderSide(
            color: hasIssues ? scheme.error : scheme.outlineVariant,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.only(
            left: TFSpace.md,
            right: TFSpace.xs,
            top: 4,
            bottom: 4,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                hasIssues
                    ? Icons.warning_amber_rounded
                    : Icons.check_circle_outline,
                size: 16,
                color: fgColor,
              ),
              const SizedBox(width: TFSpace.xs),
              Flexible(
                child: Text(
                  statusText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: fgColor, fontSize: 12),
                ),
              ),
              const SizedBox(width: TFSpace.xs),
              TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: TFSpace.sm),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: onExit,
                child: Text(l10n?.layoutDraftPreviewExit ?? 'Exit preview'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
