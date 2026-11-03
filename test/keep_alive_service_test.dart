import 'package:daily_inc/src/services/keep_alive_service.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakePlugin implements KeepAlivePlugin {
  final calls = <String>[];
  bool running = false;

  @override
  Future<bool> get isRunning async => running;

  @override
  Future<ServiceRequestResult> start(
      KeepAliveKind kind, String title, String text) async {
    calls.add('start:${kind.name}');
    running = true;
    return const ServiceRequestSuccess();
  }

  @override
  Future<ServiceRequestResult> update(
      {String? title, required String text}) async {
    calls.add('update:$title|$text');
    return const ServiceRequestSuccess();
  }

  @override
  Future<ServiceRequestResult> stop() async {
    calls.add('stop');
    running = false;
    return const ServiceRequestSuccess();
  }
}

void main() {
  late _FakePlugin plugin;
  final timerA = Object();
  final timerB = Object();
  const download = KeepAliveService.download;

  Future<void> holdDownload() => KeepAliveService.acquire(
      download, KeepAliveKind.download, title: 'D', text: 'd');
  Future<void> holdTimer(Object who, String name) => KeepAliveService.acquire(
      who, KeepAliveKind.timer, title: name, text: name.toLowerCase());

  setUp(() {
    plugin = _FakePlugin();
    KeepAliveService.plugin = plugin;
    KeepAliveService.isAndroid = true;
    KeepAliveService.resetForTest();
  });

  test('the first hold starts the service once', () async {
    await holdTimer(timerA, 'A');
    expect(plugin.calls, ['start:timer']);
  });

  test('a second holder updates the notification instead of starting',
      () async {
    await holdDownload();
    await holdTimer(timerA, 'A');
    expect(plugin.calls, ['start:download', 'update:A|a']);
  });

  test('releasing the first of two holders does not stop', () async {
    await holdDownload();
    await holdTimer(timerA, 'A');
    await KeepAliveService.release(download);
    expect(plugin.calls, isNot(contains('stop')));
    expect(plugin.running, isTrue);
  });

  test('releasing the last holder stops once, even if released twice',
      () async {
    await holdTimer(timerA, 'A');
    await KeepAliveService.release(timerA);
    await KeepAliveService.release(timerA);
    expect(plugin.calls.where((c) => c == 'stop'), hasLength(1));
    expect(plugin.running, isFalse);
  });

  test('releasing a holder that never held does nothing', () async {
    await holdTimer(timerA, 'A');
    final before = List.of(plugin.calls);
    await KeepAliveService.release(timerB);
    expect(plugin.calls, before);
  });

  test('an update from a holder that is not newest makes no call',
      () async {
    await holdDownload();
    await holdTimer(timerA, 'A');
    final before = List.of(plugin.calls);
    await KeepAliveService.update(download, text: '50%');
    expect(plugin.calls, before);
  });

  test('releasing the newest holder shows the next holder\'s latest text',
      () async {
    await holdDownload();
    await holdTimer(timerA, 'A');
    await KeepAliveService.update(download, text: '50%');
    await KeepAliveService.release(timerA);
    expect(plugin.calls.last, 'update:D|50%');
  });

  test('a release and an acquire sent together leave the service running',
      () async {
    await holdTimer(timerA, 'A');
    final release = KeepAliveService.release(timerA);
    final acquire = holdTimer(timerB, 'B');
    await Future.wait([release, acquire]);
    expect(plugin.running, isTrue);
    expect(plugin.calls, ['start:timer', 'stop', 'start:timer']);
  });
}
