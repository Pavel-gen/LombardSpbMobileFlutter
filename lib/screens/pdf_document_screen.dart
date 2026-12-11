import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../services/app_log.dart';

/// Downloads public PDFs to disk before handing the local file to WebKit.
class PdfDocumentScreen extends StatefulWidget {
  const PdfDocumentScreen({super.key, required this.url});

  final Uri url;

  @override
  State<PdfDocumentScreen> createState() => _PdfDocumentScreenState();
}

class _PdfDocumentScreenState extends State<PdfDocumentScreen> {
  static const _idleTimeout = Duration(seconds: 45);

  HttpClient? _client;
  Directory? _fileDirectory;
  WebViewController? _viewer;
  String? _error;
  int _received = 0;
  int? _total;
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _viewer = null;
      _error = null;
      _opening = false;
      _received = 0;
      _total = null;
    });
    final client = HttpClient()..connectionTimeout = _idleTimeout;
    _client = client;
    final elapsed = Stopwatch()..start();
    Directory? directory;
    int? status;
    var received = 0;
    var lastUpdate = 0;
    var phase = 'download';
    unawaited(AppLog.event('pdf_download_started'));

    try {
      final request = await client.getUrl(widget.url).timeout(_idleTimeout);
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final response = await request.close().timeout(_idleTimeout);
      status = response.statusCode;
      if (status != HttpStatus.ok ||
          response.headers.contentType?.mimeType != 'application/pdf') {
        throw const FormatException('Unexpected PDF response');
      }

      final total = response.contentLength > 0 ? response.contentLength : null;
      directory = await Directory.systemTemp.createTemp('lombard_pdf_');
      if (!mounted) return;
      setState(() => _total = total);
      final file = File(
        '${directory.path}${Platform.pathSeparator}document.pdf',
      );
      final sink = file.openWrite();
      try {
        await sink.addStream(
          response.timeout(_idleTimeout).map((chunk) {
            received += chunk.length;
            final now = elapsed.elapsedMilliseconds;
            if (mounted && now - lastUpdate >= 200) {
              lastUpdate = now;
              setState(() => _received = received);
            }
            return chunk;
          }),
        );
      } finally {
        await sink.close();
      }
      if (!mounted) return;
      if (received == 0 || (total != null && received != total)) {
        throw const FormatException('Incomplete PDF response');
      }

      unawaited(
        AppLog.event('pdf_download_finished', {
          'bytes': received,
          'ms': elapsed.elapsedMilliseconds,
        }),
      );
      phase = 'render';
      final localFile = File(await file.resolveSymbolicLinks());
      if (!mounted) return;
      final controller = WebViewController();
      await controller.setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) =>
              Uri.tryParse(request.url) == localFile.uri
              ? NavigationDecision.navigate
              : NavigationDecision.prevent,
          onPageFinished: (_) {
            if (!mounted || _viewer != controller || !_opening) return;
            setState(() => _opening = false);
            unawaited(AppLog.event('pdf_preview_opened'));
          },
          onWebResourceError: (error) {
            if (!mounted ||
                _viewer != controller ||
                error.isForMainFrame == false) {
              return;
            }
            _showFailure('Не удалось открыть документ.');
            unawaited(
              AppLog.event('pdf_render_error', {
                'code': error.errorCode,
                'type': error.errorType?.name,
              }),
            );
          },
        ),
      );
      if (!mounted) return;
      final previous = _fileDirectory;
      _fileDirectory = directory;
      directory = null;
      if (previous != null) unawaited(_delete(previous));
      setState(() {
        _viewer = controller;
        _opening = true;
      });
      await controller.loadFile(localFile.path);
    } catch (error) {
      if (!mounted) return;
      _showFailure(
        error is TimeoutException
            ? 'Загрузка остановилась. Проверьте подключение и повторите.'
            : 'Не удалось открыть документ.',
      );
      unawaited(
        AppLog.event('pdf_${phase}_error', {
          'type': error.runtimeType.toString(),
          'status': status,
          'bytes': received,
          'ms': elapsed.elapsedMilliseconds,
        }),
      );
    } finally {
      client.close(force: true);
      if (identical(_client, client)) _client = null;
      if (directory != null) await _delete(directory);
    }
  }

  void _showFailure(String message) {
    setState(() {
      _error = message;
      _viewer = null;
      _opening = false;
    });
  }

  Future<void> _delete(Directory directory) async {
    try {
      await directory.delete(recursive: true);
    } on FileSystemException {
      // The OS can reclaim the file from the temporary directory.
    }
  }

  @override
  void dispose() {
    _client?.close(force: true);
    final directory = _fileDirectory;
    if (directory != null) unawaited(_delete(directory));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final viewer = _viewer;
    final error = _error;
    final total = _total;
    return Scaffold(
      appBar: AppBar(title: const Text('Документ')),
      body: SafeArea(
        child: viewer != null
            ? Stack(
                children: [
                  WebViewWidget(controller: viewer),
                  if (_opening)
                    const LinearProgressIndicator(
                      semanticsLabel: 'Открытие документа',
                    ),
                ],
              )
            : Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (error != null) ...[
                        Text(error, textAlign: TextAlign.center),
                        const SizedBox(height: 16),
                        FilledButton(
                          onPressed: _load,
                          child: const Text('Повторить загрузку'),
                        ),
                      ] else ...[
                        const Text('Загрузка документа'),
                        const SizedBox(height: 12),
                        SizedBox(
                          width: 240,
                          child: LinearProgressIndicator(
                            value: total == null
                                ? null
                                : (_received / total).clamp(0.0, 1.0),
                          ),
                        ),
                        if (_received > 0) ...[
                          const SizedBox(height: 8),
                          Text(
                            total == null
                                ? _formatSize(_received)
                                : '${_formatSize(_received)} из ${_formatSize(total)}',
                          ),
                        ],
                      ],
                    ],
                  ),
                ),
              ),
      ),
    );
  }

  String _formatSize(int bytes) => '${(bytes / 1000000).toStringAsFixed(1)} МБ';
}
