import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:lombardspb/services/notification_permission.dart';
import 'package:lombardspb/services/prefs.dart';
import 'package:lombardspb/widgets/notification_permission_prompt.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    Prefs.markStale();
  });

  void iosTest(String name, WidgetTesterCallback body) {
    testWidgets(
      name,
      body,
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  Future<void> showPrompt(
    WidgetTester tester,
    NotificationPermissionController controller, {
    Future<bool> Function()? openSettings,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showIosNotificationPermissionPrompt(
                context,
                controller: controller,
                openSettings: openSettings,
              ),
              child: const Text('Start'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
  }

  iosTest('native request opens directly without a preliminary dialog', (
    tester,
  ) async {
    var nativeCalls = 0;
    final controller = NotificationPermissionController(
      readStatus: () async => AuthorizationStatus.notDetermined,
      requestStatus: () async {
        nativeCalls++;
        return AuthorizationStatus.authorized;
      },
      isForeground: () => true,
      log: (_, _) {},
    );
    await showPrompt(tester, controller);
    expect(find.byType(AlertDialog), findsNothing);
    expect(nativeCalls, 1);
    expect(controller.value, AuthorizationStatus.authorized);
    controller.dispose();
  });

  iosTest('saved denial opens Settings instead of requesting again', (
    tester,
  ) async {
    var nativeCalls = 0;
    var settingsCalls = 0;
    final controller = NotificationPermissionController(
      readStatus: () async => AuthorizationStatus.denied,
      requestStatus: () async {
        nativeCalls++;
        return AuthorizationStatus.denied;
      },
      isForeground: () => true,
      log: (_, _) {},
    );
    await showPrompt(
      tester,
      controller,
      openSettings: () async {
        settingsCalls++;
        return true;
      },
    );
    expect(find.text('Уведомления выключены'), findsOneWidget);
    await tester.tap(find.text('Открыть настройки'));
    await tester.pumpAndSettle();
    expect(settingsCalls, 1);
    expect(nativeCalls, 0);
    controller.dispose();
  });

  iosTest('native refusal is not followed by a Settings dialog on resume', (
    tester,
  ) async {
    var status = AuthorizationStatus.notDetermined;
    var nativeCalls = 0;
    final controller = NotificationPermissionController(
      readStatus: () async => status,
      requestStatus: () async {
        nativeCalls++;
        return status = AuthorizationStatus.denied;
      },
      isForeground: () => true,
      log: (_, _) {},
    );
    await showPrompt(tester, controller);
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(nativeCalls, 1);
    expect(find.byType(AlertDialog), findsNothing);
    controller.dispose();
  });

  iosTest('old intro flag does not suppress the first native request', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'ios_notification_intro_shown': true,
    });
    Prefs.markStale();
    var nativeCalls = 0;
    final controller = NotificationPermissionController(
      readStatus: () async => AuthorizationStatus.notDetermined,
      requestStatus: () async {
        nativeCalls++;
        return AuthorizationStatus.authorized;
      },
      isForeground: () => true,
      log: (_, _) {},
    );
    await showPrompt(tester, controller);
    expect(find.byType(AlertDialog), findsNothing);
    expect(nativeCalls, 1);
    controller.dispose();
  });

  iosTest('interrupted request is retried when foreground returns', (
    tester,
  ) async {
    var active = true;
    var interrupt = true;
    var nativeCalls = 0;
    final controller = NotificationPermissionController(
      readStatus: () async {
        if (interrupt) active = false;
        return AuthorizationStatus.notDetermined;
      },
      requestStatus: () async {
        nativeCalls++;
        return AuthorizationStatus.authorized;
      },
      isForeground: () => active,
      log: (_, _) {},
    );
    await showPrompt(tester, controller);
    expect(nativeCalls, 0);
    expect(find.byType(AlertDialog), findsNothing);
    active = true;
    interrupt = false;
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(nativeCalls, 1);
    controller.dispose();
  });

  iosTest('explicit push opt out prevents the automatic native request', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'push_opt_out': true});
    Prefs.markStale();
    var nativeCalls = 0;
    final controller = NotificationPermissionController(
      readStatus: () async => AuthorizationStatus.notDetermined,
      requestStatus: () async {
        nativeCalls++;
        return AuthorizationStatus.authorized;
      },
      isForeground: () => true,
      log: (_, _) {},
    );
    await showPrompt(tester, controller);
    expect(nativeCalls, 0);
    expect(find.byType(AlertDialog), findsNothing);
    controller.dispose();
  });

  iosTest('inactive application does not display a permission dialog', (
    tester,
  ) async {
    var nativeCalls = 0;
    final controller = NotificationPermissionController(
      readStatus: () async {
        nativeCalls++;
        return AuthorizationStatus.notDetermined;
      },
      requestStatus: () async {
        nativeCalls++;
        return AuthorizationStatus.authorized;
      },
      isForeground: () => false,
      log: (_, _) {},
    );
    await showPrompt(tester, controller);
    expect(find.byType(AlertDialog), findsNothing);
    expect(nativeCalls, 0);
    controller.dispose();
  });
}
