import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:obtainium/services/app_update_coordinator.dart';

class _FakeAppsProvider extends ChangeNotifier implements AppsProvider {
  @override
  final AppListings apps = AppListings();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('AppUpdateCoordinator', () {
    test('claimApps deduplicates and ignores already-active apps', () {
      final coordinator = AppUpdateCoordinator();
      final int initialRevision = coordinator.activeRevision;

      final firstClaim = coordinator.claimApps([
        'app.a',
        'app.b',
        'app.a',
      ], isDeferred: (_) => false);
      expect(firstClaim, ['app.a', 'app.b']);
      expect(coordinator.hasActiveApps, isTrue);
      expect(coordinator.isAppActive('app.a'), isTrue);
      expect(coordinator.isAppActive('app.b'), isTrue);
      expect(coordinator.isAppActive('app.c'), isFalse);
      expect(coordinator.activeRevision, greaterThan(initialRevision));

      final secondClaim = coordinator.claimApps([
        'app.b',
        'app.c',
      ], isDeferred: (_) => false);
      expect(secondClaim, ['app.c']);
      expect(coordinator.activeAppIds, {'app.a', 'app.b', 'app.c'});

      coordinator.releaseApp('app.a');
      expect(coordinator.isAppActive('app.a'), isFalse);
      expect(coordinator.hasActiveApps, isTrue);

      coordinator.releaseApps(['app.b', 'app.c']);
      expect(coordinator.hasActiveApps, isFalse);
    });

    test('enqueueInstall serializes overlapping calls in FIFO order', () async {
      final coordinator = AppUpdateCoordinator();
      final List<String> events = <String>[];
      final Completer<void> firstGate = Completer<void>();
      final Completer<void> secondGate = Completer<void>();

      final Future<void> first = coordinator.enqueueInstall(() async {
        events.add('start-1');
        await firstGate.future;
        events.add('end-1');
      });
      final Future<void> second = coordinator.enqueueInstall(() async {
        events.add('start-2');
        await secondGate.future;
        events.add('end-2');
      });

      await pumpEventQueue();
      expect(events, ['start-1']);

      firstGate.complete();
      await first;
      await pumpEventQueue();
      expect(events, ['start-1', 'end-1', 'start-2']);

      secondGate.complete();
      await second;
      expect(events, ['start-1', 'end-1', 'start-2', 'end-2']);
    });

    test('enqueueInstall error does not poison subsequent installs', () async {
      final coordinator = AppUpdateCoordinator();
      final List<String> events = <String>[];

      final Future<void> failing = coordinator.enqueueInstall(() async {
        events.add('fail-1');
        throw StateError('boom');
      });
      final Future<String> succeeding = coordinator.enqueueInstall(() async {
        events.add('ok-2');
        return 'done';
      });

      await expectLater(failing, throwsStateError);
      expect(await succeeding, 'done');
      expect(events, ['fail-1', 'ok-2']);
    });

    test('runInteractive serializes overlapping user prompts and propagates errors', () async {
      final coordinator = AppUpdateCoordinator();
      final List<String> events = <String>[];
      final Completer<String> firstPrompt = Completer<String>();

      final Future<String> p1 = coordinator.runInteractive(() async {
        events.add('prompt-1-open');
        final String answer = await firstPrompt.future;
        events.add('prompt-1-close');
        return answer;
      });
      final Future<String> p2 = coordinator.runInteractive(() async {
        events.add('prompt-2-open');
        throw StateError('cancelled');
      });
      final Future<String> p3 = coordinator.runInteractive(() async {
        events.add('prompt-3-open');
        return 'picked';
      });

      await pumpEventQueue();
      expect(events, ['prompt-1-open']);

      firstPrompt.complete('apk-a');
      expect(await p1, 'apk-a');
      await expectLater(p2, throwsStateError);
      expect(await p3, 'picked');
      expect(events, [
        'prompt-1-open',
        'prompt-1-close',
        'prompt-2-open',
        'prompt-3-open',
      ]);
    });

    test(
      'deferred self-update waits for newly added apps before installing',
      () async {
        final coordinator = AppUpdateCoordinator();
        final List<String> installOrder = <String>[];
        bool isSelf(String id) => id == 'self';

        // Batch 1: app.a and self-update start together.
        coordinator.claimApps(['app.a', 'self'], isDeferred: isSelf);

        // Self-update finishes downloading first and queues its install.
        final Future<void> selfInstall = coordinator.enqueueInstall(() async {
          installOrder.add('self');
        }, deferUntilNonDeferredDone: true);

        await pumpEventQueue();
        expect(installOrder, isEmpty);

        // While app.a is still running, user starts app.b.
        coordinator.claimApps(['app.b'], isDeferred: isSelf);

        // app.a finishes downloading and installs.
        await coordinator.enqueueInstall(() async {
          installOrder.add('app.a');
        });
        coordinator.releaseApp('app.a');

        // app.b is still active, so self-update must still wait.
        await pumpEventQueue();
        expect(installOrder, ['app.a']);

        // app.b finishes downloading and installs.
        await coordinator.enqueueInstall(() async {
          installOrder.add('app.b');
        });
        coordinator.releaseApp('app.b');

        // Now all non-deferred apps have drained; self-update installs last.
        await selfInstall;
        coordinator.releaseApp('self');
        expect(installOrder, ['app.a', 'app.b', 'self']);
        expect(coordinator.hasActiveApps, isFalse);
      },
    );

    test(
      'deferred self-update installs immediately when no other apps are active',
      () async {
        final coordinator = AppUpdateCoordinator();
        coordinator.claimApps(['self'], isDeferred: (id) => id == 'self');

        bool installed = false;
        await coordinator.enqueueInstall(() async {
          installed = true;
        }, deferUntilNonDeferredDone: true);
        coordinator.releaseApp('self');

        expect(installed, isTrue);
        expect(coordinator.hasActiveApps, isFalse);
      },
    );
  });

  group('AppsProviderInstall parallel update gating', () {
    AppInMemory makeEntry(String id, {double? downloadProgress}) => AppInMemory(
      App(
        id: id,
        url: 'https://github.com/example/$id',
        name: id,
        author: 'Example',
        installedVersion: '1.0.0',
        latestVersion: '2.0.0',
        preferredApkIndex: 0,
        additionalSettings: {},
      ),
      downloadProgress,
      null,
      null,
    );

    test('parallelDownloads=true allows starting other apps while one is active', () {
      final provider = _FakeAppsProvider();
      provider.apps['app.a'] = makeEntry('app.a', downloadProgress: 40);
      provider.apps['app.b'] = makeEntry('app.b');

      expect(provider.areDownloadsRunning(), isTrue);
      expect(provider.isAppUpdateInProgress('app.a'), isTrue);
      expect(provider.isAppUpdateInProgress('app.b'), isFalse);

      // Parallel mode: only app.a is blocked; app.b can start.
      expect(
        provider.canStartUpdateForApp('app.a', parallelDownloads: true),
        isFalse,
      );
      expect(
        provider.canStartUpdateForApp('app.b', parallelDownloads: true),
        isTrue,
      );

      // Sequential mode: both are blocked while any download is running.
      expect(
        provider.canStartUpdateForApp('app.a', parallelDownloads: false),
        isFalse,
      );
      expect(
        provider.canStartUpdateForApp('app.b', parallelDownloads: false),
        isFalse,
      );

      // Claimed app (pre-download resolution phase) is also marked in progress.
      provider.updateCoordinator.claimApps(['app.b'], isDeferred: (_) => false);
      expect(provider.isAppUpdateInProgress('app.b'), isTrue);
      expect(
        provider.canStartUpdateForApp('app.b', parallelDownloads: true),
        isFalse,
      );
      provider.updateCoordinator.releaseApp('app.b');
      expect(
        provider.canStartUpdateForApp('app.b', parallelDownloads: true),
        isTrue,
      );
    });
  });
}
