# Gate 3 — plan readiness audit

## Backend record

- Run 1: pi DeepSeek (`deepseek-v4-pro --thinking high`) hit the 900 s cap (exit 124) with no output → counted as failed.
- Run 2 (retry, same backend, `--mode json --thinking medium`): stopped by the owner after a few minutes ("stop. wasting time") before it reported.
- Run 3: switched backend at the owner's request to a native Claude Code subagent, model **Haiku**. Finished in 227 s.

## Raw findings (Haiku)

- Major 1: Phase 4 greps for `KeepAliveService` can never match — `main.dart:30-32` prints only `record.message`, not the logger name.
- Major 2: the capture stop command `kill $(cat …pid)` kills only the backgrounded subshell; `timeout`, `adb` and `grep` keep running.
- Major 3: the Phase 4.3 fallback edit (forced frame → `release(this)`) is an unplanned code change with no verify step.
- Major 4: spec §2 behaviour text calls `FlutterForegroundTask` directly while the test seam routes calls through `KeepAlivePlugin` — tests would hit the real plugin.
- Nit 1: fake-plugin test shape (call log, return values, how "no call" is asserted) unspecified.
- Nit 2: `update` for a holder not in `_holders` unspecified.
- Nit 3: 3.3 verify count off by one — `_holdKeepAlive\(\)` also matches the definition.
- Nit 4: `dumpsys` prints a numeric service type, not the word "mediaPlayback".
- Confirmed matching: the cited lines in `timer_view.dart`, `stopwatch_view.dart`, `app_update_controller.dart`, `main.dart`, the manifest, and the plugin options.

## Disposition

| # | Finding | Sev | Decision | How checked | Where fixed |
|---|---|---|---|---|---|
| M1 | Log greps cannot match the logger name | Major | Accept | Read `main.dart:30-32`: prints `level: time: message` | plan 3.1 (all messages start `Keep-alive`), 4.1-4.3 greps |
| M2 | Capture stop leaves the pipeline running | Major | Accept | `kill` of a subshell PID does not signal its children | plan Executor rules (`setsid` + `kill -- -PGID` + `pgrep` check) |
| M3 | 4.3 fallback edit is unplanned | Major | Accept | plan 4.3 text | plan task 3.6 (conditional, with verify); spec §5 points to it |
| M4 | Spec behaviour bypasses the test seam | Major | Accept | spec §2 vs "Test seam" | spec §2: every plugin call goes through `KeepAliveService.plugin` |
| N1 | Fake-plugin shape unspecified | Nit | Accept | — | plan 3.1 fake plugin shape |
| N2 | `update` for unknown holder unspecified | Nit | Accept | — | spec §2 update: no-op unless holder is held |
| N3 | Verify count off by one | Nit | Accept | regex also matches the definition | plan 3.3 verify |
| N4 | dumpsys shows a number | Nit | Accept | `FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK` = 2 | plan 4.1 EXPECT |

Counts: 8 findings — 8 accepted, 0 rejected, 0 escalated. No Blockers.
