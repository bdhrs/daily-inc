# Gate 1 — idea stress-test

Backend: pi `--provider deepseek --model deepseek-v4-pro --thinking high --tools read --no-mcp -nc -ne -ns --no-session`. Smoke probe passed (read `kamma/tech.md`, returned its first line, 10 s). Six reviewers, one lens each, run in parallel with a 900 s cap; all six exited 0. No backend switch.

## Raw findings

### Lens: contrarian

## Findings

**Blocker** — The manifest cannot start a `mediaPlayback` foreground service.
Evidence: `android/app/src/main/AndroidManifest.xml:58` declares the plugin service with `android:foregroundServiceType="dataSync"` only, and the only FGS-type permission present is `FOREGROUND_SERVICE_DATA_SYNC` (`AndroidManifest.xml:15`). `ForegroundDownloadService.startAppDownload` currently passes `dataSync` (`lib/src/services/foreground_download_service.dart:38`).
Failure: On Android 14+ the proposed `serviceTypes: [ForegroundServiceTypes.mediaPlayback]` will throw `SecurityException`/`MissingForegroundServiceTypeException` because the type is not declared and `FOREGROUND_SERVICE_MEDIA_PLAYBACK` is missing.
Fix: add the permission and `dataSync|mediaPlayback` — or drop the FGS (see below).

**Blocker** — "Shared so neither stops the other" is false for this plugin.
Evidence: `flutter_foreground_task.dart:116-118` throws `ServiceAlreadyStartedException` when a service is already running, and `AppUpdateController._download` unconditionally calls `ForegroundDownloadService.stop()` in `finally` (`lib/src/services/app_update_controller.dart:143`).
Failure: A timer service running during an auto-update download, or a download running when the timer starts, will make the second `startService` fail; the download's `stop()` will also stop the timer service. This is a single-service API with no two-owner semantics.
Fix: explicit coordination/queueing, or avoid sharing the plugin between two owners.

**Major** — The foreground service is unnecessary (YAGNI). The app already has `flutter_local_notifications` and `NotificationService._zonedScheduleWithFallback` using `AndroidScheduleMode.exactAllowWhileIdle` (`lib/src/services/notification_service.dart:49`), plus `SCHEDULE_EXACT_ALARM`/`USE_EXACT_ALARM` (`AndroidManifest.xml:11-12`).
Simpler standard solution: at timer start, schedule a one-shot exact notification for the finish time (bell as a raw-resource sound) and compute remaining/elapsed from wall-clock timestamps. A stopwatch needs no background execution at all: elapsed = `now - persistedStart`. This eliminates the FGS, ongoing notification, wake lock, and the download conflict.

**Major** — "Stop on pause" contradicts "keep alive until the bell has played / across chaining."
Evidence: `_onTimerComplete` sets `_isPaused = true` immediately (`lib/src/views/timer_view.dart:555`) before `_audioHelper.playTimerCompleteNotification` (`timer_view.dart:551`) and before the auto-advance dwell/navigation.
Failure: a naive "stop when `_isPaused`" stops the service at completion, cutting the bell and the chained next timer's auto-start.
Fix: distinguish user-paused from completed/awaiting-advance state.

**Major** — The plan does not persist the start clock reading. `_remainingSeconds`/`_elapsedSeconds` live only in widget state and are saved only on exit/completion. If the process is killed (force-stop, reboot, low memory), the session is lost. Clock-based recomputation is incomplete without persisting a start/end timestamp to `shared_preferences`/`DataManager`.

**Nit** — Wall-clock recompute must also drive subdivision bells, not just the display. Both views fire subdivision bells inside the 100 ms tick (`timer_view.dart:511-515`, `stopwatch_view.dart:363-367`); bells missed while backgrounded will not fire on resume unless each subdivision is also scheduled as an exact alarm.

**Nit** — `mediaPlayback` is the wrong FGS type for a habit timer; Android expects `specialUse` (with a subtype) for non-media long-running timers, and a continuous partial wake lock drains battery for no benefit versus exact alarms.

### Lens: cost

## Findings

**Blocker — The proposed `mediaPlayback` FGS cannot start with the current manifest, and `dataSync` carries a hard daily quota.**
Evidence: `android/app/src/main/AndroidManifest.xml:63` declares the plugin service with `android:foregroundServiceType="dataSync"` only, and the manifest grants `FOREGROUND_SERVICE` + `FOREGROUND_SERVICE_DATA_SYNC` but not `FOREGROUND_SERVICE_MEDIA_PLAYBACK`. On targetSdk 36 / Android 17, `startForeground()` with an undeclared type throws (`SecurityException` / `ForegroundServiceTypeException`), so the timer's `mediaPlayback` service would fail to start. Meanwhile reusing `dataSync` (Android 15+) burns the 6 h / 24 h type budget: each 60-minute timer consumes 1 h, and the update download (same type, `foreground_download_service.dart:39`) competes for it; after ~6 hours/day `startForeground` starts throwing for both. Fix: declare `android:foregroundServiceType="dataSync|mediaPlayback"` and add `FOREGROUND_SERVICE_MEDIA_PLAYBACK`; don't run the countdown as `dataSync`.

**Major — The timer would hold a partial CPU wake lock (and a WiFi high-perf lock) for the full 60 minutes with the screen off.**
Evidence: `foreground_download_service.dart:22-27` sets `allowWakeLock: true` and `allowWifiLock: true` in the single global `FlutterForegroundTask.init`; `ForegroundService.kt:431` acquires `PowerManager.PARTIAL_WAKE_LOCK` (`setReferenceCounted(false)`) and `ForegroundService.kt:441` acquires `WIFI_MODE_FULL_HIGH_PERF`, both released only at `stopService` (`ForegroundService.kt` `releaseLockMode`). Because the timer FGS reuses the same global init, a 60-minute screen-off countdown keeps the SoC from suspending and holds WiFi in high-perf mode for an hour — the dominant battery cost of the whole approach, and it defeats Doze's deep-idle. Fix: for the timer, re-init with `allowWakeLock: false, allowWifiLock: false` (or don't hold a wake lock at all). A countdown only needs an exact alarm (`AlarmManager.setExactAndAllowWhileIdle`) for the finish bell, with the FGS raised only around the bell.

**Major — Single-service contention: the timer and the auto update download silently clobber each other.**
Evidence: `flutter_foreground_task.dart:114` throws `ServiceAlreadyStartedException` if the service is already running; `daily_things_view.dart:183` auto-starts `checkAndMaybeDownload` from the main list's `initState`, and `app_update_controller.dart:146` stops it in `finally`. If the user starts a 60-minute timer and then the list is shown, `startAppDownload` gets a `ServiceRequestFailure` and the update silently aborts; conversely, if a download is in flight, the timer's `startService` fails and the countdown stays unprotected. Fix: queue/serialize the two FGS uses (or merge them), and check `isRunningService` before starting the timer, not just assume success.

**Major — The existing no-op callback still spawns a background Flutter engine/isolate for the whole service lifetime.**
Evidence: `foreground_download_service.dart:40` passes `callback: _noOpCallback`; `flutter_foreground_task` runs that callback in a dedicated background isolate (`ForegroundService.kt` `createForegroundTask()` → `ForegroundTask`). A timer helper copied from this pattern would keep a second engine/isolate resident for 60 minutes (~tens of MB and extra GC), contradicting the "no task-handler isolate" hypothesis. Fix: start with `callback: null` if the plugin supports it (verify), or use a non-Flutter task runner; the countdown needs only a foreground ticket, not a task isolate.

**Nit — The 100 ms tick is not the cost driver; it does no drawing with the screen off.**
Evidence: `timer_view.dart:494`, `:528`, `:447` and `stopwatch_view.dart:358`, `:381`. With lifecycle paused/hidden Flutter suppresses frames, so each `Timer.periodic(100ms)` fires ~36,000 times/hour doing `setState` + float math that never renders until resume. That CPU is negligible next to the held wake lock. It matters only because it is the wrong time source (frozen CPU loses time) and, if the wake lock is removed in favor of alarms, it becomes a pointless source of wakeups. Fix: compute remaining/elapsed from clock readings; drop the periodic tick to a one-shot alarm.

### Lens: ux

## Goldfish review — UX & developer ergonomics

**Blocker — Timer silently loses time when the screen is off or app is frozen.**
`lib/src/views/timer_view.dart:447` (`_overtimeSeconds += 0.1`), `:494` and `:528` (`_remainingSeconds -= 0.1`), `lib/src/views/stopwatch_view.dart:358` (`_elapsedSeconds += 0.1`).
The countdown/stopwatch advances by counting 100 ms ticks inside `Timer.periodic`. When Android 17 freezes the process or the CPU sleeps, those ticks never run, so the display is behind real elapsed time when the user returns — with no badge or message that time was lost. Other Android timers compute from a start timestamp. Fix: store a start `DateTime` (and paused offset) and derive remaining/elapsed from wall clock.

**Blocker — No completion cue when backgrounded/screen off.**
`lib/src/views/helpers/audio_helper.dart:16-18` fires `_audioPlayer.play(...)` without awaiting and from the main isolate; `timer_view.dart`/`stopwatch_view.dart` never start a foreground service; `android/app/src/main/AndroidManifest.xml:65` declares the plugin service only as `dataSync`.
Failure: with the screen off, the finish bell is silenced on Android 17 (no FGS), no notification is posted, and auto-advance (`timer_view.dart:582` `Future.delayed` → `:839` `Navigator.pushReplacement`) stalls without frames. The user gets zero feedback that the timer finished, and may return to a stale screen. Fix: run a `mediaPlayback` FGS while timing, post a completion notification via `NotificationService`, and drive auto-advance from wall-clock scheduling rather than UI timers.

**Major — Permission denial is silently swallowed.**
`lib/main.dart:47` calls `_notificationService.requestPermissions()` and discards the `bool`; nothing gates scheduling or timer start on `hasRequiredPermissions()` (`notification_service.dart:118-135`). If the user denies `POST_NOTIFICATIONS`/exact alarms, nag reminders and any future FGS timer notification vanish with no explanation or settings link. Fix: check the result, explain why notifications are needed, and deep-link to settings.

**Major — Stopwatch "Stop" button only pauses.**
`lib/src/views/stopwatch_view.dart:813-815` returns `'Stop'`, but `_toggleStopwatch` sets `_isPaused = true` and keeps `_elapsedSeconds`, then `'Start'` resumes. In standard Android timer apps, "Stop" finishes or resets; here it behaves like Pause, which is surprising and inconsistent with the countdown's "Pause" label (`timer_view.dart:948-955`). Fix: label it "Pause", or make Stop finalize.

**Nit — Notification tap ignores the item payload.**
`lib/src/services/notification_service.dart:493-495` pops to the first route and only handles `weekly_review`; tapping "It's time to do it!" lands on the list, not the specific task. Users expect the tap to open the task. Fix: route on `response.payload` (item id).

**Nit — Shared FGS notification/content will collide with auto-update.**
`lib/src/views/daily_things_view.dart:183` triggers update download on startup; `lib/src/services/app_update_controller.dart:146` stops the service in `finally`. If the timer reuses the single plugin service, the timer's notification is replaced by "Downloading update…" or killed entirely. Fix: separate service id/channel for timer vs download, or serialize ownership explicitly.

### Lens: migration

## Findings

**1. Blocker — One FGS cannot serve both the timer and the update download; the download's `finally` kills the timer service.**
Evidence: `lib/src/services/app_update_controller.dart:124` and `:146`; `lib/src/services/foreground_download_service.dart:34-40`; plugin `flutter_foreground_task.dart:111` (`if (await isRunningService) throw ServiceAlreadyStartedException()`) and `:145` (`stopService` stops for everyone).
Scenario: `checkAndMaybeDownload` auto-runs from `daily_things_view.dart:183`. If the timer FGS (`mediaPlayback`) is running, `startAppDownload()` gets `ServiceRequestFailure` (the plugin returns, never throws) and the result is ignored; the download then runs without the partial wake lock, and `_download`'s `finally` calls `ForegroundDownloadService.stop()`, stopping the running timer FGS mid-countdown. The reverse also holds: with an update FGS running, the timer's `startService` silently fails and the countdown has no wake lock/audio.
Fix: never share one plugin service. Use a second service component or ownership arbitration; check `ServiceRequestResult`; only stop a service this feature actually started.

**2. Blocker — Changing the manifest type to `mediaPlayback` only breaks the existing update-download service on every install.**
Evidence: `android/app/src/main/AndroidManifest.xml:53-56` (`foregroundServiceType="dataSync"`); `lib/src/services/foreground_download_service.dart:38` (`serviceTypes: [ForegroundServiceTypes.dataSync]`).
Scenario: if the service declaration becomes `mediaPlayback` (and drops `dataSync`), Android rejects `startForeground(..., FOREGROUND_SERVICE_TYPE_DATA_SYNC)`; the native `onStartCommand` catches the exception and stops the service, so update downloads lose FGS and fail on all existing installs.
Fix: declare `android:foregroundServiceType="dataSync|mediaPlayback"`, add `FOREGROUND_SERVICE_MEDIA_PLAYBACK`, and keep `FOREGROUND_SERVICE_DATA_SYNC`.

**3. Major — A second `FlutterForegroundTask.init` overwrites global options.**
Evidence: `lib/src/services/foreground_download_service.dart:14-27` vs plugin `flutter_foreground_task.dart:66-80` (static init).
Scenario: the timer helper calling `init` with its own channel and `allowWifiLock: false` replaces the download's `daily_inc_update` channel/wifi-lock/eventAction for later downloads (or vice-versa).
Fix: single init with superset options (`allowWifiLock: true`, `eventAction: nothing()`), or re-init immediately before each start.

**4. Major — Clock readings change saved `actualValue` semantics with no migration marker.**
Evidence: tick accumulation `lib/src/views/timer_view.dart:447,494,528`, `lib/src/views/stopwatch_view.dart:358,381`; save paths `timer_view.dart:_saveProgress`, `stopwatch_view.dart:421-422`; `lib/src/models/history_entry.dart` has no version field.
Scenario: after the switch, the same real session yields a larger `actualValue` than the old tick-based entries (frozen/sleep time now counts). Old and new entries sit in the same `history` list but are not comparable, and a partial today-entry saved pre-upgrade becomes a tick-based baseline the new clock-based session adds to.
Fix: accept and document, or add a `HistoryEntry` schema/version flag and normalize on load.

**5. Major — Stopwatch reopen double-counts today's accumulated time (restored state corruption).**
Evidence: `lib/src/views/stopwatch_view.dart:292-293` (loads `_todaysAccumulatedMinutes` and also seeds `_elapsedSeconds = accumulated*60`) and `:421-422` (`newTotalMinutes = _todaysAccumulatedMinutes + _elapsedSeconds/60`).
Scenario: reopen a stopwatch item that already has today's entry, run 1 minute, exit → saves ~2× the prior total. The clock-based plan keeps this shape, so restored values remain wrong.
Fix: don't seed `_elapsedSeconds` from the saved total, or subtract the baseline when saving.

**6. Nit — Rollback.** `HistoryEntry` JSON is unchanged, so a downgrade still parses; but the old tick-based build reinterprets new wall-clock `actualValue` as active time (understates remaining/overstates totals), and there is no version gate or downgrade test. Manifest changes revert with the old APK. Document this in release notes.

### Lens: observability

## Findings

**Blocker — FGS start failures are swallowed and invisible.** `lib/src/services/foreground_download_service.dart:34` discards the `ServiceRequestResult` from `FlutterForegroundTask.startService`; the plugin returns `ServiceRequestFailure` rather than throwing (`flutter_foreground_task.dart:114-119`). The planned timer FGS will reuse this path. The current manifest declares only `dataSync` (`AndroidManifest.xml` service + `FOREGROUND_SERVICE_DATA_SYNC`), so a `mediaPlayback` start would throw `SecurityException`/type-not-allowed — and the developer would see nothing because the result is ignored. Failure scenario: fix ships, FGS never starts, countdown still freezes, no log explains it. Fix: check `result is ServiceRequestFailure`, log `result.error` severe; treat already-running as success.

**Blocker — Update flow silently kills the shared service.** `lib/src/services/app_update_controller.dart:146` runs `finally { await ForegroundDownloadService.stop(); }`; `foreground_download_service.dart:53` calls `stopService` unconditionally with the result ignored. If the timer FGS is running when a download finishes/errors, the download's `finally` stops it for everyone; the timer keeps ticking or freezes with no record of who stopped the service. Fix: refcount/owner-tag the service; only stop when this flow started it; log stop decisions with caller.

**Blocker — Silenced audio has no observable path.** `lib/src/views/helpers/audio_helper.dart:19,32,49` fire `play()` without awaiting; the `catch` only sees synchronous throws. Android 17 background-audio silencing produces *no exception* (per the brief's fact 9), so a silent bell logs nothing. Fix: `await play`, subscribe to `AudioPlayer.onPlayerStateChanged/onLog/onError` and log "bell requested/playing/completed/failed" with a stable key.

**Major — No lifecycle logging in the timer/stopwatch views.** Neither `TimerView` nor `StopwatchView` implements `WidgetsBindingObserver`; `main.dart:87-92` only acts on `resumed`. There is no record of `paused/hidden/inactive` transitions to correlate with `am_freeze`. Fix: add an observer logging each state plus `_remainingSeconds`/`_elapsedSeconds` and a timestamp.

**Major — Freeze catch-up is unmeasurable.** `timer_view.dart:494,528` and `stopwatch_view.dart:358,381` count 100 ms ticks with no clock anchor, so the developer cannot log or assert how much time the freeze lost. Fix: store a `Stopwatch`/`DateTime` at start; on each tick and on resume, log "catch-up" when wall-clock delta minus tick-count exceeds ~250 ms.

**Major — Wakelock/FGS lock acquisition unverified.** `WakelockPlus.enable()` is fire-and-forget in both views; `ForegroundService.kt:431` acquires `PARTIAL_WAKE_LOCK` with no log line. If the lock is refused or released, nothing records it. Fix: await and log enable/disable results; add a unique logcat tag around `startForeground` id/type.

**Major — Update controller swallows errors.** `app_update_controller.dart:70` and `:143` use `catch (_)` with no logging, then `:146` stops the service. Network/download failures leave no trace. Fix: log `warning` with error/stack before resetting state.

**Nit — Logs are untagged `print`.** `main.dart:32` emits to logcat under `flutter`, making filtering noisy. Fix: use `dart:developer log(name: 'daily_inc')` or android `Log` with a fixed tag.

## Device checks the plan must include

- `adb logcat -s daily_inc` (or `flutter`) while reproducing screen-off — expect service start/foreground, bell requested/completed, catch-up, service stop.
- `adb logcat -b events | grep -E 'am_freeze|am_unfreeze'` — prove the PID is no longer frozen while running.
- `adb shell dumpsys activity services com.example.daily_inc` — verify `isForeground=true`, type includes `mediaPlayback`, `startForeground` called.
- `adb shell dumpsys power | grep ForegroundService` — verify partial wake lock held.
- `adb shell dumpsys notification` — ongoing notification present.
- `adb shell dumpsys audio` plus `logcat -s AudioFlinger` — verify route/state when a bell is silenced.
- `adb shell cmd deviceidle step` — force standby and re-run the above.

### Lens: debt

## Findings

**1. Blocker — the single shared FGS cannot be shared as proposed.**
Evidence: `flutter_foreground_task.dart:114` (`ServiceAlreadyStartedException`); `app_update_controller.dart:146` (`finally { await ForegroundDownloadService.stop(); }`); `daily_things_view.dart:183` (auto-start download).
Scenario: the timer's service is running; the main list's `initState` auto-triggers `checkAndMaybeDownload`, whose `startAppDownload` fails silently (caught as `ServiceRequestFailure`). Reverse order: download running → user starts timer → timer start fails. Worst: when the download finishes, its `finally` calls global `stopService()`, killing the timer's partial wake lock/media capability mid-countdown with no error. "Neither stops the other" is false with this plugin's single-service API.
Fix: one owner with a lease/refcount; download must never call `stopService()` while the timer holds a lease. Otherwise use a second service (needs plugin fork/alternate).

**2. Major — `mediaPlayback` is not durable at targetSdk 37.**
Evidence: `AndroidManifest.xml` service declares only `foregroundServiceType="dataSync"` and lacks `FOREGROUND_SERVICE_MEDIA_PLAYBACK`; brief facts 9/10 (Android 17 while-in-use requirement).
Scenario: at targetSdk 37 a `mediaPlayback` FGS must be started while the app is visible or from a user action. The auto-advance chain (`timer_view.dart:582` `Future.delayed` → `_navigateToNextTask`) resumes with the screen off; any new start there throws `ForegroundServiceStartNotAllowedException`. Also `mediaPlayback` is semantically false — no continuous media runs during a countdown — so a future OS enforcement (like the 6h `dataSync` limit) can break it.
Fix: keep one service alive across the whole chain (as proposed) but that depends on fragile hand-off flags; otherwise pick a type whose start rules match the actual foreground lifecycle.

**3. Major — duplicated tick/time logic across three places; no single owner.**
Evidence: `timer_view.dart:447` (`_overtimeSeconds += 0.1`), `:494` and `:528` (`_remainingSeconds -= 0.1`); `stopwatch_view.dart:358`, `:381` (`_elapsedSeconds += 0.1`); `timer_state.dart` `updateStateOnRunCountdown`/`updateStateOnRunOvertime` repeat the same `-=0.1`/`+=0.1`.
Scenario: the clock-anchor fix must be applied in all three; the views will drift, and the `TimerStateHelper` already returns stringly-typed `Map<String, dynamic>` state, so nothing catches mismatched fields at compile time.
Fix: one `RunningClock`/`TimerEngine` helper owning wall-clock anchors, pause accumulation, subdivision bell scheduling, and FGS lifecycle; both views delegate.

**4. Major — stopwatch already double-counts persisted time (shared time state already produced a bug).**
Evidence: `stopwatch_view.dart` `_initializeState` sets `_elapsedSeconds = _todaysAccumulatedMinutes * 60`; `_saveProgress` computes `newTotalMinutes = _todaysAccumulatedMinutes + (_elapsedSeconds / 60)`.
Scenario: resume a 5-min accumulated stopwatch, run 1 min → saves 11 min. Refactoring to clock anchors is the right moment to fix this, but duplicating the logic again will preserve it.
Fix: store session delta separately from persisted accumulated minutes.

**5. Major — brittle hand-off flags spread across views.**
Evidence: `timer_view.dart` `_isChainingNext`/`_isNavigatingNext`, dispose skips `WakelockPlus.disable()` when chaining; `stopwatch_view.dart` dispose always disables; auto-start is a post-frame callback in one view only.
Scenario: adding FGS ownership on top of these booleans means any new view or a pause-on-exit change that forgets one flag leaks the service (battery, stuck notification) or kills it mid-chain.
Fix: a single lifecycle state machine object, not per-`State` booleans.

**6. Nit — manifest not prepared for the new service type.**
Evidence: `AndroidManifest.xml` service entry is `dataSync` only.
Fix: add `FOREGROUND_SERVICE_MEDIA_PLAYBACK` and include the type in the service declaration when implementing.

## Disposition (deduplicated)

Lens tags: C contrarian, $ cost, U ux, M migration, O observability, D debt.

| # | Finding (lenses) | Sev | Decision | How checked | Where fixed |
|---|---|---|---|---|---|
| F1 | Manifest declares only `dataSync`; a `mediaPlayback` (or `specialUse`) start would throw. Must declare `dataSync\|<timer type>` and add the type permission, keeping `dataSync` for downloads (C,$,M,O,D) | Blocker | Accept | Read `AndroidManifest.xml:15,58-61` | spec "What it should do" §3 |
| F2 | One plugin service: second `startService` returns `ServiceRequestFailure` (`ServiceAlreadyStartedException`), and the download's `finally { stop() }` kills a running timer service (C,$,U,M,O,D) | Blocker | Accept | Read plugin `flutter_foreground_task.dart:99-140`, `app_update_controller.dart:124,146`, `daily_things_view.dart:183` | spec §2 (holder set) |
| F3 | FGS is unnecessary — use wall clock + one exact-alarm notification for the finish (C,$) | Major | Reject | Android 17 silences background audio from an app with no visible activity and no FGS (bg-audio page, fact 9). Subdivision bells mid-session would need one scheduled notification per bell, rescheduled on every pause, and channel sounds are fixed at channel creation, so per-item bell choice is lost. Not simpler. | spec "What's not included" |
| F4 | "Stop on pause" conflicts with "keep alive through the finish bell and chaining": `_onTimerComplete` sets `_isPaused = true` before the bell finishes (C) | Major | Accept | Read `timer_view.dart:542-585` | spec §2 (explicit acquire/release points, not tied to `_isPaused`) |
| F5 | Persist the start timestamp so a killed process can recover the session (C) | Major | Reject | Phone log shows freeze, not kill (same PID 12756 across freezes); with an FGS a kill is unlikely. Adds storage and restore logic for a case not observed. | spec "What's not included" |
| F6 | With clock-based time, one tick can cross several subdivisions; bells must ring once, not N times, and not be lost (C) | Nit | Accept | Read bell checks `timer_view.dart:451-461,506-516`, `stopwatch_view.dart:361-368` — they already compare `floor > last` and set `last = current`, so they ring once per tick | spec §1 |
| F7 | `mediaPlayback` is semantically wrong for a timer / may not be durable; `specialUse` suggested (C,D) | Major | Escalate | Google's bg-audio mitigation names `mediaPlayback`; `specialUse` is the catch-all; both satisfy the Android 17 audio rule at target 36 and, when started while visible, at 37. Two defensible answers → owner. | spec Decisions |
| F8 | Partial wake lock and Wi-Fi high-perf lock held for the whole session cost battery; the timer does not need the Wi-Fi lock (\$) | Major | Accept (Wi-Fi part); keep partial wake lock | Read plugin `ForegroundService.kt:427-447`. Without the partial lock the CPU can suspend with the screen off and Dart timers (and bells) stop. | spec §2 (`allowWifiLock: false` for the timer) |
| F9 | Copying the download's `_noOpCallback` would run a second Dart isolate for the whole session (\$) | Major | Accept | Read plugin `ForegroundTask.kt:46-68`: with `callback: null` no Dart callback runs (an engine object is still created, no isolate entry point) | spec §2 (no callback) |
| F10 | A silenced bell leaves no trace: `play()` is not awaited and Android 17 silencing throws nothing (O) | Major | Accept (as a device check, not new code) | bg-audio page: silencing is logged with an `AudioHardening` prefix in logcat/`dumpsys audio` | plan device-check tasks |
| F11 | `startService`/`stopService` results are ignored; a failed start is invisible (O) | Blocker | Accept | Read `foreground_download_service.dart:34-41`; plugin returns `ServiceRequestFailure` instead of throwing | spec §2 (log failures) |
| F12 | Add lifecycle observers/logging to both views (O) | Major | Reject | `am_freeze` events and `dumpsys activity services` already show the state from outside; one log line per acquire/release in the helper is enough | — |
| F13 | No completion cue when the screen is off; post a "finished" notification (U) | Blocker | Reject | With the FGS the finish bell plays (that is the cue the owner uses today); a second notification is new UX nobody asked for | spec "What's not included" |
| F14 | Notification-permission denial is swallowed (U) | Major | Reject | `POST_NOTIFICATIONS` granted on the phone (`dumpsys package`); on Android 13+ an FGS still runs when notifications are denied, only its notification is hidden | spec Assumptions |
| F15 | Stopwatch button says "Stop" but only pauses (U) | Major | Reject (out of scope) | Unrelated to background running | — |
| F16 | Reminder-notification tap ignores the item payload (U) | Nit | Reject (out of scope) | Unrelated | — |
| F17 | Clock-based time changes `actualValue` meaning vs old tick-based entries (M) | Major | Reject | Old entries were recorded with the screen held on by `WakelockPlus`, where ticks ≈ clock time; the new values are the real elapsed time the owner expects. No schema change. | spec Assumptions |
| F18 | Stopwatch double-counts today's saved time on reopen: `_elapsedSeconds` is seeded with the saved total (`stopwatch_view.dart:293-294`) and `_saveProgress` adds the saved total again (`:422`) (M,D) | Major | Escalate | Traced every write: only `:293-294` set them; `5 min saved + run 1 min → saves 5 + 6 = 11` | owner question |
| F19 | A second `FlutterForegroundTask.init` overwrites the global options/channel (M) | Major | Accept | Read plugin `flutter_foreground_task.dart:66-96` (static fields) | spec §2 (init right before each start, only by the first holder) |
| F20 | Time logic duplicated in 5 tick loops; one small helper should own the clock (D) | Major | Accept (small clock helper only); reject the "TimerEngine/state machine" | 5 loops at `timer_view.dart:440,487,521`, `stopwatch_view.dart:351,374` | spec §1 |
| F21 | Auto-advance chaining stalls with the screen off because no frames are drawn (U, and brief fact 11) | Blocker | Escalate (scope) | Flutter SDK `scheduler/binding.dart:418-428` disables frames on hidden/paused; `scheduleForcedFrame` docs say it works with the screen off. Not yet proven on device. | owner question |
| F22 | At targetSdk 37 the chain cannot start a new FGS from the background; keep one service alive across the chain (D) | Major | Accept | bg-audio page (WIU rule); `timer_view.dart:837` `_isChainingNext` pattern | spec §2 |
| F23 | `TimerStateHelper.updateStateOnRunCountdown/Overtime` repeat `-= 0.1` (D) | Major | Reject | `rg` finds no callers of any `updateStateOn*` helper — dead code, not a fourth clock | — |

Counts: 23 deduplicated findings — 11 accepted (F1, F2, F4, F6, F8, F9, F10, F11, F19, F20, F22), 9 rejected (F3, F5, F12, F13, F14, F15, F16, F17, F23), 3 escalated (F7, F18, F21).

## Owner answers to escalations (2026-11-03)

- F21 (chains with the screen off): **"Chains continue"** — force one frame at the hand-off and prove it on the phone; if Android 17 does not honour the forced frame, chaining with the screen off splits into a follow-up thread.
- F7 (service type): owner: *"this app is for personal use, not play store. pick the easiest one for me. that requires no extra bs."* → **`mediaPlayback`** (one permission line; `specialUse` also needs a manifest `<property>` text).
- F18 (stopwatch double count): **"Fix it here"**.
