// Разбор текста уведомления на ссылки и политика «где открывать».
// Чистый Dart — запускается через `dart test test/pure`.
import 'package:test/test.dart';

import 'package:lombardspb/utils/link_parser.dart';

void main() {
  group('parseLinkedText', () {
    test('текст без ссылок — один кусок', () {
      expect(parseLinkedText('Просто текст'), [const LinkPart('Просто текст')]);
      expect(parseLinkedText(''), isEmpty);
    });

    test('голый адрес остаётся кликабельным', () {
      expect(
        parseLinkedText('Смотрите https://lombard.center/news сегодня'),
        [
          const LinkPart('Смотрите '),
          const LinkPart('https://lombard.center/news', 'https://lombard.center/news'),
          const LinkPart(' сегодня'),
        ],
      );
    });

    test('www-адрес дополняется схемой, точка в конце не попадает в ссылку', () {
      expect(
        parseLinkedText('Заходите на www.lombard.center.'),
        [
          const LinkPart('Заходите на '),
          const LinkPart('www.lombard.center', 'https://www.lombard.center'),
          const LinkPart('.'),
        ],
      );
    });

    test('markdown: видно подпись, адрес спрятан', () {
      expect(
        parseLinkedText('Обновитесь в [РуСторе](https://apps.rustore.ru/app/ru.lombard)!'),
        [
          const LinkPart('Обновитесь в '),
          const LinkPart('РуСторе', 'https://apps.rustore.ru/app/ru.lombard'),
          const LinkPart('!'),
        ],
      );
    });

    test('markdown без схемы и с deep link', () {
      expect(parseLinkedText('[тут](apps.rustore.ru/app/x)'),
          [const LinkPart('тут', 'https://apps.rustore.ru/app/x')]);
      expect(parseLinkedText('[магазин](rustore://apps/x)'),
          [const LinkPart('магазин', 'rustore://apps/x')]);
    });

    test('несколько ссылок в одном тексте, обычные скобки не ломают разбор', () {
      final parts = parseLinkedText(
        'Скидка (до 10%) на [оценку](https://lombard.center/price) и https://lombard.center/faq',
      );
      expect(parts.where((p) => p.isLink).map((p) => p.text).toList(), ['оценку', 'https://lombard.center/faq']);
      expect(parts.first.text, 'Скидка (до 10%) на ');
    });

    test('незакрытая разметка остаётся обычным текстом', () {
      expect(parseLinkedText('[слово] без адреса'), [const LinkPart('[слово] без адреса')]);
    });
  });

  group('stripLinkMarkup', () {
    test('разметка превращается в обычное слово (текст для шторки)', () {
      expect(
        stripLinkMarkup('Обновитесь в [РуСторе](https://apps.rustore.ru/app/x)!'),
        'Обновитесь в РуСторе!',
      );
    });

    test('голый адрес и текст без ссылок не меняются', () {
      expect(stripLinkMarkup('см. https://lombard.center/news'), 'см. https://lombard.center/news');
      expect(stripLinkMarkup('Просто текст'), 'Просто текст');
    });
  });

  group('linkTargetFor', () {
    test('свой сайт — внутри приложения', () {
      expect(linkTargetFor('https://lombard.center/'), LinkTarget.inApp);
      expect(linkTargetFor('https://www.lombard.center/news'), LinkTarget.inApp);
      // Магазин — тот же сайт, поддомен: тоже внутри приложения.
      expect(linkTargetFor('https://shop.lombard.center/'), LinkTarget.inApp);
      expect(linkTargetFor('https://shop.lombard.center/catalog/item-1'), LinkTarget.inApp);
      expect(linkTargetFor('http://lombard.center'), LinkTarget.inApp);
    });

    test('чужой домен и deep link — наружу', () {
      expect(linkTargetFor('https://apps.rustore.ru/app/x'), LinkTarget.external);
      expect(linkTargetFor('rustore://apps/x'), LinkTarget.external);
      expect(linkTargetFor('market://details?id=x'), LinkTarget.external);
      expect(linkTargetFor('tel:+79990000000'), LinkTarget.external);
    });

    test('домен-обманка не считается своим', () {
      expect(linkTargetFor('https://lombard.center.evil.ru/'), LinkTarget.external);
    });
  });
}
