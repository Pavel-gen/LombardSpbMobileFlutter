import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lombardspb/screens/calculator_screen.dart';

void main() {
  Future<void> openCalculator(WidgetTester tester) async {
    tester.view.physicalSize = const Size(430, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(home: CalculatorScreen()));
    await tester.pumpAndSettle();
  }

  testWidgets('iOS calculator accepts decimal comma and clears the estimate', (
    tester,
  ) async {
    await openCalculator(tester);
    await tester.enterText(find.byType(TextField), '2,5');
    await tester.pump();
    expect(find.text('10 525.00 ₽'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '0');
    await tester.pump();
    expect(find.text('0.00 ₽'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '');
    await tester.pump();
    expect(find.text('0.00 ₽'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iOS calculator updates gold estimate for hallmark and payment', (
    tester,
  ) async {
    await openCalculator(tester);
    await tester.tap(find.byType(DropdownButtonFormField<int>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('585').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '2');
    await tester.pump();
    expect(find.text('13 330.00 ₽'), findsOneWidget);
    await tester.tap(find.text('Безнал'));
    await tester.pump();
    expect(find.text('13 530.00 ₽'), findsOneWidget);
    await tester.tap(find.text('Среднее'));
    await tester.pump();
    expect(find.text('13 520.00 ₽'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iOS calculator switches to silver without a gold surcharge', (
    tester,
  ) async {
    await openCalculator(tester);
    await tester.tap(find.text('Безнал'));
    await tester.tap(find.text('Серебро'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '3');
    await tester.pump();
    expect(find.text('300.00 ₽'), findsOneWidget);
    await tester.tap(find.text('Плохое'));
    await tester.pump();
    expect(find.text('240.00 ₽'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
