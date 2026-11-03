# Review — `20261103_background_timer`

Date: 2026-11-03. **Not produced by `/kamma:3-review`.** The owner asked for CodeRabbit plus a pi DeepSeek review instead, then asked to wrap the thread up. This file records that review and its evidence so finalize has them.

## Verdict

**PASSED (owner-accepted).** All five phone tests passed (plan.md Phase 4). The Phase 5 review fixes passed the suite but were **not** re-run on the phone; the owner chose to wrap up without that recheck ("I am happy with the way it's working, let's wrap up the thread").

## Reviewers

- CodeRabbit CLI: `coderabbit review --agent --uncommitted --include-untracked --fresh` — 5 findings.
- pi, DeepSeek `deepseek-v4-pro`, `--thinking max`, read-only tools, given the diff and new code files (not the thread logs or notes) — 3 findings, verdict "No blocking bugs".

## Findings and fixes

| # | Source | Severity | Finding | Outcome |
|---|---|---|---|---|
| 1 | Both | major | Auto-advance chain ending (or reaching a non-auto-start item) with the screen off keeps the old view's hold — `dispose` waits for frames | Fixed: `_navigateToNextTask` releases 30 s after the hand-off (plan 5.1) |
| 2 | CodeRabbit | major | Edit screen open with the timer stopped keeps the wake lock | Fixed: both `_editItem`s release before the edit route; cancel path re-acquires (5.2) |
| 3 | CodeRabbit | minor | RunClock runs backwards if the clock is set back mid-run | Fixed: keeps the highest reading; new test, mutation-checked 4/2 (5.3) |
| 4 | DeepSeek | nit | Spec log wording differs from code | Fixed in spec §2 (5.4) |
| 5 | CodeRabbit | major (doc) | 4.2 claimed screen-off subdivision bells | Fixed: 4.2 result names the gap (5.5) |
| 6 | CodeRabbit | major | Timer joining a download-started service inherits `dataSync`'s 6-hour cap | Skipped: needs a >6 h timer during a download; trade-off already in spec §2 |
| 7 | DeepSeek | minor | No tests tie RunClock / save fix to the views | Skipped: suite has no widget tests (spec Constraints); views checked on the phone |

## Files changed

- `android/app/src/main/AndroidManifest.xml`
- `lib/main.dart`
- `lib/src/core/run_clock.dart` (new)
- `lib/src/services/app_update_controller.dart`
- `lib/src/services/foreground_download_service.dart` (deleted)
- `lib/src/services/keep_alive_service.dart` (new)
- `lib/src/views/stopwatch_view.dart`
- `lib/src/views/timer_view.dart`
- `test/keep_alive_service_test.dart` (new)
- `test/run_clock_test.dart` (new)

## Test evidence

- `flutter test --no-pub`: +114, all passed (after Phase 5).
- `flutter analyze`: 1 issue, pre-existing (`onReorder` deprecation, `daily_things_view.dart:1264`).
- Phone (Pixel 8 Pro, Android 17): 4.1 background bells and notification, 4.2 screen-off finish bell and 30 s release, 4.3 auto-advance with the screen off, 4.4 stopwatch save, 4.5 swipe-away — results and log lines in plan.md; logs in `artifacts/`.

## Open items

- The owner did not confirm that the items changed for testing (countdown "Test", the chain sequence, the new stopwatch "Test") were restored.
- The Phase 5 fixes were not checked on the phone.
- Subdivision bells with the screen off were not observed (finish, start and chain bells were).
