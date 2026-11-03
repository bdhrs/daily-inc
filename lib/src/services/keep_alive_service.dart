import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:logging/logging.dart';

/// Which feature holds the service. The first holder's kind decides the
/// service type, channel and locks until the service stops.
enum KeepAliveKind {
  download(
    channelId: 'daily_inc_update',
    channelName: 'App update',
    channelDescription: 'Shown while downloading an app update',
    type: ForegroundServiceTypes.dataSync,
    wifiLock: true,
  ),
  timer(
    channelId: 'daily_inc_timer',
    channelName: 'Timer',
    channelDescription: 'Shown while a timer or stopwatch is running',
    type: ForegroundServiceTypes.mediaPlayback,
    wifiLock: false,
  );

  const KeepAliveKind({
    required this.channelId,
    required this.channelName,
    required this.channelDescription,
    required this.type,
    required this.wifiLock,
  });

  final String channelId;
  final String channelName;
  final String channelDescription;
  final ForegroundServiceTypes type;
  final bool wifiLock;
}

/// The plugin calls the service makes, replaceable in tests because the
/// real plugin cannot run under `flutter test`.
abstract class KeepAlivePlugin {
  Future<bool> get isRunning;
  Future<ServiceRequestResult> start(
      KeepAliveKind kind, String title, String text);
  Future<ServiceRequestResult> update({String? title, required String text});
  Future<ServiceRequestResult> stop();
}

class _FlutterForegroundTaskPlugin implements KeepAlivePlugin {
  @override
  Future<bool> get isRunning => FlutterForegroundTask.isRunningService;

  @override
  Future<ServiceRequestResult> start(
      KeepAliveKind kind, String title, String text) async {
    // init sets the plugin's global options, so it must run right before
    // the start it belongs to, inside the same queued call.
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: kind.channelId,
        channelName: kind.channelName,
        channelDescription: kind.channelDescription,
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        autoRunOnBoot: false,
        allowWakeLock: true,
        allowWifiLock: kind.wifiLock,
        allowAutoRestart: false,
        // stopWithTask stays unset: on plugin 9.2.2 `true` stops the service
        // as soon as the app leaves the screen. The manifest's
        // android:stopWithTask stops it on swipe-away instead.
      ),
    );
    if (kind == KeepAliveKind.download) {
      await FlutterForegroundTask.requestNotificationPermission();
    }
    return FlutterForegroundTask.startService(
      serviceId: 1002,
      serviceTypes: [kind.type],
      notificationTitle: title,
      notificationText: text,
    );
  }

  @override
  Future<ServiceRequestResult> update(
          {String? title, required String text}) =>
      FlutterForegroundTask.updateService(
          notificationTitle: title, notificationText: text);

  @override
  Future<ServiceRequestResult> stop() => FlutterForegroundTask.stopService();
}

/// Shares the plugin's single foreground service between the update
/// download and the timer screens. It starts on the first hold and stops on
/// the last release, so neither feature stops it under the other.
class KeepAliveService {
  KeepAliveService._();

  /// Holder token for the update download. Timer screens pass their State.
  static const Object download = 'download';

  @visibleForTesting
  static KeepAlivePlugin plugin = _FlutterForegroundTaskPlugin();

  @visibleForTesting
  static bool isAndroid = Platform.isAndroid;

  static final _log = Logger('KeepAliveService');
  static final List<Object> _holders = [];
  static final Map<Object, (String, String)> _texts = {};
  static Future<void> _queue = Future.value();

  @visibleForTesting
  static void resetForTest() {
    _holders.clear();
    _texts.clear();
    _queue = Future.value();
  }

  static Future<void> acquire(Object holder, KeepAliveKind kind,
          {required String title, required String text}) =>
      _run(() async {
        _holders.remove(holder);
        _holders.add(holder);
        _texts[holder] = (title, text);
        if (await plugin.isRunning) {
          // Never start a second time: a chained timer may be in the
          // background, where Android refuses new foreground services.
          _report('update', await plugin.update(title: title, text: text));
          return;
        }
        if (_report('start', await plugin.start(kind, title, text))) {
          _log.info(
              'Keep-alive started (${kind.name}), holders: ${_holders.length}');
        }
      });

  static Future<void> update(Object holder, {required String text}) =>
      _run(() async {
        final current = _texts[holder];
        if (current == null) return;
        _texts[holder] = (current.$1, text);
        // Only the newest holder shows its text, so download progress
        // never covers a running timer.
        if (!identical(_holders.last, holder)) return;
        _report('update', await plugin.update(text: text));
      });

  static Future<void> release(Object holder) => _run(() async {
        final wasTop =
            _holders.isNotEmpty && identical(_holders.last, holder);
        if (!_holders.remove(holder)) return;
        _texts.remove(holder);
        if (_holders.isEmpty) {
          if (!await plugin.isRunning) return;
          if (_report('stop', await plugin.stop())) {
            _log.info('Keep-alive stopped');
          }
          return;
        }
        if (wasTop) {
          final (title, text) = _texts[_holders.last]!;
          _report('update', await plugin.update(title: title, text: text));
        }
      });

  // Calls run one at a time: an await inside one call must not let another
  // call see the service half started or half stopped.
  static Future<void> _run(Future<void> Function() body) {
    if (!isAndroid) return Future.value();
    final op = _queue.then((_) async {
      try {
        await body();
      } catch (e) {
        _log.warning('Keep-alive error: $e');
      }
    });
    _queue = op;
    return op;
  }

  static bool _report(String action, ServiceRequestResult result) {
    if (result is ServiceRequestFailure) {
      _log.warning('Keep-alive $action failed: ${result.error}');
      return false;
    }
    return true;
  }
}
