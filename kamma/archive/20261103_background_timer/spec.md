# Spec — Keep timers running in the background and with the screen off

Thread: `20261103_background_timer` · Type: bug fix (Android behaviour) · No GitHub issue.

## Overview

The owner runs countdowns (and stopwatches, and auto-advance sequences of countdowns) and then uses other apps or turns the screen off. Today the countdown stops counting, and bells do not ring, until the app is back on screen.

Two things cause this, both verified (see "Verified facts" below):

1. **Android freezes the app.** On the owner's Pixel 8 Pro (Android 17), the cached-apps freezer froze the app's process several times this morning (`am_freeze` / `am_unfreeze` in `adb logcat -b events`, same PID — frozen, not killed). With the screen off the CPU can also suspend. `WakelockPlus` only keeps the *screen* on while the window is visible; it is not a CPU wake lock.
2. **The countdown counts ticks, not time.** Every 100 ms tick subtracts 0.1 s (`timer_view.dart:494`, `:528`; overtime adds 0.1 at `:447`; stopwatch adds 0.1 at `stopwatch_view.dart:358`, `:381`). Time spent frozen or asleep is never counted, so the countdown resumes from where it froze.

On top of that, Android 17 silences audio from any background app that has no foreground service, whatever its target SDK — so even an unfrozen app could not ring its bells with the screen off.

The fix is the standard one Android timer apps use: run a **foreground service** (ongoing notification + partial CPU wake lock) while a countdown or stopwatch runs, and **compute time from clock readings** instead of adding up ticks. The app already ships the `flutter_foreground_task` package for its update download, so no new dependency is needed.

## Current behaviour (main @ 7147243)

- `TimerView` (`lib/src/views/timer_view.dart`) runs one `Timer.periodic(100 ms)` per mode: overtime `_runOvertime` (`:428-465`), countdown with subdivisions (`:487-519`), countdown without (`:521-538`). Subdivision bells fire inside the tick when `floor(elapsed / interval)` passes `_lastTriggeredSubdivision`.
- `StopwatchView` (`lib/src/views/stopwatch_view.dart`) has the same two loops in `_runStopwatch` (`:344-389`).
- `_onTimerComplete` (`timer_view.dart:542-585`) plays the finish bell, sets `_isPaused = true`, saves, and — when `widget.autoAdvance` — waits `chainDelaySeconds` then calls `_navigateToNextTask` (`:797-862`), which `Navigator.pushReplacement`s a new `TimerView`; that view auto-starts in a post-frame callback (`:341-351`). `_isChainingNext` stops the old view's `dispose` from disabling the screen wakelock.
- The foreground service is used only by the update download: `lib/src/services/foreground_download_service.dart` (`init` once from `main.dart:26`; `startService` with `dataSync`, `callback: _noOpCallback`; `stop()`), called from `AppUpdateController._download` (`app_update_controller.dart:124`, `:131`, `:146`). The download starts automatically from the main list's `initState` (`daily_things_view.dart:183`).
- The manifest (`android/app/src/main/AndroidManifest.xml`) declares the plugin service with `android:foregroundServiceType="dataSync"` and permissions `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_DATA_SYNC`, `WAKE_LOCK`, `POST_NOTIFICATIONS`.
- **Stopwatch double count (pre-existing bug):** `_initializeState` seeds `_elapsedSeconds = _todaysAccumulatedMinutes * 60` (`stopwatch_view.dart:293-294`), and `_saveProgress` saves `_todaysAccumulatedMinutes + _elapsedSeconds / 60` (`:421-422`). Reopening an item with 5 min saved today and running 1 min saves 11 min instead of 6.

## What it should do

### 1. Time comes from clock readings — new `lib/src/core/run_clock.dart`

A small class both views use:

```dart
/// Measures running time from clock readings, so time the app spends frozen
/// or asleep in the background still counts.
class RunClock {
  RunClock({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;
  DateTime? _startedAt;
  double _startSeconds = 0;

  /// Starts measuring from [fromSeconds]; [seconds] then grows with real time.
  void start(double fromSeconds) {
    _startSeconds = fromSeconds;
    _startedAt = _now();
  }

  double get seconds {
    final startedAt = _startedAt;
    if (startedAt == null) return _startSeconds;
    final ms = _now().difference(startedAt).inMilliseconds;
    // A clock set backwards must not run the timer backwards.
    return _startSeconds + (ms < 0 ? 0 : ms) / 1000.0;
  }
  // After review (2026-11-03) the getter keeps the highest reading since the
  // last start(), so a clock set back mid-run holds the time instead of
  // running it backwards. See the code for the current form.
}
```

- `DateTime.now()` (wall clock) is chosen over `Stopwatch` (monotonic) because the monotonic clock stops while the phone is in deep sleep; the owner expects a 20-minute session to mean 20 real minutes. Trade-off, accepted: if the phone's clock is set *forward* by hand during a session, the countdown jumps forward by the same amount. Automatic time sync corrects by milliseconds to seconds, and time-zone or daylight-saving changes do not move `DateTime` differences (they are taken in UTC microseconds). A backward change is clamped to zero. Android's boot-time clock would avoid both, but needs a platform channel; not worth it for a hand-set clock mid-session (Gate 2 D1, rejected).
- Each view owns one `final RunClock _clock = RunClock();`. Every place that starts a tick loop calls `_clock.start(<current value>)` first; each tick sets the value from `_clock.seconds`. No stop call is needed: a paused view cancels its `Timer` and the value keeps its last tick (at most 100 ms stale, as today).
  - Countdown (both loops): `final totalSeconds = _todaysTargetMinutes * 60; _clock.start(totalSeconds - _remainingSeconds);` tick: `_remainingSeconds = totalSeconds - _clock.seconds;`
  - Overtime: `_clock.start(_overtimeSeconds);` tick: `_overtimeSeconds = _clock.seconds;`
  - Stopwatch (both loops): `_clock.start(_elapsedSeconds);` tick: `_elapsedSeconds = _clock.seconds;`
  - `_preciseElapsedSeconds` keeps its current formulas, now fed by the clock-based values.
- When a countdown tick finds `_remainingSeconds <= 0`, it sets `_remainingSeconds = 0` before calling `_onTimerComplete`, so a late tick after a catch-up never saves more than the target as countdown time (overtime is the only way to exceed it, as today).
- Subdivision bells keep their existing `currentSubdivision > _lastTriggeredSubdivision` check, which already rings **once** per tick even if one catch-up tick crosses several subdivisions (Gate 1 F6, accepted).
- The tick interval stays 100 ms (it drives the on-screen display; nothing is drawn while in the background).
- The time spent inside the edit screen (`_editItem`) is still not counted: the cancel path calls `_runCountdown`/`_runOvertime`/`_runStopwatch` again, which restart the clock from the current value — same as today.

### 2. One shared keep-alive service — new `lib/src/services/keep_alive_service.dart`

`flutter_foreground_task` has exactly one service: a second `startService` returns `ServiceRequestFailure(ServiceAlreadyStartedException)` and `stopService` stops it for everyone (plugin `flutter_foreground_task.dart:99-140`). The download and the timers must therefore share it through a holder list (Gate 1 F2, Blocker, accepted). This file **replaces** `foreground_download_service.dart`, which is deleted.

```dart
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
  // const constructor + final fields
}

class KeepAliveService {
  static const Object download = 'download'; // holder token for the update download
  static final List<Object> _holders = [];

  static Future<void> acquire(Object holder, KeepAliveKind kind,
      {required String title, required String text});
  static Future<void> update(Object holder, {required String text});
  static Future<void> release(Object holder);
}
```

State: `_holders` (ordered list of holder objects, most recent last), `_texts` (a `Map<Object, (String, String)>` of each holder's latest title and text), and `_queue` (a `Future<void>`, initially `Future.value()`).

**All three methods run one at a time.** Each public method appends its body to `_queue` (`final op = _queue.then((_) => body()); _queue = op.catchError((_) {}); return op;`), so no `acquire`, `update` or `release` interleaves with another at an `await`. This removes two races Gate 2 found: a timer's `init` overwriting the download's static options between the download's `init` and `startService` (D3), and a `stopService` still in flight while a new `acquire` sees the service as running and skips the start (D4). The body catches and logs its own errors, so one failure never blocks later calls.

Behaviour (all three methods return at once, doing nothing, when `!KeepAliveService.isAndroid`). Every plugin call named below — the running check, `init`, `startService`, `updateService`, `stopService` — goes through `KeepAliveService.plugin` (`isRunning`, `start`, `update`, `stop`; see "Test seam"), never straight to `FlutterForegroundTask`:

- **acquire**: move `holder` to the end of `_holders` (remove, then add) and store `_texts[holder] = (title, text)`. If `await FlutterForegroundTask.isRunningService`, call `updateService(notificationTitle: title, notificationText: text)` and return — no second start, so a chained view never starts a service from the background. Otherwise call `plugin.start(kind, title, text)`, whose real version does `FlutterForegroundTask.init(androidNotificationOptions: AndroidNotificationOptions(channelId: kind.channelId, channelName: kind.channelName, channelDescription: kind.channelDescription, onlyAlertOnce: true), iosNotificationOptions: const IOSNotificationOptions(), foregroundTaskOptions: ForegroundTaskOptions(eventAction: ForegroundTaskEventAction.nothing(), autoRunOnBoot: false, allowWakeLock: true, allowWifiLock: kind.wifiLock, allowAutoRestart: false))` — `stopWithTask` left unset, see below; for `KeepAliveKind.download` only, call `FlutterForegroundTask.requestNotificationPermission()` (keeps today's download behaviour); then `startService(serviceId: 1002, serviceTypes: [kind.type], notificationTitle: title, notificationText: text)` with **no `callback`** (no task-handler Dart code runs; Gate 1 F9). `init` runs right before each fresh start, so each kind gets its own channel (Gate 1 F19).
- **update**: no-op unless `holder` is in `_holders`. Otherwise store `_texts[holder]` with the new text (title unchanged). Only when `_holders.isNotEmpty && identical(_holders.last, holder)` — the most recent holder owns the notification — call `updateService(notificationText: text)`. So download progress never overwrites a running timer's text.
- **release**: remove `holder` from `_holders` and `_texts` (no-op if absent — makes double release and late release safe). If `_holders` is now empty: call `stopService()` only if `await FlutterForegroundTask.isRunningService` (a swiped-away or never-started service is not an error, Gate 2 D6). If holders remain and the released holder was the last one, re-apply the new last holder's stored title and text with `updateService` (Gate 2 D5), so a finished timer's time does not stay on top of a running download.
- Every `ServiceRequestResult` from `startService`/`stopService` is checked; a `ServiceRequestFailure` is logged with `Logger('KeepAliveService').warning('Keep-alive <action> failed: ${result.error}')`. A successful start logs `Keep-alive started (<kind>), holders: <n>` and a successful stop logs `Keep-alive stopped` (Gate 1 F11; wording matched to the code after review, 2026-11-03). `updateService` failures log at `warning` too.
- `allowWakeLock: true` makes the plugin hold a `PARTIAL_WAKE_LOCK` (plugin `ForegroundService.kt:427-447`) — this is what keeps the CPU (and the Dart timers and bells) running with the screen off. The Wi-Fi lock is off for timers (Gate 1 F8, accepted).
- **Swipe-away is handled by the manifest, not the Dart `stopWithTask` option** (corrected 2026-11-03 after task 4.1 failed). On plugin 9.2.2, `stopWithTask: true` makes `ForegroundService.onStartCommand` install `TrackVisibilityUtils`, which calls `stopForegroundService()` as soon as no activity is resumed — the service died 15 ms after the owner left the app (`artifacts/bg.log`, 09:27:40). The tracker is a process-wide singleton that is never uninstalled, so even a per-kind `true` would leave it armed for later starts in the same process. The option is therefore left **unset** (`null`): the plugin then removes its `STOP_WITH_TASK` pref, never installs the tracker, and `ForegroundServiceUtils.isSetStopWithTaskFlag` falls back to the manifest's `FLAG_STOP_WITH_TASK` (§3). With that flag Android itself stops the service when the task is swiped away, and the plugin returns `START_NOT_STICKY` and schedules no restart alarm. Without it, a swipe would destroy the Flutter engine without running any `dispose`, and the service and its wake lock would run on with no owner.
- `allowAutoRestart: false` stops the plugin restarting a service that has no Dart owner left.
- Download behaviour versus main: the old download service left `stopWithTask` unset too, so it already survived backgrounding; that is kept. The one change for the download is that a swipe-away now stops its service (before, the plugin set a restart alarm and the notification stayed with no download behind it).
- The service keeps the type, channel and lock options of whichever holder started it. If the download started it (`dataSync`, "App update" channel, Wi-Fi lock on) and a timer joins, the timer runs under those until the service stops; on Android 17 at target 36 any non-`shortService` service satisfies the background-audio rule, and the partial wake lock is held either way. Restarting the service to switch kinds is not worth the gap it would open (Gate 2 C1/C5, documented).

**Test seam.** The holder logic is the riskiest new code and the plugin cannot run in `flutter test`. The service therefore calls the plugin through a small replaceable object:

```dart
@visibleForTesting
abstract class KeepAlivePlugin {
  Future<bool> get isRunning;
  Future<ServiceRequestResult> start(KeepAliveKind kind, String title, String text); // init (+ download permission request) + startService
  Future<ServiceRequestResult> update({String? title, required String text});
  Future<ServiceRequestResult> stop();
}

class KeepAliveService {
  @visibleForTesting
  static KeepAlivePlugin plugin = _FlutterForegroundTaskPlugin(); // the real calls
  @visibleForTesting
  static bool isAndroid = Platform.isAndroid;
  @visibleForTesting
  static void resetForTest() { _holders.clear(); _texts.clear(); _queue = Future.value(); }
  ...
}
```

`test/keep_alive_service_test.dart` sets `isAndroid = true` and a fake plugin that records calls and tracks "running", and asserts: first acquire starts once; a second holder's acquire updates and does not start; releasing the first of two holders does not stop; releasing the last stops once; release of an unknown holder does nothing; `update` from a holder that is not last makes no plugin call; releasing the top holder re-applies the next holder's title and text; and a release followed at once by an acquire (not awaited between) ends with the service running.

**Download call sites** (`app_update_controller.dart`) become:
- `:124` → `await KeepAliveService.acquire(KeepAliveService.download, KeepAliveKind.download, title: 'Downloading update…', text: 'Preparing download');`
- `:131` → `KeepAliveService.update(KeepAliveService.download, text: 'Downloading update… ${(progress * 100).toStringAsFixed(0)}%');` (the percentage formatting moves here from the deleted file)
- `:146` → `await KeepAliveService.release(KeepAliveService.download);`
- `main.dart`: remove the `foreground_download_service.dart` import (`:9`) and the `ForegroundDownloadService.initialize();` call (`:26`); init now happens inside `acquire`.

### 3. Manifest — `android/app/src/main/AndroidManifest.xml`

- Add `<uses-permission android:name="android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK"/>` next to the existing `FOREGROUND_SERVICE_DATA_SYNC` line.
- Change the plugin service to `android:foregroundServiceType="dataSync|mediaPlayback"`. Keep `dataSync` — dropping it breaks the update download (Gate 1 F1, Blocker, accepted).
- Add `android:stopWithTask="true"` to the same `<service>` element, so Android stops the service when the app is swiped away from recent apps (§2 explains why this is not the Dart option).
- Nothing else changes.

### 4. When each view holds the service

Each view passes **its own `State` object (`this`)** as the holder, so one view's late release can never drop another view's hold.

`TimerView` (`_TimerViewState`):
- **acquire** at the end of the start branch of `_toggleTimer` (after the overtime/countdown branch is chosen, `:374-414`): title `_currentItem.name`; text from `_keepAliveText()` — `<mm:ss> left` for a countdown, `Overtime +<mm:ss>` in overtime (owner request 2026-11-03, §7). This covers taps, auto-start, and starting overtime.
- **release** in the pause branch of `_toggleTimer` (`:415-424`).
- **finish without auto-advance**: in `_onTimerComplete` where `!widget.autoAdvance` (`:572-575`), do not release at once — the finish bell is up to 24 s long (longest bundled bell `bell1.mp3` = 23.8 s by `ffprobe`; bells can only be bundled assets, `audio_helper.dart` uses `AssetSource`). Schedule `Future.delayed(const Duration(seconds: 30), () { if (_isPaused) KeepAliveService.release(this); })`. If the owner starts overtime within 30 s, `_isPaused` is false and the hold stays (Gate 1 F4, accepted).
- **finish with auto-advance**: keep the hold through the dwell and the hand-off. `_navigateToNextTask` then schedules `release(this)` 30 s later (added after review 2026-11-03): `dispose` waits for the route transition, which draws no frames with the screen off, so a chain that ends — or reaches a non-countdown item or one without auto-start — with the screen off would otherwise hold the wake lock until the screen comes on. An immediate release would stop the service before the next view's first frame acquires it, and Android refuses a new start from the background.
- **release** in `_exitTimerDisplay` next to `WakelockPlus.disable()` (`:608`). If the owner taps Cancel and the timer was running, the existing `_toggleTimer()` call re-acquires.
- **release** in `_editItem` before the edit screen opens, since nothing counts while it is open; the edit-cancelled path re-acquires (`_holdKeepAlive()`) when the timer resumes (changed after review 2026-11-03: releasing only on return left the wake lock held for as long as the edit screen stayed open).
- **release** in `dispose` (`:355-368`), always — not gated on `_isChainingNext`; the next view has its own hold.

`StopwatchView` (`_StopwatchViewState`):
- **acquire** in the start branch of `_toggleStopwatch` (`:319-331`): title `_currentItem.name`, text `<mm:ss>` elapsed from `_keepAliveText()` (§7).
- **release** in its pause branch (`:332-339`), in `_exitStopwatchDisplay` next to `WakelockPlus.disable()` (`:399`), and in `dispose` (`:303-314`).
- **release** in `_editItem` (`:817-866`) before the edit screen opens; the edit-cancelled path re-acquires when the stopwatch resumes. The updated-item branch cancels the tick but leaves `_isPaused` false (a pre-existing quirk this thread does not change), so without the release the service and wake lock would stay on with nothing counting (Gate 2 C2/D2, accepted; release point moved after review 2026-11-03).

### 5. Auto-advance chains keep going with the screen off (owner decision)

Flutter disables frames while the app is hidden or paused (`flutter/packages/flutter/lib/src/scheduler/binding.dart` `handleAppLifecycleStateChanged`), and the next `TimerView` is only built — and only auto-starts — inside a frame. In `_navigateToNextTask`, straight after `Navigator.pushReplacement(...)` (`:839-855`):

```dart
// No frames are drawn while the screen is off, and the next timer only
// builds (and auto-starts) inside a frame.
if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
  WidgetsBinding.instance.scheduleForcedFrame();
}
```

(`WidgetsBinding` extends `SchedulerBinding`, so no new import is needed.)

`scheduleForcedFrame` is documented to run a frame "even if the device's screen is turned off". One frame builds the new route (its `initState` runs and registers the auto-start post-frame callback, which runs at the end of that same frame). The route's slide animation and the old view's `dispose` wait until the screen is back on — the old view's hold stays meanwhile, so there is no gap. If this does not work on the owner's phone, record the evidence and split chaining-with-screen-off into a follow-up thread (owner's instruction); everything else in this spec stands without it. In that case one more change is required in this thread, as plan task 3.6 (Gate 2 D7, accepted): the old view must not hold the service while the chain waits for the screen, or the wake lock stays on for as long as the screen stays off. Replace the forced-frame block with `if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) KeepAliveService.release(this);` at the same place; the next view then starts when the screen comes on, and its tap-free auto-start acquires again while the app is visible.

### 7. Live time in the notification (owner request 2026-11-03)

The owner asked for the notification to show the running time. The plugin has no notification chronometer (checked 9.2.2 and 10.0.0: no `setUsesChronometer`), so each view rewrites the text itself through `KeepAliveService.update`:

- `TimerView`: `_keepAliveText()` returns `'${formatMinutesToMmSs(_remainingSeconds / 60)} left'`, or `'Overtime +${formatMinutesToMmSs(_overtimeSeconds / 60)}'` in overtime (`TimerLogicHelper.formatMinutesToMmSs`, the formatter the screen uses).
- `StopwatchView`: `_keepAliveText()` returns `formatMinutesToMmSs(_elapsedSeconds / 60)` (the view's own `TimerLogicHelper`).
- Each view keeps `String? _notifiedText`. The acquire sets it; each tick calls `_notifyKeepAlive()` after its `setState`, which sends an update only when the text changed — about once a second, not ten times. The plugin rebuilds the whole notification on every update (`ForegroundService.updateNotification`).
- No message case: the owner confirmed only countdown, overtime and stopwatch times are shown. After a finish without auto-advance the text stays `00:00 left` until the release 30 s later.
- Owner report the same day: with the build from Phase 3, bells rang only on return to the app. That is the §2 `stopWithTask` failure (service stopped on leaving, app frozen, no ticks); task 4.1 now checks bells while away.

### 6. Stopwatch double count (owner decision: fix here)

In `StopwatchView._saveProgress` (`:421-422`) save `_elapsedSeconds / 60` as the day's total — `_elapsedSeconds` already starts from today's saved total (`:294`). `_todaysAccumulatedMinutes` stays for `_saveCommentOnly` (`:484`). The on-screen time is unchanged. Example: 5 min saved, run 1 min → saves 6. Entries already double-counted stay as they are.

## Assumptions & uncertainties

Verified this session (source, device, docs):
- Phone: Pixel 8 Pro, Android 17 (SDK 37), app 1.6.9+38, targetSdk 36; not exempt from battery optimisation; `am_freeze` events for the app's PID; `POST_NOTIFICATIONS` granted.
- Android 17 background audio rule (https://developer.android.com/about/versions/17/changes/bg-audio): all apps need a visible activity or a non-`shortService` foreground service; target-37 apps also need the service started while visible. The fix starts the timer's service from a tap or from an existing hold, so it is also ready for target 37.
- FGS types (https://developer.android.com/develop/background-work/services/fgs/service-types): `mediaPlayback` needs only `FOREGROUND_SERVICE_MEDIA_PLAYBACK`, no runtime prerequisite, no documented time limit.
- Plugin 9.2.2 behaviour: single service, `ServiceRequestFailure` instead of throwing, partial wake lock, `allowAutoRestart` option, `stopWithTask` = "stop when no activity is resumed" when set to true (`TrackVisibilityUtils`; found on the phone in task 4.1, see §2), `callback` optional (with `null` no Dart entry point runs; the plugin still creates an engine object, `ForegroundTask.kt:46-68`).
- `TimerStateHelper.updateStateOn*` helpers that also do `-= 0.1` have no callers (dead code; not touched).

Not verified — must be proven on the phone (plan tasks):
- That a running `mediaPlayback` service with a partial wake lock stops the freezer and keeps Dart `Timer`s and `audioplayers` bells running with the screen off on Android 17. Expected from the docs; not yet observed.
- That `scheduleForcedFrame` runs a frame with the screen off on this phone (item 5).
- That tapping the ongoing notification brings the running app back (plugin default opens the launch activity; `MainActivity` is `singleTop`).

Accepted Gate-1 findings (see `egm/gate1.md`): F1 manifest type/permission (Blocker); F2 single-service sharing via holder list (Blocker); F4 explicit hold points not tied to `_isPaused` (Major); F6 bells ring once after catch-up (Nit); F8 no Wi-Fi lock for timers (Major); F9 no task callback (Major); F10 silenced-audio check on device (Major); F11 log start/stop failures (Blocker); F19 init right before each start (Major); F20 one clock helper for both views (Major); F22 keep one service alive across the chain (Major).

Other assumptions:
- Old history entries were recorded with the screen held on, where ticks ≈ clock time, so switching to clock readings does not need a data migration (Gate 1 F17, rejected).
- Battery cost: one partial wake lock for the length of a running session plus 10 ticks/s of arithmetic with no drawing. This is the price of bells with the screen off; the service stops on pause, exit, and 30 s after a finish.
- Holder races are removed by running every keep-alive call one at a time (§2). A plugin call can still fail for its own reasons; that is logged, and the holder list still keeps the service from being stopped early.
- The timer path does not ask for notification permission; `NotificationService.requestPermissions()` already asks at app start (`main.dart:47`), it is granted on the phone, and a foreground service runs even when its notification is hidden (Gate 2 C4, rejected).

## Constraints

- No new dependency. No change to `HistoryEntry` or any saved format.
- Android only for the service; on Linux/iOS `KeepAliveService` does nothing. The clock change applies on every platform.
- Never `adb uninstall` or `pm clear` (wipes data). Install with `just update` (`adb install -r`, same keystore).
- No widget tests exist for `TimerView`/`StopwatchView`; a green `flutter test` says nothing about view behaviour. Every view behaviour here is checked on the phone.
- Keep existing comments; comment only to explain why.
- Do not bump `pubspec.yaml` here — `adb install -r` accepts the same versionCode (38).

## How we'll know it's done

1. `flutter test --no-pub` passes, including new `test/run_clock_test.dart` and `test/keep_alive_service_test.dart`; `flutter analyze` shows no new issues.
2. Phone, countdown, other app: start a countdown, switch to another app for 2 minutes, come back — subdivision bells that fall due while away ring on time, not on return (owner report 2026-11-03); the remaining time matches the wall clock within 1 s; no `am_freeze` for the app while it runs; `adb shell dumpsys activity services com.example.daily_inc` shows the plugin service in the foreground with type `mediaPlayback`.
3. Phone, screen off: a 3-minute countdown with 3 subdivisions, screen turned off right after start — subdivision bells at 1:00 and 2:00 and the finish bell are heard; `adb logcat -d | grep AudioHardening` shows no line for the app.
4. The ongoing notification shows the item name and the live time (time left for a countdown, `Overtime +mm:ss` in overtime, elapsed for a stopwatch), changing once a second; it disappears on Pause at once, and about 30 s after a finish.
5. A sequence of two short countdowns with auto-advance and auto-start runs to the end with the screen off, both finish bells heard — or, if the forced frame fails, the evidence is recorded and a follow-up thread is named.
6. Stopwatch: an item with time saved today, reopened and run for 1 minute, saves (saved + 1) minutes.
7. Swiping the app away during a countdown removes the notification.

## What's not included

- Exact-alarm notifications as a replacement or safety net for the service (Gate 1 F3, rejected: bells are silenced without a service, and per-item bells cannot be notification sounds).
- Saving the start time to survive the app being killed (F5, rejected: the phone freezes, it does not kill).
- A "finished" notification, or notification buttons (pause/stop).
- An `Ends at <clock time>` line in the notification (owner chose "time left only", 2026-11-03).
- A battery-optimisation exemption prompt (`REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` stays declared and unused). Add only if the phone test shows the service is not enough.
- Raising `targetSdk` to 37.
- The stopwatch "Stop" label, reminder-tap routing, and the stopwatch edit path that leaves `_isPaused` false with the tick cancelled (pre-existing, unrelated).
- The known first-tick subdivision bell when a stopwatch resumes restored time (`CLAUDE.md` note) — unchanged.

## Review record

EGM review files are in `kamma/threads/20261103_background_timer/egm/`:
- `brief.md` — request, verified facts, hypothesis.
- `gate1.md` — 6 DeepSeek (pi) reviewers; 23 deduplicated findings: 11 accepted, 9 rejected, 3 escalated (all three answered by the owner).
- `gate2.md` — 2 DeepSeek (pi) reviewers (comprehension, design critic); 12 deduplicated findings: 9 accepted, 3 rejected, 0 escalated.
- `gate3.md` — plan readiness: DeepSeek timed out (900 s, no output), retry stopped by the owner; rerun on a Claude Haiku subagent. 8 findings: 8 accepted, 0 rejected, 0 escalated; no Blockers.
