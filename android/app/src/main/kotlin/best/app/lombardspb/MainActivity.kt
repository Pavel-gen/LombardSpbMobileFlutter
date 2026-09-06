package best.app.lombardspb

import android.content.Intent
import android.net.Uri
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Открытие внешних ссылок ОТДЕЛЬНОЙ задачей.
 *
 * Зачем свой канал вместо url_launcher: тот зовёт `activity.startActivity()` без
 * FLAG_ACTIVITY_NEW_TASK (url_launcher_android 6.3.32, UrlLauncher.java:95),
 * поэтому чужое приложение — RuStore, банк, звонилка — попадает в НАШУ задачу.
 * В «недавних» тогда одна карточка «Ломбард», а внутри неё чужой экран, и
 * кнопка «назад» возвращает в наше приложение. Здесь тот же ACTION_VIEW, но с
 * NEW_TASK: приложение открывается своей карточкой, как и ожидает пользователь.
 *
 * Dart-обёртка — lib/utils/external_link.dart (openExternalUrl).
 */
class MainActivity : FlutterActivity() {
    private companion object {
        const val CHANNEL = "best.app.lombardspb/external_link"
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method != "open") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val url = call.argument<String>("url")
                if (url.isNullOrEmpty()) {
                    result.success(false)
                } else {
                    result.success(openInNewTask(url))
                }
            }
    }

    /** false — ссылку открыть некому (нет браузера / магазина / приложения банка). */
    private fun openInNewTask(url: String): Boolean {
        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return try {
            startActivity(intent)
            true
        } catch (e: Exception) {
            // ActivityNotFoundException — обработчика нет; SecurityException —
            // экспортируемая активность отказала. Дальше Dart попробует
            // url_launcher как запасной путь.
            false
        }
    }
}
