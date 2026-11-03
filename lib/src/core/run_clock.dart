/// Measures running time from clock readings, so time the app spends frozen
/// or asleep in the background still counts.
class RunClock {
  RunClock({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;
  DateTime? _startedAt;
  double _startSeconds = 0;
  double _highest = 0;

  /// Starts measuring from [fromSeconds]; [seconds] then grows with real time.
  void start(double fromSeconds) {
    _startSeconds = fromSeconds;
    _highest = fromSeconds;
    _startedAt = _now();
  }

  double get seconds {
    final startedAt = _startedAt;
    if (startedAt == null) return _startSeconds;
    final reading =
        _startSeconds + _now().difference(startedAt).inMilliseconds / 1000.0;
    // A clock set backwards must not run the timer backwards.
    if (reading > _highest) _highest = reading;
    return _highest;
  }
}
