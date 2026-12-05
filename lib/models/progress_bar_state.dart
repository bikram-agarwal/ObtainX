sealed class ProgressBarState {
  const ProgressBarState();

  bool get isActive => switch (this) {
    ProgressIdle() || ProgressFinished() => false,
    ProgressStarting() || ProgressRunning() => true,
  };

  double get fraction => switch (this) {
    ProgressIdle() || ProgressStarting() => 0,
    ProgressRunning(:final completed, :final total) =>
      total == 0 ? 0 : completed / total,
    ProgressFinished() => 1,
  };
}

final class ProgressIdle extends ProgressBarState {
  const ProgressIdle();
}

final class ProgressStarting extends ProgressBarState {
  const ProgressStarting();
}

final class ProgressRunning extends ProgressBarState {
  final int completed;
  final int total;

  const ProgressRunning({required this.completed, required this.total})
    : assert(completed >= 0),
      assert(total >= completed);

  @override
  bool operator ==(Object other) =>
      other is ProgressRunning &&
      other.completed == completed &&
      other.total == total;

  @override
  int get hashCode => Object.hash(completed, total);
}

/// The operation ended. Errors and cancellation are handled separately.
final class ProgressFinished extends ProgressBarState {
  const ProgressFinished();
}
