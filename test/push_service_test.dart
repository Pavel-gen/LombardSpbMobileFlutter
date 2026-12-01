// PushService: серверный ящик (inbox), сверка привязки, ack, обработка пуша.
// `flutter test` (SharedPreferences mock + MockClient вместо сети).
import 'dart:convert';

import 'package:firebase_messaging/firebase_messaging.dart';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:lombardspb/services/app_log.dart';
import 'package:lombardspb/services/push_service.dart';
import 'package:lombardspb/services/push_storage.dart';

// resolveDeviceId() дергает канал android_id — на хосте плагина нет, мокируем.
const _androidIdChannel = MethodChannel('android_id');

// _sendTokenToServer() собирает тело из package_info_plus и device_info_plus.
// На Windows-хосте их плагинов нет, и регистрация падала MissingPluginException
// ещё ДО HTTP-запроса — то есть проверить тело было нечем. Мокируем оба канала.
const _packageInfoChannel = MethodChannel(
  'dev.fluttercommunity.plus/package_info',
);
const _deviceInfoChannel = MethodChannel(
  'dev.fluttercommunity.plus/device_info',
);

/// Минимальный, но полный ответ device_info_plus: AndroidDeviceInfo.fromMap
/// требует все поля непустыми, хотя приложению нужны лишь manufacturer, model
/// и version.release.
const _androidInfoStub = <String, dynamic>{
  'version': <String, dynamic>{
    'codename': 'REL',
    'incremental': '1',
    'previewSdkInt': 0,
    'release': '14',
    'sdkInt': 34,
    'baseOS': '',
    'securityPatch': '',
  },
  'board': 'b',
  'bootloader': 'bl',
  'brand': 'test',
  'device': 'd',
  'display': 'disp',
  'fingerprint': 'fp',
  'hardware': 'hw',
  'host': 'h',
  'id': 'id',
  'manufacturer': 'TestCorp',
  'model': 'TestPhone',
  'product': 'p',
  'name': 'n',
  'tags': 't',
  'type': 'user',
  'isPhysicalDevice': true,
  'freeDiskSize': 1,
  'totalDiskSize': 2,
  'isLowRamDevice': false,
  'physicalRamSize': 1,
  'availableRamSize': 1,
  'supported32BitAbis': <String>[],
  'supported64BitAbis': <String>[],
  'supportedAbis': <String>[],
  'systemFeatures': <String>[],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    messenger.setMockMethodCallHandler(
      _androidIdChannel,
      (call) async => call.method == 'getId' ? 'test-device-uuid' : null,
    );
    messenger.setMockMethodCallHandler(
      _packageInfoChannel,
      (call) async => <String, dynamic>{
        'appName': 'LombardSpb',
        'packageName': 'best.app.lombardspb',
        'version': '2.1.0',
        'buildNumber': '11',
      },
    );
    messenger.setMockMethodCallHandler(
      _deviceInfoChannel,
      (call) async => _androidInfoStub,
    );
    PushService.resetForTest();
    AppLog.resetForTest();
    AppLog.httpClient = MockClient((_) async => http.Response('{}', 200));
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_androidIdChannel, null);
    messenger.setMockMethodCallHandler(_packageInfoChannel, null);
    messenger.setMockMethodCallHandler(_deviceInfoChannel, null);
  });

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 20));

  group('remote notification tap', () {
    test('notification-only Firebase test opens and is saved without a local banner', () async {
      await PushService.debugOpenRemoteNotification(
        const RemoteMessage(
          notification: RemoteNotification(
            title: 'Firebase test',
            body: 'Hello iPhone',
          ),
        ),
      );
      expect(PushService.pendingPush.value?.title, 'Firebase test');
      expect((await PushStorage.getAll()).single.body, 'Hello iPhone');
    });

    test('tap after inbox sync reuses history id and sends ACK', () async {
      final id = await PushStorage.addPush(
        title: 'Saved',
        body: 'Body',
        link: 'link',
        msgId: 'ios-tap',
      );
      final requests = <http.Request>[];
      PushService.httpClient = MockClient((request) async {
        requests.add(request);
        return http.Response('{}', 200);
      });
      await PushService.debugOpenRemoteNotification(
        const RemoteMessage(
          data: {
            'title': 'Title',
            'body': 'Body',
            'msg_id': 'ios-tap',
            'link': 'https://lombard.center/',
          },
        ),
      );
      await settle();
      expect(PushService.pendingPush.value?.id, id);
      expect(PushService.pendingPush.value?.msgId, 'ios-tap');
      expect(await PushStorage.getAll(), hasLength(1));
      expect(jsonDecode(requests.single.body)['source'], 'tap');
    });
  });

  group('syncInbox', () {
    test('без verified_user_id сетевого запроса нет', () async {
      var called = false;
      PushService.httpClient = MockClient((_) async {
        called = true;
        return http.Response('{}', 200);
      });
      await PushService.syncInbox();
      expect(called, isFalse);
    });

    test('забирает пропущенные, кладёт в историю, двигает inbox_last_id, шлёт POST-back', () async {
      SharedPreferences.setMockInitialValues({'verified_user_id': 'user-1'});
      final reqs = <http.BaseRequest>[];
      PushService.httpClient = MockClient((r) async {
        reqs.add(r);
        if (r.method == 'GET') {
          return http.Response(
            jsonEncode({
              'items': [
                {
                  'id': 10,
                  'msg_id': 'm10',
                  'title': 'A',
                  'body': 'a',
                  'link': 'https://lombard.center/',
                  'created_at': '2026-08-31 10:00:00',
                },
                {
                  'id': 11,
                  'msg_id': 'm11',
                  'title': 'B',
                  'body': 'b',
                  'link': 'https://lombard.center/',
                  'created_at': '2026-08-31 11:00:00',
                },
              ],
              'last_id': 11,
            }),
            200,
          );
        }
        return http.Response('{"status":"ok"}', 200);
      });

      await PushService.syncInbox();
      await settle();

      final hist = await PushStorage.getAll();
      expect(hist.map((e) => e.msgId), containsAll(<String>['m10', 'm11']));
      final p = await SharedPreferences.getInstance();
      expect(p.getInt('inbox_last_id'), 11);
      expect(reqs.any((r) => r.method == 'POST'), isTrue);

      final get = reqs.firstWhere((r) => r.method == 'GET');
      expect(get.url.queryParameters['user_id'], 'user-1');
      expect(get.url.queryParameters['since_id'], '0');
    });

    test('повторный вызов подставляет since_id из префов', () async {
      SharedPreferences.setMockInitialValues({
        'verified_user_id': 'u',
        'inbox_last_id': 42,
      });
      String? since;
      PushService.httpClient = MockClient((r) async {
        if (r.method == 'GET') since = r.url.queryParameters['since_id'];
        return http.Response(
          jsonEncode({'items': <dynamic>[], 'last_id': 42}),
          200,
        );
      });
      await PushService.syncInbox();
      expect(since, '42');
    });

    test('item с уже известным msg_id в историю не дублируется', () async {
      SharedPreferences.setMockInitialValues({'verified_user_id': 'u'});
      await PushStorage.addPush(
        title: 'локальный',
        body: '',
        link: 'l',
        msgId: 'm10',
      );
      PushService.httpClient = MockClient((r) async {
        if (r.method == 'GET') {
          return http.Response(
            jsonEncode({
              'items': [
                {
                  'id': 10,
                  'msg_id': 'm10',
                  'title': 'из ящика',
                  'body': '',
                  'link': 'l',
                  'created_at': '2026-08-31 10:00:00',
                },
              ],
              'last_id': 10,
            }),
            200,
          );
        }
        return http.Response('{}', 200);
      });

      await PushService.syncInbox();
      final hist = await PushStorage.getAll();
      expect(hist.where((e) => e.msgId == 'm10'), hasLength(1));
      expect(hist.single.title, 'локальный');
    });

    test('HTTP 500 от inbox.php не роняет и не двигает last_id', () async {
      SharedPreferences.setMockInitialValues({'verified_user_id': 'u'});
      PushService.httpClient = MockClient(
        (_) async => http.Response('err', 500),
      );
      await PushService.syncInbox();
      final p = await SharedPreferences.getInstance();
      expect(p.getInt('inbox_last_id'), isNull);
    });
  });

  group('reconcileBindState', () {
    test('сервер bound:true, локально не привязан → выставляет phone_verified, номер, маску, и возвращает true', () async {
      PushService.httpClient = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'bound': true,
            'push_enabled': true,
            'user_id': 'srv-user',
            'phone': '+79995550095',
            'phone_mask': '+7xxx95',
          }),
          200,
        ),
      );
      final restored = await PushService.reconcileBindState();
      expect(restored, isTrue);
      final p = await SharedPreferences.getInstance();
      expect(p.getBool('phone_verified'), isTrue);
      expect(p.getString('verified_user_id'), 'srv-user');
      expect(p.getString('verified_phone'), '+79995550095');
      expect(p.getString('verified_phone_mask'), '+7xxx95');
    });

    test('сервер bound:true, но локально уже привязан → маску обновляет, возвращает false', () async {
      SharedPreferences.setMockInitialValues({
        'phone_verified': true,
        'verified_user_id': 'keep',
      });
      PushService.httpClient = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'bound': true,
            'user_id': 'keep',
            'phone_mask': '+7xxx42',
          }),
          200,
        ),
      );
      final restored = await PushService.reconcileBindState();
      expect(restored, isFalse);
      final p = await SharedPreferences.getInstance();
      expect(p.getString('verified_phone_mask'), '+7xxx42');
    });

    test('сервер bound:true, но user_id пуст (пуши без привязки) → НЕ включает, возвращает false', () async {
      PushService.httpClient = MockClient(
        (_) async => http.Response(
          jsonEncode({'bound': true, 'user_id': '', 'push_enabled': false}),
          200,
        ),
      );
      final restored = await PushService.reconcileBindState();
      expect(restored, isFalse);
      final p = await SharedPreferences.getInstance();
      expect(p.getBool('phone_verified'), isNot(isTrue));
      expect(p.getString('verified_user_id'), isNull);
    });

    test(
      'сервер bound:false НЕ снимает уже стоящий флаг, возвращает false',
      () async {
        SharedPreferences.setMockInitialValues({
          'phone_verified': true,
          'verified_user_id': 'keep',
        });
        PushService.httpClient = MockClient(
          (_) async => http.Response(jsonEncode({'bound': false}), 200),
        );
        final restored = await PushService.reconcileBindState();
        expect(restored, isFalse);
        final p = await SharedPreferences.getInstance();
        expect(p.getBool('phone_verified'), isTrue);
        expect(p.getString('verified_user_id'), 'keep');
      },
    );

    // Строка на сервере погашена (умер токен) → сервер уже перевёл клиента на
    // SMS (fcmMaybeDisablePushIn1C). Раньше приложение об этом не узнавало и
    // продолжало показывать «✅ подключены». Теперь досылаем регистрацию —
    // fcm-token.php в ветке liveBefore === 0 вернёт клиенту push-канал в 1С.
    /// Событие журнала — единственный устойчивый след «лечения» в тестах:
    /// сам `_sendTokenToServer` на хосте не доходит до HTTP (нет плагинов
    /// package_info / device_info), а буфер префов к моменту проверки уже
    /// выгружен срочным `token_send_fail`. Поэтому смотрим, что улетело в
    /// `app-log.php`.
    Future<bool> healEventSent(Map<String, dynamic> bindStatus) async {
      SharedPreferences.setMockInitialValues({
        'phone_verified': true,
        'verified_user_id': 'keep',
      });
      PushService.debugSetToken('tok-alive');
      final logged = <String>[];
      AppLog.httpClient = MockClient((r) async {
        logged.add(r.body);
        return http.Response('{}', 200);
      });
      PushService.httpClient = MockClient((r) async {
        if (r.url.path.contains('bind-status')) {
          return http.Response(jsonEncode(bindStatus), 200);
        }
        return http.Response('{}', 200);
      });

      await PushService.reconcileBindState();
      await settle();
      await AppLog.flush(force: true);
      await settle();

      return logged.any((b) => b.contains('push_channel_heal'));
    }

    test(
      'bound:true + push_enabled:false → токен до-регистрируется на сервере',
      () async {
        final healed = await healEventSent({
          'bound': true,
          'push_enabled': false,
          'user_id': 'keep',
        });
        expect(
          healed,
          isTrue,
          reason: 'регистрация досылается — это и возвращает push-канал',
        );
      },
    );

    test('bound:true + push_enabled:true → лишней регистрации нет', () async {
      final healed = await healEventSent({
        'bound': true,
        'push_enabled': true,
        'user_id': 'keep',
      });
      expect(healed, isFalse);
    });

    test('ошибка сервера (500) ничего не ломает', () async {
      SharedPreferences.setMockInitialValues({'phone_verified': true});
      PushService.httpClient = MockClient(
        (_) async => http.Response('err', 500),
      );
      await PushService.reconcileBindState();
      final p = await SharedPreferences.getInstance();
      expect(p.getBool('phone_verified'), isTrue);
    });
  });

  group('retryBindIfMissing', () {
    // bootstrap() сверяется с сервером ровно один раз. На холодном старте без
    // сети эта попытка пропадала, и человек, которому магазин обновил
    // приложение ночью, видел форму ввода номера до следующего запуска. Для
    // парка, переезжающего с Kotlin-версии, bind-status — единственный путь
    // вернуть привязку, поэтому попытка повторяется.
    test('привязки нет → идёт в bind-status и восстанавливает', () async {
      SharedPreferences.setMockInitialValues({});
      final hits = <String>[];
      PushService.httpClient = MockClient((r) async {
        hits.add(r.url.path);
        if (r.url.path.contains('bind-status')) {
          return http.Response(
            jsonEncode({
              'bound': true,
              'push_enabled': true,
              'user_id': 'srv-user',
            }),
            200,
          );
        }
        return http.Response('{}', 200);
      });

      await PushService.retryBindIfMissing();
      await settle();

      expect(hits.where((h) => h.contains('bind-status')), isNotEmpty);
      final p = await SharedPreferences.getInstance();
      await p.reload();
      expect(p.getBool('phone_verified'), isTrue);
      expect(p.getString('verified_user_id'), 'srv-user');
    });

    test('привязка уже есть → запроса нет', () async {
      SharedPreferences.setMockInitialValues({
        'phone_verified': true,
        'verified_user_id': 'keep',
      });
      var called = false;
      PushService.httpClient = MockClient((_) async {
        called = true;
        return http.Response('{}', 200);
      });

      await PushService.retryBindIfMissing();
      await settle();

      expect(called, isFalse);
    });

    test('пользователь отписался → привязку не поднимаем', () async {
      SharedPreferences.setMockInitialValues({'push_opt_out': true});
      var called = false;
      PushService.httpClient = MockClient((_) async {
        called = true;
        return http.Response('{}', 200);
      });

      await PushService.retryBindIfMissing();
      await settle();

      expect(called, isFalse);
    });
  });

  group('ack', () {
    test('пустой msg_id → запроса нет', () async {
      var called = false;
      PushService.httpClient = MockClient((_) async {
        called = true;
        return http.Response('', 200);
      });
      await PushService.debugSendAck('', 'test');
      expect(called, isFalse);
    });

    test('msg_id → ровно один POST, повторный вызов не шлёт', () async {
      var count = 0;
      PushService.httpClient = MockClient((_) async {
        count++;
        return http.Response('{"status":"ok"}', 200);
      });
      await PushService.debugSendAck('msg-1', 'foreground');
      await PushService.debugSendAck('msg-1', 'foreground');
      expect(count, 1);
    });

    test('POST не прошёл → ack остаётся в очереди и уходит при следующем flushPendingAcks', () async {
      var ok = false;
      var posts = 0;
      PushService.httpClient = MockClient((_) async {
        posts++;
        return ok
            ? http.Response('{"status":"ok"}', 200)
            : http.Response('down', 503);
      });

      await PushService.debugSendAck('msg-x', 'background'); // 503 → в очередь
      final p = await SharedPreferences.getInstance();
      expect(p.getStringList('pending_acks'), isNotEmpty);
      expect(
        p.getStringList('acked_msg_ids') ?? const [],
        isNot(contains('msg-x')),
      );

      ok = true;
      await PushService.flushPendingAcks(); // сеть вернулась
      expect(p.getStringList('pending_acks'), isEmpty);
      expect(p.getStringList('acked_msg_ids'), contains('msg-x'));

      final before = posts;
      await PushService.flushPendingAcks(); // больше не шлём
      expect(posts, before);
    });
  });

  group('обработка входящего пуша (debugHandleData)', () {
    test('обычный пуш → в историю + ушёл ack', () async {
      final hits = <String>[];
      PushService.httpClient = MockClient((r) async {
        hits.add('${r.method} ${r.url.path}');
        return http.Response('{"status":"ok"}', 200);
      });
      await PushService.debugHandleData({
        'title': 'Привет',
        'body': 'текст',
        'link': 'https://lombard.center/',
        'msg_id': 'p1',
      }, source: 'foreground');
      await settle();

      final hist = await PushStorage.getAll();
      expect(hist.single.msgId, 'p1');
      expect(hist.single.title, 'Привет');
      expect(hits.any((s) => s.contains('push-ack')), isTrue);
    });

    test('тот же msg_id второй раз — в историю не попадает', () async {
      PushService.httpClient = MockClient(
        (_) async => http.Response('{"status":"ok"}', 200),
      );
      await PushService.debugHandleData({
        'title': 'A',
        'body': '',
        'link': 'l',
        'msg_id': 'p2',
      });
      await PushService.debugHandleData({
        'title': 'A',
        'body': '',
        'link': 'l',
        'msg_id': 'p2',
      });
      await settle();
      final hist = await PushStorage.getAll();
      expect(hist.where((e) => e.msgId == 'p2'), hasLength(1));
    });
  });

  // Отписка гасит РЕГИСТРАЦИЮ токена на сервере, но не его получение. Раньше
  // гейт стоял на получении, и выходил дедлок: сервер не привязывал номер
  // устройству без токена, а токен не запрашивался, пока нет привязки, —
  // отписавшись, подписаться обратно было невозможно (разбор 2026-09-06).
  group('opt-out', () {
    test('отписан → токен на сервер НЕ уходит', () async {
      SharedPreferences.setMockInitialValues({'push_opt_out': true});
      var called = false;
      PushService.httpClient = MockClient((_) async {
        called = true;
        return http.Response('{"status":"ok"}', 200);
      });
      PushService.debugSetToken('tok-opted-out');
      await PushService.refreshServerRegistration();
      await settle();
      expect(called, isFalse);

      final p = await SharedPreferences.getInstance();
      await p.reload();
      final events = p.getStringList('app_log_buffer') ?? const <String>[];
      expect(events.where((e) => e.contains('token_hold')), isNotEmpty);
    });

    test('не отписан → гейт пропускает, регистрация начинается', () async {
      SharedPreferences.setMockInitialValues({});
      PushService.httpClient = MockClient(
        (_) async => http.Response('{"status":"ok"}', 200),
      );
      PushService.debugSetToken('tok-live');

      await PushService.refreshServerRegistration();
      await settle();

      // Дальше _sendTokenToServer собирает модель/версию через плагины, которых
      // в `flutter test` нет, — до самого POST здесь не дойти. Но проверяем
      // именно гейт: token_hold пишется ровно там, где отписка обрывает
      // отправку, и без отписки его быть не должно.
      final p = await SharedPreferences.getInstance();
      await p.reload();
      final events = p.getStringList('app_log_buffer') ?? const <String>[];
      expect(events.where((e) => e.contains('token_hold')), isEmpty);
    });

    // Согласие живёт на сервере. Префы теряются при переустановке / очистке
    // данных, а device_uuid (ANDROID_ID) — нет, поэтому сервер обязан напомнить
    // телефону, что тот отписан. Иначе устройство снова станет получателем.
    test(
      'bind-status говорит opted_out → флаг восстановлен, привязка НЕ поднята',
      () async {
        SharedPreferences.setMockInitialValues({}); // префы «потеряны»
        PushService.httpClient = MockClient(
          (_) async => http.Response(
            jsonEncode({
              'bound': true, // строка помнит user_id и verified_at
              'opted_out': true, // но человек отписывался
              'user_id': 'user-1',
              'phone': '+79990000000',
            }),
            200,
          ),
        );

        final restored = await PushService.reconcileBindState();
        await settle();

        expect(
          restored,
          isFalse,
          reason: 'привязку отписавшемуся не возвращаем',
        );
        final p = await SharedPreferences.getInstance();
        await p.reload();
        expect(
          p.getBool('push_opt_out'),
          isTrue,
          reason: 'локальный флаг восстановлен с сервера',
        );
        expect(
          p.getBool('phone_verified'),
          isNot(isTrue),
          reason: 'экран не должен показать «подключено»',
        );
      },
    );

    test(
      'bind-status без opted_out → привязка восстанавливается как раньше',
      () async {
        SharedPreferences.setMockInitialValues({});
        PushService.httpClient = MockClient(
          (_) async => http.Response(
            jsonEncode({
              'bound': true,
              'opted_out': false,
              'user_id': 'user-1',
            }),
            200,
          ),
        );

        final restored = await PushService.reconcileBindState();
        await settle();

        expect(restored, isTrue);
        final p = await SharedPreferences.getInstance();
        await p.reload();
        expect(p.getBool('phone_verified'), isTrue);
        expect(p.getBool('push_opt_out'), isNot(isTrue));
      },
    );

    // Привязка обязана вернуть клиента на push-канал в 1С. Серверный гейт
    // `liveBefore === 0` на это не годится: у устройства копятся старые строки
    // fcm_tokens (UNIQUE висит на token, а не на device_uuid), они считаются
    // «живыми», и setpush(1) не уходил — код на вход в ЛК приходил SMS.
    test('allowPush(justBound) шлёт регистрацию с just_bound даже при уже принятом токене', () async {
      SharedPreferences.setMockInitialValues({'verified_user_id': 'u-1'});
      PushService.debugSetToken('tok-alive');
      final bodies = <String>[];
      AppLog.httpClient = MockClient((_) async => http.Response('{}', 200));
      PushService.httpClient = MockClient((r) async {
        if (r.url.path.contains('fcm-token')) bodies.add(r.body);
        return http.Response('{}', 200);
      });

      // Первая регистрация «уже прошла» — раньше это глушило вторую.
      await PushService.refreshServerRegistration();
      bodies.clear();

      await PushService.allowPush(justBound: true);
      await settle();

      expect(
        bodies,
        isNotEmpty,
        reason: 'регистрация после привязки уходит всегда',
      );
      expect(bodies.any((b) => b.contains('"just_bound":true')), isTrue);
    });

    // Магазин установки — единственный честный признак «откуда пришло
    // устройство». Различать парк по номеру версии нельзя: как только в оба
    // магазина уезжает одна сборка, признак пропадает, а сайдлоад он не
    // описывает вовсе.
    test('регистрация несёт installer_store', () async {
      SharedPreferences.setMockInitialValues({'verified_user_id': 'u-1'});
      PushService.debugSetToken('tok-alive');
      final bodies = <String>[];
      AppLog.httpClient = MockClient((_) async => http.Response('{}', 200));
      PushService.httpClient = MockClient((r) async {
        if (r.url.path.contains('fcm-token')) bodies.add(r.body);
        return http.Response('{}', 200);
      });

      await PushService.refreshServerRegistration();
      await settle();

      expect(bodies, isNotEmpty);
      expect(bodies.first.contains('installer_store'), isTrue);
    });

    test('обычная регистрация just_bound не шлёт', () async {
      SharedPreferences.setMockInitialValues({'verified_user_id': 'u-1'});
      PushService.debugSetToken('tok-alive');
      final bodies = <String>[];
      AppLog.httpClient = MockClient((_) async => http.Response('{}', 200));
      PushService.httpClient = MockClient((r) async {
        if (r.url.path.contains('fcm-token')) bodies.add(r.body);
        return http.Response('{}', 200);
      });

      await PushService.refreshServerRegistration();
      await settle();

      expect(bodies.any((b) => b.contains('just_bound')), isFalse);
    });

    test(
      'allowPush снимает флаг — иначе подписаться обратно нельзя никогда',
      () async {
        SharedPreferences.setMockInitialValues({'push_opt_out': true});
        PushService.httpClient = MockClient(
          (_) async => http.Response('{"status":"ok"}', 200),
        );
        PushService.debugSetToken('tok-back');

        await PushService.allowPush();

        final prefs = await SharedPreferences.getInstance();
        await prefs.reload();
        expect(prefs.getBool('push_opt_out'), isFalse);
      },
    );
  });
}
