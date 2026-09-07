import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/device_id.dart';
import '../utils/external_link.dart';
import 'app_log.dart';
import 'prefs.dart';
import 'update_logic.dart';

/// Манифест актуальной версии. Источник истины — наш сервер, а не магазин:
/// приложение раздаётся и через Google Play, и через RuStore, и APK-файлом, и
/// только сервер знает про все три сразу. Заодно это единственный способ
/// сделать принудительное обновление (`force` / `min_supported_build`), какого
/// у магазинов нет. См. docs/APP_UPDATE.md.
const _versionEndpoint = 'https://lombard.center/api/app-version.php';

/// Что показать пользователю.
class UpdatePrompt {
  final UpdateAction action;
  final UpdateManifest manifest;
  final String? installerStore;

  const UpdatePrompt({
    required this.action,
    required this.manifest,
    required this.installerStore,
  });
}

/// Проверка обновления приложения.
///
/// Правила поведения (как в банковских приложениях):
///  * на ХОЛОДНОМ СТАРТЕ манифест запрашивается всегда, на возврате из фона —
///    не чаще раза в час. Раньше троттлинг был общий, 6 часов, и это выходило
///    боком: подняли версию на сервере — приложение узнавало о ней только через
///    6 часов после своей прошлой удачной проверки, а `force` (аварийный
///    рубильник) доезжал с той же задержкой. Экономии в этом не было:
///    `app-version.php` не ходит в базу и отдаёт 566 байт, он дешевле, чем
///    регистрация токена, которая и так идёт на каждом старте. Частота запусков
///    приложения сама по себе достаточное ограничение, а возвратов из фона за
///    день бывают десятки — вот там интервал и нужен;
///  * навязчивость диалога регулируется ОТДЕЛЬНО, полем `snooze_hours` с
///    сервера, и к частоте запросов отношения не имеет;
///  * «Позже» откладывает предложение на 3 суток и привязано к конкретной
///    сборке: вышла следующая — спросим снова;
///  * обязательное обновление отсрочку игнорирует и показывается сразу;
///  * ответ сервера кэшируется, поэтому блокирующий экран отработает и без
///    сети (иначе обязательное обновление обходилось бы авиарежимом);
///  * любая ошибка (нет сети, эндпоинта ещё нет на сервере, мусор в ответе) —
///    молча ничего не показываем. Проверка версии не должна мешать работать.
class UpdateService {
  UpdateService._();

  static const _kLastCheck = 'update_last_check_ms';
  static const _kSnoozedBuild = 'update_snoozed_build';
  static const _kSnoozedUntil = 'update_snoozed_until_ms';
  static const _kCache = 'update_manifest_cache';

  /// Минимальный интервал между сетевыми проверками при ВОЗВРАТЕ ИЗ ФОНА.
  /// Холодный старт этот интервал игнорирует — см. [checkAndPrompt].
  static const _checkInterval = Duration(hours: 1);

  /// Заполняется, когда есть что показать; `main.dart` слушает и открывает
  /// диалог — тем же приёмом, что `PushService.pendingPush`.
  static final ValueNotifier<UpdatePrompt?> pending = ValueNotifier(null);

  /// HTTP-клиент. В проде обычный, в тестах подменяется на MockClient.
  @visibleForTesting
  static http.Client httpClient = http.Client();

  static bool _inProgress = false;

  @visibleForTesting
  static void resetForTest() {
    _inProgress = false;
    pending.value = null;
  }

  /// Проверить и, если нужно, выставить [pending]. Безопасно дёргать часто.
  ///
  /// Сначала решение принимается по КЭШУ — так обязательное обновление
  /// показывается мгновенно и без сети. Затем, если пришло время, манифест
  /// обновляется по сети и решение пересчитывается.
  ///
  /// `coldStart` — вызов при запуске приложения. Такой вызов идёт в сеть
  /// ВСЕГДА, без оглядки на [_checkInterval]: иначе новая версия и `force`
  /// доходили бы до устройства с задержкой в целый интервал.
  static Future<void> checkAndPrompt({bool coldStart = false}) async {
    if (_inProgress) return;
    _inProgress = true;
    try {
      final pkg = await PackageInfo.fromPlatform();
      final currentBuild = int.tryParse(pkg.buildNumber) ?? 0;
      if (currentBuild <= 0) return; // без buildNumber сравнивать нечего

      final prefs = await Prefs.instance();

      final cached = _readCache(prefs);
      var cachedAction = UpdateAction.none;
      if (cached != null) {
        cachedAction = _publish(cached, currentBuild, prefs, pkg.installerStore);
      }

      final last = prefs.getInt(_kLastCheck) ?? 0;
      final now = DateTime.now().millisecondsSinceEpoch;
      // Заблокированное устройство перепроверяем по сети ВСЕГДА, игнорируя
      // троттлинг. Иначе снятый на сервере force доходил бы до устройства
      // только через 6 часов, и всё это время человек сидел бы в
      // неотменяемом диалоге, из которого сам выйти не может.
      if (!coldStart &&
          cachedAction != UpdateAction.force &&
          now - last < _checkInterval.inMilliseconds) {
        return;
      }

      final fresh = await _fetch(pkg);
      if (fresh == null) return;

      await prefs.setInt(_kLastCheck, now);
      await prefs.setString(_kCache, jsonEncode(_toJson(fresh)));
      _publish(fresh, currentBuild, prefs, pkg.installerStore);
    } catch (e) {
      unawaited(AppLog.event('update_check_fail', {'err': '$e'}));
    } finally {
      _inProgress = false;
    }
  }

  /// Принимает решение по манифесту и, если надо, выставляет [pending].
  /// Возвращает решение — вызывающий по нему понимает, заблокировано ли
  /// устройство сейчас.
  static UpdateAction _publish(
    UpdateManifest m,
    int currentBuild,
    SharedPreferences prefs,
    String? installerStore,
  ) {
    final action = decideUpdate(
      currentBuild: currentBuild,
      manifest: m,
      snoozedBuild: prefs.getInt(_kSnoozedBuild) ?? 0,
      snoozedUntilMs: prefs.getInt(_kSnoozedUntil) ?? 0,
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
    if (action == UpdateAction.none) {
      // Обновляться больше не нужно (на сервере сняли force / человек уже
      // обновился). Снимаем pending — открытый диалог, в том числе
      // неотменяемый, закроется сам (см. UpdateDialog).
      pending.value = null;
      return action;
    }
    // Диалог уже висит — не подменяем его под руками у пользователя.
    if (pending.value != null) return action;

    unawaited(AppLog.event('update_prompt', {
      'action': action.name,
      'cur': currentBuild,
      'latest': m.latestBuild,
      'store': installerStore ?? '',
    }));
    pending.value = UpdatePrompt(action: action, manifest: m, installerStore: installerStore);
    return action;
  }

  static Future<UpdateManifest?> _fetch(PackageInfo pkg) async {
    String deviceUuid = '';
    try {
      deviceUuid = await resolveDeviceId();
    } catch (_) {}

    // Параметры нужны серверу, чтобы уметь раскатывать постепенно (по
    // device_uuid) и по-разному отвечать разным магазинам.
    final uri = Uri.parse(_versionEndpoint).replace(queryParameters: {
      'platform': defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android',
      'version': pkg.version,
      'build': pkg.buildNumber,
      'store': pkg.installerStore ?? '',
      'device_uuid': deviceUuid,
      'app_source': 'flutter',
    });

    final resp = await httpClient.get(uri).timeout(const Duration(seconds: 10));
    if (resp.statusCode != 200) return null;
    final decoded = jsonDecode(resp.body);
    if (decoded is! Map<String, dynamic>) return null;
    return UpdateManifest.fromJson(decoded);
  }

  static UpdateManifest? _readCache(SharedPreferences prefs) {
    final raw = prefs.getString(_kCache);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      return UpdateManifest.fromJson(decoded);
    } catch (_) {
      return null;
    }
  }

  static Map<String, dynamic> _toJson(UpdateManifest m) => {
        'latest_version': m.latestVersion,
        'latest_build': m.latestBuild,
        'min_supported_build': m.minSupportedBuild,
        'force': m.force,
        'title': m.title,
        'message': m.message,
        'snooze_hours': m.snoozeHours,
        'url_play': m.urlPlay,
        'url_play_web': m.urlPlayWeb,
        'url_rustore': m.urlRustore,
        'url_rustore_web': m.urlRustoreWeb,
      };

  /// Пользователь нажал «Позже» — не спрашивать про ЭТУ сборку заданный срок.
  ///
  /// Срок задаёт сервер (`snooze_hours`). При `0` отсрочка не запоминается
  /// вовсе: диалог закроется сейчас, но появится снова при следующем запуске
  /// и при каждом возврате из фона — режим настойчивого напоминания.
  static Future<void> snooze(UpdateManifest m) async {
    pending.value = null;
    final hours = m.snoozeHours;
    unawaited(AppLog.event('update_snoozed', {'latest': m.latestBuild, 'hours': hours}));
    if (hours <= 0) return;
    try {
      final prefs = await Prefs.instance();
      await prefs.setInt(_kSnoozedBuild, m.latestBuild);
      await prefs.setInt(
        _kSnoozedUntil,
        DateTime.now().add(Duration(hours: hours)).millisecondsSinceEpoch,
      );
    } catch (_) {}
  }

  /// Открыть магазин. Идём по ссылкам сверху вниз: диплинк `market://` или
  /// `rustore://` не откроется, если магазина на устройстве нет, — тогда
  /// пробуем https-версию. Возвращает true, если хоть что-то открылось.
  static Future<bool> openStore(UpdatePrompt prompt) async {
    final urls = storeUrlsFor(prompt.installerStore, prompt.manifest);
    for (final url in urls) {
      try {
        final ok = await openExternalUrl(url);
        if (ok) {
          unawaited(AppLog.event('update_store_opened', {'url': url}));
          return true;
        }
      } catch (_) {
        // следующая ссылка в списке
      }
    }
    unawaited(AppLog.event('update_store_fail', {'tried': urls.length}));
    return false;
  }
}
