// Внешние ссылки уходят через нативный канал (ACTION_VIEW + NEW_TASK), а не
// через url_launcher — иначе чужое приложение открывается внутри нашей задачи.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lombardspb/utils/external_link.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.android);

  tearDown(() {
    messenger.setMockMethodCallHandler(externalLinkChannel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test('ссылка уходит в нативный канал с методом open и адресом', () async {
    MethodCall? seen;
    messenger.setMockMethodCallHandler(externalLinkChannel, (call) async {
      seen = call;
      return true;
    });

    expect(await openExternalUrl('https://apps.rustore.ru/app/x'), isTrue);
    expect(seen!.method, 'open');
    expect(seen!.arguments, {'url': 'https://apps.rustore.ru/app/x'});
  });

  test('deep link магазина уходит тем же путём', () async {
    var seen = '';
    messenger.setMockMethodCallHandler(externalLinkChannel, (call) async {
      seen = (call.arguments as Map)['url'] as String;
      return true;
    });

    expect(await openExternalUrl('rustore://apps/x'), isTrue);
    expect(seen, 'rustore://apps/x');
  });

  test('нативный отказ (некому открыть) не бросает, а даёт false', () async {
    // false с той стороны = ActivityNotFoundException; url_launcher в тестах
    // тоже недоступен, поэтому итог — false, а не исключение.
    messenger.setMockMethodCallHandler(externalLinkChannel, (call) async => false);
    expect(await openExternalUrl('https://apps.rustore.ru/app/x'), isFalse);
  });

  test('пустой адрес и мусор канал не дёргают', () async {
    var called = 0;
    messenger.setMockMethodCallHandler(externalLinkChannel, (call) async {
      called++;
      return true;
    });

    expect(await openExternalUrl(''), isFalse);
    expect(called, 0);
  });
}
