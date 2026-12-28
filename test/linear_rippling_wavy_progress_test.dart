import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/components/rippling_wavy_progress/linear.dart';
import 'package:progress_indicator_m3e/progress_indicator_m3e.dart';

void main() {
  for (final size in LinearProgressM3ESize.values) {
    testWidgets('keeps $size height and baseline across progress shapes', (
      tester,
    ) async {
      Future<void> show(double? value, {bool disableAnimations = false}) async {
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: disableAnimations),
              child: Column(
                children: [
                  LinearRipplingWavyProgressIndicator(value: value, size: size),
                ],
              ),
            ),
          ),
        );
        await tester.pump(
          LinearRipplingWavyProgressIndicator.defaultDragDuration,
        );
      }

      await show(0);
      final indicator = find.byType(LinearRipplingWavyProgressIndicator);
      final painter = find.byType(LinearProgressIndicatorM3E);
      final height = tester.getSize(indicator).height;
      final baseline = tester.getCenter(painter).dy;
      expect(
        tester.widget<LinearProgressIndicatorM3E>(painter).shape,
        ProgressM3EShape.flat,
      );

      for (final value in <double?>[0.005, 0.1, 1, null, 0]) {
        await show(value);
        expect(tester.getSize(indicator).height, height);
        expect(tester.getCenter(painter).dy, baseline);
        expect(
          tester.widget<LinearProgressIndicatorM3E>(painter).shape,
          value != null && value < 0.01
              ? ProgressM3EShape.flat
              : ProgressM3EShape.wavy,
        );
      }

      await show(0.5, disableAnimations: true);
      expect(tester.getSize(indicator).height, height);
      expect(tester.getCenter(painter).dy, baseline);
      expect(
        tester.widget<LinearProgressIndicatorM3E>(painter).shape,
        ProgressM3EShape.flat,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
