import 'package:flutter/material.dart';

import '../services/update_logic.dart';
import '../services/update_service.dart';

/// Диалог «доступно обновление».
///
/// Обычное обновление закрывается кнопкой «Позже», системной кнопкой «назад» и
/// тапом мимо. Обязательное ([UpdateAction.force]) не закрывается ничем: у него
/// нет «Позже», `PopScope` глушит кнопку «назад», а `barrierDismissible: false`
/// (см. [showUpdateDialog]) — тап по фону. Пользователь либо уходит в магазин,
/// либо сворачивает приложение; при следующем открытии диалог будет снова,
/// потому что решение берётся из кэша манифеста и работает без сети.
class UpdateDialog extends StatefulWidget {
  final UpdatePrompt prompt;

  const UpdateDialog({super.key, required this.prompt});

  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  bool _opening = false;
  bool _popped = false;
  String? _error;

  bool get _isForce => widget.prompt.action == UpdateAction.force;

  @override
  void initState() {
    super.initState();
    UpdateService.pending.addListener(_onPendingChanged);
  }

  @override
  void dispose() {
    UpdateService.pending.removeListener(_onPendingChanged);
    super.dispose();
  }

  /// [UpdateService] снял `pending` — обновляться больше не нужно. Для
  /// обязательного обновления это единственный способ закрыть диалог: сам
  /// пользователь этого сделать не может, и без такой реакции ошибочно
  /// выставленный на сервере `force` запирал бы людей до переустановки.
  void _onPendingChanged() {
    if (UpdateService.pending.value == null) _close();
  }

  /// Единственная точка закрытия — иначе «Позже» и слушатель `pending`
  /// popнули бы дважды и сняли заодно экран под диалогом.
  void _close() {
    if (_popped || !mounted) return;
    _popped = true;
    Navigator.of(context).pop();
  }

  Future<void> _onUpdate() async {
    setState(() {
      _opening = true;
      _error = null;
    });
    final ok = await UpdateService.openStore(widget.prompt);
    if (!mounted) return;
    if (ok) {
      // Обязательное обновление держим на экране: пользователь вернётся из
      // магазина в это же приложение, и если он ничего не установил, диалог
      // должен встретить его снова.
      if (!_isForce) {
        UpdateService.pending.value = null;   // слушатель закроет диалог
      } else {
        setState(() => _opening = false);
      }
      return;
    }
    setState(() {
      _opening = false;
      _error = 'Не удалось открыть магазин приложений. '
          'Обновите «Ломбард» вручную через Google Play или RuStore.';
    });
  }

  void _onLater() {
    UpdateService.snooze(widget.prompt.manifest);   // снимает pending → _close()
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.prompt.manifest;
    final cs = Theme.of(context).colorScheme;

    return PopScope(
      canPop: !_isForce,
      child: AlertDialog(
        title: Text(_isForce ? 'Требуется обновление' : m.title),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (m.message.isNotEmpty) Text(m.message),
              if (_isForce)
                Padding(
                  padding: EdgeInsets.only(top: m.message.isEmpty ? 0 : 12),
                  child: const Text(
                    'Эта версия приложения больше не поддерживается. '
                    'Чтобы продолжить, установите обновление.',
                  ),
                ),
              if (m.latestVersion.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    'Новая версия: ${m.latestVersion}',
                    style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
                  ),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(_error!, style: TextStyle(fontSize: 13, color: cs.error)),
                ),
            ],
          ),
        ),
        actions: [
          if (!_isForce)
            TextButton(
              onPressed: _opening ? null : _onLater,
              child: const Text('Позже'),
            ),
          TextButton(
            onPressed: _opening ? null : _onUpdate,
            child: Text(_opening ? 'Открываем…' : 'Обновить'),
          ),
        ],
      ),
    );
  }
}

/// Показывает [UpdateDialog] и по закрытии снимает [UpdateService.pending],
/// чтобы следующая проверка могла показать диалог снова.
Future<void> showUpdateDialog(BuildContext context, UpdatePrompt prompt) async {
  await showDialog<void>(
    context: context,
    barrierDismissible: prompt.action != UpdateAction.force,
    builder: (_) => UpdateDialog(prompt: prompt),
  );
  if (UpdateService.pending.value == prompt) {
    UpdateService.pending.value = null;
  }
}
