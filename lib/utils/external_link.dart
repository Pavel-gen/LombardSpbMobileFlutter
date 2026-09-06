import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

/// Канал к MainActivity.kt: ACTION_VIEW с FLAG_ACTIVITY_NEW_TASK.
@visibleForTesting
const externalLinkChannel = MethodChannel('best.app.lombardspb/external_link');

/// Открыть ссылку во внешнем приложении — отдельной задачей.
///
/// Зачем не просто `launchUrl`: url_launcher стартует активность из нашей же
/// активности без FLAG_ACTIVITY_NEW_TASK, и чужое приложение (RuStore, банк)
/// оказывается ВНУТРИ нашей задачи — в «недавних» одна карточка «Ломбард», а в
/// ней чужой экран. Поэтому сначала пробуем нативный канал, а url_launcher
/// оставляем запасным путём: на не-Android платформах, в тестах и если
/// нативный обработчик почему-то не ответил.
///
/// Возвращает true, если ссылку кто-то открыл.
Future<bool> openExternalUrl(String url) async {
  if (url.isEmpty) return false;
  final uri = Uri.tryParse(url);
  if (uri == null) return false;

  if (defaultTargetPlatform == TargetPlatform.android) {
    try {
      final ok = await externalLinkChannel.invokeMethod<bool>('open', {'url': url});
      if (ok ?? false) return true;
    } catch (_) {
      // MissingPluginException (тесты) / PlatformException — пробуем запасной путь
    }
  }

  try {
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}
