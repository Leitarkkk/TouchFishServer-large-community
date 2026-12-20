import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../utils/talker.dart';
import 'api/tf_api_client.dart';
import 'auth_state.dart';
import 'app_notification_service.dart';
import 'community_inbox.dart';

/// 电池优化豁免不在这里申请
class BackgroundPermissionService {
  BackgroundPermissionService._();
  static final BackgroundPermissionService instance =
      BackgroundPermissionService._();

  static const MethodChannel _channel = MethodChannel(
    'touchfish/background_notification',
  );

  static bool _routeHandlerInstalled = false;

  bool _serviceStarted = false;
  int _configRevision = 0;

  void installNotificationRouteHandler() {
    if (_routeHandlerInstalled) return;
    _routeHandlerInstalled = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'openNotificationRoute' && call.arguments is String) {
        AppNotificationService.instance.openRoute(call.arguments as String);
      }
      return null;
    });
  }

  Future<String?> takePendingNotificationRoute() async {
    if (kIsWeb || !Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<String>(
        'takePendingNotificationRoute',
      );
    } catch (error, stackTrace) {
      talker.error(
        'Failed to read pending notification route',
        error,
        stackTrace,
      );
      return null;
    }
  }

  Future<void> startBackgroundService() async {
    if (kIsWeb || !Platform.isAndroid || _serviceStarted) return;
    _serviceStarted = true;
    try {
      await _channel.invokeMethod('startBackgroundService');
      talker.info('Android background notification service started.');
    } catch (error, stackTrace) {
      _serviceStarted = false;
      talker.error(
        'Failed to start Android background notification service',
        error,
        stackTrace,
      );
    }
  }

  Future<bool> syncBackgroundServiceConfig() async {
    if (kIsWeb || !Platform.isAndroid) return false;
    final revision = ++_configRevision;
    final communityId = CommunityInbox.instance.activeId;
    final uid = AuthState.instance.uid;
    final currentPassword = AuthState.instance.password;
    Future<bool> discard() async {
      if (revision == _configRevision) await clearBackgroundServiceConfig();
      return false;
    }

    if (communityId == null ||
        communityId.trim().isEmpty ||
        uid == null ||
        uid <= 0 ||
        currentPassword == null ||
        currentPassword.isEmpty) {
      return discard();
    }

    bool isCurrent() =>
        revision == _configRevision &&
        communityId == CommunityInbox.instance.activeId &&
        uid == AuthState.instance.uid &&
        currentPassword == AuthState.instance.password;
    try {
      final baseUrl = await TfApiClient.instance.getBaseUrl();
      if (!isCurrent()) return discard();
      await _channel.invokeMethod('configureBackgroundService', {
        'communityId': communityId,
        'uid': uid,
        'password': currentPassword,
        'baseUrl': baseUrl,
      });
      if (!isCurrent()) return discard();
      return true;
    } catch (error, stackTrace) {
      talker.error(
        'Failed to configure Android background notification service',
        error,
        stackTrace,
      );
      return discard();
    }
  }

  /// Stops the Android background notification service.
  Future<void> stopBackgroundService() async {
    if (kIsWeb || !Platform.isAndroid) return;
    _configRevision++;
    _serviceStarted = false;
    try {
      await _channel.invokeMethod('stopBackgroundService');
      talker.info('Android background notification service stopped.');
    } catch (error, stackTrace) {
      talker.error(
        'Failed to stop Android background notification service',
        error,
        stackTrace,
      );
    }
  }

  Future<void> clearBackgroundServiceConfig() async {
    if (kIsWeb || !Platform.isAndroid) return;
    _configRevision++;
    _serviceStarted = false;
    try {
      await _channel.invokeMethod('clearBackgroundServiceConfig');
    } catch (error, stackTrace) {
      talker.error(
        'Failed to clear Android background notification configuration',
        error,
        stackTrace,
      );
    }
  }
}
