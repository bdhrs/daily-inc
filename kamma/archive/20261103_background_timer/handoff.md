# Handoff — `20261103_background_timer`

Written: 2026-11-03, ~09:40 (owner local time). Handed from a GLM Flash session to a stronger model at the owner's explicit request ("I don't trust your ability ... i will handover"). The next agent should **verify** the findings below against the sources named — treat this as input, not gospel.

## Update — 2026-11-03, later session (Opus)

- The handoff's "keep `true` for download" was wrong: the old download service never set `stopWithTask`. Also `TrackVisibilityUtils` is a process-wide singleton, never uninstalled, so a per-kind `true` would stay armed. Fix done as task 3.7: Dart option unset, `android:stopWithTask="true"` on the manifest `<service>` (spec §2, §3).
- Owner added two requests, done as task 3.8 / spec §7: live time in the notification (`mm:ss left`, `Overtime +mm:ss`, stopwatch `mm:ss`; no "Ends at"), and bells must ring while in another app (same root cause as 3.7; 4.1 now checks it).
- Capture pattern fixed in plan.md. Suite +113, analyze 1 pre-existing issue.
- **Phone tests 4.1–4.5 all PASSED** (results in plan.md); 3.6 not needed. Only open item: owner confirms test settings restored, then the Phase 4 PHASE COMPLETE box. Next: `/kamma:3-review` in a fresh session. Nothing committed.
- Capture lesson: `setsid` forks, so `$!` is not the capture; never `pgrep -f` in the command that kills (it killed its own shell once). Use `ps -eo pid,args | grep "[a]db logcat -v time"`, then kill those PIDs separately.

## Where the thread stands (as handed over)

**Read first:** `spec.md`, `plan.md` (task results are embedded in it), `egm/` review files.

- **Phase 1** — 1.1 done (baseline: +100 tests, 1 pre-existing analyze issue, clean tree). 1.2 (on-phone repro of the broken build) **deferred by owner decision** ("code first, test at end") — annotated on the task. The morning session's earlier verification (spec "Verified this session") stands in for it.
- **Phase 2 — COMPLETE.** `RunClock` (`lib/src/core/run_clock.dart`, 5 tests, clamp mutation-proven) used by TimerView + StopwatchView; stopwatch double-count fixed. All `±= 0.1` tick arithmetic removed.
- **Phase 3 — COMPLETE.** `KeepAliveService` (`lib/src/services/keep_alive_service.dart`, serviceId 1002, holder list + future queue, 8 tests + 2 mutation-proven) replaces `foreground_download_service.dart` (deleted). Download moved onto it (`app_update_controller.dart`, `main.dart`). Manifest: `FOREGROUND_SERVICE_MEDIA_PLAYBACK` permission + `dataSync|mediaPlayback` service type. Both views hold/release the service at the spec §4 points. One forced frame at auto-advance hand-off (spec §5).
- **Phase 4 — STARTED, 4.1 FAILED in a known, source-verified way (below).** 3.6 is the conditional fallback task (only if 4.3 fails). 4.2–4.5 not started.
- Tests: **+113 all pass** (`flutter test --no-pub`); analyze: same single pre-existing issue as baseline (`onReorder` deprecation, `daily_things_view.dart:1264:11`).
- Git: **nothing committed** (owner hasn't asked; shared tree — do not reset/stash). Changed: `AndroidManifest.xml`, `main.dart`, `app_update_controller.dart`, deleted `foreground_download_service.dart`, `stopwatch_view.dart`, `timer_view.dart`. New: `run_clock.dart`, `keep_alive_service.dart`, `run_clock_test.dart`, `keep_alive_service_test.dart`, `kamma/threads/`.

## The blocker (task 4.1) — root cause verified in plugin source

Device: Pixel 8 Pro, Android 17 (SDK 37), app versionCode 38, target 36. Test timeline (all in `artifacts/bg.log`):

1. 09:25:58 owner taps Start → wake lock ACQ (`dumpsys power`: `ACQ ForegroundService:WakeLock (partial)` at 09:25:58.617), notification "Ends at 10:25" ✓
2. 09:27:40.130 owner leaves (RecentsView gesture in events log)
3. **09:27:40.930 `am_foreground_service_stop … STOP_FOREGROUND`** and `notification_canceled 0|com.example.daily_inc|1002` at .936 — 15 ms after `wm_stop_activity`
4. 09:27:40.916 wake lock REL (dumpsys power history)
5. 09:28:51.029 → 09:29:48.500 `am_freeze` / `am_unfreeze` — **the app froze for ~58 s with a countdown running** (no service, no wake lock)
6. On return 09:29:55 the countdown showed 56:09 (wall-clock ≈ 56:03, assuming return ~09:32 — owner's exact time unconfirmed): **RunClock works when running; the freeze is what must be prevented**, and the service that would prevent it dies exactly when needed.

**Root cause — plugin 9.2.2, read from disk (`~/.pub-cache/hosted/pub.dev/flutter_foreground_task-9.2.2/`):**

- `ForegroundService.kt` `onStartCommand` (lines ~128–133): when the `STOP_WITH_TASK` pref is set, it installs `TrackVisibilityUtils.install(application) { stopForegroundService() }`.
- `utils/TrackVisibilityUtils.kt`: an `ActivityLifecycleCallbacks` impl whose `onActivityPaused` calls the callback **as soon as the resumed-activity set goes empty** — i.e. the service stops the moment the app leaves the screen.
- File mtimes are all May 2026 (campaign-fill), identical to siblings — this is **authentic published 9.2.2 behaviour**, not a local patch. There is no patch mechanism in the repo (no `patches/`, no overrides in `pubspec.yaml`).
- **So on 9.2.2, `stopWithTask: true` means "stop when the app is invisible", NOT "stop on swipe-away" as spec §2 assumed.** It was almost certainly right for the old download service (downloads stopping in the background is reasonable/welcome) — the spec simply carried it over to the timer kind.

## Fix direction to re-derive (strong model's job)

Set `stopWithTask: false` for `KeepAliveKind.timer` (keep `true` for the download kind — that preserves today's download behaviour). Consequences worked out from the plugin source — verify each claim before acting:

- With the pref false, `onStartCommand` skips the visibility tracker → the service (and its partial wake lock) survives backgrounding. This is the core fix.
- `onTaskRemoved` (swipe-away): `ForegroundServiceUtils.isSetStopWithTaskFlag(this)` reads the **same pref** (`STOP_WITH_TASK` in `FOREGROUND_TASK_OPTIONS_PREFS`); false → else-branch schedules `RestartReceiver` at 1000 ms. But `RestartReceiver.onReceive` returns early when `ForegroundServiceStatus.isCorrectlyStopped()` — and on swipe the activity is destroyed, `TimerView.dispose()` runs, `KeepAliveService.release(this)` empties the holders, and the service stops properly via `API_STOP`. So 4.5's "notification disappears on swipe" should still hold **if dispose reliably runs on task removal** (if the process is `am_kill`-ed with "remove task" — seen at 08:59 for the old PID — dispose never runs, but a dead process can't hold a notification either). Worth checking what actually happens on-device rather than assuming.
- Per-kind pref caveat: `KeepAliveService.init` writes global plugin prefs per fresh start; whichever kind's `init` runs last wins for any later `onStartCommand` (restarts, updates). The queue serializes calls; think through "timer started first, download joins later" — download's `init` does NOT re-run `startService` (isRunning → update path), so the running service keeps the behaviour of its own start; but any system restart (action RESTART) re-reads the last-written pref.
- `pub-cache` also holds **flutter_foreground_task 10.0.0** (constraint in pubspec.yaml is `^9.2.1`, so blocked). Bumping the plugin is a real design option the owner could weigh — but spec constraints say "no new dependency" and the plan says don't bump; changing that is an owner decision first.
- Owner asked (during 4.1): "could we show time remaining in the notification?" — currently excluded by spec §"What's not included", but the plumbing exists (`KeepAliveService.update`). Record as a candidate follow-up thread; owner hasn't decided.

## What needs updating in spec/plan (drift gate)

- Spec §2 (and the Architecture Decisions in plan.md) describe `stopWithTask: true` with the old semantics — both are now known wrong for 9.2.2 and must be rewritten to the visibility-tracker reality, with the download/timer split.
- Spec §"How we'll know it's done"/plan task 4.5's swipe-away expectation should be re-derived from the restart-alarm path above.
- If the plugin upgrade is chosen, audit `ForegroundService.kt` of 10.0.0 for these same code paths (the mtime caveat doesn't apply — it's a different file tree).

## Operational notes for the next session (learned the hard way)

- **The capture pattern in the plan's Executor rules misses all Flutter log lines**: real lines are `I/flutter(28983): ...` (slash after I, no space), but the plan greps `"I flutter"` with a space. This is why `bg.log` has zero `Keep-alive` lines despite the service running — we never saw the Dart-side logs. Use `-E "daily_inc|flutter|AudioHardening"` next time. (During the next test the `Keep-alive started/stopped` info lines must appear — if they don't, something else is wrong.)
- Capture harness (repo root): `mkdir -p kamma/threads/20261103_background_timer/artifacts` then `setsid sh -c 'timeout 1800 adb logcat -v time -b main -b events | grep --line-buffered -E "<pattern>" > kamma/threads/20261103_background_timer/artifacts/<name>.log' & echo $! > <name>.pid`. Stop with `kill -- -"$(cat .../<name>.pid)"`; NEVER `pkill -f` on your own pattern (self-match kills the shell — happened once today).
- Test 4.1's remaining step list (owner-side): Pause → notification vanishes at once; exit → Don't Save. Formal verification criteria unchanged from plan.md 4.1; expect `dumpsys` service type printed as `2` / `0x2`, `grep -c am_freeze` = 0 while the timer runs (bg's freeze happened at 09:28:51 — with the fix this must not recur).
- Historical log context in `bg.log` for reference: freezes at 07:16, 09:02 (pre-test), am_kill "remove task" at 08:59 (old PID 12756). Old PID 28983 was the tested run's process.
- Baseline facts: suite +113 tests pass; analyze has exactly 1 pre-existing issue (`onReorder`, daily_things_view.dart:1264:11) — recheck after every edit to keep "no new issue" honest.
- Owner decisions on record: Phase-1 baseline deferred to end ("code first, test at end"), owner-approved the 3.1 stop-gate exception (task 3.1 implemented on the fast model — tests + 2 mutation checks passed under it), and explicitly requested this handover to a stronger model for the stopWithTask rethink.
- The plan's `flutter_foreground_task` API knowledge held up (single service, `ServiceRequestFailure`, optional callback) EXCEPT for the stopWithTask semantics — the one spec-level error found today.
- Handoff for phase model switching already exists in plan.md heading conventions; the ≥ task 3.1/phase-4 STOP gates are satisfied by this handover's destination model.

## Suggested next steps

1. Rewrite spec §2 + plan's stopWithTask statements (above) and adjust `keep_alive_service.dart` (`ForegroundTaskOptions(stopWithTask: ...)` per kind).
2. Rerun tests, re-analyze, and have the owner `just update`.
3. Re-run task 4.1 with the corrected capture pattern; verify wake-lock window and no freeze.
4. Continue 4.2–4.5 (and 3.6 fallback if 4.3 fails).
