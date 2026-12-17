import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:rd_manager/services/logger.dart';
import 'package:sentry/sentry.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:rd_manager/notifications.dart';

class DownloadRequest {
  final String name;
  final String url;
  final String digest;

  const DownloadRequest({
    required this.name,
    required this.url,
    required this.digest,
  });
}

class DownloadRecord {
  final String name;
  final String digest;
  final String path;

  const DownloadRecord({
    required this.name,
    required this.digest,
    required this.path,
  });
}

/// Keeps downloaded files in memory only. Data is lost when the app restarts.
class DownloadHistoryStore {
  DownloadHistoryStore._();

  static final DownloadHistoryStore instance = DownloadHistoryStore._();

  final Map<String, DownloadRecord> _records = {};

  Future<void> insert({
    required String name,
    required String digest,
    required String path,
  }) async {
    _records[name] = DownloadRecord(name: name, digest: digest, path: path);
  }

  Future<Set<String>> getDownloadedNames() async {
    return _records.keys.toSet();
  }

  Future<void> close() async {
    _records.clear();
  }
}

class DownloadCoordinator {
  static const _channel = MethodChannel('com.revance.rd_manager/installer');

  final ValueNotifier<double> progressNotifier = ValueNotifier<double>(0.0);
  final ValueNotifier<String> statusNotifier = ValueNotifier<String>(
    'Starting...',
  );

  Timer? _watchdog;
  Completer<void>? _completion;
  Transfer? _transfer;
  VoidCallback? _transferProgressListener;
  int _runGeneration = 0;
  bool _isCancelled = false;
  bool _isRunning = false;
  VoidCallback? _onCancelled;

  bool get isRunning => _isRunning;

  Future<void> startDownload(
    DownloadRequest request, {
    Duration inactivityTimeout = const Duration(seconds: 60),
    VoidCallback? onCompleted,
    ValueChanged<String>? onError,
    VoidCallback? onCancelled,
  }) async {
    if (_isRunning) {
      return Future.error(StateError('A download is already in progress.'));
    }

    if (Platform.isAndroid) {
      await Permission.notification.request();
    }

    _isRunning = true;
    _isCancelled = false;
    final generation = ++_runGeneration;
    _onCancelled = onCancelled;
    progressNotifier.value = 0;
    statusNotifier.value = 'Starting...';
    _completion = Completer<void>();

    _resetWatchdog(
      timeout: inactivityTimeout,
      onTimeout: () {
        if (!_isCurrentRun(generation)) return;
        cancelDownload();
        onError?.call('Download timed out due to inactivity.');
      },
    );

    unawaited(
      _runDownload(
        request,
        generation: generation,
        inactivityTimeout: inactivityTimeout,
        onCompleted: onCompleted,
        onError: onError,
      ),
    );

    return _completion!.future;
  }

  Future<void> _runDownload(
    DownloadRequest request, {
    required int generation,
    required Duration inactivityTimeout,
    VoidCallback? onCompleted,
    ValueChanged<String>? onError,
  }) async {
    Transfer? transfer;
    try {
      final task = DownloadTask(
        url: request.url,
        filename: request.name,
        directory: 'ReVancedDownloader',
        baseDirectory: BaseDirectory.temporary,
        updates: Updates.statusAndProgress,
        transferHints: {TransferHint.userInitiated, TransferHint.largeFile},
        notificationConfig: TaskNotificationConfig(
          running: TaskNotification('Downloading', '{filename} - {progress}'),
          complete: TaskNotification('Download complete', '{filename}'),
          error: TaskNotification('Download failed', '{filename}'),
          canceled: TaskNotification('Download canceled', '{filename}'),
          progressBar: true,
        ),
      );
      transfer = await FileDownloader().transfers.start(task);
      if (!_isCurrentRun(generation)) {
        await transfer.cancel();
        return;
      }

      _transfer = transfer;
      Null progressListener() {
        if (!_isCurrentRun(generation)) return;
        final progress = transfer!.progressNotifier.value;
        if (progress == null) return;

        _resetWatchdog(
          timeout: inactivityTimeout,
          onTimeout: () {
            if (!_isCurrentRun(generation)) return;
            cancelDownload();
            onError?.call('Download timed out due to inactivity.');
          },
        );
        progressNotifier.value = progress;
        statusNotifier.value = '${(progress * 100).toStringAsFixed(1)}%';
      }

      _transferProgressListener = progressListener;
      transfer.progressNotifier.addListener(progressListener);
      progressListener();

      final file = await transfer.file;
      if (!_isCurrentRun(generation)) return;
      _watchdog?.cancel();
      _watchdog = null;

      String? failureContext;
      try {
        failureContext = 'verifying download';
        statusNotifier.value = 'Verifying download...';
        await _verifyDigest(path: file.path, digest: request.digest);

        failureContext = 'saving download metadata';
        statusNotifier.value = 'Saving download metadata...';
        await DownloadHistoryStore.instance.insert(
          name: request.name,
          digest: request.digest,
          path: file.path,
        );

        failureContext = 'launching installer';
        statusNotifier.value = 'Launching installer...';
        await _channel.invokeMethod('installApk', {'path': file.path});
        AppLog.info(
          'Installer launched',
          attributes: {
            'download.name': SentryAttribute.string(request.name),
            'download.url': SentryAttribute.string(request.url),
          },
        );
        await NotificationsService.showNotification(
          id: 2,
          title: 'Installation',
          body: 'Installer opened successfully',
        );

        _finish(generation: generation);
        onCompleted?.call();
      } catch (e) {
        _finish(generation: generation);
        AppLog.error(
          'Download post-processing failed ($failureContext)',
          exception: e,
        );
      }
    } catch (e) {
      if (!_isCurrentRun(generation)) return;
      _finish(generation: generation);
      AppLog.error('Download failed', exception: e);
      onError?.call('Download error: $e');
    }
  }

  void cancelDownload() {
    if (!_isRunning || _isCancelled) return;

    _isCancelled = true;
    final generation = _runGeneration;
    final transfer = _transfer;
    if (transfer != null) {
      unawaited(_cancelTransfer(transfer));
    }
    _onCancelled?.call();
    _finish(generation: generation);
  }

  Future<void> _cancelTransfer(Transfer transfer) async {
    try {
      await transfer.cancel();
    } catch (e) {
      AppLog.error('Failed to cancel download', exception: e);
    }
  }

  void dispose() {
    cancelDownload();
    _watchdog?.cancel();
    progressNotifier.dispose();
    statusNotifier.dispose();
  }

  void _resetWatchdog({
    required Duration timeout,
    required VoidCallback onTimeout,
  }) {
    _watchdog?.cancel();
    _watchdog = Timer(timeout, onTimeout);
  }

  bool _isCurrentRun(int generation) =>
      generation == _runGeneration && _isRunning && !_isCancelled;

  void _finish({required int generation}) {
    if (generation != _runGeneration) return;

    _watchdog?.cancel();
    _watchdog = null;
    final transfer = _transfer;
    final progressListener = _transferProgressListener;
    if (transfer != null && progressListener != null) {
      transfer.progressNotifier.removeListener(progressListener);
    }
    transfer?.dispose();
    _transfer = null;
    _transferProgressListener = null;
    _onCancelled = null;
    _isRunning = false;
    if (!(_completion?.isCompleted ?? true)) {
      _completion?.complete();
    }
  }

  Future<void> _verifyDigest({
    required String path,
    required String digest,
  }) async {
    final normalized = _normalizeDigest(digest);
    if (normalized == null) {
      if (digest.trim().isNotEmpty) {
        throw Exception('Invalid digest format.');
      }
      return;
    }

    final file = File(path);
    if (!await file.exists()) {
      throw Exception('Downloaded file does not exist.');
    }

    final hash = await sha256.bind(file.openRead()).first;
    final computed = hash.toString();
    if (computed != normalized) {
      throw Exception('Digest mismatch detected.');
    }
  }

  String? _normalizeDigest(String raw) {
    final value = raw.trim().toLowerCase();
    if (value.isEmpty) return null;
    if (value.startsWith('sha256:')) return value.substring('sha256:'.length);
    if (RegExp(r'^[a-f0-9]{64}$').hasMatch(value)) return value;
    return null;
  }
}
