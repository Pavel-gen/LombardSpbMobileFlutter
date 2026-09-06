// Отрисовка кликабельного текста уведомления: подпись вместо адреса, синий
// цвет ссылки и вызов onOpenLink по тапу.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lombardspb/widgets/linkified_text.dart';

/// Собирает все span-ы текста в плоский список.
List<TextSpan> _spansOf(WidgetTester tester) {
  final richText = tester.widget<RichText>(find.byType(RichText).first);
  final out = <TextSpan>[];
  void walk(InlineSpan s) {
    if (s is TextSpan) {
      out.add(s);
      s.children?.forEach(walk);
    }
  }

  walk(richText.text);
  return out;
}

Future<void> _pump(WidgetTester tester, Widget child, {Brightness brightness = Brightness.light}) {
  return tester.pumpWidget(MaterialApp(
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFFB8860B), brightness: brightness),
      useMaterial3: true,
    ),
    home: Scaffold(body: child),
  ));
}

void main() {
  testWidgets('markdown-ссылка показывает подпись, а не адрес', (tester) async {
    await _pump(tester, const LinkifiedText('Обновитесь в [РуСторе](https://apps.rustore.ru/app/x)'));

    final texts = _spansOf(tester).map((s) => s.text).whereType<String>().toList();
    expect(texts, contains('РуСторе'));
    expect(texts.join(), isNot(contains('apps.rustore.ru')));
  });

  testWidgets('ссылка синяя и подчёркнута тем же цветом, а не акцентом темы', (tester) async {
    await _pump(tester, const LinkifiedText('см. https://lombard.center/news'));

    final link = _spansOf(tester).firstWhere((s) => s.recognizer != null);
    expect(link.style!.color, const Color(0xFF1565C0));
    expect(link.style!.decoration, TextDecoration.underline);
    expect(link.style!.decorationColor, const Color(0xFF1565C0));
  });

  testWidgets('на тёмной теме ссылка светло-синяя', (tester) async {
    await _pump(tester, const LinkifiedText('см. https://lombard.center/news'),
        brightness: Brightness.dark);

    final link = _spansOf(tester).firstWhere((s) => s.recognizer != null);
    expect(link.style!.color, const Color(0xFF64B5F6));
  });

  testWidgets('тап по подписи отдаёт спрятанный адрес в onOpenLink', (tester) async {
    String? opened;
    await _pump(
      tester,
      LinkifiedText(
        'Идите в [РуСтор](https://apps.rustore.ru/app/x) сейчас',
        onOpenLink: (url) => opened = url,
      ),
    );

    final link = _spansOf(tester).firstWhere((s) => s.recognizer != null);
    (link.recognizer! as TapGestureRecognizer).onTap!();
    expect(opened, 'https://apps.rustore.ru/app/x');
  });
}
