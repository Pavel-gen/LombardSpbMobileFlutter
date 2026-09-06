/// Разбор текста уведомления на обычные куски и ссылки + политика «где
/// открывать ссылку». Чистый Dart, без Flutter — тестируется через
/// `dart test test/pure` (см. test/pure/link_parser_test.dart).
///
/// Поддерживаются два вида ссылок в тексте пуша:
///   1. голый адрес — `https://apps.rustore.ru/app/…` или `www.example.ru`;
///   2. markdown-разметка `[РуСтор](https://apps.rustore.ru/app/…)` — видно
///      только слово «РуСтор», а адрес спрятан. Именно её присылает 1С/админка,
///      когда нужен читабельный текст, а не портянка URL.
library;

/// Кусок текста: либо обычный (`url == null`), либо кликабельная ссылка.
class LinkPart {
  const LinkPart(this.text, [this.url]);

  /// Что показать пользователю (для markdown — подпись, а не адрес).
  final String text;

  /// Куда вести по тапу; null — обычный текст.
  final String? url;

  bool get isLink => url != null;

  @override
  String toString() => url == null ? 'text($text)' : 'link($text -> $url)';

  @override
  bool operator ==(Object other) =>
      other is LinkPart && other.text == text && other.url == url;

  @override
  int get hashCode => Object.hash(text, url);
}

/// `[подпись](адрес)` — подпись без `]` и переводов строки, адрес без пробелов
/// и скобок. Вторая ветка — голый http(s)/www-адрес: хвостовая пунктуация
/// (`. , ! ? ; :` и закрывающие кавычки) в ссылку не попадает, как в
/// Patterns.WEB_URL на Android.
final RegExp _linkPattern = RegExp(
  r'\[([^\]\n]+)\]\(\s*([^\s()]+)\s*\)'
  r'|((?:https?://|www\.)[^\s<>()\[\]«»"]+[^\s<>()\[\]«»".,!?;:])',
  caseSensitive: false,
);

/// Схемы, которые уже самодостаточны и не требуют `https://` впереди.
final RegExp _hasScheme = RegExp(r'^[a-z][a-z0-9+.\-]*:', caseSensitive: false);

/// Приводит адрес из текста к тому, что можно отдать в `Uri.parse`:
/// `www.example.ru` → `https://www.example.ru`, `rustore://…` и `tel:…`
/// остаются как есть.
String normalizeUrl(String raw) {
  final url = raw.trim();
  if (url.isEmpty) return url;
  if (_hasScheme.hasMatch(url)) return url;
  return 'https://$url';
}

/// Режет текст на части. Пустых кусков не возвращает; текст без ссылок даёт
/// ровно один элемент (или пустой список для пустой строки).
List<LinkPart> parseLinkedText(String text) {
  final parts = <LinkPart>[];
  var index = 0;

  void addPlain(String s) {
    if (s.isNotEmpty) parts.add(LinkPart(s));
  }

  for (final m in _linkPattern.allMatches(text)) {
    addPlain(text.substring(index, m.start));
    final label = m.group(1);
    if (label != null) {
      // markdown: показываем подпись, ведём по спрятанному адресу
      parts.add(LinkPart(label, normalizeUrl(m.group(2)!)));
    } else {
      final url = m.group(3)!;
      parts.add(LinkPart(url, normalizeUrl(url)));
    }
    index = m.end;
  }
  addPlain(text.substring(index));
  return parts;
}

/// Текст без разметки: `[РуСтор](https://…)` → `РуСтор`. Нужен там, где
/// кликать негде и разметка была бы видна сырой — шторка уведомления Android
/// (там ссылка в принципе не может быть кликабельной) и превью в списке
/// истории.
String stripLinkMarkup(String text) => parseLinkedText(text).map((p) => p.text).join();

/// Куда вести ссылку из уведомления.
enum LinkTarget {
  /// Свой сайт — открываем в WebView приложения, пользователь остаётся внутри.
  inApp,

  /// Чужой домен или deep link (`rustore://`, `tel:`, `market://`) — отдаём ОС,
  /// иначе RuStore/банк/звонилка отрендерятся веб-страницей вместо приложения.
  external,
}

const _siteHost = 'lombard.center';

/// Политика открытия: свой сайт — внутри, всё остальное — наружу.
LinkTarget linkTargetFor(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null) return LinkTarget.external;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return LinkTarget.external;
  final host = uri.host.toLowerCase();
  if (host == _siteHost || host.endsWith('.$_siteHost')) return LinkTarget.inApp;
  return LinkTarget.external;
}
