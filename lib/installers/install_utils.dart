import 'dart:async';
import 'dart:io';

import 'package:android_package_manager/android_package_manager.dart';
import 'package:obtainium/providers/apps_provider.dart' show getInstalledInfo;

/// Snapshot of a package's install state, taken before an install so that
/// [waitForPackageInstall] can later tell whether the install landed.
class InstallBaseline {
  final bool wasInstalled;
  final int? versionCode;
  final int? updateTime;
  const InstallBaseline({
    required this.wasInstalled,
    this.versionCode,
    this.updateTime,
  });
}

/// Captures the current install state of [appId] to compare against later.
Future<InstallBaseline> captureInstallBaseline(String appId) async {
  final info = await getInstalledInfo(appId);
  return InstallBaseline(
    wasInstalled: info != null,
    versionCode: info?.versionCode,
    updateTime: info?.lastUpdateTime,
  );
}

/// Polls for an install that can't report completion synchronously (a silent
/// background install, or a hand-off to an external installer). Returns true as
/// soon as the package appears (when it wasn't installed before) or its update
/// timestamp changes relative to [baseline] — a version-agnostic signal that
/// also works with pseudo-versions — or false if neither happens within
/// [attempts] × [interval]. Without a baseline timestamp the version code is
/// compared instead, so an unknown timestamp no longer reads as "installed" on
/// the first poll (upstream 65126176).
///
/// [shouldStop] ends the poll early (returning false) once the caller no
/// longer needs the answer, e.g. an install race that the installer's own
/// result has already settled. Each poll can list every installed package (in
/// the background engine), so a poll nobody waits for is pure cost.
Future<bool> waitForPackageInstall(
  String appId,
  InstallBaseline baseline, {
  required int attempts,
  Duration interval = const Duration(milliseconds: 500),
  bool Function()? shouldStop,
}) async {
  for (var attempt = 0; attempt < attempts; attempt++) {
    if (shouldStop?.call() ?? false) return false;
    final info = await getInstalledInfo(appId);
    if (info != null) {
      if (!baseline.wasInstalled) return true;
      if (baseline.updateTime != null) {
        final updateTimeAfter = info.lastUpdateTime;
        if (updateTimeAfter != null && updateTimeAfter != baseline.updateTime) {
          return true;
        }
      } else {
        final newCode = info.versionCode;
        if (newCode != null && newCode != baseline.versionCode) {
          return true;
        }
      }
    }
    if (attempt < attempts - 1) {
      await Future.delayed(interval);
    }
  }
  return false;
}

/// Whether [after] shows that installing [target] succeeded relative to
/// [before] (for example, when a concurrent isolate completed the same install
/// or an installer reported an error after committing).
bool didTargetPackageInstallLand({
  required PackageInfo? before,
  required PackageInfo target,
  required PackageInfo? after,
}) {
  if (after == null || after.packageName != target.packageName) return false;
  final int? targetVersionCode = target.versionCode;
  if (targetVersionCode == null || after.versionCode != targetVersionCode) {
    return false;
  }
  if (before == null) return true;
  if (before.versionCode != targetVersionCode) return true;
  return before.lastUpdateTime != null &&
      after.lastUpdateTime != null &&
      after.lastUpdateTime != before.lastUpdateTime;
}

/// Serializes installs of [packageId] across Dart isolates (e.g., foreground
/// UI and WorkManager background engine) using an atomic lock file in
/// [lockDirectory].
///
/// A lock file older than [staleAfter] is treated as orphaned (e.g., from a
/// killed process) and replaced. If the lock cannot be acquired within
/// [waitTimeout], [action] runs anyway so an orphaned/stalled lock cannot
/// deadlock installs forever.
Future<T> runWithPackageInstallLock<T>({
  required Directory lockDirectory,
  required String packageId,
  required Future<T> Function() action,
  Duration pollInterval = const Duration(milliseconds: 250),
  Duration waitTimeout = const Duration(minutes: 2),
  Duration staleAfter = const Duration(minutes: 10),
}) async {
  final String safePackageId = packageId.replaceAll(
    RegExp(r'[^A-Za-z0-9._-]'),
    '_',
  );
  final File lockFile = File(
    '${lockDirectory.path}/.install_$safePackageId.lock',
  );
  bool acquired = false;
  final DateTime deadline = DateTime.now().add(waitTimeout);

  while (!acquired) {
    try {
      if (!lockDirectory.existsSync()) {
        lockDirectory.createSync(recursive: true);
      }
      lockFile.createSync(exclusive: true);
      acquired = true;
    } on PathExistsException {
      bool removedStale = false;
      try {
        final DateTime modified = lockFile.lastModifiedSync();
        if (DateTime.now().difference(modified) > staleAfter) {
          lockFile.deleteSync();
          removedStale = true;
        }
      } on FileSystemException {
        // Lock was already released by the other isolate; retry immediately.
        removedStale = true;
      }
      if (removedStale) continue;
      if (DateTime.now().isAfter(deadline)) break;
      await Future<void>.delayed(pollInterval);
    } on FileSystemException {
      // Directory unwritable or transient FS error; don't block the install.
      break;
    }
  }

  try {
    return await action();
  } finally {
    if (acquired) {
      try {
        if (lockFile.existsSync()) {
          lockFile.deleteSync();
        }
      } on FileSystemException {
        // Ignore cleanup races.
      }
    }
  }
}
