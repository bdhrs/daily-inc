import 'package:daily_inc/src/core/run_clock.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('RunClock', () {
    test('before start, seconds is 0', () {
      var now = DateTime.utc(2026, 1, 1);
      final clock = RunClock(now: () => now);
      expect(clock.seconds, 0);
    });

    test('start(10) then advancing now by 5.5 s gives 15.5', () {
      var now = DateTime.utc(2026, 1, 1);
      final clock = RunClock(now: () => now);
      clock.start(10);
      now = now.add(const Duration(milliseconds: 5500));
      expect(clock.seconds, 15.5);
    });

    test('a big jump (600 s, as after a freeze) gives start + 600', () {
      var now = DateTime.utc(2026, 1, 1);
      final clock = RunClock(now: () => now);
      clock.start(10);
      now = now.add(const Duration(seconds: 600));
      expect(clock.seconds, 610);
    });

    test('moving now backwards after start(10) gives exactly 10', () {
      var now = DateTime.utc(2026, 1, 1);
      final clock = RunClock(now: () => now);
      clock.start(10);
      now = now.subtract(const Duration(hours: 1));
      expect(clock.seconds, 10);
    });

    test('a clock set back after time has passed keeps the highest reading',
        () {
      var now = DateTime.utc(2026, 1, 1);
      final clock = RunClock(now: () => now);
      clock.start(10);
      now = now.add(const Duration(seconds: 600));
      expect(clock.seconds, 610);
      now = now.subtract(const Duration(seconds: 60));
      expect(clock.seconds, 610);
      now = now.add(const Duration(seconds: 120));
      expect(clock.seconds, 670);
    });

    test('calling start(3) again rebases: after 2 more seconds, 5', () {
      var now = DateTime.utc(2026, 1, 1);
      final clock = RunClock(now: () => now);
      clock.start(100);
      now = now.add(const Duration(seconds: 7));
      clock.start(3);
      now = now.add(const Duration(seconds: 2));
      expect(clock.seconds, 5);
    });
  });
}
