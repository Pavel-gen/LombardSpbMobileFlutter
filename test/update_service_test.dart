// UpdateService: когда проверка версии идёт в сеть, а когда обходится кэшем.
// Политику «показывать или нет» проверяет update_logic_test.dart — здесь только
// троттлинг. `flutter test`.
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:lombardspb/services/app_log.dart';
import 'package:lombardspb/services/update_service.dart';

// resolveDeviceId() и PackageInfo дергают каналы плагинов — на хосте их нет.
const _androidIdChannel = MethodChannel('android_id');
const _packageInfoChannel = MethodChannel('dev.fluttercommunity.plus/package_info');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  /// Манифест с версией НОВЕЕ установленной — чтобы было что показывать.
  String manifestJson() => jsonEncode({
        'latest_version': '2.2.0',
        'latest_build': 20,
        'min_supported_build': 0,
        'force': false,
        'snooze_hours': 0,
      });

  setUp(() {
    messenger.setMockMethodCallHandler(
      _androidIdChannel,
      (c) async => c.method == 'getId' ? 'test-device-uuid' : null,
    );
    messenger.setMockMethodCallHandler(
      _packageInfoChannel,
      (c) async => <String, dynamic>{
        'appName': 'LombardSpb',
        'packageName': 'best.app.lombardspb',
        'version': '2.1.0',
        'buildNumber': '12',
      },
    );
    UpdateService.resetForTest();
    AppLog.resetForTest();
    AppLog.httpClient = MockClient((_) async => http.Response('{}', 200));
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_androidIdChannel, null);
    messenger.setMockMethodCallHandler(_packageInfoChannel, null);
  });

  /// Сколько раз сходили за манифестом.
  Future<int> fetchCount(Future<void> Function() run) async {
    var hits = 0;
    UpdateService.httpClient = MockClient((_) async {
      hits++;
      return http.Response(manifestJson(), 200);
    });
    await run();
    return hits;
  }

  group('троттлинг проверки версии', () {
    // Разбор 07.09.2026: подняли latest_build на сервере, и никто из
    // тестировщиков предложения не увидел. Проверка успела пройти ДО правки,
    // легла в кэш, а следующий сетевой запрос общий троттлинг отложил на 6
    // часов. Холодный старт обязан спрашивать сервер всегда.
    test('холодный старт идёт в сеть, даже если проверяли только что', () async {
      SharedPreferences.setMockInitialValues({
        'update_last_check_ms': DateTime.now().millisecondsSinceEpoch,
      });

      final hits = await fetchCount(() => UpdateService.checkAndPrompt(coldStart: true));
      expect(hits, 1);
    });

    test('возврат из фона сразу после проверки в сеть НЕ идёт', () async {
      SharedPreferences.setMockInitialValues({
        'update_last_check_ms': DateTime.now().millisecondsSinceEpoch,
      });

      final hits = await fetchCount(() => UpdateService.checkAndPrompt());
      expect(hits, 0);
    });

    test('возврат из фона спустя час идёт в сеть', () async {
      SharedPreferences.setMockInitialValues({
        'update_last_check_ms': DateTime.now()
            .subtract(const Duration(hours: 2))
            .millisecondsSinceEpoch,
      });

      final hits = await fetchCount(() => UpdateService.checkAndPrompt());
      expect(hits, 1);
    });

    test('после холодного старта отметка о проверке обновляется', () async {
      SharedPreferences.setMockInitialValues({});
      await fetchCount(() => UpdateService.checkAndPrompt(coldStart: true));

      final p = await SharedPreferences.getInstance();
      await p.reload();
      expect(p.getInt('update_last_check_ms'), isNotNull);
      expect(UpdateService.pending.value?.manifest.latestBuild, 20);
    });
  });
}
