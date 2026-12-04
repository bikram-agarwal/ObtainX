import 'dart:async';

/// Coordinates overlapping app update flows on a single [AppsProvider]:
///
/// - Tracks which app listing keys are currently in flight (from start through
///   download and install) so the same app cannot be started twice.
/// - Serializes interactive user prompts (APK picker, origin/cleartext
///   confirmations, installer permission prompts) so dialogs never stack.
/// - Serializes installs across overlapping update runs while allowing
///   downloads to run concurrently.
/// - Defers self-updates until all other active downloads and installs have
///   drained, even if another app is added while the self-update is in flight.
class AppUpdateCoordinator {
  final Set<String> _activeAppIds = <String>{};
  final Set<String> _activeNonDeferredAppIds = <String>{};
  int _activeRevision = 0;

  Future<void> _interactiveChain = Future<void>.value();
  Future<void> _installChain = Future<void>.value();
  Completer<void>? _nonDeferredDrainCompleter;

  bool get hasActiveApps => _activeAppIds.isNotEmpty;

  int get activeRevision => _activeRevision;

  Set<String> get activeAppIds => Set<String>.unmodifiable(_activeAppIds);

  bool isAppActive(String listingKey) => _activeAppIds.contains(listingKey);

  /// Claims any [listingKeys] not already active and returns the newly claimed
  /// keys in input order (deduplicated). Keys selected by [isDeferred] (e.g.
  /// self-updates) are tracked separately so they wait for all non-deferred
  /// work to drain before installing.
  List<String> claimApps(
    Iterable<String> listingKeys, {
    required bool Function(String id) isDeferred,
  }) {
    final List<String> claimed = <String>[];
    for (final String key in listingKeys) {
      if (_activeAppIds.add(key)) {
        claimed.add(key);
        if (!isDeferred(key)) {
          _activeNonDeferredAppIds.add(key);
        }
      }
    }
    if (claimed.isNotEmpty) {
      _activeRevision++;
    }
    return claimed;
  }

  /// Releases [listingKey] once its update (download + install, or skip/error)
  /// has finished.
  void releaseApp(String listingKey) {
    final bool removed = _activeAppIds.remove(listingKey);
    final bool removedNonDeferred = _activeNonDeferredAppIds.remove(listingKey);
    if (removed) {
      _activeRevision++;
    }
    if (removedNonDeferred && _activeNonDeferredAppIds.isEmpty) {
      _signalNonDeferredDrained();
    }
  }

  void releaseApps(Iterable<String> listingKeys) {
    bool anyRemoved = false;
    bool anyNonDeferredRemoved = false;
    for (final String key in listingKeys) {
      if (_activeAppIds.remove(key)) {
        anyRemoved = true;
      }
      if (_activeNonDeferredAppIds.remove(key)) {
        anyNonDeferredRemoved = true;
      }
    }
    if (anyRemoved) {
      _activeRevision++;
    }
    if (anyNonDeferredRemoved && _activeNonDeferredAppIds.isEmpty) {
      _signalNonDeferredDrained();
    }
  }

  void _signalNonDeferredDrained() {
    final Completer<void>? completer = _nonDeferredDrainCompleter;
    _nonDeferredDrainCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  Future<void> _waitForNonDeferredDrain() {
    if (_activeNonDeferredAppIds.isEmpty) {
      return Future<void>.value();
    }
    _nonDeferredDrainCompleter ??= Completer<void>();
    return _nonDeferredDrainCompleter!.future;
  }

  /// Runs [action] exclusively among interactive prompts (one at a time, FIFO).
  /// Errors propagate to the caller without poisoning subsequent prompts.
  Future<T> runInteractive<T>(Future<T> Function() action) {
    final Completer<T> completer = Completer<T>();
    _interactiveChain = _interactiveChain.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  /// Enqueues an install [action] onto the shared serial install queue.
  ///
  /// When [deferUntilNonDeferredDone] is true (e.g. a self-update), waits
  /// until no non-deferred apps remain active before taking its turn on the
  /// install queue.
  Future<T> enqueueInstall<T>(
    Future<T> Function() action, {
    bool deferUntilNonDeferredDone = false,
  }) async {
    if (deferUntilNonDeferredDone) {
      while (_activeNonDeferredAppIds.isNotEmpty) {
        await _waitForNonDeferredDrain();
      }
    }
    final Completer<T> completer = Completer<T>();
    _installChain = _installChain.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }
}
