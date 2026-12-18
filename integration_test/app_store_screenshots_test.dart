import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:lombardspb/main.dart' as app;
import 'package:lombardspb/screens/main_webview_screen.dart';
import 'package:lombardspb/screens/phone_verification_screen.dart';
import 'package:webview_flutter/webview_flutter.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('capture App Store screenshots', (tester) async {
    await app.main();
    final home = find.text('Наши услуги');
    final startup = Stopwatch()..start();
    while (startup.elapsed < const Duration(seconds: 45)) {
      await tester.pump(const Duration(milliseconds: 400));
      final notice = find.text('Понятно').hitTestable();
      final later = find.text('Позже').hitTestable();
      if (notice.evaluate().isNotEmpty) {
        await tester.tap(notice.first);
        continue;
      }
      if (later.evaluate().isNotEmpty) {
        await tester.tap(later.first);
        continue;
      }
      if (home.hitTestable().evaluate().isNotEmpty &&
          startup.elapsed > const Duration(seconds: 6)) {
        break;
      }
    }
    expect(home.hitTestable(), findsOneWidget);
    await binding.takeScreenshot('01-home');
    final calculator = find.text('Калькулятор займа');
    await tester.ensureVisible(calculator);
    await tester.tap(calculator);
    await tester.pumpAndSettle();
    expect(find.text('Металл:'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, '3.5');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await binding.takeScreenshot('02-calculator');
    await tester.pageBack();
    await tester.pumpAndSettle();
    Future<void> captureWebPage(Finder button, String screenshot) async {
      await tester.ensureVisible(button);
      await tester.tap(button);
      final loading = Stopwatch()..start();
      while (loading.elapsed < const Duration(seconds: 35)) {
        await tester.pump(const Duration(milliseconds: 500));
        if (loading.elapsed > const Duration(seconds: 6) &&
            find.byType(WebViewWidget).evaluate().isNotEmpty &&
            find.byType(LinearProgressIndicator).evaluate().isEmpty) {
          break;
        }
      }
      expect(find.byType(MainWebViewScreen), findsOneWidget);
      expect(find.byType(WebViewWidget), findsOneWidget);
      await binding.takeScreenshot(screenshot);
      Navigator.of(tester.element(find.byType(MainWebViewScreen))).pop();
      await tester.pumpAndSettle();
    }
    await captureWebPage(find.text('Личный кабинет'), '03-cabinet');
    await captureWebPage(home, '04-services');

    final notifications = find.text('Уведомления');
    await tester.ensureVisible(notifications);
    await tester.tap(notifications);
    final waiting = Stopwatch()..start();
    final notificationsScreen = find.byType(PhoneVerificationScreen);
    while (waiting.elapsed < const Duration(seconds: 25)) {
      await tester.pump(const Duration(milliseconds: 400));
      final later = find.text('Позже').hitTestable();
      if (later.evaluate().isNotEmpty) {
        await tester.tap(later.first);
        continue;
      }
      if (notificationsScreen.evaluate().isNotEmpty &&
          waiting.elapsed > const Duration(seconds: 4)) {
        break;
      }
    }
    expect(notificationsScreen, findsOneWidget);
    await binding.takeScreenshot('05-notifications');
  });
}
