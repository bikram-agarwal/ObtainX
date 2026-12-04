import 'package:flutter_test/flutter_test.dart';
import 'package:obtainium/models/progress_bar_state.dart';

void main() {
  test('only startup and running states are active', () {
    expect(const ProgressIdle().isActive, isFalse);
    expect(const ProgressStarting().isActive, isTrue);
    expect(const ProgressRunning(completed: 0, total: 2).isActive, isTrue);
    expect(const ProgressFinished().isActive, isFalse);
  });

  test('states map to indicator fractions', () {
    expect(const ProgressIdle().fraction, 0);
    expect(const ProgressStarting().fraction, 0);
    expect(const ProgressFinished().fraction, 1);
    expect(const ProgressRunning(completed: 0, total: 0).fraction, 0);
    expect(const ProgressRunning(completed: 0, total: 2).fraction, 0);
    expect(const ProgressRunning(completed: 1, total: 2).fraction, 0.5);
    expect(const ProgressRunning(completed: 2, total: 2).fraction, 1);
  });

  test('running counts cannot be negative or exceed the total', () {
    expect(
      () => ProgressRunning(completed: -1, total: 2),
      throwsAssertionError,
    );
    expect(() => ProgressRunning(completed: 1, total: 0), throwsAssertionError);
    expect(
      () => ProgressRunning(completed: 0, total: -1),
      throwsAssertionError,
    );
  });
}
