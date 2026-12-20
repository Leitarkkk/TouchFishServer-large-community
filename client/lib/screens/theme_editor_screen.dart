import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';

import '../l10n/app_localizations.dart';
import '../models/theme_config.dart';
import '../services/api/tf_api_client.dart';
import '../services/auth_state.dart';
import '../services/file_service.dart';
import '../services/snackbar_service.dart';
import '../services/theme_config_service.dart';
import '../theme/theme_mapper.dart';
import '../utils/talker.dart';
import '../widgets/app_alert_dialog.dart';
import '../widgets/ui/loading_indicator.dart';
import '../widgets/welcome_view.dart';

const List<String> _themeEditorInlineErrorFields = [
  'brand.app_name',
  'welcome.title',
  'welcome.subtitle',
  'welcome.description',
  'welcome.button_text',
  'welcome.background_image_url',
  'colors.primary',
  'colors.dark_primary',
  'shape.corner_radius',
  'typography.font_family',
  'motion.lottie',
];

/// 把服务端返回的字段路径落到编辑器可展示的字段。
///
/// 例：`theme.colors.primary` → `colors.primary`；
/// 深层路径 `theme.motion.lottie.layers[0]` → `motion.lottie`。
String tfCanonicalThemeEditorErrorField(String field) {
  final normalized = field.startsWith('theme.')
      ? field.substring('theme.'.length)
      : field;
  for (final known in _themeEditorInlineErrorFields) {
    if (normalized == known ||
        normalized.startsWith('$known.') ||
        normalized.startsWith('$known[')) {
      return known;
    }
  }
  return normalized;
}

/// 管理端主题编辑器（TOU-38）：预设、主色、圆角、文案、背景图、Lottie、
/// 实时预览；上传复用现有文件服务；错误定位到具体字段。
class ThemeEditorScreen extends StatefulWidget {
  const ThemeEditorScreen({super.key, this.auth, this.api});

  final AuthState? auth;
  final TfApiClient? api;

  @override
  State<ThemeEditorScreen> createState() => _ThemeEditorScreenState();
}

class _ThemeEditorScreenState extends State<ThemeEditorScreen> {
  final _appNameController = TextEditingController();
  final _titleController = TextEditingController();
  final _subtitleController = TextEditingController();
  final _descriptionController = TextEditingController();
  final _buttonTextController = TextEditingController();
  final _backgroundController = TextEditingController();
  final _fontController = TextEditingController();

  TfThemeConfig _baseConfig = TfThemeConfig.builtIn;
  TfWelcomeLayout _layout = TfWelcomeLayout.hero;
  String _primaryColor = TfThemeColors().primary;
  String _darkPrimaryColor = TfThemeColors().darkPrimary;
  int _cornerRadius = 20;
  TfMotionMode _motionMode = TfMotionMode.full;
  Map<String, dynamic>? _lottie;
  TfServerLicense? _license;
  int _version = 0;
  bool _isLoading = true;
  bool _isSaving = false;
  FileType? _uploading;
  bool get _isUploadingImage => _uploading == FileType.image;
  bool get _isUploadingLottie => _uploading == FileType.custom;
  bool get _busy => _isSaving || _uploading != null;
  final Map<String, String> _fieldErrors = {};

  AuthState get _auth => widget.auth ?? AuthState.instance;
  TfApiClient get _api => widget.api ?? TfApiClient.instance;

  bool get _canManage =>
      _auth.currentUser?.isRoot == true &&
      _auth.uid != null &&
      (_auth.password != null || _auth.isJwtMode);

  @override
  void initState() {
    super.initState();
    _loadTheme();
  }

  @override
  void dispose() {
    _appNameController.dispose();
    _titleController.dispose();
    _subtitleController.dispose();
    _descriptionController.dispose();
    _buttonTextController.dispose();
    _backgroundController.dispose();
    _fontController.dispose();
    super.dispose();
  }

  Future<void> _loadTheme() async {
    if (!_canManage) {
      if (mounted) setState(() => _isLoading = false);
      return;
    }
    if (!_isLoading) setState(() => _isLoading = true);
    try {
      final settings = await _api.queryServerSettings(
        _auth.uid!,
        _auth.password ?? '',
      );
      if (!mounted || settings == null) return;
      _applyConfigToFields(settings.theme);
      _version = settings.themeVersion;
      _license = settings.license;
    } catch (e, stackTrace) {
      talker.error('ThemeEditorScreen._loadTheme failed', e, stackTrace);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _applyConfigToFields(TfThemeConfig config) {
    _baseConfig = config;
    _layout = config.welcome.layout;
    _primaryColor = config.colors.primary;
    _darkPrimaryColor = config.colors.darkPrimary;
    _cornerRadius = config.shape.cornerRadius;
    _motionMode = config.motion.mode;
    _lottie = config.motion.lottie == null
        ? null
        : Map<String, dynamic>.from(config.motion.lottie!);
    _appNameController.text = config.brand.appName;
    _titleController.text = config.welcome.title;
    _subtitleController.text = config.welcome.subtitle;
    _descriptionController.text = config.welcome.description;
    _buttonTextController.text = config.welcome.buttonText;
    _backgroundController.text = config.welcome.backgroundImageUrl;
    _fontController.text = config.typography.fontFamily;
    _fieldErrors.clear();
  }

  TfThemeConfig _composeDraft() {
    return _baseConfig.copyWith(
      brand: TfThemeBrand(
        appName: _appNameController.text.trim(),
        logoUrl: _baseConfig.brand.logoUrl,
      ),
      welcome: TfThemeWelcome(
        layout: _layout,
        title: _titleController.text.trim(),
        subtitle: _subtitleController.text.trim(),
        description: _descriptionController.text.trim(),
        buttonText: _buttonTextController.text.trim(),
        backgroundImageUrl: _backgroundController.text.trim(),
      ),
      colors: TfThemeColors(
        primary: _primaryColor,
        secondary: _baseConfig.colors.secondary,
        tertiary: _baseConfig.colors.tertiary,
        darkPrimary: _darkPrimaryColor,
        darkSecondary: _baseConfig.colors.darkSecondary,
        darkTertiary: _baseConfig.colors.darkTertiary,
      ),
      shape: TfThemeShape(cornerRadius: _cornerRadius),
      typography: TfThemeTypography(fontFamily: _fontController.text.trim()),
      motion: TfThemeMotion(mode: _motionMode, lottie: _lottie),
    );
  }

  void _onEdited(String field) {
    setState(() {
      _fieldErrors.remove(field);
    });
  }

  void _applyPreset(TfThemePreset preset) {
    if (!_canManage || _isSaving) return;
    final config = preset.config;
    setState(() {
      _baseConfig = _baseConfig.copyWith(colors: config.colors);
      _primaryColor = config.colors.primary;
      _darkPrimaryColor = config.colors.darkPrimary;
      _cornerRadius = config.shape.cornerRadius;
      _fieldErrors.remove('colors.primary');
      _fieldErrors.remove('colors.dark_primary');
      _fieldErrors.remove('shape.corner_radius');
    });
  }

  String? _errorFor(String field) => _fieldErrors[field];

  String? _validateDraft(TfThemeConfig draft) {
    if (!isValidThemeHexColor(draft.colors.primary)) return 'colors.primary';
    if (!isValidThemeHexColor(draft.colors.darkPrimary)) {
      return 'colors.dark_primary';
    }
    if (draft.shape.cornerRadius < kThemeCornerRadiusMin ||
        draft.shape.cornerRadius > kThemeCornerRadiusMax) {
      return 'shape.corner_radius';
    }
    if (!isValidThemeUrl(draft.welcome.backgroundImageUrl)) {
      return 'welcome.background_image_url';
    }
    if (!isValidThemeUrl(draft.brand.logoUrl)) return 'brand.logo_url';
    final lottieCheck = validateThemeLottie(draft.motion.lottie);
    if (!lottieCheck.isValid) return 'motion.lottie';
    return null;
  }

  Future<void> _pickColor({
    required String title,
    required String current,
    required String field,
    required ValueChanged<String> onChanged,
  }) async {
    final l10n = AppLocalizations.of(context)!;
    final selected = parseThemeHexColor(current) ?? const Color(0xFF6750A4);
    final result = await showAppDialog<Color>(
      context,
      builder: (dialogContext, pop) {
        var temp = selected;
        return AlertDialog(
          title: Text(title),
          content: SingleChildScrollView(
            child: ColorPicker(
              pickerColor: selected,
              onColorChanged: (color) => temp = color,
              labelTypes: const [],
              pickerAreaHeightPercent: 0.8,
            ),
          ),
          actions: [
            TextButton(onPressed: () => pop(), child: Text(l10n.cancel)),
            TextButton(onPressed: () => pop(temp), child: Text(l10n.confirm)),
          ],
        );
      },
    );
    if (result == null || !mounted) return;
    onChanged(formatThemeHexColor(result));
    _onEdited(field);
  }

  Future<void> _uploadAsset(FileType type) async {
    if (_busy || !_canManage) return;
    final l10n = AppLocalizations.of(context)!;
    final image = type == FileType.image;
    setState(() => _uploading = type);
    try {
      final result = await FilePicker.platform.pickFiles(
        type: type,
        allowedExtensions: image ? null : const ['json'],
        allowMultiple: false,
        withData: true,
      );
      if (!mounted || !_canManage || result == null || result.files.isEmpty) {
        return;
      }
      final file = result.files.first;
      final bytes = file.bytes;
      if (bytes == null) {
        TouchFishSnackbarService.instance.show(l10n.adminThemeUploadFailed);
        return;
      }
      if (image) {
        final hash = await FileService.instance.uploadBytes(
          uid: _auth.uid!,
          password: _auth.password ?? '',
          fileName: file.name,
          bytes: bytes,
        );
        if (!mounted) return;
        if (hash == null || hash.isEmpty) {
          TouchFishSnackbarService.instance.show(l10n.adminThemeUploadFailed);
          return;
        }
        // 存相对路径：管理员可能通过 localhost/内网地址登录，绝对 URL 对其他用户无效
        _backgroundController.text = TfApiClient.filePathForHash(hash);
        _onEdited('welcome.background_image_url');
      } else {
        // 大小按紧凑 JSON 计，与服务端一致。
        final check = parseThemeLottieBytes(bytes);
        if (!check.isValid || check.lottie == null) {
          setState(
            () => _fieldErrors['motion.lottie'] = l10n.adminThemeLottieInvalid,
          );
          TouchFishSnackbarService.instance.show(l10n.adminThemeLottieInvalid);
          return;
        }
        _lottie = check.lottie;
        _onEdited('motion.lottie');
      }
      TouchFishSnackbarService.instance.show(l10n.adminThemeUploadSuccess);
    } catch (e, stackTrace) {
      talker.error('ThemeEditorScreen asset upload failed', e, stackTrace);
      if (!mounted) return;
      TouchFishSnackbarService.instance.show(l10n.adminThemeUploadFailed);
    } finally {
      if (mounted) setState(() => _uploading = null);
    }
  }

  Future<void> _save() async {
    if (!_canManage || _busy || _version <= 0) return;
    final l10n = AppLocalizations.of(context)!;
    final draft = _composeDraft();
    final invalidField = _validateDraft(draft);
    if (invalidField != null) {
      setState(() {
        _fieldErrors[invalidField] =
            invalidField == 'welcome.background_image_url'
            ? l10n.adminThemeInvalidUrl
            : invalidField == 'motion.lottie'
            ? l10n.adminThemeLottieInvalid
            : invalidField.startsWith('colors.')
            ? l10n.adminThemeInvalidColor
            : l10n.adminThemeFieldInvalid;
      });
      return;
    }
    setState(() => _isSaving = true);
    try {
      final result = await _api.updateServerTheme(
        _auth.uid!,
        _auth.password ?? '',
        draft,
      );
      if (!mounted) return;
      if (!result.success) {
        setState(() {
          _isSaving = false;
          final field = result.errorField;
          if (field != null && field.isNotEmpty) {
            _fieldErrors[tfCanonicalThemeEditorErrorField(field)] =
                l10n.adminThemeFieldInvalid;
          }
        });
        TouchFishSnackbarService.instance.show(l10n.adminThemeSaveFailed);
        return;
      }
      setState(() {
        _isSaving = false;
        _version = result.version ?? (_version + 1);
        _fieldErrors.clear();
      });
      await ThemeConfigService.instance.refresh();
      if (!mounted) return;
      TouchFishSnackbarService.instance.show(l10n.adminThemeSaveSuccess);
    } catch (e, stackTrace) {
      talker.error('ThemeEditorScreen._save failed', e, stackTrace);
      if (!mounted) return;
      setState(() => _isSaving = false);
      TouchFishSnackbarService.instance.show(l10n.adminThemeSaveFailed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    if (_isLoading) {
      return const Scaffold(body: Center(child: LoadingIndicator()));
    }
    if (!_canManage) {
      return Scaffold(
        appBar: AppBar(title: Text(l10n.adminThemeEditor)),
        body: Center(child: Text(l10n.adminThemeNoPermission)),
      );
    }
    // 保存会覆盖整个主题；首次读取失败时不能用默认值覆盖服务端的数据。
    if (_version <= 0) {
      return Scaffold(
        appBar: AppBar(title: Text(l10n.adminThemeEditor)),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(l10n.adminThemeLoadFailed),
              FilledButton.icon(
                onPressed: _loadTheme,
                icon: const Icon(Icons.refresh_rounded),
                label: Text(l10n.retry),
              ),
            ],
          ),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.adminThemeEditor),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.icon(
              onPressed: _busy ? null : _save,
              icon: const Icon(Icons.save_outlined),
              label: Text(l10n.adminThemeSave),
            ),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 920),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  l10n.adminThemeEditorDescription,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  l10n.adminThemeSavedVersion(_version),
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                if (_fieldErrors.entries.any(
                  (entry) => !_themeEditorInlineErrorFields.contains(entry.key),
                )) ...[
                  const SizedBox(height: 8),
                  for (final entry in _fieldErrors.entries)
                    if (!_themeEditorInlineErrorFields.contains(entry.key))
                      Text(
                        '${entry.key}: ${entry.value}',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                ],
                const SizedBox(height: 16),
                _buildSection(
                  title: l10n.adminThemePresets,
                  child: ThemePresetPicker(
                    license: _license,
                    onSelected: _applyPreset,
                  ),
                ),
                const SizedBox(height: 16),
                _buildPreviewCard(context),
                const SizedBox(height: 16),
                _buildSection(
                  title: l10n.adminThemeBrandSection,
                  child: _buildTextField(
                    controller: _appNameController,
                    label: l10n.adminThemeAppName,
                    field: 'brand.app_name',
                    maxLength: 40,
                  ),
                ),
                const SizedBox(height: 16),
                _buildSection(
                  title: l10n.adminThemeWelcomeSection,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        l10n.adminThemeLayout,
                        style: Theme.of(context).textTheme.bodyLarge,
                      ),
                      const SizedBox(height: 8),
                      SegmentedButton<TfWelcomeLayout>(
                        segments: [
                          ButtonSegment(
                            value: TfWelcomeLayout.hero,
                            label: Text(l10n.adminThemeLayoutHero),
                          ),
                          ButtonSegment(
                            value: TfWelcomeLayout.split,
                            label: Text(l10n.adminThemeLayoutSplit),
                          ),
                          ButtonSegment(
                            value: TfWelcomeLayout.minimal,
                            label: Text(l10n.adminThemeLayoutMinimal),
                          ),
                        ],
                        selected: {_layout},
                        onSelectionChanged: (selection) {
                          setState(() => _layout = selection.first);
                        },
                      ),
                      const SizedBox(height: 16),
                      _buildTextField(
                        controller: _titleController,
                        label: l10n.adminThemeTitle,
                        field: 'welcome.title',
                        maxLength: 80,
                      ),
                      const SizedBox(height: 12),
                      _buildTextField(
                        controller: _subtitleController,
                        label: l10n.adminThemeSubtitle,
                        field: 'welcome.subtitle',
                        maxLength: 160,
                      ),
                      const SizedBox(height: 12),
                      _buildTextField(
                        controller: _descriptionController,
                        label: l10n.adminThemeDescription,
                        field: 'welcome.description',
                        maxLength: 600,
                        maxLines: 3,
                      ),
                      const SizedBox(height: 12),
                      _buildTextField(
                        controller: _buttonTextController,
                        label: l10n.adminThemeButtonText,
                        field: 'welcome.button_text',
                        maxLength: 32,
                      ),
                      const SizedBox(height: 12),
                      _buildTextField(
                        controller: _backgroundController,
                        label: l10n.adminThemeBackgroundImage,
                        field: 'welcome.background_image_url',
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          OutlinedButton.icon(
                            onPressed: _busy
                                ? null
                                : () => _uploadAsset(FileType.image),
                            icon: _isUploadingImage
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.upload_file_outlined),
                            label: Text(
                              _isUploadingImage
                                  ? l10n.adminThemeUploading
                                  : l10n.adminThemeUploadImage,
                            ),
                          ),
                          TextButton(
                            onPressed: _backgroundController.text.isEmpty
                                ? null
                                : () {
                                    _backgroundController.clear();
                                    _onEdited('welcome.background_image_url');
                                  },
                            child: Text(l10n.adminThemeRemove),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                _buildSection(
                  title: l10n.adminThemeColorsSection,
                  child: Row(
                    children: [
                      Expanded(
                        child: _buildColorField(
                          context,
                          label: l10n.adminThemePrimaryColor,
                          field: 'colors.primary',
                          value: _primaryColor,
                          onChanged: (value) {
                            setState(() => _primaryColor = value);
                          },
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _buildColorField(
                          context,
                          label: l10n.adminThemeDarkPrimaryColor,
                          field: 'colors.dark_primary',
                          value: _darkPrimaryColor,
                          onChanged: (value) {
                            setState(() => _darkPrimaryColor = value);
                          },
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                _buildSection(
                  title: l10n.adminThemeShapeSection,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              l10n.adminThemeCornerRadius,
                              style: Theme.of(context).textTheme.bodyLarge,
                            ),
                          ),
                          Text('$_cornerRadius'),
                        ],
                      ),
                      Slider(
                        value: _cornerRadius.toDouble(),
                        min: kThemeCornerRadiusMin.toDouble(),
                        max: kThemeCornerRadiusMax.toDouble(),
                        divisions:
                            kThemeCornerRadiusMax - kThemeCornerRadiusMin,
                        label: '$_cornerRadius',
                        onChanged: (value) {
                          setState(() {
                            _cornerRadius = value.round();
                            _fieldErrors.remove('shape.corner_radius');
                          });
                        },
                      ),
                      if (_errorFor('shape.corner_radius') != null)
                        Text(
                          _errorFor('shape.corner_radius')!,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      const SizedBox(height: 8),
                      _buildTextField(
                        controller: _fontController,
                        label: l10n.adminThemeFontFamily,
                        field: 'typography.font_family',
                        maxLength: 64,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                _buildSection(
                  title: l10n.adminThemeMotionSection,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        l10n.adminThemeMotionMode,
                        style: Theme.of(context).textTheme.bodyLarge,
                      ),
                      const SizedBox(height: 8),
                      SegmentedButton<TfMotionMode>(
                        segments: [
                          ButtonSegment(
                            value: TfMotionMode.full,
                            label: Text(l10n.adminThemeMotionFull),
                          ),
                          ButtonSegment(
                            value: TfMotionMode.reduce,
                            label: Text(l10n.adminThemeMotionReduce),
                          ),
                        ],
                        selected: {_motionMode},
                        onSelectionChanged: (selection) {
                          setState(() => _motionMode = selection.first);
                        },
                      ),
                      const SizedBox(height: 16),
                      Text(
                        l10n.adminThemeLottie,
                        style: Theme.of(context).textTheme.bodyLarge,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _lottie == null
                            ? l10n.adminThemeLottieNone
                            : l10n.adminThemeLottieReady,
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                      if (_errorFor('motion.lottie') != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          _errorFor('motion.lottie')!,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ],
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          OutlinedButton.icon(
                            onPressed: _busy
                                ? null
                                : () => _uploadAsset(FileType.custom),
                            icon: _isUploadingLottie
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.animation_outlined),
                            label: Text(
                              _isUploadingLottie
                                  ? l10n.adminThemeUploading
                                  : l10n.adminThemeUploadLottie,
                            ),
                          ),
                          TextButton(
                            onPressed: _lottie == null
                                ? null
                                : () {
                                    setState(() {
                                      _lottie = null;
                                      _fieldErrors.remove('motion.lottie');
                                    });
                                  },
                            child: Text(l10n.adminThemeRemove),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.icon(
                    onPressed: _busy ? null : _save,
                    icon: const Icon(Icons.save_outlined),
                    label: Text(l10n.adminThemeSave),
                  ),
                ),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSection({required String title, required Widget child}) {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              title,
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 16),
            child,
          ],
        ),
      ),
    );
  }

  Widget _buildPreviewCard(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final draft = _composeDraft();
    final brightness = Theme.of(context).brightness;
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
            child: Text(
              l10n.adminThemePreview,
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
          ),
          Theme(
            data: tfBuildThemeData(
              draft,
              brightness: brightness,
              fontFamily: null,
            ),
            child: SizedBox(
              height: 340,
              child: ClipRect(
                child: ThemeWelcomeView(
                  key: const ValueKey('theme-editor-preview'),
                  config: draft,
                  onStart: () {},
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTextField({
    required TextEditingController controller,
    required String label,
    required String field,
    int? maxLength,
    int maxLines = 1,
  }) {
    final error = _errorFor(field);
    return TextField(
      controller: controller,
      maxLength: maxLength,
      maxLines: maxLines,
      decoration: InputDecoration(
        labelText: label,
        errorText: error,
        counterText: '',
      ),
      onChanged: (_) {
        _onEdited(field);
      },
    );
  }

  Widget _buildColorField(
    BuildContext context, {
    required String label,
    required String field,
    required String value,
    required ValueChanged<String> onChanged,
  }) {
    final color = parseThemeHexColor(value);
    final error = _errorFor(field);
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => _pickColor(
        title: label,
        current: value,
        field: field,
        onChanged: onChanged,
      ),
      child: InputDecorator(
        decoration: InputDecoration(labelText: label, errorText: error),
        child: Row(
          children: [
            Container(
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                color: color ?? Theme.of(context).colorScheme.primary,
                shape: BoxShape.circle,
                border: Border.all(
                  color: Theme.of(context).colorScheme.outlineVariant,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(child: Text(value)),
          ],
        ),
      ),
    );
  }
}

/// Presets are shortcuts, not a restriction on editing or loading colors.
class ThemePresetPicker extends StatefulWidget {
  const ThemePresetPicker({
    super.key,
    required this.license,
    required this.onSelected,
  });

  final TfServerLicense? license;
  final ValueChanged<TfThemePreset> onSelected;

  @override
  State<ThemePresetPicker> createState() => _ThemePresetPickerState();
}

class _ThemePresetPickerState extends State<ThemePresetPicker> {
  bool _checking = false;
  bool _unavailable = false;

  Future<void> _select(TfThemePreset preset) async {
    if (_checking) return;
    setState(() => _checking = true);
    // Settings may have been open past expiry. Ask only the selected server.
    final info = await TfApiClient.instance.fetchServerInfo();
    if (!mounted) return;
    setState(() {
      _checking = false;
      _unavailable = info?.license?.themePresets != true;
    });
    if (!_unavailable && widget.license?.themePresets == true) {
      widget.onSelected(preset);
    }
  }

  String _presetLabel(AppLocalizations l10n, String id) {
    return switch (id) {
      'ocean' => l10n.adminThemePresetOcean,
      'forest' => l10n.adminThemePresetForest,
      'sunset' => l10n.adminThemePresetSunset,
      'sakura' => l10n.adminThemePresetSakura,
      'mono' => l10n.adminThemePresetMono,
      _ => l10n.adminThemePresetDefault,
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    if (_unavailable || widget.license?.themePresets != true) {
      return Text(l10n.adminThemePresetsLocked);
    }
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final preset in buildTfThemePresets())
          ActionChip(
            avatar: CircleAvatar(
              backgroundColor:
                  parseThemeHexColor(preset.config.colors.primary) ??
                  Theme.of(context).colorScheme.primary,
              radius: 10,
            ),
            label: Text(_presetLabel(l10n, preset.id)),
            onPressed: _checking ? null : () => _select(preset),
          ),
      ],
    );
  }
}
