// Смоук-тест запуска приложения: LombardApp строится, лендинг рендерится.
// connectivity_plus мокируется на уровне каналов (на хосте плагина нет).
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:lombardspb/main.dart';

const _connMethod = MethodChannel('dev.fluttercommunity.plus/connectivity');
const _connEvent = EventChannel(
  'dev.fluttercommunity.plus/connectivity_status',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    messenger.setMockMethodCallHandler(_connMethod, (call) async {
      // connectivity_plus 6.x: check → invokeListMethod, ждёт List, не String.
      if (call.method == 'check') return <String>['wifi'];
      return null;
    });
    messenger.setMockStreamHandler(
      _connEvent,
      MockStreamHandler.inline(
        onListen: (args, sink) => sink.success(<String>['wifi']),
      ),
    );
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_connMethod, null);
    messenger.setMockStreamHandler(_connEvent, null);
  });

  testWidgets('LombardApp поднимается и показывает MaterialApp', (
    tester,
  ) async {
    await tester.pumpWidget(const LombardApp());
    await tester.pump();
    expect(find.byType(MaterialApp), findsOneWidget);
  });

  testWidgets('на лендинге видна версия приложения', (tester) async {
    // Версия берётся из самой сборки, поэтому в тесте подменяем PackageInfo.
    PackageInfo.setMockInitialValues(
      appName: 'Ломбард',
      packageName: 'best.app.lombardspb',
      version: '2.1.0',
      buildNumber: '11',
      buildSignature: '',
    );

    await tester.pumpWidget(const LombardApp());
    await tester.pump(); // первый кадр
    await tester.pump(); // прилетел ответ PackageInfo → setState

    // Номер сборки рядом с именем версии: по одному имени в поддержке не
    // понять, какая именно сборка у человека (2.0.0 покрывало 7, 8 и 9).
    expect(find.text('Версия 2.1.0 (11)'), findsOneWidget);
  });
  testWidgets('главное меню в одну колонку и шире на iPad', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(820, 1180);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const LombardApp());
    await tester.pumpAndSettle();

    final services = find.widgetWithText(ElevatedButton, 'Наши услуги');
    final cabinet = find.widgetWithText(ElevatedButton, 'Личный кабинет');
    final tabletWidth = tester.getSize(services).width;
    expect(tester.getTopLeft(services).dx, tester.getTopLeft(cabinet).dx);
    expect(
      tester.getTopLeft(services).dy,
      lessThan(tester.getTopLeft(cabinet).dy),
    );

    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    expect(tabletWidth, greaterThan(tester.getSize(services).width));

    expect(tester.getTopLeft(services).dx, tester.getTopLeft(cabinet).dx);
    expect(
      tester.getTopLeft(services).dy,
      lessThan(tester.getTopLeft(cabinet).dy),
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
