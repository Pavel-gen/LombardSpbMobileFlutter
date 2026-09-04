import 'dart:io';
import 'dart:math';

import 'package:android_id/android_id.dart';
import 'package:device_info_plus/device_info_plus.dart';

import '../services/prefs.dart';

/// Ключ, под которым лежит собственный идентификатор — на случай, когда
/// платформа своего не дала (см. [resolveDeviceId]).
const _fallbackKey = 'device_uuid_fallback';

/// Идентификатор устройства для регистрации на сервере (FCM-токен, 1С).
/// На Android — ANDROID_ID, как в оригинальном приложении. У iOS аналога
/// ANDROID_ID нет, поэтому там используется identifierForVendor.
///
/// Если платформа идентификатор не отдала, генерируем свой и сохраняем — но
/// НИКОГДА не возвращаем общую заглушку вроде `'unknown'`. Раньше возвращалась
/// именно она, и это было опасно: `bind-status.php` ищет привязку по одному
/// только `device_uuid`, поэтому второе устройство с тем же `'unknown'`
/// получало `user_id` и телефон ЧУЖОГО клиента, записывало их себе в префы, а
/// затем успешно читало чужой ящик (`inbox.php` проверяет пару
/// `user_id` + `device_uuid`, а она в этом случае существует).
Future<String> resolveDeviceId() async {
  String? id;
  try {
    if (Platform.isIOS) {
      id = (await DeviceInfoPlugin().iosInfo).identifierForVendor;
    } else {
      id = await const AndroidId().getId();
    }
  } catch (_) {
    // платформа не ответила — уходим на собственный идентификатор
  }
  if (_isUsable(id)) return id!;
  return _fallbackId();
}

/// Отсеивает пустое, заглушки и вырожденные значения вида `00000000...`,
/// которые попадаются на эмуляторах и перепрошитых устройствах: они одинаковы
/// на разных аппаратах и слить их в один `device_uuid` нельзя.
bool _isUsable(String? id) {
  if (id == null) return false;
  final v = id.trim();
  if (v.length < 8) return false;
  if (v.toLowerCase() == 'unknown' || v.toLowerCase() == 'null') return false;
  return RegExp(r'[^0]').hasMatch(v);
}

/// Свой идентификатор, живущий столько же, сколько данные приложения.
/// Переустановка/очистка данных выдаст новый — это честно: сервер увидит новое
/// устройство, а не приклеит его к чужой привязке.
Future<String> _fallbackId() async {
  final prefs = await Prefs.instance();
  final saved = prefs.getString(_fallbackKey);
  if (saved != null && saved.isNotEmpty) return saved;

  final r = Random.secure();
  final generated =
      'gen-${List<int>.generate(16, (_) => r.nextInt(256)).map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
  await prefs.setString(_fallbackKey, generated);
  return generated;
}
