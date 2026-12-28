// A background update check retries a failed app within the same run only
// when asking again can help (backgroundRetryWaitSeconds), and handles
// transient retries in-process without fanning out WorkManager tasks (#445).

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:obtainium/custom_errors.dart';
import 'package:obtainium/main.dart';
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/providers/logs_provider.dart';
import 'package:obtainium/providers/notifications_provider.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

ObtainiumError _httpError(int statusCode) => ObtainiumError(
  'HTTP $statusCode',
  code: 'HTTP_ERROR',
  data: {'statusCode': statusCode},
);

App _makeApp(String id, {String latestVersion = '1.0', DateTime? checked}) =>
    App(
      id: id,
      url: 'https://github.com/example/$id',
      author: 'Example',
      name: id,
      installedVersion: '1.0',
      latestVersion: latestVersion,
      preferredApkIndex: 0,
      lastUpdateCheck: checked,
      additionalSettings: const {},
    );

class _FakeLogsProvider implements LogsProvider {
  final List<String> messages = [];

  @override
  Future<Log> add(String message, {LogLevel level = LogLevel.info}) async {
    messages.add(message);
    return Log(message, level);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeNotificationsProvider implements NotificationsProvider {
  @override
  Future<void> notify(
    ObtainiumNotification notif, {
    bool cancelExisting = false,
  }) async {}

  @override
  Future<void> cancel(int id) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAppsProvider implements AppsProvider {
  _FakeAppsProvider({required this.settingsProvider});

  @override
  final SettingsProvider settingsProvider;

  @override
  AppListings apps = AppListings();

  Future<void> recordSavedApps(List<App> appsToSave) async {
    for (final App app in appsToSave) {
      apps[app.listingKey] = AppInMemory(app, null, null, null);
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<SettingsProvider> _makeSettings({int updateInterval = 360}) async {
  SharedPreferences.setMockInitialValues({'updateInterval': updateInterval});
  final SettingsProvider settings = SettingsProvider();
  settings.prefs = await SharedPreferences.getInstance();
  return settings;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a rate limit is waited out in full', () {
    expect(backgroundRetryWaitSeconds(RateLimitError(45), attempt: 0), 45 * 60);
    expect(
      backgroundRetryWaitSeconds(RateLimitError.withoutRetryTime(), attempt: 0),
      RateLimitError.defaultRetryWaitMinutes * 60,
    );
  });

  test('a CAPTCHA waits like a rate limit', () {
    expect(
      backgroundRetryWaitSeconds(BotVerificationError('Farsroid'), attempt: 0),
      RateLimitError.defaultRetryWaitMinutes * 60,
    );
  });

  test('a transient failure is retried soon, a little later each time', () {
    expect(backgroundRetryWaitSeconds(_httpError(503), attempt: 0), 1);
    expect(backgroundRetryWaitSeconds(_httpError(503), attempt: 2), 3);
    expect(
      backgroundRetryWaitSeconds(const SocketException('offline'), attempt: 1),
      2,
    );
  });

  // #339: repeating a refused request seconds later only adds load.
  test('a plain 403 refusal is reported now, not retried', () {
    expect(backgroundRetryWaitSeconds(_httpError(403), attempt: 0), isNull);
  });

  test('a source that answered with nothing usable is not asked again', () {
    expect(backgroundRetryWaitSeconds(NoReleasesError(), attempt: 0), isNull);
    expect(backgroundRetryWaitSeconds(NoAPKError(), attempt: 0), isNull);
  });

  test('nothing is retried after the last attempt', () {
    expect(backgroundRetryWaitSeconds(RateLimitError(1), attempt: 4), isNull);
    expect(backgroundRetryWaitSeconds(_httpError(503), attempt: 4), isNull);
  });

  group('bgRunUpdateCheck in-process retries and rate-limit backoff (#445)', () {
    test(
      'retries transient failures in-process and returns update on recovery',
      () async {
        final settings = await _makeSettings();
        final logs = _FakeLogsProvider();
        final notifs = _FakeNotificationsProvider();
        final List<Duration> waits = [];
        final List<Set<String>> seenRetriedIds = [];
        int pass = 0;

        final app = _makeApp('a');
        final updatedApp = _makeApp('a', latestVersion: '2.0');
        final provider = _FakeAppsProvider(settingsProvider: settings);
        provider.apps['a'] = AppInMemory(app, null, null, null);

        final result = await bgRunUpdateCheck(
          'test_task',
          [const MapEntry('a', 0)],
          provider,
          notifs,
          logs,
          retryDelay: (d) async => waits.add(d),
          saveAppsFn: provider.recordSavedApps,
          checkUpdatesFn: ({required specificIds, required retriedIds}) async {
            seenRetriedIds.add(retriedIds);
            pass++;
            if (pass <= 2) {
              final errors = MultiAppMultiError();
              errors.add('a', _httpError(503), appName: 'a');
              throw CheckUpdatesException(const [], errors);
            }
            return [updatedApp];
          },
        );

        expect(pass, 3);
        expect(waits, [const Duration(seconds: 1), const Duration(seconds: 2)]);
        expect(seenRetriedIds, [
          isEmpty,
          {'a'},
          {'a'},
        ]);
        expect(result.updates.map((a) => a.latestVersion), ['2.0']);
        expect(result.toThrow.rawErrors, isEmpty);
      },
    );

    test(
      'caps in-process transient retries at 4 and advances lastUpdateCheck',
      () async {
        final settings = await _makeSettings();
        final logs = _FakeLogsProvider();
        final notifs = _FakeNotificationsProvider();
        final List<Duration> waits = [];
        final fixedNow = DateTime(2026, 12, 14, 12, 0);
        int pass = 0;

        final provider = _FakeAppsProvider(settingsProvider: settings);
        provider.apps['a'] = AppInMemory(_makeApp('a'), null, null, null);

        final result = await bgRunUpdateCheck(
          'test_task',
          [const MapEntry('a', 0)],
          provider,
          notifs,
          logs,
          retryDelay: (d) async => waits.add(d),
          nowProvider: () => fixedNow,
          saveAppsFn: provider.recordSavedApps,
          checkUpdatesFn: ({required specificIds, required retriedIds}) async {
            pass++;
            final errors = MultiAppMultiError();
            errors.add('a', _httpError(503), appName: 'a');
            throw CheckUpdatesException(const [], errors);
          },
        );

        // Initial pass (attempt 0) + 4 retries (attempts 1..4) = 5 passes.
        expect(pass, 5);
        expect(waits, [
          const Duration(seconds: 1),
          const Duration(seconds: 2),
          const Duration(seconds: 3),
          const Duration(seconds: 4),
        ]);
        expect(result.toThrow.rawErrors.keys, ['a']);
        expect(provider.apps['a']!.app.lastUpdateCheck, fixedNow);
      },
    );

    test(
      'defers RateLimitError via persisted backoff without sleeping in-process',
      () async {
        final settings = await _makeSettings(updateInterval: 360);
        final logs = _FakeLogsProvider();
        final notifs = _FakeNotificationsProvider();
        final List<Duration> waits = [];
        final fixedNow = DateTime(2026, 12, 14, 12, 0);

        final provider = _FakeAppsProvider(settingsProvider: settings);
        provider.apps['rl'] = AppInMemory(_makeApp('rl'), null, null, null);

        final result = await bgRunUpdateCheck(
          'test_task',
          [const MapEntry('rl', 0)],
          provider,
          notifs,
          logs,
          retryDelay: (d) async => waits.add(d),
          nowProvider: () => fixedNow,
          saveAppsFn: provider.recordSavedApps,
          checkUpdatesFn: ({required specificIds, required retriedIds}) async {
            final errors = MultiAppMultiError();
            errors.add('rl', RateLimitError(45), appName: 'rl');
            throw CheckUpdatesException(const [], errors);
          },
        );

        expect(waits, isEmpty);
        expect(result.toThrow.rawErrors, isEmpty);
        expect(provider.apps['rl']!.app.lastUpdateCheck, isNull);
        final backoff = settings.bgRateLimitBackoff['rl'];
        expect(backoff, isNotNull);
        expect(backoff!.attempts, 1);
        expect(backoff.until, fixedNow.add(const Duration(minutes: 45)));
      },
    );

    test('exhausted RateLimitError clears backoff and advances lastUpdateCheck quietly', () async {
      final settings = await _makeSettings(updateInterval: 360);
      final fixedNow = DateTime(2026, 12, 14, 15, 0);
      settings.bgRateLimitBackoff = {
        'rl': BgRateLimitBackoff(
          until: fixedNow.subtract(const Duration(minutes: 1)),
          attempts: 4,
        ),
      };
      final logs = _FakeLogsProvider();
      final notifs = _FakeNotificationsProvider();

      final provider = _FakeAppsProvider(settingsProvider: settings);
      provider.apps['rl'] = AppInMemory(_makeApp('rl'), null, null, null);

      final result = await bgRunUpdateCheck(
        'test_task',
        [const MapEntry('rl', 0)],
        provider,
        notifs,
        logs,
        nowProvider: () => fixedNow,
        saveAppsFn: provider.recordSavedApps,
        checkUpdatesFn: ({required specificIds, required retriedIds}) async {
          final errors = MultiAppMultiError();
          errors.add('rl', RateLimitError(30), appName: 'rl');
          throw CheckUpdatesException(const [], errors);
        },
      );

      expect(result.toThrow.rawErrors, isEmpty);
      expect(settings.bgRateLimitBackoff, isEmpty);
      expect(provider.apps['rl']!.app.lastUpdateCheck, fixedNow);
    });
  });

  group('tryRunWithBgUpdateLock (#445)', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('bg_lock_test_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test(
      'skips concurrent run while lock is held and releases afterwards',
      () async {
        final Completer<void> hold = Completer<void>();
        final Completer<void> entered = Completer<void>();
        int secondRuns = 0;

        final Future<bool> first = tryRunWithBgUpdateLock(
          lockDirectory: tempDir,
          action: () async {
            entered.complete();
            await hold.future;
          },
        );
        await entered.future;

        final bool secondRan = await tryRunWithBgUpdateLock(
          lockDirectory: tempDir,
          action: () async {
            secondRuns++;
          },
        );

        expect(secondRan, isFalse);
        expect(secondRuns, 0);

        hold.complete();
        expect(await first, isTrue);

        final bool thirdRan = await tryRunWithBgUpdateLock(
          lockDirectory: tempDir,
          action: () async {
            secondRuns++;
          },
        );
        expect(thirdRan, isTrue);
        expect(secondRuns, 1);
      },
    );

    test('replaces a stale lock left behind by a killed worker', () async {
      final File staleLock = File('${tempDir.path}/.obtainx_bg_update.lock');
      staleLock.createSync();
      staleLock.setLastModifiedSync(
        DateTime.now().subtract(const Duration(minutes: 30)),
      );

      bool ran = false;
      final bool acquired = await tryRunWithBgUpdateLock(
        lockDirectory: tempDir,
        staleAfter: const Duration(minutes: 15),
        action: () async {
          ran = true;
        },
      );

      expect(acquired, isTrue);
      expect(ran, isTrue);
      expect(staleLock.existsSync(), isFalse);
    });
  });

  group('runWorkManagerTask (#445)', () {
    test('logs unhandled exception and returns true so WorkManager does not retry endlessly', () async {
      final logs = _FakeLogsProvider();

      final bool result = await runWorkManagerTask(
        null,
        logs: logs,
        runCheck: (taskId, params) async {
          throw StateError('boom');
        },
      );

      expect(result, isTrue);
      expect(
        logs.messages.any((m) => m.contains('WorkManager callback crashed')),
        isTrue,
      );
    });
  });
}
