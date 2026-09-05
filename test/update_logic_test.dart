import 'package:flutter_test/flutter_test.dart';
import 'package:lombardspb/services/update_logic.dart';

/// Тесты политики «показывать обновление или нет». Всё чистое — без сети,
/// диска и устройства (см. lib/services/update_logic.dart).
void main() {
  const now = 1000000;

  UpdateAction decide(
    int currentBuild,
    UpdateManifest m, {
    int snoozedBuild = 0,
    int snoozedUntilMs = 0,
  }) =>
      decideUpdate(
        currentBuild: currentBuild,
        manifest: m,
        snoozedBuild: snoozedBuild,
        snoozedUntilMs: snoozedUntilMs,
        nowMs: now,
      );

  group('decideUpdate', () {
    const latest12 = UpdateManifest(latestVersion: '2.1.0', latestBuild: 12);

    test('версия устарела → предлагаем обновиться', () {
      expect(decide(10, latest12), UpdateAction.soft);
    });

    test('версия актуальная → молчим', () {
      expect(decide(12, latest12), UpdateAction.none);
    });

    test('локальная сборка новее магазина (тестировщик) → молчим', () {
      expect(decide(99, latest12), UpdateAction.none);
    });

    test('сервер не настроен (latest_build = 0) → молчим', () {
      expect(decide(10, const UpdateManifest()), UpdateAction.none);
    });

    test('build ниже min_supported_build → обязательное обновление', () {
      const m = UpdateManifest(latestBuild: 12, minSupportedBuild: 11);
      expect(decide(10, m), UpdateAction.force);
    });

    test('build равен min_supported_build → обычное предложение', () {
      const m = UpdateManifest(latestBuild: 12, minSupportedBuild: 10);
      expect(decide(10, m), UpdateAction.soft);
    });

    test('флаг force → обязательное обновление для всех, кто ниже', () {
      const m = UpdateManifest(latestBuild: 12, force: true);
      expect(decide(11, m), UpdateAction.force);
    });

    test('force не показывается тому, кто уже на свежей сборке', () {
      const m = UpdateManifest(latestBuild: 12, force: true);
      expect(decide(12, m), UpdateAction.none);
    });
  });

  group('отсрочка «Позже»', () {
    const latest12 = UpdateManifest(latestVersion: '2.1.0', latestBuild: 12);

    test('в течение отсрочки не спрашиваем', () {
      expect(
        decide(10, latest12, snoozedBuild: 12, snoozedUntilMs: now + 1),
        UpdateAction.none,
      );
    });

    test('отсрочка истекла → спрашиваем снова', () {
      expect(
        decide(10, latest12, snoozedBuild: 12, snoozedUntilMs: now - 1),
        UpdateAction.soft,
      );
    });

    test('отсрочка привязана к сборке: вышла новая — спрашиваем', () {
      expect(
        decide(10, latest12, snoozedBuild: 11, snoozedUntilMs: now + 999999),
        UpdateAction.soft,
      );
    });

    test('обязательное обновление отсрочку игнорирует', () {
      const m = UpdateManifest(latestBuild: 12, minSupportedBuild: 12);
      expect(
        decide(10, m, snoozedBuild: 12, snoozedUntilMs: now + 999999),
        UpdateAction.force,
      );
    });
  });

  group('UpdateManifest.fromJson', () {
    test('числа принимаются и строкой (PHP отдаёт по-разному)', () {
      final m = UpdateManifest.fromJson({
        'latest_version': '2.1.0',
        'latest_build': '12',
        'min_supported_build': 11,
        'force': '1',
      });
      expect(m.latestBuild, 12);
      expect(m.minSupportedBuild, 11);
      expect(m.force, isTrue);
    });

    test('пустой ответ не роняет разбор и не приводит к показу диалога', () {
      final m = UpdateManifest.fromJson({});
      expect(m.latestBuild, 0);
      expect(m.force, isFalse);
      expect(decide(10, m), UpdateAction.none);
    });

    test('мусор в latest_build трактуется как «нет версии»', () {
      final m = UpdateManifest.fromJson({'latest_build': 'скоро'});
      expect(m.latestBuild, 0);
    });

    test('заголовок по умолчанию, если сервер его не прислал', () {
      expect(UpdateManifest.fromJson({'title': ''}).title, 'Доступно обновление');
    });

    test('snooze_hours читается, в т.ч. 0 (напоминать каждый запуск)', () {
      expect(UpdateManifest.fromJson({'snooze_hours': 0}).snoozeHours, 0);
      expect(UpdateManifest.fromJson({'snooze_hours': '24'}).snoozeHours, 24);
    });

    test('старый сервер без snooze_hours → прежние 3 суток', () {
      // Важно отличать «поля нет» от «прислали 0»: _int вернул бы 0 в обоих
      // случаях, и молчаливый сервер включил бы самый настойчивый режим.
      expect(UpdateManifest.fromJson({'latest_build': 12}).snoozeHours, 72);
    });
  });

  group('настойчивое напоминание (snooze_hours = 0)', () {
    const nag = UpdateManifest(latestBuild: 12, snoozeHours: 0);

    test('отсрочка не сохраняется, поэтому диалог виден снова', () {
      // При snoozeHours = 0 UpdateService.snooze() ничего не пишет в префы,
      // то есть snoozedBuild остаётся 0 — решение снова soft.
      expect(decide(10, nag, snoozedBuild: 0, snoozedUntilMs: 0), UpdateAction.soft);
    });

    test('обновившийся человек напоминание больше не получает', () {
      expect(decide(12, nag), UpdateAction.none);
    });
  });

  group('storeUrlsFor', () {
    const m = UpdateManifest(
      latestBuild: 12,
      urlPlay: 'market://p',
      urlPlayWeb: 'https://play/p',
      urlRustore: 'rustore://r',
      urlRustoreWeb: 'https://rustore/r',
    );

    test('установлено из Play → сначала Play, потом запасной RuStore', () {
      expect(storeUrlsFor('com.android.vending', m),
          ['market://p', 'https://play/p', 'rustore://r', 'https://rustore/r']);
    });

    test('установлено из RuStore → сначала RuStore', () {
      expect(storeUrlsFor('ru.vk.store', m).first, 'rustore://r');
    });

    test('магазин неизвестен (сайдлоад) → ведём в RuStore', () {
      expect(storeUrlsFor(null, m).first, 'rustore://r');
      expect(storeUrlsFor('', m).first, 'rustore://r');
    });

    test('пустые ссылки в список не попадают', () {
      const only = UpdateManifest(latestBuild: 12, urlRustoreWeb: 'https://rustore/r');
      expect(storeUrlsFor('com.android.vending', only), ['https://rustore/r']);
    });

    test('ссылок нет вовсе → пустой список, открывать нечего', () {
      expect(storeUrlsFor('com.android.vending', const UpdateManifest()), isEmpty);
    });
  });
}
