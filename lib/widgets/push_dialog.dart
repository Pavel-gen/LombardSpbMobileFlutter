import 'package:flutter/material.dart';

import '../services/push_service.dart';
import 'linkified_text.dart';

/// Диалог с текстом пуша — общий для экранов, которые могут его показать
/// (стартовый экран и открытый WebView). «Понятно» — просто закрыть диалог и
/// остаться на текущем экране; сайт открывается, только если человек сам
/// тапнет по ссылке внутри текста — через [onOpenLink] (у каждого экрана свой
/// способ её открыть: WebView-контроллер уже на экране или новый маршрут).
Future<void> showPushDialog(
  BuildContext context,
  PendingPush push, {
  required void Function(String url) onOpenLink,
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(push.title),
      content: SingleChildScrollView(
        child: LinkifiedText(
          push.body,
          onOpenLink: (url) {
            Navigator.pop(ctx);
            onOpenLink(url);
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Понятно'),
        ),
      ],
    ),
  );
}
