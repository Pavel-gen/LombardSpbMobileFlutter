import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/app_log.dart';
import '../services/notification_permission.dart';
import '../services/prefs.dart';

const _introShownKey = 'ios_notification_intro_shown';
bool _promptOpen = false;

Future<bool> openNotificationSettings() async {
  try {
    return await launchUrl(
      Uri.parse('app-settings:'),
      mode: LaunchMode.externalApplication,
    );
  } catch (error) {
    await AppLog.event('permission_settings_fail', {'err': '$error'});
    return false;
  }
}

Future<void> showIosNotificationPermissionPrompt(
  BuildContext context, {
  bool force = false,
  NotificationPermissionController? controller,
  Future<bool> Function()? openSettings,
}) async {
  if (!IosNotificationPermissions.isIOS || _promptOpen) return;
  final permissions = controller ?? IosNotificationPermissions.controller;
  bool canShow() =>
      context.mounted &&
      permissions.isForeground() &&
      (ModalRoute.of(context)?.isCurrent ?? true);
  if (!canShow()) return;
  _promptOpen = true;
  try {
    final prefs = await Prefs.instance();
    if (!force &&
        ((prefs.getBool(_introShownKey) ?? false) ||
            (prefs.getBool('push_opt_out') ?? false))) {
      return;
    }
    final status = await permissions.refresh(
      source: force ? 'notifications_action' : 'first_screen',
    );
    if (!context.mounted ||
        !canShow() ||
        status == null ||
        status == AuthorizationStatus.authorized) {
      return;
    }
    final denied = status == AuthorizationStatus.denied;
    final enabled = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(denied ? 'Уведомления выключены' : 'Включить уведомления?'),
        content: Text(
          denied
              ? 'Разрешите уведомления для приложения «Ломбард» в настройках iPhone. '
                    'Привязка номера сама по себе не включает их показ.'
              : 'Разрешите уведомления, чтобы получать сообщения по вашим договорам. '
                    'Подключить номер можно в разделе «Уведомления».',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Позже'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(denied ? 'Открыть настройки' : 'Включить'),
          ),
        ],
      ),
    );
    if (enabled != true) {
      await prefs.setBool(_introShownKey, true);
      return;
    }
    if (!canShow()) {
      await prefs.setBool(_introShownKey, false);
      return;
    }
    if (denied) {
      await prefs.setBool(_introShownKey, true);
      final opened = await (openSettings ?? openNotificationSettings)();
      if (!opened && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Откройте Настройки → Приложения → Ломбард → Уведомления',
            ),
          ),
        );
      }
    } else {
      final result = await permissions.request(source: 'enable_button');
      // If the app lost focus or native initialization failed, retry the intro
      // on resume instead of silently recording a request that never happened.
      await prefs.setBool(_introShownKey, result != null);
    }
  } finally {
    _promptOpen = false;
  }
}

/// Phone binding and OS authorization are separate; show the latter explicitly.
class IosNotificationPermissionBanner extends StatelessWidget {
  const IosNotificationPermissionBanner({super.key});

  @override
  Widget build(BuildContext context) {
    if (!IosNotificationPermissions.isIOS) return const SizedBox.shrink();
    return ValueListenableBuilder<AuthorizationStatus?>(
      valueListenable: IosNotificationPermissions.controller,
      builder: (context, status, _) {
        if (status == null || status == AuthorizationStatus.authorized) {
          return const SizedBox.shrink();
        }
        final denied = status == AuthorizationStatus.denied;
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  denied
                      ? 'Показ уведомлений выключен в iPhone'
                      : 'Разрешите показ уведомлений',
                ),
                TextButton(
                  onPressed: () =>
                      showIosNotificationPermissionPrompt(context, force: true),
                  child: Text(
                    denied
                        ? 'Открыть настройки уведомлений'
                        : 'Включить уведомления',
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
