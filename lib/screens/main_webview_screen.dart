import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../services/analytics_service.dart';
import '../services/app_log.dart';
import '../services/push_service.dart';
import '../services/push_storage.dart';
import '../utils/external_link.dart';
import '../utils/link_parser.dart';
import '../widgets/push_dialog.dart';
import 'pdf_document_screen.dart';
import 'phone_verification_screen.dart';

/// Полноэкранный WebView сайта lombard.center — аналог MainActivity.kt.
class MainWebViewScreen extends StatefulWidget {
  const MainWebViewScreen({super.key, this.initialUrl});

  /// Стартовый адрес. null → главная lombard.center (кнопка «Наши услуги»).
  /// Задаётся, например, кнопкой «Личный кабинет».
  final String? initialUrl;

  /// true, пока этот экран смонтирован — по нему main.dart решает, нужно ли
  /// открывать новый экран поверх текущего при тапе по уведомлению, или он
  /// уже открыт и сам подхватит пуш через свой listener (см. showPendingPushDialog).
  static bool isOpen = false;

  @override
  State<MainWebViewScreen> createState() => _MainWebViewScreenState();
}

class _MainWebViewScreenState extends State<MainWebViewScreen> {
  static const _pageLoadIdleTimeout = Duration(seconds: 15);
  static const _homeUrl = 'https://lombard.center/';

  /// https-хосты, которые ОБЯЗАНЫ открываться нативным приложением/системным
  /// браузером, а не рендериться в WebView.
  /// - СБП/банки: иначе оплата «зависает»/«невозможна». `qr.nspk.ru` —
  ///   универсальная ссылка СБП; она через app links должна отдать управление
  ///   приложению банка (Ozon Банк, Сбер, Т-Банк и т.д.).
  /// - RuStore/Google Play: страницы стора внутри встроенного WebView либо
  ///   зависают, либо ведут себя нестабильно (тяжёлый JS, антибот-проверки на
  ///   нестандартный UA) — снаружи, в системном браузере/приложении стора,
  ///   грузятся штатно.
  bool _isExternalHandoff(Uri uri) {
    final h = uri.host.toLowerCase();
    if (h == 'nspk.ru' || h.endsWith('.nspk.ru')) return true; // СБП
    if (h == 'sbp.ru' || h.endsWith('.sbp.ru')) return true;
    // Ozon: во время оплаты редирект уходит на finance.ozon.ru / ozon.ru —
    // это переход в приложение Ozon Банка, не контент нашего сайта.
    if (h == 'finance.ozon.ru' || h == 'ozon.ru' || h == 'www.ozon.ru') {
      return true;
    }
    if (h == 'play.google.com') return true;
    if (h == 'rustore.ru' || h == 'www.rustore.ru') return true;
    return false;
  }

  late final WebViewController _controller;
  late final StreamSubscription<List<ConnectivityResult>> _connSub;

  bool _loading = true;
  bool _loadStalled = false;
  int _loadProgress = 0;
  bool _autoRetried = false;
  late Uri? _loadingUrl = Uri.tryParse(widget.initialUrl ?? _homeUrl);
  bool _pageFailed = false;
  bool _hasUnread = false;
  bool _showingPdf = false;
  bool _documentRouteOpen = false;
  Timer? _loadTimeoutTimer;
  final _pageLoadTime = Stopwatch();
  static int _nextViewId = 0;
  final int _viewId = ++_nextViewId;

  void _logWebView(String event, [Map<String, Object?> details = const {}]) {
    unawaited(AppLog.event('webview_$event', {'view': _viewId, ...details}));
  }

  @override
  void initState() {
    super.initState();
    AnalyticsService.reportScreen('MainWebView');
    MainWebViewScreen.isOpen = true;
    _logWebView('opened');
    PushService.pendingPush.addListener(_onPendingPushChanged);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _onPendingPushChanged(),
    );

    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.white)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (url) {
            if (!mounted) return;
            _loadingUrl = Uri.tryParse(url);
            _beginPageLoad();
            _logWebView('page_started');
            _showingPdf =
                defaultTargetPlatform == TargetPlatform.iOS &&
                _isPdf(Uri.tryParse(url));
            if (_showingPdf) return;
            // 1) Синхронная замена addJavascriptInterface("Android", isApp()) —
            //    JavaScriptChannel в webview_flutter асинхронный (postMessage),
            //    поэтому сайту отдаём обычный синхронный метод через инъекцию JS.
            // 2) window.open(url) → навигация в текущем окне: платёжные виджеты
            //    часто открывают ссылку банка/СБП через window.open, а WebView
            //    без обработчика новых окон её молча теряет → «оплата невозможна».
            //    После подмены переход проходит через onNavigationRequest и
            //    отдаётся приложению банка.
            unawaited(
              _controller
                  .runJavaScript(
                    'window.Android = window.Android || {};'
                    'window.Android.isApp = function() { return true; };'
                    // Отличает новое Flutter-приложение от старого Kotlin: у того
                    // это нативный мост без такого флага, а не JS-инъекция, поэтому
                    // сайт может показывать баннер «обновите приложение» по
                    // умолчанию всем и прятать только при isFlutterApp === true.
                    'window.Android.isFlutterApp = function() { return true; };'
                    '(function(){var o=window.open;window.open=function(u){'
                    'if(u){try{window.location.href=String(u);}catch(e){}return null;}'
                    'return o?o.apply(window,arguments):null;};})();',
                  )
                  .catchError((Object error) {
                    _logWebView('bridge_fail', {
                      'type': error.runtimeType.toString(),
                    });
                  }),
            );
          },
          onProgress: _onLoadProgress,
          onPageFinished: (url) {
            _loadTimeoutTimer?.cancel();
            if (!mounted) return;
            // _pageFailed НЕ сбрасываем здесь: onPageStarted уже сделал это в начале
            // текущей загрузки. Если между onPageStarted и onPageFinished успел
            // сработать onWebResourceError (Android WebView после ошибки всё равно
            // вызывает onPageFinished для своей внутренней страницы ошибки) —
            // заглушка должна остаться на экране, а не гаситься этим "успешным" finish.
            _pageLoadTime.stop();
            if (!_pageFailed) {
              _logWebView('page_finished', {
                'ms': _pageLoadTime.elapsedMilliseconds,
              });
            }
            setState(() {
              _loading = false;
              _loadStalled = false;
              if (!_pageFailed) _autoRetried = false;
            });
            _onPendingPushChanged();
            if (defaultTargetPlatform != TargetPlatform.iOS) {
              unawaited(_checkPageNotBlank());
            }
          },
          onWebResourceError: (error) {
            if (!mounted) return;
            if (defaultTargetPlatform == TargetPlatform.iOS &&
                error.errorCode == -999) {
              return; // WebKit cancelled a navigation in favor of another.
            }
            if (error.isForMainFrame ?? true) {
              _logWebView('load_error', {
                'code': error.errorCode,
                'type': error.errorType?.name,
                'ms': _pageLoadTime.elapsedMilliseconds,
              });
              _showOfflinePlaceholder();
            }
          },
          onNavigationRequest: _handleNavigation,
        ),
      )
      ..loadRequest(Uri.parse(widget.initialUrl ?? _homeUrl));

    _beginPageLoad();
    _refreshBadge();
    _connSub = Connectivity().onConnectivityChanged.listen((results) {
      final online = !results.contains(ConnectivityResult.none);
      if (!mounted) return;
      if (!online) {
        _showOfflinePlaceholder();
      } else if (_pageFailed) {
        _reload();
      }
    });
  }

  @override
  void dispose() {
    _logWebView('closed');
    MainWebViewScreen.isOpen = false;
    PushService.pendingPush.removeListener(_onPendingPushChanged);
    _loadTimeoutTimer?.cancel();
    _connSub.cancel();
    super.dispose();
  }

  static bool _isPdf(Uri? uri) =>
      uri != null &&
      (uri.scheme == 'https' || uri.scheme == 'http') &&
      uri.path.toLowerCase().endsWith('.pdf');

  Future<NavigationDecision> _handleNavigation(
    NavigationRequest request,
  ) async {
    final uri = Uri.tryParse(request.url);
    if (uri == null) return NavigationDecision.navigate;

    if (request.isMainFrame && _isPdf(uri)) {
      _logWebView('pdf_requested');
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        if (uri.scheme == 'https' &&
            uri.host == 'lombard.center' &&
            uri.path.startsWith('/assets/docs/')) {
          unawaited(_openDocument(uri));
          return NavigationDecision.prevent;
        }
        return NavigationDecision.navigate;
      }
      unawaited(
        _controller
            .loadRequest(
              Uri.https('docs.google.com', '/gview', {
                'embedded': 'true',
                'url': uri.toString(),
              }),
            )
            .catchError((Object error) {
              _showOfflinePlaceholder();
            }),
      );
      return NavigationDecision.prevent;
    }

    switch (uri.scheme) {
      case 'https':
      case 'http':
        if (request.isMainFrame && _isExternalHandoff(uri)) {
          final host = uri.host.toLowerCase();
          final store =
              host == 'play.google.com' ||
              host == 'rustore.ru' ||
              host == 'www.rustore.ru';
          await _openExternally(
            uri,
            failMessage: store
                ? 'Не удалось открыть магазин приложений.'
                : _bankFailMessage,
          );
          return NavigationDecision.prevent;
        }
        return NavigationDecision.navigate;
      case '':
      case 'about':
      case 'blob':
      case 'data':
      case 'javascript':
        return NavigationDecision.navigate;
    }

    final bank = RegExp(
      r'^(?:bank[0-9]+|sberbankonline|sbol|tinkoffbank|ozonbank|sbp)$',
    ).hasMatch(uri.scheme);
    if (request.isMainFrame || bank) {
      await _openExternally(
        uri,
        failMessage: bank ? _bankFailMessage : 'Не удалось открыть ссылку.',
      );
    }
    return NavigationDecision.prevent;
  }

  Future<void> _openDocument(Uri uri) async {
    if (!mounted || _documentRouteOpen) return;
    _documentRouteOpen = true;
    try {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => PdfDocumentScreen(url: uri)),
      );
    } finally {
      _documentRouteOpen = false;
    }
  }

  static const _bankFailMessage =
      'Не удалось открыть приложение банка. Установите приложение банка '
      '(Ozon Банк, Сбербанк, Т-Банк …) и повторите оплату.';

  Future<void> _openExternally(Uri uri, {required String failMessage}) async {
    if (!mounted) return;
    var opened = false;
    try {
      opened = await openExternalUrl(uri.toString());
    } catch (_) {
      opened = false;
    }
    if (opened || !mounted) return;
    _logWebView('external_open_fail');
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(failMessage),
        duration: const Duration(seconds: 5),
      ),
    );
  }

  /// Единая точка открытия ссылок из уведомлений (текст пуша, кнопка «Понятно»,
  /// ссылка из истории). Свой сайт остаётся внутри приложения, чужой домен и
  /// deep link (`rustore://`, `market://`, `tel:`) уходят в ОС — иначе, например,
  /// RuStore откроется веб-страницей в WebView вместо самого магазина.
  Future<void> _openPushLink(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || url.isEmpty) return;
    if (linkTargetFor(url) == LinkTarget.inApp) {
      _controller.loadRequest(uri);
      return;
    }
    await _openExternally(uri, failMessage: 'Не удалось открыть ссылку: $url');
  }

  /// Аналог showPendingPushDialog() — как только страница догрузилась и есть
  /// пуш, по которому тапнули (сейчас или ранее), показываем диалог.
  void _onPendingPushChanged() {
    final push = PushService.pendingPush.value;
    if (push == null || _loading) return;
    _showPushDialog(push);
  }

  Future<void> _showPushDialog(PendingPush push) async {
    PushService.pendingPush.value = null;
    await PushStorage.markRead(push.id);
    _refreshBadge();
    if (!mounted) return;
    // Ссылки в тексте пуша и кнопка «Понятно» открываются через _openPushLink:
    // свой сайт — в этом же WebView, чужой домен — наружу.
    await showPushDialog(context, push, onOpenLink: _openPushLink);
  }

  void _beginPageLoad() {
    _pageLoadTime
      ..reset()
      ..start();
    setState(() {
      _pageFailed = false;
      _loading = true;
      _loadStalled = false;
      _loadProgress = 0;
    });
    _watchLoadProgress();
  }

  void _onLoadProgress(int progress) {
    if (!mounted || !_loading || _pageFailed || progress <= _loadProgress) {
      return;
    }
    setState(() {
      _loadProgress = progress;
      _loadStalled = false;
    });
    _watchLoadProgress();
  }

  void _watchLoadProgress() {
    _loadTimeoutTimer?.cancel();
    if (_loadProgress >= 100) return;
    _loadTimeoutTimer = Timer(_pageLoadIdleTimeout, () {
      if (!mounted || !_loading || _pageFailed) return;
      _logWebView('load_stalled', {
        'ms': _pageLoadTime.elapsedMilliseconds,
        'progress': _loadProgress,
      });
      final url = _loadingUrl;
      if (_loadProgress == 0 &&
          !_autoRetried &&
          url != null &&
          _canAutoRetry(url)) {
        _autoRetried = true;
        _logWebView('auto_retry');
        _beginPageLoad();
        unawaited(
          _controller.loadRequest(url).catchError((Object error) {
            _showOfflinePlaceholder();
          }),
        );
        return;
      }
      // A slow request may still finish. Keep the page visible and clickable.
      setState(() => _loadStalled = true);
    });
  }

  // Replay only public pages as a fresh GET. Account and payment flows may
  // have pending form data or one-time links.
  bool _canAutoRetry(Uri url) {
    if (url.scheme != 'https' || url.hasQuery) return false;
    final path = url.path.isEmpty ? '/' : url.path;
    if (url.host == 'shop.lombard.center') return path == '/';
    return url.host == 'lombard.center' &&
        const {
          '/',
          '/about-company/',
          '/branch-addresses/',
          '/novosti-komanii/',
        }.contains(path);
  }

  /// Ловит случай, когда WebView сам не увидел ошибки (`onPageFinished`
  /// отработал штатно), а страница сайта фактически ничего не отрисовала —
  /// например, из-за JS-исключения на самой странице (гонка с впрыском
  /// `window.Android` в onPageStarted на некоторых движках WebView). Без этой
  /// проверки такой случай выглядит для пользователя как голый белый экран,
  /// а не как понятная заглушка «не удалось загрузить».
  Future<void> _checkPageNotBlank() async {
    // Даём странице время дорисовать асинхронный контент, прежде чем судить
    // о ней как о пустой.
    await Future.delayed(const Duration(milliseconds: 700));
    if (!mounted || _pageFailed) return;
    try {
      final result = await _controller.runJavaScriptReturningResult(
        '(function(){try{var b=document.body;if(!b)return 0;'
        'return b.innerHTML.replace(/\\s+/g,"").length;}catch(e){return -1;}})()',
      );
      final length = int.tryParse(result.toString()) ?? -1;
      // -1 — не смогли проверить (ошибка выполнения JS), считаем страницу ОК.
      // Небольшой порог вместо строгого 0 — у части реальных страниц в body
      // остаются пустые обёртки/комментарии на десяток символов.
      if (length >= 0 && length < 30) {
        _showOfflinePlaceholder();
      }
    } catch (_) {
      // не смогли проверить — не считаем это ошибкой загрузки
    }
  }

  void _showOfflinePlaceholder() {
    _loadTimeoutTimer?.cancel();
    _pageLoadTime.stop();
    if (!mounted) return;
    setState(() {
      _pageFailed = true;
      _loading = false;
      _loadStalled = false;
    });
  }

  void _reload() {
    _autoRetried = false;
    _logWebView('retry');
    _beginPageLoad();
    unawaited(
      _controller.reload().catchError((Object error) {
        _showOfflinePlaceholder();
      }),
    );
  }

  Future<void> _refreshBadge() async {
    final unread = await PushStorage.hasUnread();
    if (!mounted) return;
    setState(() => _hasUnread = unread);
  }

  Future<void> _openVerification() async {
    // Экран уведомлений возвращает ссылку, если из истории тапнули по ссылке
    // на свой сайт: показывать её нужно здесь, в основном WebView.
    final result = await Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => const PhoneVerificationScreen()));
    _refreshBadge();
    if (result is String && mounted) await _openPushLink(result);
  }

  Future<void> _goBack() async {
    final canGoBack = await _controller.canGoBack();
    if (!mounted) return;
    if (canGoBack) {
      await _controller.goBack();
    } else {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (!didPop) await _goBack();
      },
      child: Scaffold(
        appBar: _showingPdf
            ? AppBar(
                title: const Text('Документ'),
                leading: BackButton(onPressed: _goBack),
              )
            : null,
        body: SafeArea(
          child: Stack(
            children: [
              WebViewWidget(controller: _controller),
              if (_loading && !_loadStalled && _loadProgress < 100)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                    child: LinearProgressIndicator(
                      value: _loadProgress == 0 ? null : _loadProgress / 100,
                    ),
                  ),
                ),
              if (_loadStalled)
                Positioned(
                  top: 8,
                  right: 8,
                  child: Material(
                    elevation: 2,
                    borderRadius: BorderRadius.circular(24),
                    child: TextButton(
                      onPressed: _reload,
                      child: const Text('Повторить загрузку'),
                    ),
                  ),
                ),
              if (_pageFailed) _offlineOverlay(),
              Positioned(bottom: 16, left: 16, child: _homeButton()),
              Positioned(bottom: 16, right: 16, child: _notificationsButton()),
            ],
          ),
        ),
      ),
    );
  }

  /// Возврат на стартовый экран из любой глубины. Кнопка «назад» здесь ведёт
  /// по истории сайта (см. PopScope выше), и, уйдя вглубь lombard.center,
  /// выбраться на главную можно было только многократными нажатиями. С
  /// подписью, а не одной иконкой: «домик» без текста читается не всеми.
  ///
  /// `popUntil(isFirst)` снимает все экраны над лендингом сразу — в том числе
  /// «Уведомления», если их открыли поверх WebView.
  Widget _homeButton() {
    return Material(
      color: Theme.of(context).colorScheme.surface,
      elevation: 4,
      borderRadius: BorderRadius.circular(24),
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: () {
          _logWebView('home_requested');
          Navigator.of(context).popUntil((route) => route.isFirst);
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.home_outlined,
                size: 20,
                color: Theme.of(context).colorScheme.onSurface,
              ),
              const SizedBox(width: 6),
              Text(
                'На главную',
                style: TextStyle(
                  fontSize: 14,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Кнопка открытия истории уведомлений — внизу экрана (аналог кнопки
  /// "Уведомления" на LandingActivity.kt), а не сверху, как временная иконка
  /// verifyIcon в оригинальном MainActivity.kt.
  Widget _notificationsButton() {
    final color = _hasUnread
        ? const Color(0xFFE53935)
        : const Color(0xFF555555);
    return Material(
      color: Theme.of(context).colorScheme.surface,
      shape: const CircleBorder(),
      elevation: 4,
      child: IconButton(
        icon: Icon(Icons.mail_outline, color: color),
        onPressed: _openVerification,
      ),
    );
  }

  Widget _offlineOverlay() {
    return Container(
      color: Theme.of(context).colorScheme.surface,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline, size: 72, color: Colors.grey),
            const SizedBox(height: 24),
            const Text(
              'Не удалось загрузить страницу',
              style: TextStyle(fontSize: 18),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.only(bottom: 32),
              child: Text(
                'Проверьте подключение к интернету и попробуйте снова',
                style: TextStyle(fontSize: 14, color: Colors.grey.shade600),
                textAlign: TextAlign.center,
              ),
            ),
            SizedBox(
              width: double.infinity,
              height: 52,
              child: ElevatedButton(
                onPressed: _reload,
                child: const Text(
                  'Повторить загрузку',
                  style: TextStyle(fontSize: 16),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
