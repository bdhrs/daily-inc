# EGM brief — 20261103_background_timer

## Request (owner's words)

- I need the app to stay open in the background when I am using other apps.
- Right now it doesn't sustain in the background if I don't have it in the foreground.
- Especially it must keep the countdown running even if the screen is off.
- Research this on the internet; come up with the best solution — how have other people solved this simply.
- Use pi DeepSeek subagents for the Goldfish.

## Verified facts (checked 2026-11-03 against source, device and docs)

1. Owner's phone: Google Pixel 8 Pro, Android 17 (SDK 37), build CP3A.261005.005 (`adb shell getprop`).
   Installed app: `com.example.daily_inc` 1.6.9 (versionCode 38), targetSdk 36, minSdk 24.
2. The app is NOT exempt from battery optimisation (`dumpsys deviceidle whitelist` has no entry). Standby bucket 10 (active).
3. Android's cached-apps freezer is on and freezes this app: `logcat -b events` shows
   `am_freeze: [12756,com.example.daily_inc]` at 05:26:26, 05:40:00, 06:06:44 and matching `am_unfreeze` later, same PID 12756 — the process is frozen, not killed.
4. The countdown counts ticks, not clock time: `lib/src/views/timer_view.dart:494` and `:528` do `_remainingSeconds -= 0.1` inside `Timer.periodic(100ms)`; overtime does `_overtimeSeconds += 0.1` (`:447`). The stopwatch does `_elapsedSeconds += 0.1` (`lib/src/views/stopwatch_view.dart:358`, `:381`). Any time the isolate is frozen or the CPU sleeps is simply not counted.
5. Screen-on is held with `wakelock_plus` (`WakelockPlus.enable()`), which keeps the screen on only while the window is visible; it is not a CPU (partial) wake lock. Pressing the power button turns the screen off regardless.
6. `flutter_foreground_task` 9.2.2 is already a direct dependency, used only by `lib/src/services/foreground_download_service.dart` (update download, `serviceTypes: [dataSync]`, `allowWakeLock: true`). The plugin's `allowWakeLock` acquires `PowerManager.PARTIAL_WAKE_LOCK` (plugin source `ForegroundService.kt:431`). The plugin has one service: `startService` throws `ServiceAlreadyStartedException` if it is already running (`flutter_foreground_task.dart:114`), and `stopService` stops it for everyone.
7. The manifest declares the plugin service with `android:foregroundServiceType="dataSync"` and permissions `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_DATA_SYNC`, `WAKE_LOCK`, `POST_NOTIFICATIONS` (granted on device), `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` (declared, never used in Dart).
8. The update download starts automatically from the main list's `initState` (`lib/src/views/daily_things_view.dart:183`, `checkAndMaybeDownload`), and stops the service in a `finally` (`lib/src/services/app_update_controller.dart:146`).
9. Android 17 background audio hardening (https://developer.android.com/about/versions/17/changes/bg-audio): for ALL apps on Android 17, regardless of target, background audio playback/focus needs a visible activity or a running foreground service that is not `shortService`; otherwise playback is silenced with no error. Apps targeting 37 additionally need the FGS to have while-in-use capability (started while the app is visible or from a user action). Google's mitigation text says: "manually start a `mediaPlayback` FGS. Always start a foreground service while the app is in the foreground if background audio may occur."
10. FGS types (https://developer.android.com/develop/background-work/services/fgs/service-types): `mediaPlayback` needs `FOREGROUND_SERVICE_MEDIA_PLAYBACK`, no runtime prerequisite, no time limit stated. `dataSync` has a 6 h / 24 h limit on Android 15+. `shortService` is ~3 minutes. `specialUse` is a catch-all reviewed by Play (this app is not on Play; it self-updates from GitHub APKs).
11. Flutter disables frames when the app lifecycle is paused/hidden (background or screen off). Dart `Timer` callbacks still run if the process is not frozen, but widget builds, `addPostFrameCallback`, and route pushes do not complete until a frame. Auto-advance chaining (`timer_view.dart:582` `Future.delayed` then `_navigateToNextTask` → `Navigator.pushReplacement` at `:839`, and the next view's auto-start in a post-frame callback at `:345`) therefore probably stalls while the screen is off. NOT yet verified on device.
12. Audio is played with `audioplayers` 6.5.0 (`lib/src/views/helpers/audio_helper.dart`), from the main isolate.

## Anchored hypothesis

When the app leaves the screen, Android 17 freezes its process (seen in the phone's logs), and with the screen off the CPU may sleep; the countdown adds up 100 ms ticks, so frozen time is lost, and Android 17 also silences bells from a background app with no foreground service. The fix: while a countdown or stopwatch is running, run the already-installed `flutter_foreground_task` foreground service (type `mediaPlayback`, partial wake lock, ongoing notification, no task-handler isolate), started on the user's tap while the app is visible, kept alive across auto-advance chaining and until the finish bell has played, stopped on pause and exit; and compute remaining/elapsed time from clock readings taken at start instead of counting ticks. The single plugin service is shared with the update download so neither stops the other. Scope: timer view, stopwatch view, the foreground-service helper, AndroidManifest. Android only for the service; the clock change applies on all platforms.
