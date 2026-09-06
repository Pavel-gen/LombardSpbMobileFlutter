import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import '../utils/external_link.dart';
import '../utils/link_parser.dart';

/// Текст, в котором ссылки кликабельны: и голые адреса (`https://…`, `www.…`),
/// и markdown-разметка `[РуСтор](https://apps.rustore.ru/app/…)` — во втором
/// случае видно только слово, а адрес спрятан.
///
/// Аналог formatTextWithClickableLinks() + LinkMovementMethod из Android-версии
/// (PhoneVerificationActivity.kt / MainActivity.kt), где body пуша прогонялся
/// через Patterns.WEB_URL и Html.fromHtml.
class LinkifiedText extends StatefulWidget {
  const LinkifiedText(
    this.text, {
    super.key,
    this.style,
    this.linkStyle,
    this.onOpenLink,
  });

  final String text;
  final TextStyle? style;

  /// Стиль ссылки. По умолчанию — синий с подчёркиванием того же цвета
  /// (золотой акцент темы приложения для ссылок читается плохо).
  final TextStyle? linkStyle;

  /// Если задан — вызывается вместо системного браузера (например, чтобы
  /// открыть ссылку своего сайта в WebView текущего экрана; см. linkTargetFor).
  /// Иначе ссылка уходит во внешнее приложение отдельной задачей
  /// (см. openExternalUrl).
  final void Function(String url)? onOpenLink;

  /// Цвет ссылок: тёмно-синий на светлой теме, светло-синий на тёмной.
  static Color linkColor(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
          ? const Color(0xFF64B5F6)
          : const Color(0xFF1565C0);

  @override
  State<LinkifiedText> createState() => _LinkifiedTextState();
}

class _LinkifiedTextState extends State<LinkifiedText> {
  /// Разобранный текст и распознаватели тапов — живут дольше одного build(),
  /// поэтому строятся один раз на текст, а стиль применяется уже при отрисовке
  /// (он зависит от темы, а её в initState ещё нет).
  late List<LinkPart> _parts;
  final List<TapGestureRecognizer> _recognizers = [];

  @override
  void initState() {
    super.initState();
    _rebuild();
  }

  @override
  void didUpdateWidget(LinkifiedText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) _rebuild();
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _disposeRecognizers() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  void _rebuild() {
    _disposeRecognizers();
    _parts = parseLinkedText(widget.text);
    for (final part in _parts) {
      final url = part.url;
      if (url == null) continue;
      _recognizers.add(TapGestureRecognizer()..onTap = () => _open(url));
    }
  }

  Future<void> _open(String url) async {
    final onOpenLink = widget.onOpenLink;
    if (onOpenLink != null) {
      onOpenLink(url);
      return;
    }
    await openExternalUrl(url);
  }

  @override
  Widget build(BuildContext context) {
    final baseStyle = widget.style ?? DefaultTextStyle.of(context).style;
    final color = LinkifiedText.linkColor(context);
    final linkStyle = widget.linkStyle ??
        TextStyle(
          color: color,
          // decorationColor задаём явно: иначе подчёркивание берёт цвет от
          // родительского стиля текста и получается разноцветным.
          decorationColor: color,
          decoration: TextDecoration.underline,
        );

    final spans = <InlineSpan>[];
    var linkIndex = 0;
    for (final part in _parts) {
      if (part.isLink) {
        spans.add(TextSpan(
          text: part.text,
          style: linkStyle,
          recognizer: _recognizers[linkIndex++],
        ));
      } else {
        spans.add(TextSpan(text: part.text));
      }
    }
    return Text.rich(TextSpan(style: baseStyle, children: spans));
  }
}
