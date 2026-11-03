# Plan — Keep timers running in the background and with the screen off

Thread: `20261103_background_timer` · Spec: `kamma/threads/20261103_background_timer/spec.md` (read it first; this plan does not repeat its code sketches).

## Architecture Decisions

- **Foreground service, not alarms.** On Android 17 a background app's audio is silenced unless a foreground service runs, so bells with the screen off need one (spec §Overview, Gate 1 F3). Type `mediaPlayback`, owner's choice ("easiest, no extra bs").
- **Reuse `flutter_foreground_task` 9.2.2** (already a dependency). No new package.
- **One holder list for one service.** The plugin has a single service, shared by the update download and the timer views. `KeepAliveService` (new `lib/src/services/keep_alive_service.dart`) replaces `foreground_download_service.dart`. All its calls run one at a time on a future queue. Holders are objects: each view passes its own `State` (`this`); the download passes `KeepAliveService.download`.
- **Clock readings, not tick counts**, through one small `RunClock` (new `lib/src/core/run_clock.dart`) used by both views. Wall clock (`DateTime.now()`), so deep sleep still counts.
- **Explicit hold points**, not tied to `_isPaused` (which `_onTimerComplete` sets before the bell plays). The finish without auto-advance releases 30 s later (longest bundled bell is 23.8 s).
- **One forced frame** at the auto-advance hand-off so chains continue with the screen off; a release-based fallback if the phone does not honour it.
- **Not abstracted**: no shared "timer engine" between `TimerView` and `StopwatchView`; only the clock is shared. The views keep their own state and flags.
- **Swipe-away via the manifest** (corrected 2026-11-03, task 3.7): the Dart `stopWithTask` option is left unset, because on 9.2.2 `true` stops the service whenever the app leaves the screen; `android:stopWithTask="true"` on the manifest `<service>` stops it on swipe-away instead (spec §2, §3).
- **Test seam**: `KeepAliveService.plugin` and `KeepAliveService.isAndroid` are `@visibleForTesting` statics, so the holder logic is unit-tested with a fake.

## Executor rules

- **Line numbers** (`:418` and so on) are from commit `7147243`, before any edit. Phase 2 adds lines, so later numbers drift by a few lines. Always find the spot by the quoted code next to the number (for example "next to `WakelockPlus.disable();` in the pause branch"), never by the number alone. If the quoted code is not there, stop and ask the owner.
- **Model tiers.** Two parts need a strong model (Opus or Sonnet class): task 3.1 (the shared service, whose queue and holder logic fail in subtle ways) and all of Phase 4 (reading phone diagnostics, judging whether a result really passed, choosing the fallback). Each carries a STOP gate. Everything else suits a fast, small model. When a STOP gate applies to you, stop at once and ask the owner to switch; do not do "just the easy part" first.

- Who: **Agent** = the implementing coding agent. **Owner** = the person with the phone. The agent never taps on the phone and never runs the app; the owner installs and operates it.
- The agent may run: `flutter test --no-pub`, `flutter analyze`, `git status --short`, `git diff --stat`, `rg`, and these read-only phone commands: `adb devices`, `adb shell getprop`, `adb shell pidof com.example.daily_inc`, `adb shell dumpsys activity services com.example.daily_inc`, `adb shell dumpsys power`, `adb shell dumpsys audio`, `adb logcat` (reading, with `-d` or streamed into a file).
- The agent must not run: `adb uninstall`, `adb shell pm clear`, `adb logcat -c`, `git commit`/`push`/`stash`, any formatter over a whole directory.
- The owner runs: `cd /home/bodhirasa/MyFiles/3_Active/daily-inc && just update` (builds a release APK and installs it with `adb install -r`, keeping data). No version bump is needed (same versionCode 38 installs with `-r`).
- Phone logs go to `kamma/threads/20261103_background_timer/artifacts/` (create it). Capture only this app's lines. Start a capture like this, from the repo root:
  ```
  mkdir -p kamma/threads/20261103_background_timer/artifacts
  setsid sh -c 'timeout 1800 adb logcat -v time -b main -b events | grep --line-buffered -E "daily_inc|flutter|AudioHardening" > kamma/threads/20261103_background_timer/artifacts/<name>.log' & echo $! > kamma/threads/20261103_background_timer/artifacts/<name>.pid
  ```
  Stop it after the step with `kill -- -"$(cat kamma/threads/20261103_background_timer/artifacts/<name>.pid)"` (kills the whole process group: `timeout`, `adb logcat` and `grep`), then confirm with `pgrep -f "adb logcat -v time"` printing nothing. The `timeout 1800` caps a forgotten capture at 30 minutes. **Correction (2026-11-03):** `setsid` forks when the shell's job is a group leader, so `$!` is the short-lived parent and the `kill -- -<pid>` above misses the capture (seen on `bg2`). Instead list the capture's processes with `ps -eo pid,args | grep "[a]db logcat -v time"`, then `kill` those PIDs in a **separate** command. Never filter with `pgrep -f` in the same command that kills: it matches that shell's own command line and kills it (happened on `screenoff`).
- Release builds do write the app's `Logger` lines to logcat under tag `flutter` (checked 2026-11-03: `I flutter : INFO: … Rescheduling all notifications`). With `-v time` the line reads `I/flutter(<pid>): …` — the pattern is plain `flutter` so it matches both forms (the first `bg` capture used `I flutter` and caught no app lines).
- Paste the real output into this plan where a task says "paste". Never write expected output in place of real output.

## Phase 1: Baseline — show the failure on the phone

- [x] 1.1 **Agent** — baseline checks on the unchanged tree.
  Run `flutter test --no-pub` and `flutter analyze`, then `git status --short` straight after (the first analyze can rewrite `analysis_options.yaml` by itself; that change is not yours).
  → verify: record here the test pass/fail counts and the analyze issue count; `git status --short` shows only `?? kamma/threads/` (plus `analysis_options.yaml` if analyze rewrote it — note it).
  **RESULT (2026-11-03):** `flutter test --no-pub` → all tests passed (+100, 0 failures). `flutter analyze` → 1 issue, pre-existing: `deprecated_member_use` — `'onReorder' is deprecated...` at `lib/src/views/daily_things_view.dart:1264:11`. `git status --short` → `?? kamma/threads/` only; `analysis_options.yaml` NOT rewritten.

- [x] 1.2 **Owner + Agent** — reproduce the reported failure with the current app (bug-thread rule: the failure is shown before any fix).
  > **COVERED (2026-11-03):** the failing behaviour was shown on the phone before the fix that cured it: in the first 4.1 run (`bg.log`) the app froze 09:28:51→09:29:48 with a countdown running, and the owner reported bells ringing only on return to the app. Task 3.7 then fixed it (4.1 rerun). The step list below was not run as written.
  > **DEFERRED — owner decision 2026-11-03:** "Code first, test at end." The on-phone repro folds into Phase 4 testing. Baseline evidence already exists: this morning's session verified the diagnosis (`am_freeze` events, tick-counted time) against the real phone (spec "Verified this session"). The installed app (versionCode 38) is the current main build, so the repro is still possible at any time before Phase 4's install.
  1. Owner: `cd /home/bodhirasa/MyFiles/3_Active/daily-inc && just update` (installs the unchanged main build, so the baseline is exactly this code).
  2. Agent: start a capture named `baseline` (Executor rules).
  3. Owner: open any countdown item whose remaining time is at least 6 minutes. Tap Start. Note the remaining time shown and the clock time.
  4. Owner: switch to another app for 2 minutes by the clock. Come back. Note the remaining time shown.
  5. Owner: press the power button to turn the screen off for 2 minutes. Turn it on and unlock. Note the remaining time shown.
  6. Owner: exit the timer and choose **Don't Save** (keeps today's history as it was).
  7. Agent: stop the capture; run `grep -E "am_freeze|am_unfreeze" kamma/threads/20261103_background_timer/artifacts/baseline.log`.
  → verify: CHECK the three noted remaining times and the grep output. EXPECT the remaining time to drop by clearly less than 120 s across step 4 (and probably step 5), and `am_freeze` lines for the app's PID during step 4. Paste the noted times and the grep lines here. If the time does NOT fall behind, stop and tell the owner — the diagnosis in the spec would be wrong.

- [x] PHASE COMPLETE: verify 1.1 and 1.2 results are pasted above and no file under `lib/` or `android/` changed (`git status --short`).
  > 1.1 done (2026-11-03). 1.2 deferred by owner decision (see note on the task). Deferred until Phase 4.

## Phase 2: Count time from clock readings

- [x] 2.1 **Agent** — add `lib/src/core/run_clock.dart` exactly as in spec §1, and `test/run_clock_test.dart` using an injected fake clock (`var now = DateTime.utc(2026, 1, 1); final clock = RunClock(now: () => now);`). Tests:
  - before `start`, `seconds` is 0;
  - `start(10)` then advancing `now` by 5.5 s gives `seconds == 15.5`;
  - a big jump (advance 600 s, as after a freeze) gives `start + 600`;
  - moving `now` backwards after `start(10)` gives exactly 10 (clamped);
  - calling `start(3)` again rebases: after 2 more seconds, `seconds == 5`.
  → verify: `flutter test --no-pub test/run_clock_test.dart` passes. Then prove the clamp test guards the clamp: change `(ms < 0 ? 0 : ms)` to `ms`, run the same command, expect exactly 1 failing test (the backwards test), and restore the line in the same command chain. Record "N passed / 1 failed on revert".
  **RESULT (2026-11-03):** 5/5 passed. On revert (clamp removed): "4 passed / 1 failed" — exactly the backwards test. Clamp restored; rerun 5/5 passed.

- [x] 2.2 **Agent** — use `RunClock` in `lib/src/views/timer_view.dart`.
  - Add `final RunClock _clock = RunClock();` to `_TimerViewState` and import `package:daily_inc/src/core/run_clock.dart`.
  - `_runOvertime` (`:428-465`): before creating the `Timer.periodic`, call `_clock.start(_overtimeSeconds);`. In the tick replace `_overtimeSeconds += 0.1; // 100ms increments` with `_overtimeSeconds = _clock.seconds;`.
  - `_runCountdown` (`:467-540`): compute `final totalSeconds = _todaysTargetMinutes * 60;` once at the top of the method (the subdivision branch already declares one at `:479` — move it up, do not declare it twice), then call `_clock.start(totalSeconds - _remainingSeconds);` just before each of the two `Timer.periodic` calls. In both ticks replace `_remainingSeconds -= 0.1; // 100ms decrements` with `_remainingSeconds = totalSeconds - _clock.seconds;`. In both `if (_remainingSeconds <= 0)` blocks add `_remainingSeconds = 0;` as the first line.
  - The trailing comments `// 100ms decrements` (twice) and `// 100ms increments` sit on the lines you replace and go with them. Do not touch any other comment.
  → verify: `rg -n "\-= 0\.1|\+= 0\.1" lib/src/views/timer_view.dart` prints nothing; `flutter analyze` shows no new issue versus 1.1; `flutter test --no-pub` passes.
  **RESULT (2026-11-03):** rg exits with no matches; analyze still 1 issue (the 1.1 pre-existing `onReorder` deprecation); `flutter test --no-pub` → +105 all passed.

- [x] 2.3 **Agent** — use `RunClock` in `lib/src/views/stopwatch_view.dart`, and fix the double count.
  - Add `final RunClock _clock = RunClock();` and the import.
  - `_runStopwatch` (`:345-385`): call `_clock.start(_elapsedSeconds);` before each of the two `Timer.periodic` calls; in both ticks replace `_elapsedSeconds += 0.1;` with `_elapsedSeconds = _clock.seconds;`.
  - `_saveProgress` (`:419-422`): replace the two lines `final totalMinutes = _elapsedSeconds / 60;` and `final newTotalMinutes = _todaysAccumulatedMinutes + totalMinutes;` with one line `final newTotalMinutes = _elapsedSeconds / 60;` and add the comment `// _elapsedSeconds already starts from today's saved total (_initializeState).` above it. Leave `_todaysAccumulatedMinutes` and its use in `_saveCommentOnly` (`:484`) as they are.
  → verify: `rg -n "\+= 0\.1|_todaysAccumulatedMinutes \+" lib/src/views/stopwatch_view.dart` prints nothing; `flutter analyze` no new issue; `flutter test --no-pub` passes.
  **RESULT (2026-11-03):** rg exits with no matches; analyze still 1 pre-existing issue; suite +105 all passed.

- [x] PHASE COMPLETE: verify `flutter test --no-pub` and `flutter analyze` match 1.1 plus the new tests, and `git diff --stat` lists only `timer_view.dart`, `stopwatch_view.dart` (plus the two new untracked files).
  **RESULT (2026-11-03):** suite +105 passed; analyze 1 issue (unchanged, pre-existing); `git diff --stat` → `stopwatch_view.dart`, `timer_view.dart` only; untracked: `run_clock.dart`, `run_clock_test.dart`, `kamma/threads/`.

## Phase 3: Keep the app alive while a timer runs

> ⚠️ **STOP — strong model required for task 3.1.** If you are a small or fast model (for example Haiku), do not start 3.1. Stop and tell the owner: "Task 3.1 needs a stronger model. Please switch with /model, then tell me to continue." Continue only after the owner confirms the switch.
  > **Owner exception 2026-11-03:** owner chose to continue task 3.1 on the current Flash model, because the plan supplies both files verbatim plus 8 pinned tests and 2 mutation checks.

- [x] 3.1 **Agent** — add the shared service and its tests.

  **File 1: `lib/src/services/keep_alive_service.dart`**
  ```dart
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
          stopWithTask: true,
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
  ```

  **File 2: `test/keep_alive_service_test.dart`**
  ```dart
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
  ```

  → verify: `flutter test --no-pub test/keep_alive_service_test.dart` → EXPECT 8 passed. Then prove two tests guard real behaviour, restoring the file each time in the same command chain (`cp` it to the scratchpad first, `cp` it back after):
  1. In `release`, replace `if (_holders.isEmpty) {` with `if (true) {`. EXPECT "releasing the first of two holders does not stop" to fail.
  2. In `_run`, replace the body with `if (!isAndroid) return Future.value(); return body();` (no queue). EXPECT "a release and an acquire sent together leave the service running" to fail.
  Record the pass/fail counts of each run here. If a run fails to compile, the revert was wrong — redo it so it compiles.
  If `flutter analyze` reports `invalid_use_of_visible_for_testing_member` for the test file, that is a real problem with this plan, not something to silence: stop and tell the owner.
  **RESULT (2026-11-03):** first run 8/8 passed. Mutation 1 (`if (true) {`): 6 passed / 2 failed — expected "releasing the first of two holders does not stop" plus collateral "releasing the newest holder shows the next holder's latest text" (same mutated branch on the empty-list path). Mutation 2 (queue removed): 7 passed / 1 failed — exactly "a release and an acquire sent together leave the service running". Restored after each; final rerun 8/8. analyze: 1 pre-existing issue, no `invalid_use_of_visible_for_testing_member`. First mutation attempt: one aborted sed that failed to mutate the file (assertion guard, no write) before the successful run.

> After 3.1 is ticked, tell the owner: "Task 3.1 is done. Tasks 3.2-3.5 can run on a fast model if you want to switch back." Then continue on whatever model the owner chooses.

- [x] 3.2 **Agent** — move the download onto `KeepAliveService` and declare the new service type.
  **RESULT (2026-11-03):** rg for old service: no matches; manifest prints 2 lines (`MEDIA_PLAYBACK` permission line 16, `dataSync|mediaPlayback` line 60); analyze 1 pre-existing issue; suite +113 all passed.
  - `lib/src/services/app_update_controller.dart`: replace `:124`, `:131`, `:146` exactly as spec §2 "Download call sites"; swap the import.
  - `lib/main.dart`: remove the import at `:9` and the `ForegroundDownloadService.initialize();` line at `:26`.
  - Delete `lib/src/services/foreground_download_service.dart`.
  - `android/app/src/main/AndroidManifest.xml`: add `<uses-permission android:name="android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK"/>` after the `FOREGROUND_SERVICE_DATA_SYNC` line; change the plugin `<service>`'s `android:foregroundServiceType="dataSync"` to `"dataSync|mediaPlayback"`.
  → verify: `rg -n --hidden "ForegroundDownloadService|foreground_download_service" lib test android` prints nothing; `rg -n "mediaPlayback|MEDIA_PLAYBACK" android/app/src/main/AndroidManifest.xml` prints 2 lines; `flutter analyze` no new issue; `flutter test --no-pub` passes.

- [x] 3.3 **Agent** — hold the service from `TimerView` (`lib/src/views/timer_view.dart`), per spec §4.
  **RESULT (2026-11-03):** rg shows 1 acquire (in `_holdKeepAlive`), 5 releases (dispose, pause branch, delayed finish, `_exitTimerDisplay`, `_editItem`), 1 `_holdKeepAlive();` call; analyze 1 pre-existing issue; suite +113 passed.
  - Add a method:
    ```dart
    void _holdKeepAlive() {
      final text = _isOvertime
          ? 'Overtime'
          : 'Ends at ${DateFormat.jm().format(DateTime.now().add(Duration(milliseconds: (_remainingSeconds * 1000).round())))}';
      KeepAliveService.acquire(this, KeepAliveKind.timer,
          title: _currentItem.name, text: text);
    }
    ```
    (add `import 'package:intl/intl.dart';` — `timer_view.dart` does not import it yet — and `import 'package:daily_inc/src/services/keep_alive_service.dart';`). The calls are not awaited — they are queued and log their own failures.
  - `_toggleTimer` start branch: call `_holdKeepAlive();` as the last statement of the `if (!_isPaused) { ... }` block (after the overtime/countdown `if/else`, so `_isOvertime` is final).
  - `_toggleTimer` pause branch: `KeepAliveService.release(this);` next to `WakelockPlus.disable();` (`:418`).
  - `_onTimerComplete`, inside `if (!widget.autoAdvance) { ... }` (`:572-575`): add
    ```dart
    // The finish bell runs up to ~24 s; stopping the service sooner lets
    // Android silence or freeze it mid-bell.
    Future.delayed(const Duration(seconds: 30), () {
      if (_isPaused) KeepAliveService.release(this);
    });
    ```
  - `_exitTimerDisplay`: `KeepAliveService.release(this);` next to `WakelockPlus.disable();` (`:608`).
  - `_editItem`: `KeepAliveService.release(this);` as the first line inside `if (updatedItem != null) {` (`:1245`).
  - `dispose`: `KeepAliveService.release(this);` before `super.dispose()`, outside the `_isChainingNext` check.
  → verify: `rg -n "KeepAliveService\.(acquire|release)|_holdKeepAlive\(\)" lib/src/views/timer_view.dart` shows 1 acquire (inside `_holdKeepAlive`) and 5 releases, and `rg -n "_holdKeepAlive\(\);" lib/src/views/timer_view.dart` shows exactly 1 call; `flutter analyze` no new issue; `flutter test --no-pub` passes.

- [x] 3.4 **Agent** — hold the service from `StopwatchView` (`lib/src/views/stopwatch_view.dart`), per spec §4.
  **RESULT (2026-11-03):** rg shows 1 acquire, 4 releases (dispose, pause branch, `_exitStopwatchDisplay`, `_editItem`); analyze 1 pre-existing issue; suite +113 passed. Note: stopwatch `dispose` has no `_isChainingNext` guard (never had one); release placed before `super.dispose()` plainly.
  - `_toggleStopwatch` start branch: `KeepAliveService.acquire(this, KeepAliveKind.timer, title: _currentItem.name, text: 'Stopwatch running');` after `WakelockPlus.enable();` (`:323`).
  - Releases (`KeepAliveService.release(this);`): pause branch next to `WakelockPlus.disable();` (`:337`); `_exitStopwatchDisplay` next to `WakelockPlus.disable();` (`:399`); `_editItem` first line inside `if (updatedItem != null) {` (`:841`); `dispose` before `super.dispose()`.
  → verify: `rg -n "KeepAliveService\.(acquire|release)" lib/src/views/stopwatch_view.dart` shows 1 acquire and 4 releases; `flutter analyze` no new issue; `flutter test --no-pub` passes.

- [x] 3.5 **Agent** — force one frame at the auto-advance hand-off (spec §5).
  In `_navigateToNextTask` (`timer_view.dart:797-862`), directly after the `Navigator.pushReplacement(...)` statement that ends at `:855` and still inside the `if (nextTask.itemType == ItemType.minutes) {` branch, add the block from spec §5 (with its two-line comment), using `WidgetsBinding.instance.scheduleForcedFrame()`.
  → verify: `rg -n "scheduleForcedFrame" lib/src/views/timer_view.dart` shows 1 line inside the minutes branch (read the surrounding 15 lines to confirm the branch); `flutter analyze` no new issue; `flutter test --no-pub` passes.

- [x] 3.6 **NOT NEEDED (4.3 passed, 2026-11-03).** **Agent — only if 4.3 shows the forced frame failed** (spec §5 fallback). In `_navigateToNextTask`, replace the forced-frame `if` block added in 3.5 with `if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) KeepAliveService.release(this);` and change its comment to `// The next timer cannot build while the screen is off; release so the wake lock does not stay on until it does.` Skip this task (mark it "not needed") if 4.3 passes.
  → verify: `rg -n "scheduleForcedFrame" lib/src/views/timer_view.dart` prints nothing; `flutter analyze` no new issue; `flutter test --no-pub` passes.

- [x] 3.7 **Agent** — stop the service on swipe-away only, not on leaving the screen (added 2026-11-03 after 4.1 failed; spec §2, §3).
  - `lib/src/services/keep_alive_service.dart`: remove `stopWithTask: true,` from the `ForegroundTaskOptions(...)` in `_FlutterForegroundTaskPlugin.start`, and put a why-comment where it was.
  - `android/app/src/main/AndroidManifest.xml`: add `android:stopWithTask="true"` to the plugin `<service>` element.
  → verify: `rg -n "stopWithTask" lib android/app/src/main/AndroidManifest.xml` shows only the comment line(s) in `keep_alive_service.dart` and the manifest attribute; `flutter analyze` no new issue; `flutter test --no-pub` passes (+113).
  **RESULT (2026-11-03):** rg shows the manifest attribute (line 61) and the two comment lines in `keep_alive_service.dart` (73, 75) only; analyze 1 pre-existing issue; suite +113 all passed.

- [x] 3.8 **Agent** — live time in the notification (owner request 2026-11-03; spec §7).
  - `timer_view.dart`: `_keepAliveText()`, `_notifyKeepAlive()`, field `String? _notifiedText`; `_holdKeepAlive` uses them; `_notifyKeepAlive();` after the `setState` in the overtime tick and both countdown ticks; the now-unused `intl` import (added by 3.3) removed.
  - `stopwatch_view.dart`: the same three members; the acquire in `_toggleStopwatch` uses them; `_notifyKeepAlive();` after the `setState` in both ticks.
  → verify: `flutter analyze` no new issue; `flutter test --no-pub` passes; live check in 4.1/4.4.
  **RESULT (2026-11-03):** analyze 1 pre-existing issue; suite +113 all passed.

- [x] PHASE COMPLETE: verify `flutter test --no-pub` passes (1.1 counts + both new test files) and `flutter analyze` shows no new issue; `git diff --stat` lists only `timer_view.dart`, `stopwatch_view.dart`, `app_update_controller.dart`, `main.dart`, `AndroidManifest.xml`, the deleted `foreground_download_service.dart`, plus the new untracked files.
  **RESULT (2026-11-03):** suite +113 all passed; analyze 1 pre-existing issue; `git diff --stat` shows exactly the six expected files (manifest, main.dart, app_update_controller, deleted download service, both views); untracked: `run_clock.dart`, `keep_alive_service.dart`, `run_clock_test.dart`, `keep_alive_service_test.dart`, `kamma/threads/`.

## Phase 4: Prove it on the phone

> ⚠️ **STOP — strong model required.** If you are a small or fast model (for example Haiku), do not start this phase. Stop and tell the owner: "Phase 4 needs a stronger model. Please switch with /model, then tell me to continue." Continue only after the owner confirms the switch.

Each task: the owner runs `just update` once at the start of 4.1 (`cd /home/bodhirasa/MyFiles/3_Active/daily-inc && just update`); the agent captures logs (Executor rules) with the named capture, and pastes results here.

- [x] 4.1 **Owner + Agent** — countdown while using another app (spec "done" 2 and 4). Capture `bg`.
  > **RESULT (2026-11-03, IN PROGRESS — FAILED, root cause found):** Owner started a countdown ~09:25:58 (notification "Ends at 10:25" ✓), switched to another app 09:27:37, returned 09:29:55. **Time counting worked** — shown 56:09 vs ~56:03–55:05 expected from wall clock (owner's exact return time unconfirmed). **But the service died on backgrounding:** `am_foreground_service_stop … STOP_FOREGROUND` at 09:27:40.930 and `notification_canceled 0|com.example.daily_inc|1002` at 09:27:40.936, 15 ms after `wm_stop_activity`; wake lock ACQ 09:25:58.617 → REL 09:27:40.916 (dumpsys power history). App then frozen 09:28:51→09:29:48 (`am_freeze`/`am_unfreeze`) while the countdown was running. serviceId 1002. Not yet done: Pause-check, Don't Save, formal pass. Root cause: **plugin 9.2.2's `stopWithTask: true` installs `TrackVisibilityUtils` which stops the service the moment the last activity pauses** (see handoff.md) — the spec's §2 assumption about that option is wrong on 9.2.2. Next: strong-model handover (owner's call).
  > **RERUN RESULT (2026-11-03, capture `bg2`, PID 32719) — PASSED.** Owner used a 2-minute countdown with no subdivisions (not the 3-min/3-subdivision item), so only the finish bell was tested in the background.
  > - `09:50:06.573 toggleTimer called` → `09:50:06.692 Keep-alive started (timer), holders: 1`; wake lock `ACQ ForegroundService:WakeLock (partial)` at 09:50:06.593.
  > - Left the app: `09:50:10.150 wm_stop_activity`. At 09:50:42 (Anki on top): `isForeground=true foregroundId=1002 types=0x00000002` (mediaPlayback); `PARTIAL_WAKE_LOCK 'ForegroundService:WakeLock' … isFrozen=false`.
  > - Notification ticked once a second (`notification_enqueue` for id 1002 at ~1 s steps); owner read "1:42 left" in the shade.
  > - `09:52:06.574 Timer completed at zero` / `onTimerComplete called` / `Playing timer complete notification` — 2:00.001 after Start, app in the background. **Owner heard the bell at 09:52.** `am_freeze` lines for the app between 09:50:06 and 09:52:40: **0**. No `AudioHardening` line.
  > - 09:52:24 owner tapped the notification: `notification_clicked` → `wm_resume_activity` — tapping the notification brings the running app back (spec "not verified" item 3, now verified).
  > - 09:52:31.703 `exitTimerDisplay called` (saved 2.00 min) → `am_foreground_service_stop … STOP_FOREGROUND`, `notification_canceled …1002`, wake lock REL 09:52:31.714, `Keep-alive stopped` 09:52:31.735. One start and one stop line. Owner confirmed the notification gone; `dumpsys activity services … | grep -c ForegroundService` → 0.
  > - Pause: `09:54:00.802 toggleTimer … isPaused is now false` → `Keep-alive started`; `09:54:05.753 toggleTimer … isPaused is now true` → `09:54:05.767 am_foreground_service_stop`, `09:54:05.773 notification_canceled …1002`, `Keep-alive stopped`. Owner confirmed the notification went at once.
  > - The app's own `notification_cancel_all` at 09:52:24 (rescheduling reminders on resume) did not remove the foreground notification.
  > **Rerun after 3.7 and 3.8.** Owner: `just update` first. Use a countdown with a 3-minute target and 3 subdivisions (write down the old target and subdivisions if you edit an item, restore after), so the 1:00 and 2:00 bells fall while you are away. Agent: capture `bg2` (the old `bg.log` stays as the failed run's evidence) and read `bg2.log` wherever the verify line says `bg.log`.
  Owner: tap Start, note the remaining time and clock time, pull down the notification shade and read the notification (it should tick), switch to another app at once, stay away until after the 2:00 bell (about 2 min 15 s), listening for both bells, come back, note the remaining time. Then tap Pause and check the notification is gone. Exit with Don't Save.
  Agent, while the owner is in the other app: `adb shell dumpsys activity services com.example.daily_inc | grep -E "ForegroundService|isForeground|foregroundServiceType|types="` and `adb shell dumpsys power | grep -i "ForegroundService:WakeLock"`.
  → verify: CHECK the time drop over the 2 minutes and the dumpsys lines. EXPECT the remaining time to match the wall clock since Start within 1 s; both bells heard while in the other app; the notification shows the item name and the time left, ticking once a second; dumpsys shows the service in the foreground with a foreground-service type value of 2 (`FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK`; dumpsys prints the number, possibly in hex as `0x00000002`, not the word) and a held `ForegroundService:WakeLock`; `grep -c am_freeze artifacts/bg.log` is 0 while the timer ran; `grep Keep-alive artifacts/bg.log` shows one "Keep-alive started" and one "Keep-alive stopped" line. Paste all of it.

- [x] 4.2 **Owner + Agent** — screen off with bells (spec "done" 3). Capture `screenoff`.
  > **RESULT (2026-11-03, capture `screenoff`, PID 32719) — PASSED, with one gap:** the subdivision bells were heard with the app in the background but the screen still on; only the finish bell (and, in 4.3, start and finish bells) were heard with the screen off. Subdivision bells with the screen off were not observed (CodeRabbit review, 2026-11-03). Owner used a 2-minute target with 3 subdivisions (bells due at 0:40, 1:20, 2:00). Start `09:55:35.801 toggleTimer … isPaused is now false` → `09:55:35.840 Keep-alive started (timer), holders: 1`. The owner switched to another app at 09:55:38 and only turned the screen off just before the finish (`dumpsys power` `mWakefulness=Awake` at 09:56:31, 09:56:44, 09:56:59, 09:57:09; `Dozing` at 09:57:25, 09:57:45, 09:58:18). So the two subdivision bells are background-with-screen-on evidence, and the finish bell plus the release are screen-off evidence.
  > - `09:56:15.803 Playing subdivision bell` (40.0 s) and `09:56:55.803 Playing subdivision bell` (80.0 s) — owner heard both.
  > - `09:57:35.803 Timer completed at zero` / `Playing timer complete notification` (120.0 s) with the screen off — **owner heard it** ("the bell rang, screen off").
  > - `09:58:05.853 REL ForegroundService:WakeLock`, `09:58:05.856 am_foreground_service_stop`, `09:58:05.863 Keep-alive stopped`, `09:58:05.866 notification_canceled …1002` — 30.05 s after the finish, screen still off.
  > - `grep -c AudioHardening screenoff.log` → 0; no `am_freeze` for the app after 09:55:35.
  Owner: pick or temporarily set a countdown item with a 3-minute target and 3 subdivisions — if editing an item, write down its old target and subdivisions first and restore them after. Tap Start, turn the screen off at once, and listen. After the finish bell, wait 40 s, turn the screen on.
  Agent afterwards: `grep -E "AudioHardening|subdivision bell|Playing timer complete|Keep-alive" artifacts/screenoff.log`.
  → verify: EXPECT the owner heard bells at 1:00 and 2:00 and the finish bell; no `AudioHardening` line for the app; one "Keep-alive stopped" line about 30 s after "Playing timer complete notification". If bells were silent, paste the `AudioHardening` line (it says `level: partial` = no service, `level: full` = service without while-in-use) and stop.

- [x] 4.3 **Owner + Agent** — auto-advance chain with the screen off (spec "done" 5). Capture `chain`.
  > **RESULT (2026-11-03, capture `chain`, PID 32719) — PASSED; the forced frame works with the screen off.** Owner built a sequence of 12-second countdowns (0.2 min) with start bells, finish bells and a ~5 s chain gap, instead of two 1-minute items. Owner heard every start and finish bell.
  > - `10:03:43.791 toggleTimer … isPaused is now false` / `Playing start bell` → `10:03:43.853 Keep-alive started (timer), holders: 1` (the only start line of the run: the chained views took the update path).
  > - `10:03:47.010 PowerManagerService: Going to sleep due to power_button`; `10:03:47.584 Dozing...`; `wm_stop_activity` 10:03:47.573. Next `wm_resume_activity` at 10:04:24.170.
  > - With the screen off: `10:03:55.797 onTimerComplete called` → `10:04:01.347 toggleTimer … false` + `Playing start bell` (item 2 auto-started) → `10:04:13.349 onTimerComplete called` → `10:04:18.863 toggleTimer … false` + `Playing start bell` (item 3). Item 3 finished at 10:04:30.864 after the screen came on; owner exited at 10:04:36 → `Keep-alive stopped`.
  > - `AudioHardening` / `am_freeze` lines after 10:03:40: 0. Service not running afterwards (`isForeground=true` count 0).
  > - Earlier runs in the same capture (10:00:51 and 10:02:21) were the owner setting up; not evidence.
  Owner: use (or build) a sequence with auto-advance on whose first two items are 1-minute countdowns with auto-start; note any settings changed, to restore later. Start the first item, turn the screen off at once, wait about 2.5 minutes (plus the chain delay, 20 s by default), listen for both finish bells, then turn the screen on.
  Agent afterwards: `grep -E "toggleTimer called|onTimerComplete called|Keep-alive" artifacts/chain.log`.
  → verify: EXPECT two `onTimerComplete called` lines about (1 min + chain delay) apart while the screen was off, and both bells heard. If the second item only started when the screen came on, the forced frame did not work: do task 3.6, have the owner run `just update` again, rerun 4.3 to confirm the chain now waits with no `ForegroundService:WakeLock` held (`dumpsys power`) while the screen is off, record the evidence here, and add a follow-up note "chaining with the screen off" to the thread's handoff for a new thread.

- [x] 4.4 **Owner + Agent** — stopwatch double count fixed (spec "done" 6).
  > **RESULT (2026-11-03, read with `adb logcat -d`, PID 5531) — PASSED.** Owner had no stopwatch with time today, so made a new stopwatch item ("Test") and ran it twice.
  > - Run 1: `10:08:16.586 toggleStopwatch … false` → `10:09:12.347 exitStopwatchDisplay` (55.8 s) → `Saving progress. Total time: 0.93 min` (owner saw 0:56).
  > - Run 2 (reopened, display resumed from 0:56): `10:09:50.662 toggleStopwatch … false` → `10:10:10.088 … true` (19.4 s; owner saw 1:15) → `10:10:20.653 Saving progress. Total time: 1.25 min`.
  > - 0.93 + 0.32 = 1.25 min saved. The old code would have saved 0.93 + 1.25 = 2.18 min.
  Owner: pick a stopwatch item that already has time saved today (note the saved total from its history), open it, tap Start, run about 1 minute, exit (it saves).
  Agent: none needed unless a log is wanted.
  → verify: EXPECT the item's history entry for today shows saved total + ~1 minute (not 2 × saved + 1). Paste the before and after values.

- [x] 4.5 **Owner + Agent** — swipe-away leaves nothing behind (spec "done" 7). Capture `swipe`.
  > **RESULT (2026-11-03, no live capture — read with `adb logcat -d`) — PASSED; the manifest `android:stopWithTask` does the stop.** First try (10:05:36, 10:05:45): the owner swiped the *notification*, not the app — `notification_canceled …1002` reason 2 (user dismissal), service still `isForeground=true`, task still in recents; the notification came back with the next once-a-second update. Second try, app card swiped from recents:
  > - `10:06:14.162 am_foreground_service_start` / `Keep-alive started (timer), holders: 1` (countdown started).
  > - `10:06:20.057 am_foreground_service_stop … STOP_SERVICE` (system stop for `FLAG_STOP_WITH_TASK`, not the app's `STOP_FOREGROUND`), `10:06:20.061 notification_canceled …1002`, `10:06:20.198 wm_task_removed`, `10:06:20.203 am_kill … remove task`, `10:06:20.298 am_proc_died`, wake lock REL 10:06:20.299.
  > - At 10:06:47: `pidof` → no process; `dumpsys activity services … | grep -c ForegroundService` → 0. No restart alarm fired. Owner confirmed the notification went with the app.
  Owner: start a countdown, open the recent-apps view, swipe Daily Inc away, check the notification shade.
  Agent: `adb shell dumpsys activity services com.example.daily_inc | grep -c ForegroundService` after the swipe.
  → verify: EXPECT the notification gone and the count 0. Note: the swipe loses that session's unsaved time (as it does today).

- [x] PHASE COMPLETE: verify 4.1–4.5 results are pasted, every item setting changed for testing is restored (owner confirms), `flutter test --no-pub` still passes, and the artifacts folder holds only this app's filtered logs.
  > **2026-11-03:** 4.1–4.5 pasted above. `flutter test --no-pub` +113 all passed; analyze 1 pre-existing issue. Artifacts: `bg.log`, `bg2.log`, `screenoff.log`, `chain.log` only; 44 other-app `LauncherAppsService` lines (matched by `flutter` in other package names) removed, `.pid` files removed. **Waiting on the owner** to confirm the test items/sequence settings are restored (countdown "Test", the chain sequence, the new stopwatch "Test").

## Phase 5: Review fixes (2026-11-03)

Reviewers: CodeRabbit (`--agent --uncommitted --include-untracked --fresh`, 5 findings) and pi DeepSeek `deepseek-v4-pro` at `--thinking max` (3 findings). Both found the chain leak.

- [x] 5.1 **Chain hold leak with the screen off** (CodeRabbit major, DeepSeek major). `_navigateToNextTask` now schedules `KeepAliveService.release(this)` 30 s after the hand-off (spec §4). → verify: suite passes; on-phone recheck of a chain that ends with the screen off is still owed.
- [x] 5.2 **Edit screen held the wake lock** (CodeRabbit major). Both `_editItem`s release before opening the edit screen; the cancel path re-acquires (`_holdKeepAlive()`; stopwatch gained the same helper). → verify: suite passes.
- [x] 5.3 **RunClock ran backwards after a mid-run clock change** (CodeRabbit minor). Getter keeps the highest reading since `start`; new test "a clock set back after time has passed keeps the highest reading". → verify: 6/6 pass; with `return reading;` instead of `return _highest;` 4 passed / 2 failed (the new test and the backwards test); restored.
- [x] 5.4 **Spec log wording disagreed with the code** (DeepSeek nit) — spec §2 now quotes the real log lines.
- [x] 5.5 **4.2 overstated** (CodeRabbit major, doc) — result now names the screen-off subdivision-bell gap.
- Skipped: `dataSync` 6-hour limit when a download starts the service and a timer joins (CodeRabbit major) — needs a download and a timer of over ~6 h together; spec §2 already records the shared-type trade-off (Gate 2 C1/C5). No view-level tests (DeepSeek minor) — known: the suite has no widget tests (spec Constraints); views were checked on the phone.
- RESULT: `flutter test --no-pub` +114 all passed; `flutter analyze` 1 pre-existing issue.
  > **Closed at wrap-up (2026-11-03)** without the owner confirming the test items were restored — listed as an open item in review.md.
