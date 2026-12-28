import 'dart:async';
import 'dart:io';

import 'package:android_package_manager/android_package_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:obtainium/installers/install_utils.dart';
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:obtainium/providers/update_history_provider.dart';

class _NoOpUpdateHistory extends UpdateHistoryProvider {
  @override
  Future<bool> record(UpdateHistoryEntry entry) async => false;
}

class _TestAppsProvider implements AppsProvider {
  @override
  bool get isBg => false;

  @override
  final UpdateHistoryProvider updateHistory = _NoOpUpdateHistory();

  @override
  dynamic noSuchMethod(Invocation invocation) {
    return super.noSuchMethod(invocation);
  }
}

class _TestPackageInfo extends PackageInfo {
  _TestPackageInfo({super.versionName, super.versionCode, super.lastUpdateTime})
    : super(
        installLocation: AndroidInstallLocation.unspecified,
        packageName: 'app.revanced.android.gms',
      );
}

App _makeApp({
  String id = 'app.revanced.android.gms',
  String? installedVersion = '7.6.1',
  String latestVersion = '7.6.2-dev.2',
  Map<String, dynamic> additionalSettings = const {},
}) {
  return App(
    id: id,
    url: 'https://github.com/MorpheApp/MicroG-RE',
    author: 'MorpheApp',
    name: 'MicroG RE',
    installedVersion: installedVersion,
    latestVersion: latestVersion,
    preferredApkIndex: 0,
    apkUrls: const [MapEntry('microg.apk', 'https://example.com/microg.apk')],
    additionalSettings: additionalSettings,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final provider = _TestAppsProvider();

  group('getCorrectedInstallStatusAppIfPossible Needs attention clearing', () {
    test('clears stale installConflict when app is already up to date (ObtainX#443)', () {
      final app = _makeApp(
        installedVersion: '7.6.2-dev.2',
        latestVersion: '7.6.2-dev.2',
        additionalSettings: {
          observedPackageIdKey: 'app.revanced.android.gms',
          observedVersionNameKey: '7.6.2-dev.2',
          observedVersionCodeKey: 255070339,
          needsAttentionCodeKey: needsAttentionInstallConflict,
        },
      );
      final info = _TestPackageInfo(
        versionName: '7.6.2-dev.2',
        versionCode: 255070339,
      );

      final corrected = provider.getCorrectedInstallStatusAppIfPossible(
        app,
        info,
      );

      expect(corrected, isNotNull);
      expect(appNeedsAttention(corrected!), isFalse);
      expect(corrected.additionalSettings[needsAttentionCodeKey], isNull);
    });

    test(
      'clears installConflict when device package updates to a newer build',
      () {
        final app = _makeApp(
          installedVersion: '7.6.1',
          latestVersion: '7.6.3',
          additionalSettings: {
            observedPackageIdKey: 'app.revanced.android.gms',
            observedVersionNameKey: '7.6.1',
            observedVersionCodeKey: 255070337,
            needsAttentionCodeKey: needsAttentionInstallConflict,
          },
        );
        final info = _TestPackageInfo(
          versionName: '7.6.2-dev.2',
          versionCode: 255070339,
        );

        final corrected = provider.getCorrectedInstallStatusAppIfPossible(
          app,
          info,
        );

        expect(corrected, isNotNull);
        expect(corrected!.installedVersion, '7.6.2-dev.2');
        expect(appNeedsAttention(corrected), isFalse);
      },
    );

    test(
      'keeps installConflict when app is still on the old unchanged version',
      () {
        final app = _makeApp(
          installedVersion: '7.6.1',
          latestVersion: '7.6.2-dev.2',
          additionalSettings: {
            observedPackageIdKey: 'app.revanced.android.gms',
            observedVersionNameKey: '7.6.1',
            observedVersionCodeKey: 255070337,
            needsAttentionCodeKey: needsAttentionInstallConflict,
          },
        );
        final info = _TestPackageInfo(
          versionName: '7.6.1',
          versionCode: 255070337,
        );

        final corrected = provider.getCorrectedInstallStatusAppIfPossible(
          app,
          info,
        );

        // No change needed; conflict still applies.
        expect(corrected, isNull);
        expect(appNeedsAttention(app), isTrue);
      },
    );

    test('clears installConflict when the conflicting app is uninstalled', () {
      final app = _makeApp(
        installedVersion: '7.6.1',
        latestVersion: '7.6.2-dev.2',
        additionalSettings: {
          observedPackageIdKey: 'app.revanced.android.gms',
          observedVersionNameKey: '7.6.1',
          observedVersionCodeKey: 255070337,
          needsAttentionCodeKey: needsAttentionInstallConflict,
        },
      );

      final corrected = provider.getCorrectedInstallStatusAppIfPossible(
        app,
        null,
      );

      expect(corrected, isNotNull);
      expect(corrected!.installedVersion, isNull);
      expect(appNeedsAttention(corrected), isFalse);
    });

    test('clears Needs attention when a pending install is confirmed', () {
      final targetInfo = _TestPackageInfo(
        versionName: '7.6.2-dev.2',
        versionCode: 255070339,
      );
      final baseApp = _makeApp(
        installedVersion: '7.6.1',
        latestVersion: '7.6.2-dev.2',
      );
      final pending = InstallReleaseSnapshot.fromApp(baseApp)
          .withPackage(targetInfo);
      final app = baseApp.copyWith(
        additionalSettings: {
          pendingInstallReleaseKey: pending.toJson(),
          needsAttentionCodeKey: needsAttentionInstallIncompatible,
        },
      );

      final corrected = provider.getCorrectedInstallStatusAppIfPossible(
        app,
        targetInfo,
      );

      expect(corrected, isNotNull);
      expect(appNeedsAttention(corrected!), isFalse);
      expect(corrected.additionalSettings[pendingInstallReleaseKey], isNull);
    });
  });

  group('didTargetPackageInstallLand', () {
    final target = _TestPackageInfo(
      versionName: '7.6.2-dev.2',
      versionCode: 255070339,
    );

    test('returns true for fresh install matching target versionCode', () {
      expect(
        didTargetPackageInstallLand(
          before: null,
          target: target,
          after: _TestPackageInfo(
            versionName: '7.6.2-dev.2',
            versionCode: 255070339,
          ),
        ),
        isTrue,
      );
    });

    test('returns true when versionCode advanced from old to target', () {
      expect(
        didTargetPackageInstallLand(
          before: _TestPackageInfo(
            versionName: '7.6.1',
            versionCode: 255070337,
          ),
          target: target,
          after: _TestPackageInfo(
            versionName: '7.6.2-dev.2',
            versionCode: 255070339,
          ),
        ),
        isTrue,
      );
    });

    test('returns false when device is still on old versionCode', () {
      expect(
        didTargetPackageInstallLand(
          before: _TestPackageInfo(
            versionName: '7.6.1',
            versionCode: 255070337,
          ),
          target: target,
          after: _TestPackageInfo(versionName: '7.6.1', versionCode: 255070337),
        ),
        isFalse,
      );
    });

    test('distinguishes same-version reinstall success vs failure via lastUpdateTime', () {
      final before = _TestPackageInfo(
        versionName: '7.6.2-dev.2',
        versionCode: 255070339,
        lastUpdateTime: 1000,
      );
      expect(
        didTargetPackageInstallLand(
          before: before,
          target: target,
          after: _TestPackageInfo(
            versionName: '7.6.2-dev.2',
            versionCode: 255070339,
            lastUpdateTime: 2000,
          ),
        ),
        isTrue,
      );
      expect(
        didTargetPackageInstallLand(
          before: before,
          target: target,
          after: _TestPackageInfo(
            versionName: '7.6.2-dev.2',
            versionCode: 255070339,
            lastUpdateTime: 1000,
          ),
        ),
        isFalse,
      );
    });
  });

  group('runWithPackageInstallLock', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('obtainx_install_lock_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('serializes concurrent callers for the same package', () async {
      final events = <String>[];
      final firstEntered = Completer<void>();
      final releaseFirst = Completer<void>();

      final first = runWithPackageInstallLock<void>(
        lockDirectory: tempDir,
        packageId: 'app.revanced.android.gms',
        pollInterval: const Duration(milliseconds: 10),
        action: () async {
          events.add('first-start');
          firstEntered.complete();
          await releaseFirst.future;
          events.add('first-end');
        },
      );

      await firstEntered.future;

      final second = runWithPackageInstallLock<void>(
        lockDirectory: tempDir,
        packageId: 'app.revanced.android.gms',
        pollInterval: const Duration(milliseconds: 10),
        action: () async {
          events.add('second-start');
        },
      );

      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(events, ['first-start']);

      releaseFirst.complete();
      await Future.wait([first, second]);
      expect(events, ['first-start', 'first-end', 'second-start']);
    });

    test('replaces a stale lock file and cleans up on error', () async {
      final staleLock = File(
        '${tempDir.path}/.install_app.revanced.android.gms.lock',
      )..createSync();
      staleLock.setLastModifiedSync(
        DateTime.now().subtract(const Duration(minutes: 20)),
      );

      await expectLater(
        runWithPackageInstallLock<void>(
          lockDirectory: tempDir,
          packageId: 'app.revanced.android.gms',
          pollInterval: const Duration(milliseconds: 10),
          staleAfter: const Duration(minutes: 10),
          action: () async {
            throw StateError('boom');
          },
        ),
        throwsStateError,
      );

      expect(staleLock.existsSync(), isFalse);
    });
  });
}
