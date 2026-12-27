import 'package:daily_inc/src/views/helpers/timer_logic.dart';
import 'package:daily_inc/src/views/widgets/timer_display.dart';
import 'package:daily_inc/src/views/widgets/timer_painter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('stopwatch ring parameters', () {
    test('one hour bell: half an hour fills half the ring, one mark', () {
      final params = TimerLogicHelper.stopwatchRingParameters(
        bellPeriodMinutes: 60,
        elapsedMinutes: 30,
      );
      expect(params.ringTotalMinutes, 60);
      expect(params.ringElapsedMinutes, 30);
      expect(params.marks, 1);
    });

    test('ring restarts after each bell period', () {
      final params = TimerLogicHelper.stopwatchRingParameters(
        bellPeriodMinutes: 60,
        elapsedMinutes: 90,
      );
      expect(params.ringTotalMinutes, 60);
      expect(params.ringElapsedMinutes, 30);
    });

    test('no bell period: plain full ring, no marks', () {
      final params = TimerLogicHelper.stopwatchRingParameters(
        bellPeriodMinutes: null,
        elapsedMinutes: 5,
      );
      expect(params.ringTotalMinutes, 0);
      expect(params.marks, 0);
    });

    test('zero bell period: plain full ring, no marks', () {
      final params = TimerLogicHelper.stopwatchRingParameters(
        bellPeriodMinutes: 0,
        elapsedMinutes: 5,
      );
      expect(params.ringTotalMinutes, 0);
      expect(params.marks, 0);
    });
  });

  group('timer display lap mode', () {
    testWidgets('lap params drive the ring while the text shows full elapsed',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: TimerDisplayWidget(
            totalTime: 0,
            elapsedTime: 90,
            lapTotalTime: 60,
            lapElapsedTime: 30,
            subdivisions: 1,
            onTap: () {},
            isOvertime: true,
          ),
        ),
      ));

      final customPaint = tester.widget<CustomPaint>(find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is TimerPainter,
      ));
      final painter = customPaint.painter! as TimerPainter;
      expect(painter.totalTime, 60);
      expect(painter.elapsedTime, 30);
      expect(painter.subdivisions, 1);

      expect(find.text('90:00'), findsOneWidget);
    });

    testWidgets('without lap params the ring keeps the plain behaviour',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: TimerDisplayWidget(
            totalTime: 0,
            elapsedTime: 90,
            subdivisions: 60,
            onTap: () {},
            isOvertime: true,
          ),
        ),
      ));

      final customPaint = tester.widget<CustomPaint>(find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is TimerPainter,
      ));
      final painter = customPaint.painter! as TimerPainter;
      expect(painter.totalTime, 0);
      expect(painter.elapsedTime, 90);
      expect(painter.subdivisions, 60);
    });
  });
}
