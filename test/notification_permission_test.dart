import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lombardspb/services/notification_permission.dart';

void main() {
  test(
    'first request records before/after and requests once in foreground',
    () async {
      final events = <Map<String, dynamic>>[];
      var requests = 0;
      final controller = NotificationPermissionController(
        readStatus: () async => AuthorizationStatus.notDetermined,
        requestStatus: () async {
          requests++;
          return AuthorizationStatus.authorized;
        },
        isForeground: () => true,
        log: (name, data) => events.add({'event': name, ...data}),
      );
      expect(
        await controller.request(source: 'test'),
        AuthorizationStatus.authorized,
      );
      expect(requests, 1);
      expect(controller.value, AuthorizationStatus.authorized);
      expect(events.last['before'], 'notDetermined');
      expect(events.last['status'], 'authorized');
      controller.dispose();
    },
  );

  test(
    'existing denial directs to settings without repeating native request',
    () async {
      var requests = 0;
      final events = <String>[];
      final controller = NotificationPermissionController(
        readStatus: () async => AuthorizationStatus.denied,
        requestStatus: () async {
          requests++;
          return AuthorizationStatus.denied;
        },
        isForeground: () => true,
        log: (name, _) => events.add(name),
      );
      expect(
        await controller.request(source: 'test'),
        AuthorizationStatus.denied,
      );
      expect(requests, 0);
      expect(events, contains('permission_requires_settings'));
      controller.dispose();
    },
  );

  test(
    'inactive application does not request or read native settings',
    () async {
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
      expect(await controller.request(source: 'test'), isNull);
      expect(nativeCalls, 0);
      controller.dispose();
    },
  );

  test(
    'leaving foreground while reading settings defers native dialog',
    () async {
      var active = true;
      var requests = 0;
      final controller = NotificationPermissionController(
        readStatus: () async {
          active = false;
          return AuthorizationStatus.notDetermined;
        },
        requestStatus: () async {
          requests++;
          return AuthorizationStatus.authorized;
        },
        isForeground: () => active,
        log: (_, _) {},
      );
      expect(await controller.request(source: 'test'), isNull);
      expect(requests, 0);
      controller.dispose();
    },
  );

  test('simultaneous actions share one native permission request', () async {
    final response = Completer<AuthorizationStatus>();
    var requests = 0;
    final controller = NotificationPermissionController(
      readStatus: () async => AuthorizationStatus.notDetermined,
      requestStatus: () {
        requests++;
        return response.future;
      },
      isForeground: () => true,
      log: (_, _) {},
    );
    final first = controller.request(source: 'startup');
    final second = controller.request(source: 'button');
    expect(identical(first, second), isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(requests, 1);
    response.complete(AuthorizationStatus.denied);
    expect(await first, AuthorizationStatus.denied);
    expect(await second, AuthorizationStatus.denied);
    controller.dispose();
  });

  test('failed native request is logged and can be retried', () async {
    var requests = 0;
    final events = <String>[];
    final controller = NotificationPermissionController(
      readStatus: () async => AuthorizationStatus.notDetermined,
      requestStatus: () async {
        if (++requests == 1) throw StateError('native error');
        return AuthorizationStatus.authorized;
      },
      isForeground: () => true,
      log: (name, _) => events.add(name),
    );
    expect(await controller.request(source: 'test'), isNull);
    expect(
      await controller.request(source: 'retry'),
      AuthorizationStatus.authorized,
    );
    expect(events, contains('permission_fail'));
    controller.dispose();
  });

  test(
    'refresh observes authorization granted through system settings',
    () async {
      var status = AuthorizationStatus.denied;
      final controller = NotificationPermissionController(
        readStatus: () async => status,
        requestStatus: () async => throw StateError('not expected'),
        isForeground: () => true,
        log: (_, _) {},
      );
      await controller.refresh(source: 'before_settings');
      expect(controller.value, AuthorizationStatus.denied);
      status = AuthorizationStatus.authorized;
      await controller.refresh(source: 'resumed');
      expect(controller.value, AuthorizationStatus.authorized);
      controller.dispose();
    },
  );
}
