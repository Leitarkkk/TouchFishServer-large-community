import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../routes/app_routes.dart';
import '../services/directory_resolver.dart';
import '../theme/tokens.dart';
import '../widgets/server_selector.dart';

/// Standalone neutral landing page shown before login so users explicitly pick
/// a community before entering credentials and loading that server's theme/layout.
class CommunityListScreen extends StatelessWidget {
  const CommunityListScreen({super.key, this.resolveCode});

  final Future<DirectoryRecord> Function(String code)? resolveCode;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: scheme.primary,
                borderRadius: BorderRadius.circular(8),
              ),
              alignment: Alignment.center,
              child: Text(
                'T',
                style: TextStyle(
                  color: scheme.onPrimary,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            const SizedBox(width: TFSpace.sm),
            const Text('TouchFish'),
          ],
        ),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: TFSpace.lg),
            child: CommunityListPanel(
              embedded: true,
              resolveCode: resolveCode ?? DirectoryResolver().resolve,
              onSelected: (_) {
                if (context.mounted) {
                  context.go(AppRoutes.login);
                }
              },
            ),
          ),
        ),
      ),
    );
  }
}
