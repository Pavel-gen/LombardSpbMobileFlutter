import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'app_log.dart';

/// Serializes native requests and never treats an existing denial as a new choice.
class NotificationPermissionController
    extends ValueNotifier<AuthorizationStatus?> {
  NotificationPermissionController({
    required this.readStatus,
    required this.requestStatus,
    required this.isForeground,
    required this.log,
  }) : super(null);

  final Future<AuthorizationStatus> Function() readStatus;
  final Future<AuthorizationStatus> Function() requestStatus;
  final bool Function() isForeground;
  final void Function(String, Map<String, dynamic>) log;
  Future<AuthorizationStatus?>? _request;

  Future<AuthorizationStatus?> refresh({required String source}) async {
    try {
      final status = await readStatus();
      value = status;
      log('permission_snapshot', {'source': source, 'status': status.name});
      return status;
    } catch (error) {
      log('permission_fail', {
        'source': source,
        'stage': 'read',
        'err': '$error',
      });
      return null;
    }
  }

  Future<AuthorizationStatus?> request({required String source}) {
    return _request ??= _requestInForeground(source).whenComplete(() {
      _request = null;
    });
  }

  Future<AuthorizationStatus?> _requestInForeground(String source) async {
    if (!isForeground()) {
      log('permission_deferred', {
        'source': source,
        'reason': 'not_foreground',
      });
      return null;
    }
    final before = await refresh(source: source);
    if (before == null || before == AuthorizationStatus.authorized) {
      return before;
    }
    if (before == AuthorizationStatus.denied) {
      log('permission_requires_settings', {'source': source});
      return before;
    }
    // Reading native settings is asynchronous; the user may have left meanwhile.
    if (!isForeground()) {
      log('permission_deferred', {
        'source': source,
        'reason': 'left_foreground',
      });
      return null;
    }
    final clock = Stopwatch()..start();
    log('permission_request_start', {'source': source, 'before': before.name});
    try {
      final after = await requestStatus();
      value = after;
      log('permission', {
        'source': source,
        'before': before.name,
        'status': after.name,
        'elapsed_ms': clock.elapsedMilliseconds,
      });
      return after;
    } catch (error) {
      log('permission_fail', {
        'source': source,
        'stage': 'request',
        'err': '$error',
      });
      return null;
    }
  }
}

class IosNotificationPermissions {
  IosNotificationPermissions._();

  static bool get isIOS =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  static final controller = NotificationPermissionController(
    readStatus: () async {
      final settings = await FirebaseMessaging.instance
          .getNotificationSettings();
      unawaited(
        AppLog.event('ios_permission_settings', {
          'flow_version': 2,
          'status': settings.authorizationStatus.name,
          'alert': settings.alert.name,
          'badge': settings.badge.name,
          'sound': settings.sound.name,
          'lifecycle':
              WidgetsBinding.instance.lifecycleState?.name ?? 'unknown',
        }),
      );
      return settings.authorizationStatus;
    },
    requestStatus: () async =>
        (await FirebaseMessaging.instance.requestPermission(
          alert: true,
          badge: true,
          sound: true,
          provisional: false,
        )).authorizationStatus,
    isForeground: () =>
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
    log: (name, data) => unawaited(AppLog.event(name, data)),
  );

  static Future<void> refresh({required String source}) async {
    if (isIOS && controller.isForeground()) {
      await controller.refresh(source: source);
    }
  }
}
