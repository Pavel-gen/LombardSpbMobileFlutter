/// Чистые (без сети/диска/Flutter) решающие функции проверки обновления —
/// по образцу `push_logic.dart`. Здесь вся политика «показывать или нет»,
/// поэтому её можно прогнать быстрыми unit-тестами без устройства.
library;

/// Что делать с найденной версией.
enum UpdateAction {
  /// Обновление не нужно либо отложено пользователем.
  none,

  /// Обычное предложение обновиться — диалог с кнопкой «Позже».
  soft,

  /// Версия больше не поддерживается: диалог без «Позже», работу продолжать
  /// нельзя. Так делают банковские приложения, когда в старой сборке остался
  /// баг с деньгами или протокол разошёлся с сервером.
  force,
}

/// Ответ `GET /api/app-version.php`. Незнакомые поля игнорируются, отсутствие
/// любого поля не должно ломать клиент — сервер может быть старее приложения.
class UpdateManifest {
  /// Версия для показа пользователю («2.1.0»).
  final String latestVersion;

  /// versionCode/buildNumber последней сборки в магазине. Сравниваем именно
  /// его, а не строку версии: строки («2.10» vs «2.9») сравнивать больно.
  final int latestBuild;

  /// Минимальная сборка, которой ещё разрешено работать. Всё, что ниже, —
  /// [UpdateAction.force].
  final int minSupportedBuild;

  /// Принудительное обновление для всех, кто ниже [latestBuild], без оглядки
  /// на [minSupportedBuild] — «рубильник» на случай аварии.
  final bool force;

  final String title;
  final String message;

  /// На сколько часов кнопка «Позже» прячет предложение обновиться.
  /// `0` — не прятать вовсе: диалог будет показываться при каждом запуске и
  /// возврате из фона, пока человек не обновится. Задаётся сервером, чтобы
  /// менять настойчивость без пересборки приложения.
  final int snoozeHours;

  /// Диплинки в магазины и их https-дубли (нужны, если магазина нет на
  /// устройстве и диплинк открыть нечем).
  final String urlPlay;
  final String urlPlayWeb;
  final String urlRustore;
  final String urlRustoreWeb;

  const UpdateManifest({
    this.latestVersion = '',
    this.latestBuild = 0,
    this.minSupportedBuild = 0,
    this.force = false,
    this.title = 'Доступно обновление',
    this.message = '',
    this.snoozeHours = 72,
    this.urlPlay = '',
    this.urlPlayWeb = '',
    this.urlRustore = '',
    this.urlRustoreWeb = '',
  });

  factory UpdateManifest.fromJson(Map<String, dynamic> j) => UpdateManifest(
        latestVersion: _str(j['latest_version']),
        latestBuild: _int(j['latest_build']),
        minSupportedBuild: _int(j['min_supported_build']),
        force: j['force'] == true || j['force'] == 1 || j['force'] == '1',
        title: _str(j['title']).isEmpty ? 'Доступно обновление' : _str(j['title']),
        message: _str(j['message']),
        // Поля нет (старый сервер) → прежние 3 суток.
        snoozeHours: j.containsKey('snooze_hours') ? _int(j['snooze_hours']) : 72,
        urlPlay: _str(j['url_play']),
        urlPlayWeb: _str(j['url_play_web']),
        urlRustore: _str(j['url_rustore']),
        urlRustoreWeb: _str(j['url_rustore_web']),
      );

  static String _str(Object? v) => v == null ? '' : v.toString();

  /// Числа из PHP приходят то числом, то строкой — принимаем оба варианта.
  static int _int(Object? v) {
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v.trim()) ?? 0;
    return 0;
  }
}

/// Решение о показе диалога.
///
/// [snoozedBuild] / [snoozedUntilMs] — что пользователь отложил кнопкой
/// «Позже». Откладывание привязано к КОНКРЕТНОЙ сборке: вышла следующая —
/// отсрочка не действует, спросим снова.
UpdateAction decideUpdate({
  required int currentBuild,
  required UpdateManifest manifest,
  required int snoozedBuild,
  required int snoozedUntilMs,
  required int nowMs,
}) {
  // Манифест без внятного latest_build (сервер ещё не настроен, отдал пустое
  // тело) — молчим. Лучше не показать обновление, чем показать ложное.
  if (manifest.latestBuild <= 0) return UpdateAction.none;

  // Сборка новее магазина — так бывает у тестировщиков с локальным билдом.
  if (currentBuild >= manifest.latestBuild) return UpdateAction.none;

  // Обязательное обновление отсрочку игнорирует.
  if (manifest.force || currentBuild < manifest.minSupportedBuild) {
    return UpdateAction.force;
  }

  if (snoozedBuild == manifest.latestBuild && nowMs < snoozedUntilMs) {
    return UpdateAction.none;
  }
  return UpdateAction.soft;
}

/// Куда вести пользователя за обновлением, исходя из того, откуда приложение
/// установлено (`PackageInfo.installerStore`).
///
/// Возвращает список ссылок по убыванию предпочтения: сначала диплинк «своего»
/// магазина, затем его https-версия, затем остальные. Вызывающий код идёт по
/// списку, пока какая-нибудь ссылка не откроется — диплинк `market://` или
/// `rustore://` не откроется, если магазина на устройстве нет.
List<String> storeUrlsFor(String? installerStore, UpdateManifest m) {
  final play = [m.urlPlay, m.urlPlayWeb];
  final rustore = [m.urlRustore, m.urlRustoreWeb];

  final id = (installerStore ?? '').toLowerCase();
  final List<String> ordered;
  if (id.contains('com.android.vending')) {
    ordered = [...play, ...rustore];
  } else if (id.contains('rustore') || id.contains('vkstore') || id == 'ru.vk.store') {
    ordered = [...rustore, ...play];
  } else {
    // Сайдлоад, GetApps, «Галерея приложений» Huawei, обновление по APK —
    // магазин неизвестен. Ведём в RuStore: он ставится на любое Android-
    // устройство, в отличие от Play на аппаратах без GMS.
    ordered = [...rustore, ...play];
  }
  return ordered.where((u) => u.isNotEmpty).toList();
}
