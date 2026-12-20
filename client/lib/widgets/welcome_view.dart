import 'package:flutter/material.dart';
import 'package:lottie/lottie.dart';

import '../l10n/app_localizations.dart';
import '../models/theme_config.dart';
import '../services/api/tf_api_client.dart';
import '../theme/theme_mapper.dart';

// 主色可任意配置，按钮有 onPrimary，直接画在页面上的文字则需另行检查。
Color _welcomeAccent(ColorScheme scheme) =>
    tfContrastRatio(scheme.primary, scheme.surface) >= 4.5
        ? scheme.primary
        : scheme.onSurface;

/// 欢迎页内容视图：hero / split / minimal 三种布局（TOU-36），
/// 同时被启动欢迎页和管理端主题编辑器实时预览复用。
class ThemeWelcomeView extends StatelessWidget {
  final TfThemeConfig config;
  final VoidCallback? onStart;
  final String? baseUrl;

  const ThemeWelcomeView({
    super.key,
    required this.config,
    this.onStart,
    this.baseUrl,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final welcome = config.welcome;
    final brandName = config.brand.appName.trim();
    final title = welcome.title.isNotEmpty
        ? welcome.title
        : (brandName.isNotEmpty ? brandName : l10n.appName);
    final subtitle = welcome.subtitle.isNotEmpty
        ? welcome.subtitle
        : l10n.appSubtitle;
    final buttonText = welcome.buttonText.isNotEmpty
        ? welcome.buttonText
        : l10n.welcomeStart;

    final content = switch (welcome.layout) {
      TfWelcomeLayout.hero => _buildHero(
        context,
        l10n,
        title: title,
        subtitle: subtitle,
        buttonText: buttonText,
      ),
      TfWelcomeLayout.split => _buildSplit(
        context,
        l10n,
        title: title,
        subtitle: subtitle,
        buttonText: buttonText,
      ),
      TfWelcomeLayout.minimal => _buildMinimal(
        context,
        l10n,
        title: title,
        subtitle: subtitle,
        buttonText: buttonText,
      ),
    };

    final backgroundUrl = welcome.backgroundImageUrl;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (backgroundUrl.isNotEmpty)
          Positioned.fill(
            child: _WelcomeBackground(url: backgroundUrl, baseUrl: baseUrl),
          ),
        content,
      ],
    );
  }

  Widget _buildStartButton(
    BuildContext context,
    String label, {
    bool compact = false,
  }) {
    return FilledButton(
      onPressed: onStart,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 24 : 32,
          vertical: compact ? 8 : 12,
        ),
        child: Text(label),
      ),
    );
  }

  Widget _buildHero(
    BuildContext context,
    AppLocalizations l10n, {
    required String title,
    required String subtitle,
    required String buttonText,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final description = config.welcome.description;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 500),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              _WelcomeVisual(config: config, size: 110, baseUrl: baseUrl),
              const SizedBox(height: 32),
              Text(
                title,
                style: Theme.of(context).textTheme.displayMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: _welcomeAccent(colorScheme),
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              Text(
                subtitle,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
              if (description.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(
                  description,
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
              const SizedBox(height: 32),
              _WelcomeFeaturesCard(l10n: l10n, vertical: true),
              const SizedBox(height: 40),
              _buildStartButton(context, buttonText),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSplit(
    BuildContext context,
    AppLocalizations l10n, {
    required String title,
    required String subtitle,
    required String buttonText,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final description = config.welcome.description;
    final visualPanel = Container(
      constraints: const BoxConstraints(minHeight: 200),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(
          config.shape.cornerRadius.toDouble(),
        ),
      ),
      alignment: Alignment.center,
      padding: const EdgeInsets.all(24),
      child: _WelcomeVisual(config: config, size: 150, baseUrl: baseUrl),
    );
    final content = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: Theme.of(context).textTheme.headlineLarge?.copyWith(
            fontWeight: FontWeight.bold,
            color: _welcomeAccent(colorScheme),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          subtitle,
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
        if (description.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(
            description,
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: 24),
        _WelcomeFeaturesCard(l10n: l10n, vertical: false),
        const SizedBox(height: 28),
        _buildStartButton(context, buttonText),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 720;
        if (wide) {
          return SingleChildScrollView(
            padding: const EdgeInsets.all(32),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 960),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(flex: 5, child: visualPanel),
                    const SizedBox(width: 32),
                    Expanded(flex: 6, child: content),
                  ],
                ),
              ),
            ),
          );
        }
        return SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(height: 200, child: visualPanel),
              const SizedBox(height: 24),
              content,
            ],
          ),
        );
      },
    );
  }

  Widget _buildMinimal(
    BuildContext context,
    AppLocalizations l10n, {
    required String title,
    required String subtitle,
    required String buttonText,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _WelcomeVisual(config: config, size: 72, baseUrl: baseUrl),
              const SizedBox(height: 24),
              Text(
                title,
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: _welcomeAccent(colorScheme),
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 10),
              Text(
                subtitle,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
              if (config.welcome.description.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(
                  config.welcome.description,
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
              const SizedBox(height: 32),
              _buildStartButton(context, buttonText, compact: true),
            ],
          ),
        ),
      ),
    );
  }
}

class _WelcomeFeaturesCard extends StatelessWidget {
  final AppLocalizations l10n;
  final bool vertical;

  const _WelcomeFeaturesCard({required this.l10n, required this.vertical});

  @override
  Widget build(BuildContext context) {
    final items = [
      _WelcomeFeatureItem(
        icon: Icons.speed_rounded,
        title: l10n.welcomeFeatureLightweightTitle,
        description: l10n.welcomeFeatureLightweightDesc,
      ),
      _WelcomeFeatureItem(
        icon: Icons.devices_rounded,
        title: l10n.welcomeFeatureMultiplatformTitle,
        description: l10n.welcomeFeatureMultiplatformDesc,
      ),
      _WelcomeFeatureItem(
        icon: Icons.dns_rounded,
        title: l10n.welcomeFeatureLanTitle,
        description: l10n.welcomeFeatureLanDesc,
      ),
    ];
    if (!vertical) {
      return Column(
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) const SizedBox(height: 12),
            items[i],
          ],
        ],
      );
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            for (var i = 0; i < items.length; i++) ...[
              if (i > 0) const SizedBox(height: 16),
              items[i],
            ],
          ],
        ),
      ),
    );
  }
}

class _WelcomeFeatureItem extends StatelessWidget {
  final IconData icon;
  final String title;
  final String description;

  const _WelcomeFeatureItem({
    required this.icon,
    required this.title,
    required this.description,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(icon, size: 32, color: colorScheme.primary),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: Theme.of(
                  context,
                ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 4),
              Text(
                description,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 视觉主体：合法且未要求减少动效时播放 Lottie，否则回退静态 Logo（TOU-37）。
class _WelcomeVisual extends StatelessWidget {
  final TfThemeConfig config;
  final double size;
  final String? baseUrl;

  const _WelcomeVisual({
    required this.config,
    required this.size,
    this.baseUrl,
  });

  @override
  Widget build(BuildContext context) {
    final motion = config.motion;
    final lottie = motion.lottie;
    final reduceMotion =
        motion.mode == TfMotionMode.reduce ||
        MediaQuery.disableAnimationsOf(context);
    if (lottie != null && !reduceMotion) {
      try {
        final bytes = tfThemeLottieBytes(lottie);
        if (bytes != null) {
          // 低端机保护：帧率不超过 30fps（帧率更低的动画保持原速）
          final rawFps = lottie['fr'];
          final fps = rawFps is num && rawFps.isFinite && rawFps > 0
              ? (rawFps < 30 ? rawFps.toDouble() : 30.0)
              : 30.0;
          return Lottie.memory(
            bytes,
            frameRate: FrameRate(fps),
            width: size,
            height: size,
            fit: BoxFit.contain,
            errorBuilder: (context, error, stackTrace) =>
                _buildStatic(context),
          );
        }
      } catch (_) {
        return _buildStatic(context);
      }
    }
    return _buildStatic(context);
  }

  Widget _buildStatic(BuildContext context) {
    return SizedBox(
      key: const ValueKey('welcome-lottie-static'),
      width: size,
      height: size,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(size * 0.24),
        child: _WelcomeLogo(config: config, baseUrl: baseUrl),
      ),
    );
  }
}

class _WelcomeLogo extends StatelessWidget {
  final TfThemeConfig config;
  final String? baseUrl;

  const _WelcomeLogo({required this.config, this.baseUrl});

  @override
  Widget build(BuildContext context) {
    final logoUrl = config.brand.logoUrl;
    final fallback = Image.asset(
      'assets/logo.png',
      fit: BoxFit.contain,
      errorBuilder: (context, error, stackTrace) => Icon(
        Icons.sailing_rounded,
        size: 48,
        color: Theme.of(context).colorScheme.primary,
      ),
    );
    if (logoUrl.isEmpty) {
      return fallback;
    }
    return _ThemedNetworkImage(
      url: logoUrl,
      baseUrl: baseUrl,
      fit: BoxFit.contain,
      placeholder: fallback,
    );
  }
}

class _WelcomeBackground extends StatelessWidget {
  final String url;
  final String? baseUrl;

  const _WelcomeBackground({required this.url, this.baseUrl});

  @override
  Widget build(BuildContext context) {
    final dimColor = Theme.of(context).colorScheme.surface;
    return Stack(
      fit: StackFit.expand,
      children: [
        _ThemedNetworkImage(
          url: url,
          baseUrl: baseUrl,
          fit: BoxFit.cover,
          placeholder: _placeholder(context),
        ),
        ColoredBox(color: dimColor.withValues(alpha: 0.55)),
      ],
    );
  }

  Widget _placeholder(BuildContext context) {
    return Container(
      key: const ValueKey('welcome-bg-placeholder'),
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      alignment: Alignment.center,
      child: Icon(
        Icons.image_outlined,
        size: 48,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
  }
}

/// 处理相对路径与加载失败占位，资源缺失时不抛出异常。
class _ThemedNetworkImage extends StatefulWidget {
  final String url;
  final String? baseUrl;
  final BoxFit fit;
  final Widget placeholder;

  const _ThemedNetworkImage({
    required this.url,
    required this.baseUrl,
    required this.fit,
    required this.placeholder,
  });

  @override
  State<_ThemedNetworkImage> createState() => _ThemedNetworkImageState();
}

class _ThemedNetworkImageState extends State<_ThemedNetworkImage> {
  Future<String>? _resolved;

  @override
  void initState() {
    super.initState();
    _resolved = _resolveUrl();
  }

  @override
  void didUpdateWidget(covariant _ThemedNetworkImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url || oldWidget.baseUrl != widget.baseUrl) {
      _resolved = _resolveUrl();
    }
  }

  Future<String> _resolveUrl() async {
    final url = widget.url.trim();
    var base = widget.baseUrl;
    if (url.startsWith('/') && (base == null || base.isEmpty)) {
      try {
        base = await TfApiClient.instance.getBaseUrl();
      } catch (_) {
        base = null;
      }
    }
    return tfResolveThemeAssetUrl(url, base);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String>(
      future: _resolved,
      builder: (context, snapshot) {
        final url = snapshot.data;
        if (url == null || url.isEmpty) {
          return widget.placeholder;
        }
        return Image.network(
          url,
          fit: widget.fit,
          errorBuilder: (context, error, stackTrace) => widget.placeholder,
        );
      },
    );
  }
}
