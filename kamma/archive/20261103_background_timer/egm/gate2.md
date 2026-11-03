# Gate 2 — spec review

Backend: pi `--provider deepseek --model deepseek-v4-pro --thinking high --tools read --no-mcp -nc -ne -ns --no-session` (probe passed in Gate 1). Two reviewers in parallel, 900 s cap; both exited 0. No backend switch.

## Raw findings

### Reviewer: comprehension

**Restatement:** The spec fixes background timers by (1) a `RunClock` that measures wall-clock time instead of tick accumulation, (2) a shared `KeepAliveService` (holder list over `flutter_foreground_task`) so download + timers share one foreground service/partial wake lock, (3) manifest `mediaPlayback` permission/type, (4) acquire/release at specific view lifecycle points, (5) a forced frame so auto-advance chains keep running with screen off, and (6) a stopwatch double-count fix.

## Findings

**Major — “Wi-Fi lock off for timers” is contradicted by the shared-service design.** Spec item 2 says timer `wifiLock: false` (F8 accepted), but `acquire` only calls `init`/`startService` on a fresh start. If the download started first (`allowWifiLock: true`, `foreground_download_service.dart:15`), a timer joining via `updateService` inherits the held Wi-Fi lock (`ForegroundService.kt` `acquireLockMode` uses options frozen at start). Fix: document that the first holder’s options (including `allowWifiLock`) stick, or restart the service when a holder of a different kind joins.

**Major — Stopwatch edit-update leaks the new keep-alive hold.** The release list for `_StopwatchViewState` omits `_editItem`’s updated-item branch. Current code (`stopwatch_view.dart` `_editItem`) leaves `_isPaused == false` with `_timer` cancelled — the spec itself admits this in “What’s not included.” With acquire-on-start added, editing a running stopwatch now leaves the foreground service and partial wake lock running indefinitely. Fix: release in the updated branch (or reset `_isPaused`/restart).

**Nit — Stale line references will make an implementer edit the wrong lines.** Stopwatch refs are ~3 low: spec `_runStopwatch :344-389`, `+=0.1 :358/:381`, `_toggleStopwatch :319-339`, `dispose :303-314`, double-count `:293-294`/`:421-422`; actual `stopwatch_view.dart:347-387`, `:360/:383`, `:322-343`, `:305-316`, `:296/:424`. Timer `_navigateToNextTask` spec `:797-862`/`pushReplacement :839-855`; actual `timer_view.dart:793-858`/`:835-851` (inserting the forced frame after `:855` lands in the wrong branch). `_exitTimerDisplay` Wakelock spec `:608`; actual `:606`. `main.dart` import/call spec `:10/:26`; actual `:9/:27`. `daily_things_view.dart:183`; actual `:181-183`. Fix: regenerate numbers.

**Nit — `KeepAliveService.acquire` omits a required parameter.** Plugin `init` requires `iosNotificationOptions` (`flutter_foreground_task.dart:70-76`); the spec’s acquire snippet only names `androidNotificationOptions` and `ForegroundTaskOptions`. Fix: pass `iosNotificationOptions: const IOSNotificationOptions()`.

**Nit — Timer start never requests `POST_NOTIFICATIONS`.** Only download does. If notification permission is denied, the FGS runs with no visible notification, failing acceptance item 4. Fix: request/check for timer kind or document the assumption explicitly.

**Nit — Channel identity is inherited too.** When download starts first, a timer’s notification stays in the “App update” channel (`dataSync`), contradicting the enum’s `channelName: 'Timer'`; spec only states the type sticks. Fix: document.

**Nit — `RunClock` clamps only backward wall-clock jumps.** A forward manual/NTP change makes countdowns finish early and inflates stopwatch/overtime. Fix: clamp forward or document the tradeoff.

### Reviewer: design

**Blocker — wall-clock forward jumps are unhandled.** `spec.md` §1 chooses `DateTime.now()` and only clamps `ms < 0`. A forward wall-clock change (NTP sync, manual set, DST/timezone) makes `RunClock.seconds` jump, so a countdown completes early, bells ring, and auto-advance fires at the wrong instant. The stated premise (“monotonic stops in deep sleep”) is incomplete: Android’s `SystemClock.elapsedRealtime()` (CLOCK_BOOTTIME) counts suspend. Fix: expose `elapsedRealtime` via a small platform channel, or detect/rebase wall-clock discontinuities.

**Major — stopwatch edit path leaks the new foreground service.** `stopwatch_view.dart` `_editItem` cancels `_timer` and calls `WakelockPlus.disable()` but leaves `_isPaused = false`; the spec adds release only in pause/exit/dispose. Running stopwatch → Edit → updated item returns: no tick, `_isPaused` still false, and the keep-alive acquired at start is never released — a partial wake lock + notification held indefinitely until Stop/exit. Fix: release and set `_isPaused = true` in the updated-item branch, mirroring `TimerView`.

**Major — acquire/init race (the spec’s holder-race note is incomplete).** §2 sequences `init` → (download only) `await requestNotificationPermission` → `startService`. Plugin `startService` reads the static `androidNotificationOptions`/`foregroundTaskOptions` at call time (`flutter_foreground_task.dart:99-140`). A timer acquire interleaved after the download’s `init` overwrites those statics, so the download starts with `mediaPlayback` channel/type. The accepted race note covers only `startService` failure. Fix: serialize acquires, or re-run `init` immediately before `startService` with no await between.

**Major — release/acquire interleaving can stop the service under a running timer.** §2/§4: `release` removes the holder synchronously then `await stopService()`. The 30 s finish release (`if (_isPaused) KeepAliveService.release(this)`) and the pause-branch release both yield during that await. If the user taps Start/Overtime then, `acquire` sees `isRunningService` still true, so it only calls `updateService` and returns; the in-flight `stopService` then completes, leaving a running timer with no foreground service/wake lock. Fix: serialize with a mutex/epoch, or make `acquire` await any pending release.

**Major — screen-off chain can hang holding a wake lock forever.** §5 adds `scheduleForcedFrame` after `pushReplacement`, but admits the forced frame is unverified. If it isn’t delivered, the new route never builds/auto-starts and the old route never disposes, so the old hold never releases — CPU wake lock + notification held until the screen turns on. The fallback (“record evidence, follow-up thread”) does not handle the hung service. Fix: add a watchdog/timeout release, or drive the chain start without depending on a frame.

**Major — notification text is not restored when a later holder releases.** §2 lets only `_holders.last` write text, and `release` never re-applies the previous holder’s text. Download starts → timer joins (title becomes “Ends at …”) → timer releases → notification stays “Ends at …” until the next download progress event, or indefinitely if progress stalls. Fix: store each holder’s last title/text and re-apply on release.

**Nit — `release` calls `stopService()` unconditionally when empty.** After `stopWithTask` swipe-away or a failed `startService`, `stopService` returns `ServiceNotStartedException` and logs a spurious warning each release. Harmless, but the spec should treat “not running” as success in this path.

## Disposition (deduplicated)

C = comprehension reviewer, D = design critic. C2 and D2 are the same finding; C7 and D1 are the same finding.

| # | Finding | Sev | Decision | How checked | Where fixed |
|---|---|---|---|---|---|
| C1 | Timer joining a download-started service inherits the Wi-Fi lock | Major | Accept (documented) | Plugin acquires locks from options frozen at start (`ForegroundService.kt:427-447`); `acquire` only calls `init` on a fresh start | spec §2, "keeps the type, channel and lock options" bullet |
| C2/D2 | Stopwatch `_editItem` updated branch cancels the tick, leaves `_isPaused` false, and never releases → service and wake lock leak | Major | Accept | Read `stopwatch_view.dart:817-866`: updated branch only sets `_currentItem` | spec §4 stopwatch, release in `_editItem` |
| C3 | Line references stale by ~2-3 lines | Nit | Reject (one ref fixed) | Re-grepped every cited line: `stopwatch_view.dart:293-294,303,316,345,358,381,399,422,484,817` and `timer_view.dart:355,370,428,447,494,528,542,608,797,839-855` all match the source as cited. Only `main.dart` import was wrong (`:9`, not `:10`) — fixed. | spec §2 main.dart line |
| C4 | `init` requires `iosNotificationOptions` | Nit | Accept | Plugin `flutter_foreground_task.dart:66-96` | spec §2 acquire |
| C5 | Timer start never requests `POST_NOTIFICATIONS` | Nit | Reject | `main.dart:47` requests at app start; granted on phone; FGS runs with hidden notification | spec Assumptions |
| C6 | A download-started service keeps the "App update" channel for a timer | Nit | Accept (documented) | Same mechanism as C1 | spec §2 |
| D1/C7 | Wall clock jumps forward on a manual/NTP change → early finish | Blocker | Reject (trade-off documented) | `DateTime.difference` uses UTC microseconds, so time-zone and DST changes do not move it; NTP corrections are small; a boot-time clock needs a platform channel | spec §1 trade-off bullet |
| D3 | A timer `init` can overwrite the download's static options between the download's `init` and `startService` | Major | Accept | Plugin `startService` reads static `androidNotificationOptions`/`foregroundTaskOptions` at call time (`flutter_foreground_task.dart:99-131`); spec's acquire awaits between them | spec §2, one-at-a-time queue |
| D4 | `release` awaiting `stopService` while a new `acquire` sees the service running and skips the start → timer with no service | Major | Accept | Same await gap | spec §2, one-at-a-time queue |
| D5 | Notification text not restored when the top holder releases | Major | Accept | Spec §2 `update` writes only for the last holder; `release` re-applied nothing | spec §2 release, `_texts` map |
| D6 | `stopService` when the service is not running logs a spurious failure | Nit | Accept | Plugin `stopService` throws `ServiceNotStartedException` inside, returned as failure (`flutter_foreground_task.dart:189-200`) | spec §2 release checks `isRunningService` |
| D7 | If the forced frame fails, the old view holds the wake lock for as long as the screen is off | Major | Accept | Old view releases only in `dispose`, which waits for the route transition, which needs frames | spec §5 fallback |

Counts: 12 deduplicated findings — 9 accepted (C1, C2/D2, C4, C6, D3, D4, D5, D6, D7), 3 rejected (C3, C5, D1/C7), 0 escalated.
