import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_auth/smart_auth.dart';

import '../models/push_item.dart';
import '../services/analytics_service.dart';
import '../services/app_log.dart';
import '../services/push_service.dart';
import '../services/push_storage.dart';
import '../services/notification_permission.dart';
import '../utils/device_id.dart';
import '../utils/external_link.dart';
import '../utils/link_parser.dart';
import '../utils/phone_mask_formatter.dart';
import '../utils/privacy_policy.dart';
import '../widgets/linkified_text.dart';
import '../widgets/notification_permission_prompt.dart';
import 'main_webview_screen.dart';

/// Привязка номера телефона (push-уведомления) + история пушей.
/// Аналог PhoneVerificationActivity.kt + SmsCodeRetriever.kt (SMS User Consent API).
class PhoneVerificationScreen extends StatefulWidget {
  const PhoneVerificationScreen({super.key});

  @override
  State<PhoneVerificationScreen> createState() =>
      _PhoneVerificationScreenState();
}

class _PhoneVerificationScreenState extends State<PhoneVerificationScreen> {
  static const _skipStatuses = {0, 2, 3, 4, 5, 6, 7};

  final _phoneController = TextEditingController();
  final _codeController = TextEditingController();

  bool _showCodeStep = false;
  bool _isVerified = false;

  /// Пользователь сам попросил форму ввода номера, хотя устройство числится
  /// привязанным («Привязать номер заново»). Это ЕДИНСТВЕННЫЙ выход из
  /// рассинхрона «в приложении подключено, а сообщения идут по SMS»: повторное
  /// подтверждение номера дёргает `binddevice`, а тот снимает `disabled_at` и
  /// зовёт 1С setpush(Oper=1) — то есть чинит обе стороны разом.
  ///
  /// Флаг ЭКРАННЫЙ, префы не трогает: пока привязка не подтверждена заново,
  /// терять `verified_user_id` нельзя (по нему работает ящик уведомлений).
  /// Отказ от затеи просто возвращает экран в прежний вид.
  bool _showRebind = false;
  bool _busy = false;
  bool _loading = true; // первичная загрузка локального состояния
  String _statusText = '';

  String _currentKod = '';
  String _currentPhone = '';
  String _currentUserId = '';

  /// Зарегистрированный номер для показа в подключённом состоянии, уже
  /// отформатированный (`+7 (999) 123-45-67`). Приоритет — полный
  /// `verified_phone`; если его нет (привязка восстановлена с сервера) —
  /// серверная маска `verified_phone_mask` как есть.
  String _verifiedPhone = '';

  List<PushItem> _history = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(
          IosNotificationPermissions.refresh(source: 'notifications_screen'),
        );
      }
    });
    AnalyticsService.reportScreen('PhoneVerification');
    _load();
  }

  @override
  void dispose() {
    // SMS User Consent API — Android-only, на iOS плагин этот вызов не поддерживает.
    if (Platform.isAndroid) {
      SmartAuth.instance.removeUserConsentApiListener();
    }
    _phoneController.dispose();
    _codeController.dispose();
    super.dispose();
  }

  /// Аналог SmsCodeRetriever.start() — слушает входящие SMS через SMS User
  /// Consent API: система сама покажет диалог с превью текста и кнопкой
  /// "Разрешить", после чего код автоматически подставляется в поле.
  /// Только Android — на iOS такого API нет, там код подставляется штатно
  /// через autofillHints: [AutofillHints.oneTimeCode] на самом текстовом поле.
  Future<void> _startSmsListener() async {
    if (!Platform.isAndroid) return;
    final result = await SmartAuth.instance.getSmsWithUserConsentApi();
    if (!mounted || !_showCodeStep) return;
    if (result.hasData && result.data?.code != null) {
      setState(() => _codeController.text = result.data!.code!);
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Код подставлен из SMS')));
    }
  }

  Future<String> _deviceId() => resolveDeviceId();

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final verifiedLocal = prefs.getBool('phone_verified') ?? false;

    // ШАГ 1. Сразу показываем последнее известное состояние из локальной
    // памяти — без ожидания сети, чтобы экран не мигал «форма ввода → ✅».
    final history0 = await PushStorage.getAll();
    if (!mounted) return;
    setState(() {
      _isVerified = verifiedLocal;
      _verifiedPhone = _readPhone(prefs);
      _history = history0;
      _loading = false;
    });

    // ШАГ 2. Тихая синхронизация с сервером в фоне. Спрашиваем сервер по
    // device_uuid (источник истины) ВСЕГДА, а не только когда локально «не
    // привязан»:
    //  • локально не привязан — флаг мог потеряться из-за очистки префов на
    //    MIUI / переустановки, ИЛИ пользователь уже подключал персональные
    //    пуши на этом устройстве раньше. Тогда включаем их сразу — без
    //    повторного ввода номера и кода из SMS;
    //  • локально привязан — сверка нужна не меньше: строка на сервере могла
    //    быть погашена (умер токен), клиент уже переведён на SMS, а экран
    //    продолжал показывать «✅ подключены». reconcileBindState() увидит
    //    push_enabled:false и до-зарегистрирует токен, вернув push-канал.
    final restored = await PushService.reconcileBindState();
    if (restored) {
      await PushService.refreshServerRegistration();
    }
    await PushService.syncInbox();

    final verifiedAfter = prefs.getBool('phone_verified') ?? false;
    final history1 = await PushStorage.getAll();
    if (!mounted) return;
    setState(() {
      _isVerified = verifiedAfter;
      _verifiedPhone = _readPhone(prefs);
      _history = history1;
    });
  }

  /// Номер для подключённого состояния: приоритет — полный `verified_phone`
  /// (форматируем в `+7 (999) 123-45-67`), иначе — серверная маска как есть.
  String _readPhone(SharedPreferences prefs) {
    final full = prefs.getString('verified_phone') ?? '';
    if (full.isNotEmpty) return formatRuPhone(full);
    return prefs.getString('verified_phone_mask') ?? '';
  }

  String _statusMessage(int status, String statusText) {
    switch (status) {
      case 0:
        return 'Номер не найден в базе. Продолжаем без уведомлений.';
      case 2:
        return 'Push-уведомления уже подключены.';
      case 3:
        return 'Для вашего аккаунта отключён ЭДО.';
      case 4:
        return 'Ошибка авторизации сервера. Попробуйте позже.';
      case 5:
        return 'Неверный формат номера телефона.';
      case 6:
        return 'Неверные параметры запроса.';
      case 7:
        return 'Номер привязан к нескольким аккаунтам. Обратитесь в поддержку.';
      default:
        return statusText.isNotEmpty
            ? statusText
            : 'Неизвестная ошибка ($status)';
    }
  }

  Future<void> _onGetCode() async {
    final digits = _phoneController.text.replaceAll(RegExp(r'\D'), '');
    if (digits.length != 11 || !digits.startsWith('7')) {
      setState(() => _statusText = 'Введите корректный номер телефона');
      return;
    }
    final phone = '+$digits';

    setState(() {
      _busy = true;
      _statusText = 'Отправка запроса...';
    });

    try {
      final response = await http.post(
        Uri.parse('https://lombard.center/api/1c.php?action=getcontactid'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'phone': phone, 'device_uuid': await _deviceId()}),
      );
      final json = jsonDecode(response.body) as Map<String, dynamic>;
      final success = json['success'] == true;
      final status = (json['status'] as num?)?.toInt() ?? -1;
      final statusTxt = json['status_text'] as String? ?? '';

      if (!success) {
        setState(
          () => _statusText = _statusMessage(
            status,
            json['message'] as String? ?? '',
          ),
        );
        _skipVerification();
        return;
      }

      if (status == 1 || status == 2) {
        setState(() {
          _currentPhone = phone;
          _currentUserId = json['user_id'] as String? ?? '';
          _currentKod = json['kod'] as String? ?? '';
          _showCodeStep = true;
          _statusText = 'Код отправлен на $phone';
          _busy = false;
        });
        _startSmsListener();
      } else if (_skipStatuses.contains(status)) {
        setState(() => _statusText = _statusMessage(status, statusTxt));
        _skipVerification();
      } else {
        setState(() {
          _statusText = 'Неизвестный статус: $status. $statusTxt';
          _busy = false;
        });
      }
    } catch (e) {
      setState(() {
        _statusText = 'Ошибка сети: $e';
        _busy = false;
      });
    }
  }

  Future<void> _onVerifyCode() async {
    final code = _codeController.text.trim();
    if (code.isEmpty) {
      setState(() => _statusText = 'Введите код');
      return;
    }
    if (code != _currentKod) {
      setState(() => _statusText = 'Неверный код. Попробуйте ещё раз');
      return;
    }

    setState(() {
      _busy = true;
      _statusText = 'Привязка устройства...';
    });

    try {
      final response = await http.post(
        Uri.parse('https://lombard.center/api/1c.php?action=binddevice'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'user_id': _currentUserId,
          'device_uuid': await _deviceId(),
          'phone': _currentPhone,
        }),
      );
      final json = jsonDecode(response.body) as Map<String, dynamic>;
      if (json['success'] == true) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('phone_verified', true);
        await prefs.setString('verified_user_id', _currentUserId);
        await prefs.setString('verified_phone', _currentPhone);
        AppLog.event('verify_ok', {'user': _currentUserId});
        // Снимаем возможную прежнюю отписку и сразу перерегистрируем FCM-токен
        // на сервере — теперь с user_id. Иначе строка токена осталась бы без
        // владельца до перезапуска приложения, и первые пуши ушли бы в SMS
        // (сервер не нашёл бы токен). Если пользователь раньше отписывался,
        // токен на устройстве был удалён — allowPush() запросит новый.
        //
        // Ждём результата, но не дольше 10 с: обычно токен приходит за 1–2 с, и
        // тогда сервер (fcm-token.php, ветка liveBefore === 0) сразу включает
        // клиенту push-канал в 1С. Не дождались — экран всё равно закрываем:
        // привязка уже состоялась, регистрация дойдёт в фоне, а до её успеха 1С
        // держит клиента на SMS, так что сообщения не теряются.
        await PushService.allowPush(justBound: true)
            .timeout(const Duration(seconds: 10), onTimeout: () => false);
        if (mounted) Navigator.of(context).pop(true);
      } else {
        AppLog.event('verify_fail', {'msg': json['message']});
        setState(() {
          _statusText = json['message'] as String? ?? 'Ошибка сервера';
          _busy = false;
        });
      }
    } catch (e) {
      setState(() {
        _statusText = 'Ошибка сети: $e';
        _busy = false;
      });
    }
  }

  void _skipVerification() {
    setState(() => _busy = false);
    // Форму открыли из подключённого состояния — экран не закрываем: привязка
    // никуда не делась, человек просто ошибся номером. Пусть прочитает причину
    // и попробует ещё раз или нажмёт «Отмена».
    if (_showRebind) return;
    Future.delayed(const Duration(milliseconds: 2500), () {
      if (mounted) Navigator.of(context).pop(true);
    });
  }

  /// «Привязать номер заново» — показать форму, не трогая префы. Нужна, когда
  /// экран говорит «подключено», а сообщения приходят по SMS: подтверждение
  /// номера идёт в `binddevice`, а тот снимает на сервере `disabled_at` и зовёт
  /// 1С setpush(Oper=1). Тем же путём меняют номер на этом устройстве.
  void _onRebind() {
    _phoneController.clear();
    _codeController.clear();
    setState(() {
      _showRebind = true;
      _showCodeStep = false;
      _statusText =
          'Подтвердите номер заново — это вернёт push-уведомления, '
          'даже если сообщения уже ушли на SMS. Можно указать и другой номер.';
    });
  }

  Future<void> _onDisconnect() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Отписаться от персональных пушей?'),
        content: const Text(
          'Сообщения ломбарда и коды подтверждения будут приходить по SMS. '
          'Снова подключить персональные пуши можно в любой момент — '
          'достаточно подтвердить номер телефона.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Отписаться'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _performDisconnect();
  }

  /// Отписка. Локальное состояние снимаем ВСЕГДА — что бы ни ответил сервер.
  ///
  /// Раньше первым шагом дёргался `1c.php?action=setpush {operation:0}`, и его
  /// неуспех обрывал всю процедуру. Но у 1С этот вызов не идемпотентен: если
  /// push-канал уже переведён на SMS — а это делает сам сервер, когда у клиента
  /// не осталось живых токенов (`fcmMaybeDisablePushIn1C` в `_fcm_tokens.php`
  /// шлёт 1С setpush(Oper=0)) — то 1С отвечает «Статус PUSH у этого
  /// КонтрАгента уже снят», то есть `success:false`. Экран показывал эту
  /// строку, оставлял «✅ подключены» и НЕ снимал ни токен, ни локальный флаг,
  /// а другой кнопки в подключённом состоянии не было. Человек оказывался в
  /// тупике: сообщения идут по SMS, отписаться нельзя, вернуться на пуши тоже.
  ///
  /// Вызов и не нужен: [PushService.unregisterToken] идёт в
  /// `fcm-token.php?action=delete`, а тот сам зовёт 1С setpush(Oper=0) с этим
  /// же `user_id`. Один путь вместо двух — и никакого дубля, который 1С
  /// встречает словами «уже снят».
  Future<void> _performDisconnect() async {
    setState(() {
      _busy = true;
      _statusText = 'Отписываем от персональных пушей...';
    });

    await PushService.unregisterToken();
    await _clearVerificationLocally();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Вы отписались от персональных пушей')),
      );
    }
  }

  Future<void> _clearVerificationLocally() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('phone_verified', false);
    await prefs.remove('verified_user_id');
    await prefs.remove('verified_phone');
    await prefs.remove('verified_phone_mask');

    _phoneController.clear();
    _codeController.clear();
    setState(() {
      _busy = false;
      _isVerified = false;
      _showCodeStep = false;
      _showRebind = false;
      _currentUserId = '';
      _currentPhone = '';
      _currentKod = '';
      _verifiedPhone = '';
      _statusText = 'Вы отписались от персональных пушей. Можно подключить снова или привязать другой номер.';
    });
  }

  Future<void> _openPush(PushItem item) async {
    if (!item.read) {
      await PushStorage.markRead(item.id);
      final history = await PushStorage.getAll();
      if (mounted) setState(() => _history = history);
    }

    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(item.title),
        // Ссылки внутри текста пуша кликабельны (в т.ч. вида `[слово](адрес)`).
        // Аналог formatTextWithClickableLinks() + LinkMovementMethod из
        // PhoneVerificationActivity.kt.
        content: SingleChildScrollView(
          child: LinkifiedText(
            item.body,
            onOpenLink: (url) => _openLink(ctx, url),
          ),
        ),
        actions: [
          if (item.link.startsWith('http'))
            TextButton(
              onPressed: () => _openLink(ctx, item.link),
              child: const Text('Открыть ссылку'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Закрыть'),
          ),
        ],
      ),
    );
  }

  /// Открывает ссылку из уведомления по общей политике: чужой домен и deep
  /// link — наружу, свой сайт — в основном WebView приложения. Для второго
  /// случая закрываем диалог и возвращаем адрес экрану-родителю: собственного
  /// WebView у этого экрана нет.
  void _openLink(BuildContext dialogCtx, String url) {
    if (url.isEmpty) return;
    if (linkTargetFor(url) == LinkTarget.inApp) {
      Navigator.pop(dialogCtx);
      Navigator.of(context).pop(url);
      return;
    }
    openExternalUrl(url);
  }

  String _formatTimestamp(int ts) {
    if (ts <= 0) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(ts);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(d.day)}.${two(d.month)}.${d.year} ${two(d.hour)}:${two(d.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    // Подписи над полями и статус-строка — цвет из темы, чтобы не сливались
    // с тёмным фоном (раньше был жёстко зашит Colors.black54).
    final labelStyle = TextStyle(
      fontSize: 14,
      fontWeight: FontWeight.w600,
      color: cs.onSurface,
    );

    return Scaffold(
      appBar: AppBar(
        title: const Text('Уведомления', overflow: TextOverflow.ellipsis),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const IosNotificationPermissionBanner(),
                    if (_statusText.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 16),
                        child: Text(
                          _statusText,
                          style: TextStyle(color: cs.onSurfaceVariant),
                        ),
                      ),
                    if (_isVerified && !_showRebind) ...[
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                          IosNotificationPermissions.isIOS
                              ? 'Номер подключён к персональным уведомлениям'
                              : '✅ Персональные push-уведомления подключены',
                          style: TextStyle(fontSize: 16, color: cs.onSurface),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(bottom: 20),
                        child: Text(
                          _verifiedPhone.isNotEmpty
                              ? 'На этом устройстве зарегистрирован номер $_verifiedPhone. '
                                    'Сообщения ломбарда и коды подтверждения приходят push-уведомлением.'
                              : 'Номер телефона зарегистрирован на этом устройстве. '
                                    'Сообщения ломбарда и коды подтверждения приходят push-уведомлением.',
                          style: TextStyle(
                            fontSize: 14,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                      // Запасной выход из подключённого состояния. Раньше здесь была
                      // ровно одна кнопка — «Отписаться», и когда сообщения де-факто
                      // уходили по SMS, вернуться на пуши было нечем.
                      _linkButton(cs, 'Привязать номер заново', _onRebind),
                      _linkButton(
                        cs,
                        'Отписаться от персональных пушей',
                        _onDisconnect,
                      ),
                    ] else if (!_showCodeStep) ...[
                      Text('Введите номер телефона:', style: labelStyle),
                      TextField(
                        controller: _phoneController,
                        keyboardType: TextInputType.phone,
                        autofillHints: const [AutofillHints.telephoneNumber],
                        inputFormatters: [PhoneMaskFormatter()],
                        decoration: const InputDecoration(
                          hintText: '+7 (999) 123-45-67',
                        ),
                      ),
                      const SizedBox(height: 8),
                      _privacyPolicyNotice(cs),
                      const SizedBox(height: 8),
                      SizedBox(
                        height: 52,
                        child: ElevatedButton(
                          onPressed: _busy ? null : _onGetCode,
                          child: const Text('Получить код'),
                        ),
                      ),
                      _skipOrCancelButton(),
                    ] else ...[
                      Text('Введите код из СМС:', style: labelStyle),
                      TextField(
                        controller: _codeController,
                        keyboardType: TextInputType.number,
                        // На iOS штатно подставляет код из SMS через QuickType — аналог
                        // SMS User Consent API, который на iOS недоступен.
                        autofillHints: const [AutofillHints.oneTimeCode],
                        decoration: const InputDecoration(hintText: '0000'),
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        height: 52,
                        child: ElevatedButton(
                          onPressed: _busy ? null : _onVerifyCode,
                          child: const Text('Подтвердить'),
                        ),
                      ),
                      _skipOrCancelButton(),
                    ],
                    Padding(
                      padding: const EdgeInsets.only(top: 16, bottom: 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              'История уведомлений:',
                              style: labelStyle,
                            ),
                          ),
                          // Появляется только когда есть что отмечать.
                          if (_unreadCount > 0)
                            TextButton(
                              onPressed: _markAllRead,
                              style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                ),
                                minimumSize: const Size(0, 36),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                textStyle: const TextStyle(fontSize: 13),
                              ),
                              child: Text('Отметить все ($_unreadCount)'),
                            ),
                        ],
                      ),
                    ),
                    _historyList(),
                  ],
                ),
              ),
            ),
    );
  }

  /// Требование AppGallery (правило 7.5): ссылка на политику должна быть явно
  /// видна прямо на форме входа/подтверждения номера, а не только в диалоге
  /// при первом запуске (LandingScreen).
  Widget _privacyPolicyNotice(ColorScheme cs) {
    return InkWell(
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => const MainWebViewScreen(initialUrl: privacyPolicyUrl),
        ),
      ),
      child: Text(
        'Отправляя номер, вы соглашаетесь с политикой конфиденциальности',
        style: TextStyle(
          fontSize: 12,
          color: cs.primary,
          decoration: TextDecoration.underline,
        ),
      ),
    );
  }

  /// Нижняя кнопка формы. Обычно это «Пропустить» — экран закрывается без
  /// привязки. Но если форму открыли из подключённого состояния
  /// («Привязать номер заново»), закрывать экран нечестно: пользователь
  /// передумал менять привязку, а не уходить с экрана — возвращаем прежний вид.
  Widget _skipOrCancelButton() => TextButton(
    onPressed: _showRebind
        ? () => setState(() {
            _showRebind = false;
            _showCodeStep = false;
            _statusText = '';
          })
        : () => Navigator.of(context).pop(false),
    child: Text(
      _showRebind ? 'Отмена' : 'Пропустить',
      style: const TextStyle(color: Colors.grey),
    ),
  );

  /// Второстепенное действие подключённого состояния — подчёркнутая ссылка,
  /// прижатая влево (как было у единственной кнопки «Отписаться»).
  Widget _linkButton(ColorScheme cs, String label, VoidCallback onPressed) =>
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton(
          onPressed: _busy ? null : onPressed,
          style: TextButton.styleFrom(
            foregroundColor: cs.onSurfaceVariant,
            padding: EdgeInsets.zero,
            minimumSize: const Size(0, 36),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            textStyle: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w400,
              decoration: TextDecoration.underline,
            ),
          ),
          child: Text(label),
        ),
      );

  int get _unreadCount => _history.where((e) => !e.read).length;

  /// «Отметить все прочитанными». После чистой установки inbox приносит всю
  /// накопленную историю разом, и открывать каждое уведомление, только чтобы
  /// снять точку с колокольчика, бессмысленно.
  Future<void> _markAllRead() async {
    final changed = await PushStorage.markAllRead();
    final history = await PushStorage.getAll();
    if (!mounted) return;
    setState(() => _history = history);
    if (changed > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Отмечено прочитанными: $changed')),
      );
    }
  }

  Widget _historyList() {
    if (_history.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Text(
          'Уведомлений пока нет',
          style: TextStyle(color: Colors.grey),
        ),
      );
    }

    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 320),
      child: ListView.separated(
        shrinkWrap: true,
        itemCount: _history.length,
        separatorBuilder: (_, __) => const Divider(height: 1),
        itemBuilder: (context, index) => _historyTile(_history[index]),
      ),
    );
  }

  /// Строка истории. Дата/время — ПОД текстом, а не в trailing: длинный
  /// заголовок теперь переносится максимум на 2 строки с многоточием и не
  /// расталкивает вёрстку (как это делала колонка в buildPushRow() Kotlin-версии).
  Widget _historyTile(PushItem item) {
    return InkWell(
      onTap: () => _openPush(item),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 4, right: 12),
              child: Icon(
                item.read ? Icons.circle_outlined : Icons.circle,
                size: 12,
                color: item.read
                    ? Colors.grey.shade300
                    : const Color(0xFFE53935),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: item.read
                          ? FontWeight.normal
                          : FontWeight.bold,
                    ),
                  ),
                  if (item.body.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        // В превью кликать негде — показываем текст без разметки.
                        stripLinkMarkup(item.body),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          color: Colors.grey.shade700,
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      _formatTimestamp(item.timestamp),
                      style: const TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
