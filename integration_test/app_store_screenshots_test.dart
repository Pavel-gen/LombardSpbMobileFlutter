import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:lombardspb/main.dart' as app;
import 'package:lombardspb/screens/main_webview_screen.dart';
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
    await tester.tap(find.text('Личный кабинет'));
    final screen = find.byType(MainWebViewScreen);
    final webView = find.byType(WebViewWidget);
    final progress = find.byType(LinearProgressIndicator);
    final timer = Stopwatch()..start();
    var readyFrames = 0;
    while (timer.elapsed < const Duration(seconds: 150)) {
      await tester.pump(const Duration(milliseconds: 600));
      if (screen.evaluate().isEmpty || webView.evaluate().isEmpty ||
          progress.evaluate().isNotEmpty ||
          find.text('Обновить').evaluate().isNotEmpty ||
          find.text('Повторить').evaluate().isNotEmpty) {
        readyFrames = 0;
        continue;
      }
      final controller = tester.widget<WebViewWidget>(webView).controller;
      try {
        final ready = await controller.runJavaScriptReturningResult(
          'document.readyState === "complete" && '
          'document.body.innerText.includes("Войдите в личный кабинет")',
        ).timeout(const Duration(seconds: 3));
        readyFrames = ready.toString() == 'true' ? readyFrames + 1 : 0;
      } on Exception {
        readyFrames = 0;
      }
      if (readyFrames >= 3) {
        await binding.takeScreenshot('03-cabinet');
        return;
      }
    }
    fail('Cabinet login form did not finish loading without the progress bar.');
  });
}