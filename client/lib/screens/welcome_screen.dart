import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../routes/app_routes.dart';
import '../services/battery_prompt_flow.dart';
import '../services/permission_center.dart';
import '../services/theme_config_service.dart';
import '../services/update_preferences.dart';
import '../widgets/welcome_view.dart';

class WelcomeScreen extends StatefulWidget {
  const WelcomeScreen({super.key});

  @override
  State<WelcomeScreen> createState() => _WelcomeScreenState();
}

class _WelcomeScreenState extends State<WelcomeScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(maybeShowBatteryOptimizationPrompt(context));
    });
  }

  Future<void> _completeWelcome() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('isFirstLaunch', false);

    if (!mounted) return;

    if (PermissionCenter.instance.isSupported &&
        !PermissionCenter.instance.onboardingHandled) {
      context.go(AppRoutes.permissionOnboarding);
      return;
    }

    // 更新偏好
    if (UpdatePreferences.shouldOfferSetup) {
      context.go(AppRoutes.updateSetup);
      return;
    }

    context.go(AppRoutes.login);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: ThemeConfigService.instance,
      builder: (context, _) {
        return Scaffold(
          body: ThemeWelcomeView(
            config: ThemeConfigService.instance.config,
            onStart: _completeWelcome,
          ),
        );
      },
    );
  }
}
