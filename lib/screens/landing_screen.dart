import 'dart:async';

import 'package:flutter/material.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../services/analytics_service.dart';
import '../services/prefs.dart';
import '../services/push_service.dart';
import '../services/push_storage.dart';
import '../services/notification_permission.dart';
import '../utils/external_link.dart';
import '../utils/link_parser.dart';
import '../utils/privacy_policy.dart';
import '../widgets/push_dialog.dart';
import '../widgets/notification_permission_prompt.dart';
import 'calculator_screen.dart';
import 'main_webview_screen.dart';
import 'phone_verification_screen.dart';

/// Стартовый экран — аналог LandingActivity.kt.
class LandingScreen extends StatefulWidget {
  const LandingScreen({super.key});

  @override
  State<LandingScreen> createState() => _LandingScreenState();
}

class _LandingScreenState extends State<LandingScreen>
    with WidgetsBindingObserver {
  bool _firstFrameShown = false;
  bool _online = true;
  int _unreadCount = 0;
  late final StreamSubscription<List<ConnectivityResult>> _connSub;

  /// Версия для показа внизу экрана. Берётся из самой сборки, поэтому
  /// обновляется сама и не может разойтись с тем, что стоит у человека.
  String _appVersion = '';

  @override
  void initState() {
    super.initState();
    AnalyticsService.reportScreen('Landing');
    WidgetsBinding.instance.addObserver(this);
    _refresh();
    _loadVersion();
    _connSub = Connectivity().onConnectivityChanged.listen((_) => _refresh());
    PushService.pendingPush.addListener(_onPendingPushChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _firstFrameShown = true;
      unawaited(_showStartupNotices());
      // Тап по уведомлению мог выставить pendingPush ДО того, как этот
      // listener подписался (см. аналогичный комментарий в main.dart) —
      // проверяем текущее значение явно.
      _onPendingPushChanged();
    });
  }

  /// Диалог с текстом пуша показываем прямо на стартовом экране — не нужно
  /// ради этого открывать сайт в WebView. Сайт открывается, только если
  /// человек сам нажмёт «Понятно» или ссылку внутри текста (см. _openPushLink).
  void _onPendingPushChanged() {
    final push = PushService.pendingPush.value;
    if (push == null) return;
    _showPushDialog(push);
  }

  Future<void> _showPushDialog(PendingPush push) async {
    PushService.pendingPush.value = null;
    await PushStorage.markRead(push.id);
    _refresh();
    if (!mounted) return;
    await showPushDialog(context, push, onOpenLink: _openPushLink);
  }

  /// Свой сайт — открываем в WebView (новый маршрут, у Landing нет живого
  /// WebView-контроллера); чужой домен/deep link — наружу, как в MainWebViewScreen.
  Future<void> _openPushLink(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || url.isEmpty) return;
    if (linkTargetFor(url) == LinkTarget.inApp) {
      await _openWeb(url);
      return;
    }
    final opened = await openExternalUrl(url);
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось открыть ссылку: $url')),
      );
    }
  }

  static const _privacyNoticeShownKey = 'privacy_notice_shown';
  bool _startupNoticesInProgress = false;

  Future<void> _showStartupNotices() async {
    if (!_firstFrameShown || _startupNoticesInProgress || !mounted) return;
    if (IosNotificationPermissions.isIOS &&
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    if (ModalRoute.of(context)?.isCurrent == false) return;
    _startupNoticesInProgress = true;
    try {
      await _maybeShowPrivacyNotice();
      if (!mounted) return;
      await showIosNotificationPermissionPrompt(context);
    } finally {
      _startupNoticesInProgress = false;
    }
  }

  /// Требование AppGallery (правило 7.5): при первом запуске явно предложить
  /// ознакомиться с политикой конфиденциальности, а не прятать её в недрах
  /// приложения. Показываем один раз за всё время жизни приложения: флаг
  /// ставится после того, как диалог закрылся — неважно, кнопкой или системной
  /// «назад» (`showDialog` довершается в обоих случаях одинаково).
  Future<void> _maybeShowPrivacyNotice() async {
    final prefs = await Prefs.instance();
    if (prefs.getBool(_privacyNoticeShownKey) ?? false) return;
    if (!mounted) return;
    final openPolicy = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        // Дефолтный размер заголовка AlertDialog (24sp) не помещает слово
        // «конфиденциальности» на строке диалога — оно рвётся посередине.
        // Меньший размер укладывает его целиком.
        title: const Text(
          'Политика конфиденциальности',
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.w600),
        ),
        content: const Text(
          'Прежде чем пользоваться приложением, ознакомьтесь с политикой '
          'конфиденциальности: какие данные мы собираем (номер телефона, '
          'данные устройства, push-токен) и как их используем.',
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop(true);
            },
            child: const Text('Открыть политику'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Понятно'),
          ),
        ],
      ),
    );
    if (openPolicy == true && mounted) {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => const MainWebViewScreen(initialUrl: privacyPolicyUrl),
        ),
      );
    }
    await prefs.setBool(_privacyNoticeShownKey, true);
  }

  /// Номер сборки показываем рядом с именем версии: имя меняется реже
  /// (2.0.0 покрывало сборки 7, 8 и 9), и в поддержке по нему не понять, какая
  /// именно сборка у человека на руках.
  Future<void> _loadVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (!mounted) return;
      setState(
        () => _appVersion = 'Версия ${info.version} (${info.buildNumber})',
      );
    } catch (_) {
      // Не смогли прочитать — строку просто не показываем.
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    PushService.pendingPush.removeListener(_onPendingPushChanged);
    _connSub.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refresh();
      unawaited(_showStartupNotices());
    }
  }

  Future<void> _refresh() async {
    final results = await Connectivity().checkConnectivity();
    final online = !results.contains(ConnectivityResult.none);
    final items = await PushStorage.getAll();
    final unread = items.where((e) => !e.read).length;
    if (!mounted) return;
    setState(() {
      _online = online;
      _unreadCount = unread;
    });
  }

  /// Личный кабинет — онлайн-погашение займа.
  static const _cabinetUrl = 'https://lombard.center/onlajn-pogashenie/';

  Future<void> _openContent() => _openWeb(null);

  Future<void> _openCabinet() => _openWeb(_cabinetUrl);

  Future<void> _openWeb(String? url) async {
    final results = await Connectivity().checkConnectivity();
    final online = !results.contains(ConnectivityResult.none);
    if (online) {
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => MainWebViewScreen(initialUrl: url)),
      );
      _refresh();
    } else {
      _refresh();
    }
  }

  Future<void> _openVerification() async {
    await showIosNotificationPermissionPrompt(context, force: true);
    if (!mounted) return;
    // Если из истории уведомлений тапнули по ссылке на свой сайт, экран
    // возвращает её адрес — открываем в WebView, а не во внешнем браузере.
    final result = await Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => const PhoneVerificationScreen()));
    _refresh();
    if (result == true && mounted) {
      await showIosNotificationPermissionPrompt(context, force: true);
    }
    if (result is String && mounted) await _openWeb(result);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Column(
                children: [
                  const SizedBox(height: 24),
                  // Чёрно-белая иконка "весы" — та же, что и в push-уведомлениях
                  // (ic_stat_name.xml из оригинального NativePushService.kt),
                  // цвет подстраивается под тему (чёрный на светлой, белый на тёмной).
                  SvgPicture.asset(
                    'assets/images/ic_scales.svg',
                    width: 140,
                    height: 140,
                    colorFilter: ColorFilter.mode(
                      Theme.of(context).colorScheme.onSurface,
                      BlendMode.srcIn,
                    ),
                  ),
                  const SizedBox(height: 24),
                  const Text('Ломбард', style: TextStyle(fontSize: 26)),
                  Padding(
                    padding: const EdgeInsets.only(top: 8, bottom: 32),
                    child: Text(
                      'Ваш личный финансовый помощник',
                      style: TextStyle(
                        fontSize: 14,
                        color: Colors.grey.shade600,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ),
                  if (!_online)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 16),
                      child: Text(
                        'Нет подключения к интернету. Доступны калькулятор и уведомления.',
                        style: TextStyle(
                          fontSize: 13,
                          color: Color(0xFFF57C00),
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  LayoutBuilder(
                    builder: (context, menu) {
                      const gap = 12.0;
                      final itemWidth = menu.maxWidth >= 552
                          ? (menu.maxWidth - gap) / 2
                          : menu.maxWidth;
                      final actions = [
                        if (_online) ...[
                          _actionButton('Наши услуги', _openContent),
                          _actionButton('Личный кабинет', _openCabinet),
                        ],
                        _actionButton(
                          'Калькулятор займа',
                          () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const CalculatorScreen(),
                            ),
                          ),
                        ),
                        Stack(
                          clipBehavior: Clip.none,
                          children: [
                            _actionButton('Уведомления', _openVerification),
                            if (_unreadCount > 0)
                              Positioned(
                                top: -4,
                                right: -4,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.red,
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                    '$_unreadCount',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 11,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ];
                      return Wrap(
                        spacing: gap,
                        runSpacing: gap,
                        children: [
                          for (final action in actions)
                            SizedBox(width: itemWidth, child: action),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 24),
                  Text(
                    'lombard.center',
                    style: TextStyle(fontSize: 12, color: Colors.grey.shade400),
                  ),
                  if (_appVersion.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Text(
                        _appVersion,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.4,
                          // Тот же красный, что у точки непрочитанного уведомления
                          // выше, — палитра остаётся единой. На тёмной теме берём
                          // более светлый оттенок: насыщенный красный на чёрном
                          // фоне читается плохо.
                          color: Theme.of(context).brightness == Brightness.dark
                              ? const Color(0xFFEF5350)
                              : const Color(0xFFE53935),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _actionButton(String text, VoidCallback onPressed) {
    return SizedBox(
      width: double.infinity,
      height: 52,
      child: ElevatedButton(
        onPressed: onPressed,
        child: Text(text, style: const TextStyle(fontSize: 16)),
      ),
    );
  }
}
