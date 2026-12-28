import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:android_intent_plus/android_intent.dart';
import 'package:android_intent_plus/flag.dart';
import 'package:android_package_manager/android_package_manager.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:http/http.dart';
import 'package:obtainium/core/logging/app_logger.dart';
import 'package:obtainium/custom_errors.dart';
import 'package:obtainium/folders/app_folder.dart';
import 'package:obtainium/providers/logs_provider.dart';
import 'package:obtainium/components/generated_form_renderer.dart';
import 'package:obtainium/components/liquid_glass_surface.dart'
    show showAppDialog;
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/providers/notifications_provider.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:path_provider/path_provider.dart';
import 'package:obtainium/services/app_check_store.dart';
import 'package:obtainium/utils/app_id_utils.dart';

/// App persistence (load/save/remove), icons, and version-detection helpers.
const _corruptFileSuffix = '.corrupt';
const Duration _staleSaveTempAge = Duration(hours: 1);
final RegExp _saveTempFilePattern = RegExp(r'\.json\.tmp_\d+_\d+$');

// Icons from getAppIcon() are often 192–432 px but only shown at ~40 dp, so
// 128 px is plenty at any device pixel ratio. Resize before caching so both the
// on-disk and in-memory representations stay small.
const int _iconMaxCachePx = 128;

int _saveAppsTmpNonce = 0;
Future<void> _saveAppsQueue = Future<void>.value();

final RegExp _androidApplicationIdPattern = RegExp(
  r'^[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z][a-zA-Z0-9_]*)+$',
);

/// Outcome of [AppsProviderLifecycle.removeAppsWithModal].
class RemoveAppsWithModalResult {
  const RemoveAppsWithModalResult._({
    required this.confirmed,
    this.deferredUndoAppIds = const <String>{},
    this.removedFromObtainiumImmediately = false,
    this.obtainiumEntryRemovedOrScheduled = false,
  });

  /// User dismissed the dialog with Cancel, or left both toggles off.
  static const RemoveAppsWithModalResult cancelled =
      RemoveAppsWithModalResult._(confirmed: false);

  final bool confirmed;

  /// When non-empty, those apps were removed from the UI and their Obtainium
  /// data is deleted after a short delay unless
  /// [AppsProviderLifecycle.undoDeferredObtainiumRemovals] runs first.
  final Set<String> deferredUndoAppIds;

  /// True when [removeApps] ran in the same step (remove + uninstall).
  final bool removedFromObtainiumImmediately;

  /// True when the app should disappear from the list (deferred or immediate).
  final bool obtainiumEntryRemovedOrScheduled;

  bool get shouldShowSnackBar =>
      deferredUndoAppIds.isNotEmpty || removedFromObtainiumImmediately;
}

/// Whether a cached app icon can be reused instead of re-reading it from the
/// platform.
///
/// An app's icon is packaged in its APK, so it can only change when the app is
/// updated. The cache is therefore only stale when the installed package's
/// [PackageInfo.lastUpdateTime] is newer than the cache file (or when
/// [ignoreCache] forces a refresh), keeping the relatively expensive
/// `getAppIcon` platform call off the hot path (upstream #3306).
bool isIconCacheUsable({
  required bool cacheExists,
  required DateTime? cacheModified,
  int? packageLastUpdateTime,
  bool ignoreCache = false,
}) {
  if (ignoreCache || !cacheExists) {
    return false;
  }
  if (packageLastUpdateTime == null || cacheModified == null) {
    return true;
  }
  return cacheModified.millisecondsSinceEpoch >= packageLastUpdateTime;
}

// Icon loading, reading and caching are best-effort (upstream #3428/#3433):
// Android can fail to draw a launcher icon ("width and height must be > 0"),
// and the cache directory can be cleared while ObtainX runs. A failure falls
// back instead of failing the load or save it is part of.

/// [load]'s icon, or [fallback] when there's no loader or it throws.
Future<Uint8List?> loadAppIconSafely(
  Future<Uint8List?> Function()? load, {
  Uint8List? fallback,
}) async {
  if (load == null) return fallback;
  try {
    return await load();
  } catch (e) {
    AppLogger.warn('Failed to load app icon', error: e);
    return fallback;
  }
}

/// The cached icon in [file], or null when it can't be read.
Future<Uint8List?> readCachedAppIconSafely(File file) async {
  try {
    return await file.readAsBytes();
  } catch (e) {
    AppLogger.warn('Failed to read cached app icon', error: e);
    return null;
  }
}

/// Writes [bytes] to [file], recreating its directory if it was deleted.
Future<void> writeCachedAppIconSafely(File file, Uint8List bytes) async {
  try {
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes);
  } catch (e) {
    AppLogger.warn('Failed to write cached app icon', error: e);
  }
}

/// [bulk]'s entry for [key], or else [lookup]'s answer.
///
/// The bulk installed-package list can come back incomplete (a truncated
/// platform transaction, upstream #3215), so a package missing from it isn't
/// proof that the app was uninstalled; a per-package lookup tells the two
/// apart.
Future<T?> resolveBulkOrLookup<T>(
  String key,
  Map<String, T> bulk, {
  required Future<T?> Function(String key) lookup,
}) async => bulk[key] ?? await lookup(key);

/// Whether reconciliation may clear a recorded installed version when the
/// package info is missing (upstream #3215).
///
/// A background load keeps a "Mark as updated" version (pseudo-version
/// detection, installed == latest): the package list may just be incomplete
/// there, and the next foreground load confirms a real uninstall. Pass the
/// fork's string-enum predicates for [versionDetectionIsStandard], never a
/// bool read of `versionDetection`.
bool shouldClearInstalledVersion({
  required bool installedInfoMissing,
  required bool trackOnly,
  required bool isBackground,
  required bool versionDetectionIsStandard,
  required String? installedVersion,
  required String latestVersion,
}) {
  if (!installedInfoMissing || installedVersion == null || trackOnly) {
    return false;
  }
  if (isBackground &&
      !versionDetectionIsStandard &&
      installedVersion == latestVersion) {
    return false;
  }
  return true;
}

extension AppsProviderLifecycle on AppsProvider {
  String? _getRealInstalledVersion(App app, PackageInfo? installedInfo) {
    if (installedInfo == null) return null;
    // Must use the same rule as the app page's displayed version: reading only
    // the derived `useVersionCodeAsOSVersion` boolean made this compare
    // versionName against a stored version code whenever the boolean and the
    // versionDetection dropdown fell out of sync.
    return app.usesVersionCodeAsOsVersion
        ? installedInfo.versionCode?.toString()
        : installedInfo.versionName;
  }

  Future<Directory> getAppsDir() async {
    final cached = cachedAppsDir;
    if (cached != null && cached.existsSync()) return cached;
    // The cached directory can disappear at runtime (external storage
    // remounted after a system update, storage cleanup). Drop the stale
    // reference and re-create it instead of renaming into a missing path
    // (upstream #2860).
    cachedAppsDir = null;
    final Directory appsDir = Directory(
      '${(await getAppStorageDir()).path}/app_data',
    );
    try {
      if (!appsDir.existsSync()) {
        appsDir.createSync(recursive: true);
      }
    } catch (_) {
      final fallbackDir = Directory(
        '${(await getApplicationDocumentsDirectory()).path}/app_data',
      );
      if (!fallbackDir.existsSync()) {
        fallbackDir.createSync(recursive: true);
      }
      return cachedAppsDir = fallbackDir;
    }
    return cachedAppsDir = appsDir;
  }

  bool isVersionDetectionPossible(AppInMemory? app) {
    if (app == null ||
        app.app.settings.getBool('trackOnly') ||
        app.installedInfo == null) {
      return false;
    }
    final observed = app.app.copyWith(
      installedVersion: _getRealInstalledVersion(app.app, app.installedInfo),
      additionalSettings: {
        ...app.app.additionalSettings,
        'versionDetection': app.app.usesVersionCodeAsOsVersion
            ? 'versionCode'
            : 'standard',
        observedPackageIdKey: app.installedInfo!.packageName,
        observedVersionNameKey: app.installedInfo!.versionName,
        observedVersionCodeKey: app.installedInfo!.versionCode,
      },
    );
    return versionDecisionForApp(observed).relation != VersionRelation.unknown;
  }

  /// Refresh observations without replacing device versions with source labels.
  App? getCorrectedInstallStatusAppIfPossible(
    App app,
    PackageInfo? installedInfo,
  ) {
    final originalApp = app;
    final trackOnly = app.settings.getBool('trackOnly');
    // A background load leaves a marked-updated app (pseudo detection,
    // installed == latest) untouched, observations included, while its
    // package info is missing: the bulk list may just be incomplete (#3215),
    // and the next foreground load confirms a real uninstall. Version-code
    // mode reads the device too, so it counts as standard. Track-only apps
    // keep the rules below.
    if (installedInfo == null &&
        !trackOnly &&
        app.installedVersion == app.latestVersion &&
        !app.usesStandardVersionDetection &&
        !shouldClearInstalledVersion(
          installedInfoMissing: true,
          trackOnly: trackOnly,
          isBackground: isBg,
          versionDetectionIsStandard:
              app.usesStandardVersionDetection ||
              app.usesVersionCodeAsOsVersion,
          installedVersion: app.installedVersion,
          latestVersion: app.latestVersion,
        )) {
      return null;
    }
    app = normalizeSelectedSourceVersion(app);
    final resetToDevice = app.additionalSettings.containsKey(
      installStatusResetKey,
    );
    final settings = Map<String, dynamic>.from(app.additionalSettings)
      ..remove(unreconciledVersionComparisonKey)
      ..remove(installStatusResetKey);
    if (trackOnly && !isTempId(app)) {
      settings['trackOnlyTemporaryPackageId'] = false;
    }
    final Object? previousObservedVersionName =
        app.additionalSettings[observedVersionNameKey];
    final Object? previousObservedVersionCode =
        app.additionalSettings[observedVersionCodeKey];
    final Object? previousLastInstalledTime =
        app.additionalSettings['lastInstalledTime'];
    var installed = app.installedVersion;
    if (installedInfo == null) {
      settings.remove(observedVersionNameKey);
      settings.remove(observedVersionCodeKey);
      settings.remove(observedPackageIdKey);
      settings.remove('lastInstalledTime');
      settings.remove(confirmedInstallReleaseKey);
      clearNeedsAttentionCode(settings, needsAttentionInstallConflict);
      final unverifiable =
          trackOnly &&
          (isTempId(app) ||
              settings['trackOnlyTemporaryPackageId'] == true ||
              app.additionalSettings[trackOnlyUserMarkedInstalledKey] == true);
      if (!unverifiable) {
        installed = null;
        if (trackOnly) {
          settings['trackOnlyUndeterminedInstalledVersion'] = false;
        }
      }
    } else {
      settings[observedVersionNameKey] = installedInfo.versionName;
      settings[observedVersionCodeKey] = installedInfo.versionCode;
      settings[observedPackageIdKey] = installedInfo.packageName;
      if (installedInfo.lastUpdateTime == null) {
        settings.remove('lastInstalledTime');
      } else {
        settings['lastInstalledTime'] = installedInfo.lastUpdateTime;
      }
      final real = _getRealInstalledVersion(app, installedInfo);
      if (trackOnly &&
          app.usesStandardVersionDetection &&
          !app.usesVersionCodeAsOsVersion &&
          settings[trackedDeviceStateVersionKey] != 1) {
        // Migrate a legacy source alias once, retaining its acknowledgement
        // separately before adopting the actual package version.
        if (!resetToDevice &&
            installed != null &&
            installed != real &&
            settings[acknowledgedSourceReleaseKey] == null) {
          settings[acknowledgedSourceReleaseKey] = acknowledgeSourceRelease(
            app.copyWith(
              latestVersion: installed,
              additionalSettings: settings,
            ),
          ).additionalSettings[acknowledgedSourceReleaseKey];
        }
        settings[trackedDeviceStateVersionKey] = 1;
      }
      if (resetToDevice ||
          app.usesStandardVersionDetection ||
          app.usesVersionCodeAsOsVersion) {
        installed = real;
      } else if (installed == null) {
        installed = app.usesStandardVersionDetection ? real : app.latestVersion;
      } else if (real != null &&
          compareVersionStrings(real, app.latestVersion).relation ==
              VersionRelation.same) {
        installed = app.latestVersion;
      }
      if (trackOnly) {
        settings['trackOnlyUndeterminedInstalledVersion'] = false;
        settings.remove(trackOnlyUserMarkedInstalledKey);
      }
      final receipt = InstallReleaseSnapshot.fromJson(
        settings[confirmedInstallReleaseKey],
      );
      if (receipt == null ||
          !receipt.belongsTo(app) ||
          !receipt.matchesPackage(installedInfo)) {
        settings.remove(confirmedInstallReleaseKey);
      }
      final pending = InstallReleaseSnapshot.fromJson(
        settings[pendingInstallReleaseKey],
      );
      if (pending == null || !pending.belongsTo(app)) {
        settings.remove(pendingInstallReleaseKey);
      }
      if (pending != null &&
          pending.belongsTo(app) &&
          pending.matchesPackage(installedInfo)) {
        settings[confirmedInstallReleaseKey] = pending.toJson();
        settings.remove(pendingInstallReleaseKey);
        clearNeedsAttention(settings);
        if (!app.usesStandardVersionDetection &&
            !app.usesVersionCodeAsOsVersion) {
          installed = pending.version;
        }
        final App confirmedAppSnapshot = app.copyWith(
          installedVersion: installed,
          additionalSettings: settings,
        );
        unawaited(
          recordInstallHistoryEntry(
            appBeforeInstall: originalApp,
            appAfterInstall: confirmedAppSnapshot,
            packageInfo: installedInfo,
            release: pending,
          ),
        );
      }
      final bool devicePackageChanged =
          (previousObservedVersionCode != null &&
              installedInfo.versionCode != previousObservedVersionCode) ||
          (previousObservedVersionName != null &&
              installedInfo.versionName != previousObservedVersionName) ||
          (previousLastInstalledTime != null &&
              installedInfo.lastUpdateTime != null &&
              installedInfo.lastUpdateTime != previousLastInstalledTime);
      final bool installedMatchesLatest =
          installed != null &&
          (installed == app.latestVersion ||
              compareVersionStrings(installed, app.latestVersion).relation ==
                  VersionRelation.same);
      if (devicePackageChanged || installedMatchesLatest) {
        clearNeedsAttentionCode(settings, needsAttentionInstallConflict);
        clearNeedsAttentionCode(settings, needsAttentionInstallIncompatible);
      }
    }
    var corrected =
        installed == app.installedVersion &&
            mapEquals(settings, app.additionalSettings)
        ? app
        : app.copyWith(
            installedVersion: installed,
            additionalSettings: settings,
          );
    corrected = normalizeSkippedLatestVersion(corrected);
    return identical(corrected, originalApp) ? null : corrected;
  }

  Future<void> loadApps({
    String? singleId,
    bool silent = false,
    Duration installedInfoTimeout = const Duration(seconds: 20),
  }) async {
    // Reserve the queue slot before yielding. Waiting first lets two callers
    // both see an idle loader and overwrite each other's completion signal.
    final previousLoad = appsLoadingCompleter;
    final loadCompletion = Completer<void>();
    appsLoadingCompleter = loadCompletion;
    bool dataChanged = false;
    final correctedInstallStatusIds = <String>[];
    var stage = 'waiting for an earlier load';
    var wasSlow = false;
    final slowLoad = Timer(const Duration(seconds: 15), () {
      wasSlow = true;
      unawaited(
        logs.add(
          'App load still waiting after 15s (${singleId ?? "all apps"}): $stage',
          level: LogLevel.warning,
        ),
      );
    });
    try {
      await previousLoad?.future;
      if (!silent) {
        loadingApps = true;
        notify();
      }
      stage = 'reading folder settings';
      final appFolders = settingsProvider.appFolders;
      final shouldMigrateFolderCriteria =
          (settingsProvider.prefs?.getInt('folderCriteriaMigrationVersion') ??
              0) <
          folderCriteriaMigrationVersion;
      final folderMembershipsToPersist = <App>[];
      // Commit any deferred "remove from ObtainX" whose in-memory deferral was
      // lost (e.g. process restart) before re-reading the app JSON dir.
      if (singleId == null) {
        stage = 'cleaning pending removals';
        await _purgeStalePendingRemovalFilesWithoutLiveDeferral();
      }
      final sp = SourceProvider();
      final List<List<String>> errors = [];
      stage = 'reading installed packages';
      var installedInfoAvailable = true;
      List<PackageInfo> installedAppsData = [];
      try {
        installedAppsData = singleId == null
            ? await getAllInstalledInfo(light: true)
                  .timeout(installedInfoTimeout)
            : [
                await getInstalledInfo(
                  singleId,
                  throwOnError: true,
                ).timeout(installedInfoTimeout),
              ].nonNulls.toList();
      } catch (error) {
        if (singleId != null) rethrow;
        // Missing observations are not evidence of an uninstall. The saved
        // library remains useful while Android's package service is unavailable.
        installedInfoAvailable = false;
        unawaited(
          logs.add(
            'Installed package snapshot unavailable; loading saved apps without '
            'changing install state: $error',
            level: LogLevel.warning,
          ),
        );
      }
      final Map<String, PackageInfo> installedAppsMap = {
        for (var i in installedAppsData)
          if (i.packageName != null) i.packageName!: i,
      };
      final List<String> removedAppIds = [];
      final DateTime? reuseWatermark = singleId == null
          ? lastFullDiskLoadAt
          : null;
      final DateTime diskLoadStartedAt = DateTime.now();
      final appsDirectory = await getAppsDir();
      final directoryModifiedAtStart = (await appsDirectory.stat()).modified;
      // A relative sqflite path uses Android's internal database directory.
      // App JSON may live on external storage, which is unsuitable for SQLite.
      final checks = appCheckStore ??= AppCheckStore('app_checks.db');
      stage = 'reading check timestamp database';
      // Both reads are optional (JSON records are durable) and independent, so
      // they run concurrently on the store's short read budget. Awaiting them
      // one after the other put two lock waits in series, directly in front of
      // the app list's first paint.
      final Future<DateTime?> checkStoreModifiedRead = checks.modified();
      final Future<Map<String, Map<String, Object?>>>
      checkTimesRead = checks.read(singleId: singleId).catchError((
        Object error,
      ) {
        // Timestamp storage is optional for loading the durable app records.
        unawaited(
          logs.add(
            'Could not load check timestamps: $error',
            level: LogLevel.warning,
          ),
        );
        return <String, Map<String, Object?>>{};
      });
      final checkStoreModifiedAtStart = await checkStoreModifiedRead;
      final Map<String, Map<String, Object?>> checkTimes = await checkTimesRead;
      // A single-ID load is by Android package, which can have a record per
      // store it is tracked from. Naming the known records keeps this off a
      // full directory listing.
      final List<FileSystemEntity> appFiles = singleId == null
          ? await appsDirectory.list().toList()
          : <FileSystemEntity>[
              for (final String recordName in <String>{
                singleId,
                for (final AppInMemory listing in apps.listingsForPackage(
                  singleId,
                ))
                  listing.listingKey,
              })
                // v1.7.5 sync D-01: names only a record inside this folder.
                if (isValidAppId(recordName))
                  File('${appsDirectory.path}/$recordName.json'),
            ];
      final DateTime staleSaveTempCutoff = DateTime.now().subtract(
        _staleSaveTempAge,
      );
      const int loadChunkSize = 16;
      for (
        int chunkStart = 0;
        chunkStart < appFiles.length;
        chunkStart += loadChunkSize
      ) {
        final int chunkEnd = min(chunkStart + loadChunkSize, appFiles.length);
        await Future.wait(
          appFiles.sublist(chunkStart, chunkEnd).map((item) async {
            stage =
                'reading app records (${chunkStart + 1}-$chunkEnd/${appFiles.length})';
            final String lowerPath = item.path.toLowerCase();
            final bool isSaveTempFile =
                lowerPath.endsWith('.json.tmp') ||
                _saveTempFilePattern.hasMatch(lowerPath);
            if (isSaveTempFile) {
              try {
                final FileStat tempFileStat = await item.stat();
                if (tempFileStat.modified.isBefore(staleSaveTempCutoff)) {
                  await item.delete();
                }
              } catch (error) {
                unawaited(
                  logs.add(
                    'Failed to clean stale save temp ${item.path}: $error',
                    level: LogLevel.warning,
                  ),
                );
              }
              return;
            }
            if (!lowerPath.endsWith('.json')) return;
            final String fileName = _fileBasename(item.path);
            if (singleId != null &&
                !_appRecordFileMatchesPackageOrListing(fileName, singleId)) {
              return;
            }
            final String idFromFile = fileName.substring(
              0,
              fileName.length - '.json'.length,
            );
            App? app;
            bool reused = false;
            final AppInMemory? existing = apps[idFromFile];
            if (existing != null && reuseWatermark != null) {
              try {
                final FileStat stat = await item.stat();
                if (stat.modified.isBefore(reuseWatermark)) {
                  app = existing.app;
                  final checkpointJson = <String, dynamic>{
                    'id': app.id,
                    'listingId': app.listingId,
                    appRecordRevisionKey: checks.revisions[app.listingKey],
                    'lastUpdateCheck':
                        app.lastUpdateCheck?.microsecondsSinceEpoch,
                  };
                  checks.apply(checkpointJson, checkTimes);
                  final checked = dateTimeFromJsonValue(
                    checkpointJson['lastUpdateCheck'],
                  );
                  if (checked != app.lastUpdateCheck) {
                    app = app.copyWith(lastUpdateCheck: checked);
                    dataChanged = true;
                  }
                  reused = true;
                }
              } catch (_) {
                // Fall through to reading and parsing this file.
              }
            }
            if (!reused) {
              try {
                final json = jsonDecode(
                  await File(item.path).readAsString(),
                ) as Map<String, dynamic>;
                checks.apply(json, checkTimes);
                app = App.fromJson(json);
                // The file name is the record's identity, so a record whose
                // stored listing ID disagrees with it adopts the file name.
                // This also reclaims records written by builds that derived the
                // name from the tracked source.
                if (idFromFile != app.listingKey) {
                  app = app.copyWith(
                    listingId: idFromFile == app.id ? null : idFromFile,
                  );
                  dataChanged = true;
                }
                dataChanged = dataChanged || existing == null;
              } catch (err) {
                if (err is FormatException) {
                  // Genuinely corrupt JSON: set it aside so it stops failing.
                  unawaited(
                    logs.add(
                      'Corrupt JSON, renaming ${item.path}: $err',
                      level: LogLevel.error,
                    ),
                  );
                  await item.rename('${item.path}$_corruptFileSuffix');
                } else {
                  // Other errors (e.g. a temporarily unresolvable source):
                  // skip but keep the file so it can load once resolved.
                  unawaited(
                    logs.add(
                      'Error loading app ${item.path} (skipped, file kept): $err',
                      level: LogLevel.warning,
                    ),
                  );
                }
              }
            }
            // Upstream #3527 (v1.7.5 sync D-01): the package ID inside a record
            // names its icon files, and its removal after a load error or an
            // uninstall. A record whose IDs could name a path outside these
            // folders (only an import from before this check could write one)
            // is set aside, as corrupt JSON is.
            if (app != null && !hasSafeStorageIds(app)) {
              unawaited(
                logs.add(
                  'Skipping app JSON with unsafe ID: ${app.id} (${item.path})',
                  level: LogLevel.warning,
                ),
              );
              try {
                await item.rename('${item.path}$_corruptFileSuffix');
              } catch (error) {
                unawaited(
                  logs.add(
                    'Could not set aside ${item.path}: $error',
                    level: LogLevel.warning,
                  ),
                );
              }
              app = null;
            }
            if (app != null) {
              // A listing key, not the package ID: removing by package ID
              // removed the package's first listing, not this one, when another
              // store's listing failed to load (v1.7.5 sync Q3).
              final String loadingListingKey = app.listingKey;
              final String loadingAppId = app.id;
              final String loadingAppName = app.finalName;
              final AppInMemory? before = apps[app.listingKey];
              try {
                // Source validation is read-only; avoid constructing an adapter
                // for every app during each list load.
                final src = sp.getSourceTemplate(
                  app.url,
                  overrideSource: app.overrideSource,
                );
                final String sourceType = src.sourceIdentifier;
                PackageInfo? installedInfo = installedInfoAvailable
                    ? installedAppsMap[app.id]
                    : before?.installedInfo;
                bool installedInfoKnown = installedInfoAvailable;
                // The bulk list can come back truncated (#3215), which read as
                // an uninstall and, with removeOnExternalUninstall, removed a
                // still-installed app. So a recorded install missing from it
                // is confirmed with a per-package lookup. Track-only and
                // uninstalled apps keep the cheap path, as upstream's do, and
                // a single-app load already read its package that way.
                if (installedInfoAvailable &&
                    singleId == null &&
                    installedInfo == null &&
                    app.installedVersion != null &&
                    !app.settings.getBool('trackOnly')) {
                  try {
                    installedInfo = await resolveBulkOrLookup(
                      app.id,
                      installedAppsMap,
                      lookup: (String packageId) =>
                          getInstalledInfo(packageId, throwOnError: true),
                    );
                  } catch (error) {
                    // No answer either way: keep what was known, and leave
                    // this app's install state alone this time.
                    installedInfo = before?.installedInfo;
                    installedInfoKnown = false;
                    unawaited(
                      logs.add(
                        'Could not confirm whether ${app.id} is installed; '
                        'leaving its install state unchanged: $error',
                        level: LogLevel.warning,
                      ),
                    );
                  }
                }
                // Sampled before the reconcile: "externally uninstalled" is the
                // *transition* from a recorded version to none, and only step 1
                // of the reconcile can make it.
                final bool hadInstalledVersion = app.installedVersion != null;
                final App? correctedApp = installedInfoKnown
                    ? getCorrectedInstallStatusAppIfPossible(app, installedInfo)
                    : null;
                if (correctedApp != null) {
                  app = correctedApp;
                  dataChanged = true;
                  correctedInstallStatusIds.add(loadingListingKey);
                  // Absence from the device is the signal for "externally
                  // uninstalled" — not a null installedVersion, which is also
                  // the state left behind by an explicit install status reset,
                  // by an app added while it was not installed, and by a
                  // track-only app whose package id was never resolved. Keying
                  // off installedVersion alone would let
                  // removeOnExternalUninstall delete a still-installed app, and
                  // keying off it without [hadInstalledVersion] would delete
                  // apps that were simply never installed the moment any
                  // unrelated correction fired.
                  if (hadInstalledVersion &&
                      correctedApp.installedVersion == null &&
                      installedInfo == null) {
                    removedAppIds.add(loadingListingKey);
                  }
                }
                final folderMembershipChanged = reconcileAppFolderMemberships(
                  app,
                  appFolders,
                  sourceIdentifier: sourceType,
                  isUpToDate: appIsUpToDateForFiltering(app),
                  migrateLegacyRules: shouldMigrateFolderCriteria,
                );
                if (folderMembershipChanged) {
                  folderMembershipsToPersist.add(app);
                  dataChanged = true;
                }
                final bool installedInfoChanged =
                    before?.installedInfo?.packageName !=
                        installedInfo?.packageName ||
                    before?.installedInfo?.versionName !=
                        installedInfo?.versionName ||
                    before?.installedInfo?.versionCode !=
                        installedInfo?.versionCode ||
                    before?.installedInfo?.lastUpdateTime !=
                        installedInfo?.lastUpdateTime;
                if (!reused ||
                    installedInfoChanged ||
                    before?.sourceType != sourceType) {
                  dataChanged = true;
                }
                // A later install must not keep showing an APK-extracted or
                // store-fetched icon. Clearing here lets [updateAppIcon] load
                // the device launcher icon instead of early-returning.
                final Uint8List? icon =
                    installedInfo != null && before?.installedInfo == null
                    ? null
                    : before?.icon;
                if (!identical(before?.app, app) ||
                    installedInfoChanged ||
                    before?.sourceType != sourceType ||
                    before?.icon != icon) {
                  apps[app.listingKey] = AppInMemory(
                    app,
                    before?.downloadProgress,
                    installedInfo,
                    icon,
                    sourceType: sourceType,
                    download: before?.download,
                  );
                }
              } catch (e) {
                if (e is RateLimitError || e is SocketException) {
                  unawaited(
                    logs.add(
                      'Transient error loading app $loadingAppId, will retry: $e',
                    ),
                  );
                } else {
                  errors.add([loadingListingKey, loadingAppName, e.toString()]);
                }
              }
            }
          }),
        );
        // No explicit per-chunk event-loop yield: the awaited file reads above
        // already yield to the event loop (so the spinner keeps animating),
        // and a forced Timer(0) between chunks only added a frame-length stall
        // that lengthened the cold-start spinner. Chunking still bounds the
        // number of file handles open at once.
      }
      if (singleId == null) {
        lastFullDiskLoadAt = installedInfoAvailable ? diskLoadStartedAt : null;
        appDirectoryModifiedAt = directoryModifiedAtStart;
        appCheckStoreModifiedAt = checkStoreModifiedAtStart;
      }
      if (folderMembershipsToPersist.isNotEmpty) {
        stage = 'saving folder membership changes';
        await saveApps(
          folderMembershipsToPersist,
          attemptToCorrectInstallStatus: installedInfoAvailable,
          updateInstalledInfo: false,
          autoExportAfterSave: false,
        );
      }
      if (shouldMigrateFolderCriteria && singleId == null) {
        if (appFolders.any((folder) => folder.loadedFromLegacyRule)) {
          settingsProvider.appFolders = appFolders
              .map(
                (folder) => AppFolder(
                  id: folder.id,
                  name: folder.name,
                  criteria: folder.criteria,
                ),
              )
              .toList();
        }
        await settingsProvider.prefs?.setInt(
          'folderCriteriaMigrationVersion',
          folderCriteriaMigrationVersion,
        );
      }
      if (errors.isNotEmpty) {
        stage = 'processing invalid app records';
        for (var error in errors) {
          unawaited(
            logs.add(
              'Removing app ${error[0]} (${error[1]}) due to load error: ${error[2]}',
              level: LogLevel.error,
            ),
          );
        }
        await removeApps(
          errors.map((e) => e[0]).toList(),
          exactListingKeys: true,
        );
        unawaited(
          NotificationsProvider().notify(
            AppsRemovedNotification(errors.map((e) => [e[1], e[2]]).toList()),
          ),
        );
        dataChanged = true;
      }
      // Delete externally uninstalled Apps if needed.
      if (removedAppIds.isNotEmpty) {
        dataChanged = true;
        if (settingsProvider.removeOnExternalUninstall) {
          await removeApps(removedAppIds);
        }
      }
    } finally {
      slowLoad.cancel();
      if (identical(appsLoadingCompleter, loadCompletion)) {
        loadingApps = false;
        appsLoadingCompleter = null;
      }
      loadCompletion.complete();
      if (wasSlow) {
        unawaited(logs.add('App load finished (${singleId ?? "all apps"})'));
      }
      if (!silent || dataChanged) {
        markAppsChanged();
        notify();
      }
    }
    // Deliberately after the load has been reported as finished, and not awaited:
    // nothing on screen waits for these writes.
    if (correctedInstallStatusIds.isNotEmpty) {
      unawaited(persistInstallStatusCorrections(correctedInstallStatusIds));
    }
  }

  /// Writes install-status corrections that [loadApps] applied in memory back to
  /// their JSON files.
  ///
  /// Without this, the corrected version lives only in memory and is re-derived
  /// on every load, so the file on disk — and therefore any backup or auto-export
  /// taken before the app is saved for some other reason — keeps reporting the
  /// stale version (#222).
  ///
  /// Cheap in the steady state: corrections are idempotent, so once a file has
  /// been written this finds nothing to write on subsequent loads. Only a load
  /// that actually corrected something persists anything.
  ///
  /// Reads each app from the live map rather than from a snapshot taken during the
  /// load, so a change made while the load was running (e.g. an install
  /// recording its version) wins instead of being overwritten.
  Future<void> persistInstallStatusCorrections(List<String> appIds) async {
    final List<App> appsToSave = <App>[];
    for (final String appId in appIds) {
      final AppInMemory? entry = apps[appId];
      if (entry != null) {
        appsToSave.add(entry.app);
      }
    }
    if (appsToSave.isEmpty) return;
    await saveApps(
      appsToSave,
      // These apps were just corrected against install info the load already
      // read: don't re-query the package manager, don't redo the correction, and
      // don't let a routine post-load write trigger an auto-export (same reasoning
      // as the folder-membership save above).
      attemptToCorrectInstallStatus: false,
      updateInstalledInfo: false,
      autoExportAfterSave: false,
    );
  }

  bool _bytesLookLikeRasterImage(Uint8List bytes) {
    if (bytes.length < 12) return false;
    // PNG
    if (bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return true;
    }
    // JPEG
    if (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) {
      return true;
    }
    // WebP (RIFF....WEBP)
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return true;
    }
    return false;
  }

  bool _bytesLookLikePng(Uint8List bytes) {
    if (bytes.length < 8) return false;
    return bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A;
  }

  /// Moves legacy user-icon overrides (`*.user.png`) out of [iconsCacheDir]
  /// (which Android "clear cache" wipes) into [userAppIconsDir].
  Future<void> migrateUserIconsFromLegacyCacheDir() async {
    // One-shot: once complete, never enumerate the (potentially large) icon
    // cache dir again on subsequent cold starts.
    const String migratedFlag = 'userIconsMigratedFromLegacyCacheDir';
    if (settingsProvider.prefs?.getBool(migratedFlag) ?? false) {
      return;
    }
    try {
      if (!await iconsCacheDir.exists()) {
        await settingsProvider.prefs?.setBool(migratedFlag, true);
        return;
      }
      for (final FileSystemEntity entity
          in await iconsCacheDir.list().toList()) {
        if (entity is! File) continue;
        final String fileName = entity.uri.pathSegments.last;
        if (!fileName.endsWith('.user.png')) continue;
        final File destination = File('${userAppIconsDir.path}/$fileName');
        if (await destination.exists()) {
          try {
            await entity.delete();
          } catch (_) {}
          continue;
        }
        try {
          await entity.copy(destination.path);
          await entity.delete();
          unawaited(
            mirrorIconToIconsDir(
              fileName.substring(0, fileName.length - '.user.png'.length),
              isUserIcon: true,
            ),
          );
        } catch (e) {
          unawaited(logs.add('User icon migrate $fileName: $e'));
        }
      }
      // Mark done only after a clean pass so an interrupted migration retries.
      await settingsProvider.prefs?.setBool(migratedFlag, true);
    } catch (e) {
      unawaited(logs.add('User icon migrate: $e'));
    }
  }

  // Icons belong to the Android package and are shared by every store listing
  // of it, while callers hold a listing key as often as a package ID. Both
  // resolvers accept either.
  File _userAppIconPngFile(String appId) {
    final String packageId = apps[appId]?.app.id ?? appId;
    return File('${userAppIconsDir.path}/$packageId.user.png');
  }

  File _deducedAppIconPngFile(String appId) {
    final String packageId = apps[appId]?.app.id ?? appId;
    return File('${deducedAppIconsDir.path}/$packageId.png');
  }

  /// Whether a deduced icon (APK-extracted or store-fetched) is already stored,
  /// so callers can skip the work of deducing another one.
  bool hasDeducedAppIcon(String appId) =>
      _deducedAppIconPngFile(appId).existsSync();

  Future<Uint8List> _resizeIconForStorage(Uint8List bytes) async {
    try {
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: _iconMaxCachePx,
        targetHeight: _iconMaxCachePx,
      );
      final frame = await codec.getNextFrame();
      final byteData = await frame.image.toByteData(
        format: ui.ImageByteFormat.png,
      );
      frame.image.dispose();
      codec.dispose();
      if (byteData != null) return byteData.buffer.asUint8List();
    } catch (e) {
      unawaited(logs.add('Icon resize failed, keeping original: $e'));
    }
    return bytes;
  }

  Future<Uint8List?> _fetchIconFromUrl(String url) async {
    try {
      final uri = Uri.tryParse(url);
      if (uri == null || !uri.hasScheme) return null;
      final res = await get(uri);
      if (res.statusCode != 200) return null;
      final bytes = res.bodyBytes;
      if (!_bytesLookLikeRasterImage(bytes)) return null;
      return bytes;
    } catch (e) {
      unawaited(logs.add('Icon fetch failed for $url: $e'));
      return null;
    }
  }

  /// Fetches the installed app's launcher icon, tolerating a missing package
  /// (JNI throws `NameNotFoundException` for uninstalled/track-only apps). On
  /// failure the stale [AppInMemory.installedInfo] is cleared so the dead lookup
  /// isn't retried, and the caller can fall back to [App.iconUrl].
  Future<Uint8List?> _getInstalledAppIconSafely(String appId) async {
    final applicationInfo = apps[appId]?.installedInfo?.applicationInfo;
    if (applicationInfo == null) return null;
    try {
      return await applicationInfo.getAppIcon();
    } catch (e) {
      unawaited(
        logs.add('App icon unavailable for $appId (clearing stale info): $e'),
      );
      // Install state is per package, so clear it on every listing of it.
      for (final AppInMemory listing
          in apps.listingsForPackage(appId).toList()) {
        if (listing.installedInfo == null) continue;
        apps[listing.listingKey] = AppInMemory(
          listing.app,
          null,
          null,
          listing.icon,
          sourceType: listing.sourceType,
          download: listing.download,
        );
      }
      return null;
    }
  }

  /// Stores the launcher icon out of a downloaded APK, for apps whose source
  /// (a code-hosting repo) publishes no icon.
  ///
  /// The archive was already parsed for its package id, so the icon costs no
  /// extra download - only a native decode. That makes it the most trustworthy
  /// deduced icon available (it comes from the very artifact ObtainX ships), so
  /// it overwrites a previously stored store-listing icon. It is only a fallback
  /// for apps that aren't on the device: a user override and an installed app's
  /// launcher icon both outrank it.
  Future<void> storeIconFromApkArchive(
    String appId,
    String archiveFilePath,
  ) async {
    try {
      final Uint8List? archiveIcon = await NativeFeatures.getApkArchiveIcon(
        archiveFilePath,
      );
      if (archiveIcon == null || !_bytesLookLikeRasterImage(archiveIcon)) {
        return;
      }
      await storeDeducedAppIcon(
        appId,
        await _resizeIconForStorage(archiveIcon),
      );
    } catch (e) {
      unawaited(logs.add('APK icon extraction failed for $appId: $e'));
    }
  }

  /// Stores [icon], already sized for storage, as [appId]'s deduced icon, and
  /// shows it on each listing of the package that isn't installed, unless the
  /// user has set their own icon.
  Future<void> storeDeducedAppIcon(String appId, Uint8List icon) async {
    await _deducedAppIconPngFile(appId).writeAsBytes(icon);
    unawaited(mirrorIconToIconsDir(appId, isUserIcon: false));
    if (_userAppIconPngFile(appId).existsSync()) return;
    bool iconApplied = false;
    for (final AppInMemory listing in apps.listingsForPackage(appId).toList()) {
      if (listing.installedInfo != null) continue;
      apps[listing.listingKey] = listing.copyWith(icon: icon);
      iconApplied = true;
    }
    if (iconApplied) notify();
  }

  /// The icon at a store's [url], sized for storage, or null.
  Future<Uint8List?> fetchStoreIcon(String url) async {
    final Uint8List? fetched = await _fetchIconFromUrl(url);
    return fetched == null ? null : await _resizeIconForStorage(fetched);
  }

  /// The icon and name an installed package has on the phone. A saved listing
  /// of it takes both over ([saveApps]). Null where [info] is null or the
  /// phone can't say.
  Future<({Uint8List? icon, String? name})> installedIconAndName(
    String appId,
    PackageInfo? info,
  ) async {
    Uint8List? icon;
    String? name;
    final applicationInfo = info?.applicationInfo;
    if (applicationInfo != null) {
      // Read apart, so an icon Android can't draw (#3428) doesn't also cost
      // the label.
      icon = await loadAppIconSafely(applicationInfo.getAppIcon);
      try {
        name = await applicationInfo.getAppLabel();
      } catch (e) {
        unawaited(
          logs.add('Installed package details unavailable for $appId: $e'),
        );
      }
    }
    return (icon: icon, name: name);
  }

  /// How [app], fetched for adding but not saved yet, will look once it is,
  /// so an import sheet shows what the apps list will.
  ///
  /// An installed package is named and drawn as it is on the phone (see
  /// [installedIconAndName]). The icon is otherwise found as [updateAppIcon]
  /// finds it: the user's own icon, then one deduced before, then
  /// [App.iconUrl]. A downloaded icon is kept until the app is added, as
  /// [NewAppLook.downloadedIcon].
  Future<NewAppLook> newAppLook(App app) async {
    final String packageId = app.id;
    final PackageInfo? info = isTempId(app)
        ? null
        : await getInstalledInfo(packageId, printErr: false);
    final installed = await installedIconAndName(packageId, info);
    Future<Uint8List?> readIcon(File file) async {
      if (!file.existsSync()) return null;
      try {
        return await file.readAsBytes();
      } catch (e) {
        unawaited(logs.add('Icon read failed for $packageId: $e'));
        return null;
      }
    }

    final Uint8List? userIcon = await readIcon(_userAppIconPngFile(packageId));
    Uint8List? icon = userIcon != null && _bytesLookLikePng(userIcon)
        ? userIcon
        : null;
    if (info != null) {
      return NewAppLook(
        name: installed.name ?? app.name,
        icon: icon ?? installed.icon,
      );
    }
    icon ??= await readIcon(_deducedAppIconPngFile(packageId));
    if (icon != null) return NewAppLook(name: app.name, icon: icon);
    final String? url = app.iconUrl;
    final Uint8List? downloaded = url != null && url.isNotEmpty
        ? await fetchStoreIcon(url)
        : null;
    return NewAppLook(
      name: app.name,
      icon: downloaded,
      downloadedIcon: downloaded,
    );
  }

  Future<void> updateAppIcon(String? appId, {bool ignoreCache = false}) async {
    if (appId == null) return;
    final AppInMemory? listing = apps[appId];
    if (listing == null) return;
    final String packageId = listing.app.id;

    final File userIconFile = _userAppIconPngFile(packageId);
    if (userIconFile.existsSync()) {
      try {
        final Uint8List iconBytes = await userIconFile.readAsBytes();
        if (_bytesLookLikePng(iconBytes)) {
          final Uint8List? currentIcon = listing.icon;
          if (currentIcon != null &&
              currentIcon.length == iconBytes.length &&
              listEquals(currentIcon, iconBytes)) {
            return;
          }
          for (final AppInMemory packageListing
              in apps.listingsForPackage(packageId).toList()) {
            apps[packageListing.listingKey] = packageListing.copyWith(
              icon: iconBytes,
            );
          }
          notify();
          return;
        }
      } catch (e) {
        unawaited(logs.add('User icon load failed for $packageId: $e'));
      }
    }

    final File cachedIcon = File('${iconsCacheDir.path}/$packageId.png');
    final bool isInstalled = listing.installedInfo != null;
    final bool cacheExists = cachedIcon.existsSync();
    // An installed app's launcher icon ships in its APK, so the cached copy
    // only goes stale when the package is updated (upstream #3306).
    final bool cacheUsable = isIconCacheUsable(
      ignoreCache: ignoreCache,
      cacheExists: cacheExists,
      cacheModified: cacheExists ? cachedIcon.lastModifiedSync() : null,
      packageLastUpdateTime: listing.installedInfo?.lastUpdateTime,
    );
    if (listing.icon != null && !ignoreCache) {
      // In-memory icons for non-installed apps (APK extract, store fetch) are
      // already the right answer. After a later install, that same in-memory
      // icon would otherwise stick forever and beat the device launcher icon.
      if (!isInstalled) return;
      if (cacheUsable) return;
    }

    if (ignoreCache && cacheExists) {
      await cachedIcon.delete();
    }
    Uint8List? icon;
    // When the app is on the device, the device supplies the icon - nothing
    // ObtainX deduces can beat it. The launcher icon is re-derivable from the OS
    // for free, so it stays in the (disposable) cache. A non-installed app has
    // no launcher icon, so both of these come up empty and we fall through.
    // An unreadable cache falls through to the platform icon, which then
    // rewrites it (#3428).
    if (cacheUsable) {
      icon = await readCachedAppIconSafely(cachedIcon);
    }
    if (icon == null) {
      icon = await _getInstalledAppIconSafely(packageId);
      if (icon != null) {
        icon = await _resizeIconForStorage(icon);
        await writeCachedAppIconSafely(cachedIcon, icon);
      }
    }
    // Deduced icons are for non-installed apps only: extracted from the app's
    // own APK, or fetched from a store listing. Persisted outside the cache so
    // "clear cache" can't force that download or network fetch to happen again.
    final File deducedIcon = _deducedAppIconPngFile(packageId);
    if (!isInstalled && icon == null && deducedIcon.existsSync()) {
      try {
        icon = await deducedIcon.readAsBytes();
      } catch (e) {
        unawaited(logs.add('Deduced icon load failed for $packageId: $e'));
      }
    }
    if (!isInstalled && icon == null) {
      final url = listing.app.iconUrl;
      if (url != null && url.isNotEmpty) {
        icon = await fetchStoreIcon(url);
        if (icon != null) {
          await writeCachedAppIconSafely(deducedIcon, icon);
          unawaited(mirrorIconToIconsDir(packageId, isUserIcon: false));
        }
      }
    }
    if (icon != null || ignoreCache) {
      final Uint8List? resolvedIcon = icon;
      // Use the constructor (not copyWith) so a null icon actually clears the
      // in-memory icon on ignoreCache resets; preserve the shared DownloadState.
      for (final AppInMemory packageListing
          in apps.listingsForPackage(packageId).toList()) {
        apps[packageListing.listingKey] = AppInMemory(
          packageListing.app,
          null,
          packageListing.installedInfo,
          resolvedIcon,
          sourceType: packageListing.sourceType,
          download: packageListing.download,
        );
      }
      notify();
    }
  }

  Future<void> _refreshCachedLauncherIcon(
    String packageId,
    Uint8List icon,
  ) async {
    // Not initialized until the provider's async init completes; the next
    // [updateAppIcon] catches a stale cache by its timestamp anyway.
    if (!iconsCacheDirReady) return;
    // Recreates the cache directory if it was cleared meanwhile (#3433).
    await writeCachedAppIconSafely(
      File('${iconsCacheDir.path}/$packageId.png'),
      await _resizeIconForStorage(icon),
    );
  }

  bool hasUserAppIconOverride(String appId) =>
      _userAppIconPngFile(appId).existsSync();

  bool validateUserAppIconPngBytes(Uint8List bytes) => _bytesLookLikePng(bytes);

  /// Icon bytes as shown when the per-app user PNG override is ignored
  /// (installed app or its cache, then the deduced icon, then [App.iconUrl]).
  /// Does not read [userAppIconsDir] or mutate state.
  Future<Uint8List?> loadIconPreviewExcludingUserOverride(String appId) async {
    final AppInMemory? listing = apps[appId];
    if (listing == null) return null;
    final String packageId = listing.app.id;
    final File cachedIcon = File('${iconsCacheDir.path}/$packageId.png');
    if (cachedIcon.existsSync()) {
      try {
        return await cachedIcon.readAsBytes();
      } catch (e) {
        unawaited(logs.add('loadIconPreviewExcludingUserOverride cache: $e'));
      }
    }
    Uint8List? icon = await _getInstalledAppIconSafely(packageId);
    if (listing.installedInfo != null) {
      return icon;
    }
    final File deducedIcon = _deducedAppIconPngFile(appId);
    if (icon == null && deducedIcon.existsSync()) {
      try {
        return await deducedIcon.readAsBytes();
      } catch (e) {
        unawaited(logs.add('loadIconPreviewExcludingUserOverride deduced: $e'));
      }
    }
    if (icon == null) {
      final String? url = listing.app.iconUrl;
      if (url != null && url.isNotEmpty) {
        icon = await _fetchIconFromUrl(url);
      }
    }
    return icon;
  }

  /// Writes validated PNG bytes to [userAppIconsDir] and updates the in-memory
  /// icon. Returns null on success, or a translated error string.
  Future<String?> applyUserAppIconPngBytes(
    String appId,
    Uint8List bytes,
  ) async {
    final AppInMemory? listing = apps[appId];
    if (listing == null) {
      return tr('unexpectedError');
    }
    if (!_bytesLookLikePng(bytes)) {
      return tr('changeAppIconInvalidPng');
    }
    final String packageId = listing.app.id;
    try {
      final File dest = _userAppIconPngFile(packageId);
      await dest.writeAsBytes(bytes);
      // One icon file, so every listing of this package shows the new icon.
      for (final AppInMemory packageListing
          in apps.listingsForPackage(packageId).toList()) {
        apps[packageListing.listingKey] = packageListing.copyWith(icon: bytes);
      }
      notify();
      unawaited(mirrorIconToIconsDir(packageId, isUserIcon: true));
      return null;
    } catch (e) {
      unawaited(logs.add('applyUserAppIconPngBytes: $e'));
      return tr('unexpectedError');
    }
  }

  /// Copies a user-selected PNG into app storage ([userAppIconsDir]) and updates
  /// memory. Returns null on success, or a translated error string.
  Future<String?> setUserAppIconFromPngPath(
    String appId,
    String filePath,
  ) async {
    try {
      final File sourceFile = File(filePath);
      if (!sourceFile.existsSync()) {
        return tr('unexpectedError');
      }
      final Uint8List bytes = await sourceFile.readAsBytes();
      return await applyUserAppIconPngBytes(appId, bytes);
    } catch (e) {
      unawaited(logs.add('setUserAppIconFromPngPath: $e'));
      return tr('unexpectedError');
    }
  }

  Future<void> resetAppIconToDefault(String appId) async {
    final AppInMemory? listing = apps[appId];
    if (listing == null) return;
    final File userFile = _userAppIconPngFile(appId);
    if (userFile.existsSync()) {
      deleteFile(userFile);
      unawaited(
        removeMirroredIconFromIconsDir(listing.app.id, isUserIcon: true),
      );
    }
    await updateAppIcon(appId, ignoreCache: true);
  }

  /// Atomically replaces one app record and invalidates older checkpoints.
  ///
  /// Re-resolves the apps directory and retries once if [directory] vanished
  /// between the existence check and the rename, which otherwise fails the
  /// save (upstream #2860). Any other failure (a blocked path, a full disk)
  /// still fails it, so a record never lands outside its batch's directory.
  Future<void> _writeAppRecord(
    Directory directory,
    App app,
    AppCheckStore checks,
  ) async {
    try {
      await _writeAppRecordTo(directory, app, checks);
    } on FileSystemException {
      if (await directory.exists()) rethrow;
      cachedAppsDir = null;
      await _writeAppRecordTo(await getAppsDir(), app, checks);
    }
  }

  Future<void> _writeAppRecordTo(
    Directory directory,
    App app,
    AppCheckStore checks,
  ) async {
    // Upstream #3527 (v1.7.5 sync D-01): the record is named after the listing
    // key, and APKs and icons after it and the package ID, so neither may name
    // a path outside these folders. Every source of an ID ends up here: Add
    // app, a source's own package lookup, links, backups and renames.
    if (!hasSafeStorageIds(app)) {
      unawaited(
        logs.add(
          'Refusing to write app JSON with unsafe ID: ${app.id} '
          '(${app.listingKey})',
          level: LogLevel.warning,
        ),
      );
      throw ObtainiumError(tr('invalidInput'));
    }
    final String listingKey = app.listingKey;
    final filePath = '${directory.path}/$listingKey.json';
    final tmpFile = File(
      '$filePath.tmp_${DateTime.now().microsecondsSinceEpoch}_${_saveAppsTmpNonce++}',
    );
    final revision = AppCheckStore.newRevision();
    try {
      final Map<String, dynamic> record = app.toJson()
        ..[appRecordRevisionKey] = revision;
      await tmpFile.writeAsString(jsonEncode(record), flush: true);
      await tmpFile.rename(filePath);
      checks.rememberRecord(listingKey, revision, record);
    } finally {
      try {
        if (await tmpFile.exists()) await tmpFile.delete();
      } catch (error) {
        unawaited(
          logs.add(
            'Failed to clean save temp for $listingKey: $error',
            level: LogLevel.warning,
          ),
        );
      }
    }
  }

  /// Persists a list of [App] objects to disk and updates in-memory state.
  Future<void> saveApps(
    List<App> apps, {
    bool attemptToCorrectInstallStatus = true,
    bool onlyIfExists = true,
    // Fork params: skip the per-app getInstalledInfo() refresh (reuse cached
    // in-memory install info) and/or skip the post-save auto-export.
    bool updateInstalledInfo = true,
    bool autoExportAfterSave = true,
    Map<String, PackageInfo>? prefetchedInstalledInfo,
  }) async {
    if (apps.isEmpty) return;
    final List<App> uniqueApps = <App>[];
    final Set<String> seenListingKeys = <String>{};
    for (int appIndex = apps.length - 1; appIndex >= 0; appIndex--) {
      final App candidate = apps[appIndex];
      if (seenListingKeys.add(candidate.listingKey)) {
        uniqueApps.add(candidate.deepCopy());
      }
    }
    final List<App> effectiveApps = uniqueApps.reversed.toList();

    final Future<void> pendingSaves = _saveAppsQueue;
    final Completer<void> saveCompletion = Completer<void>();
    _saveAppsQueue = saveCompletion.future;
    var stage = 'waiting for an earlier save';
    final slowSave = Timer(const Duration(seconds: 15), () {
      unawaited(
        logs.add(
          'App save still waiting after 15s (${effectiveApps.length} apps): $stage',
          level: LogLevel.warning,
        ),
      );
    });
    try {
      await pendingSaves;
      stage = 'reading installed package information';
      Map<String, PackageInfo>? installedInfoSnapshot = prefetchedInstalledInfo;
      if (installedInfoSnapshot == null &&
          updateInstalledInfo &&
          effectiveApps.length > 1) {
        try {
          final List<PackageInfo> installedPackages = await getAllInstalledInfo(
            light: true,
          );
          installedInfoSnapshot = {
            for (final PackageInfo info in installedPackages)
              if (info.packageName != null) info.packageName!: info,
          };
        } catch (e) {
          unawaited(
            logs.add(
              'Failed to prefetch installed package info for bulk save: $e',
              level: LogLevel.warning,
            ),
          );
        }
      }
      final Directory appsDirectory = await getAppsDir();
      final checks = appCheckStore ??= AppCheckStore('app_checks.db');
      final checkpoints = <Map<String, Object?>>[];
      final checkpointApps = <App>[];
      final sourceProvider = SourceProvider();
      final appFolders = settingsProvider.appFolders;
      final Map<String, PackageInfo>? effectiveInstalledInfoSnapshot =
          installedInfoSnapshot;
      const int saveChunkSize = 16;
      stage = 'writing app records';
      for (
        int chunkStart = 0;
        chunkStart < effectiveApps.length;
        chunkStart += saveChunkSize
      ) {
        final int chunkEnd = min(
          chunkStart + saveChunkSize,
          effectiveApps.length,
        );
        await Future.wait(
          effectiveApps.sublist(chunkStart, chunkEnd).map((a) async {
            var app = a.copyWith();
            final String listingKey = app.listingKey;
            final AppInMemory? cached = this.apps[listingKey];
            final PackageInfo? info;
            if (!updateInstalledInfo) {
              info = cached?.installedInfo;
            } else if (effectiveInstalledInfoSnapshot != null) {
              info = effectiveInstalledInfoSnapshot[app.id];
            } else {
              info = await getInstalledInfo(app.id);
            }
            Uint8List? icon = cached?.icon;
            String? installedAppName;
            if (!updateInstalledInfo) {
              installedAppName = cached?.installedInfo == null
                  ? null
                  : cached?.app.name;
            } else {
              final bool installedPackageUnchanged =
                  cached != null &&
                  cached.installedInfo?.packageName == info?.packageName &&
                  cached.installedInfo?.versionName == info?.versionName &&
                  cached.installedInfo?.versionCode == info?.versionCode &&
                  cached.installedInfo?.lastUpdateTime == info?.lastUpdateTime;
              if (installedPackageUnchanged) {
                installedAppName = info == null ? null : cached.app.name;
              } else {
                final installed = await installedIconAndName(app.id, info);
                // Still installed but the icon couldn't be drawn this time:
                // keep the one shown rather than blanking it (#3428).
                icon = installed.icon ?? (info != null ? cached?.icon : null);
                installedAppName = installed.name;
                // The package changed, so its launcher icon may have too:
                // refresh the cached copy, not just the one in memory
                // (upstream #3306).
                final Uint8List? launcherIcon = installed.icon;
                if (info != null && launcherIcon != null) {
                  unawaited(_refreshCachedLauncherIcon(app.id, launcherIcon));
                }
              }
            }
            app = app.copyWith(name: installedAppName ?? app.name);
            // A cached null may mean the package service was unavailable on
            // launch. Only a fresh query can establish that an app is absent.
            if (attemptToCorrectInstallStatus &&
                (updateInstalledInfo || info != null)) {
              app = getCorrectedInstallStatusAppIfPossible(app, info) ?? app;
            }
            app = normalizeSkippedLatestVersion(
              normalizeSelectedSourceVersion(app),
            );
            // The cached store is only a shortcut past a per-app source lookup
            // on bulk saves. It is stale the moment the URL or override moves,
            // which is exactly what a tracked-source swap does - reusing it
            // there would leave the listing (and its folder memberships)
            // claiming the store it just left.
            final bool cachedSourceStillApplies =
                cached?.sourceType != null &&
                cached!.app.url == app.url &&
                cached.app.overrideSource == app.overrideSource;
            final String sourceIdentifier = cachedSourceStillApplies
                ? cached.sourceType!
                : sourceProvider
                      .getSourceTemplate(
                        app.url,
                        overrideSource: app.overrideSource,
                      )
                      .sourceIdentifier;
            reconcileAppFolderMemberships(
              app,
              appFolders,
              sourceIdentifier: sourceIdentifier,
              isUpToDate: appIsUpToDateForFiltering(app),
            );
            if (!onlyIfExists ||
                this.apps.containsListingKey(listingKey) ||
                cached != null) {
              final revision = checks.revisions[listingKey];
              // Compared with what's on disk, not with [cached]: a caller may
              // already have put this very change into the in-memory app.
              if (!updateInstalledInfo &&
                  checks.isAvailable &&
                  cached != null &&
                  revision != null &&
                  checks.onlyCheckTimeDiffersFromRecord(listingKey, app)) {
                checkpoints.add({
                  'id': listingKey,
                  'revision': revision,
                  'checked': app.lastUpdateCheck!.microsecondsSinceEpoch,
                });
                checkpointApps.add(app);
              } else {
                await _writeAppRecord(appsDirectory, app, checks);
              }
            }
            if (cached != null) {
              this.apps[listingKey] = AppInMemory(
                app,
                cached.downloadProgress,
                info,
                icon,
                sourceType: sourceIdentifier,
                download: cached.download,
              );
            } else if (!onlyIfExists) {
              this.apps[listingKey] = AppInMemory(
                app,
                null,
                info,
                icon,
                sourceType: sourceIdentifier,
              );
            }
          }),
        );
        if (chunkEnd < effectiveApps.length) {
          await Future<void>.delayed(Duration.zero);
        }
      }
      stage = 'saving check timestamps';
      try {
        await checks.save(checkpoints);
      } catch (error) {
        stage = 'saving check timestamps in app records';
        unawaited(
          logs.add(
            'Check timestamp save failed; falling back to ${checkpointApps.length} '
            'app records: $error',
            level: LogLevel.warning,
          ),
        );
        for (final app in checkpointApps) {
          // A fresh record revision also rejects a timed-out SQLite write that
          // commits later with the old revision. No app state is lost on reload.
          await _writeAppRecord(appsDirectory, app, checks);
        }
      }
      stage = 'reading storage modification times';
      appCheckStoreModifiedAt = await checks.modified();
      appDirectoryModifiedAt = (await appsDirectory.stat()).modified;
      markAppsChanged();
      notify();
      if (autoExportAfterSave) {
        scheduleAutoExport();
      }
    } finally {
      slowSave.cancel();
      saveCompletion.complete();
    }
  }

  /// Deletes app JSON files, cached APKs, and icons for the given listing keys
  /// (a bare package ID removes every listing of that package), then updates
  /// state.
  ///
  /// Per-package files - launcher/deduced icons - are only deleted once the
  /// last listing of that package goes, since the other store's listing of the
  /// same package still displays them.
  ///
  /// [exactListingKeys]: [appIds] are listing keys to remove as given, with no
  /// package-ID expansion, even when a key isn't in memory. Load errors need
  /// this: a record that failed to load never enters [apps], so its bare key
  /// `pkg` would otherwise expand to the package's healthy `pkg@Store` listing
  /// and delete that instead (v1.7.5 sync Q3).
  Future<void> removeApps(
    List<String> appIds, {
    bool exactListingKeys = false,
  }) async {
    if (appIds.isEmpty) return;
    final Directory appsDirectory = await getAppsDir();
    final List<String> listingKeys = exactListingKeys
        ? appIds.toSet().toList()
        : _listingKeysFromIds(appIds);
    // [AppListings.remove] falls back from a package ID to that package's
    // only listing; an exact key that isn't in memory must not take it.
    void forget(String listingKey) {
      if (!exactListingKeys || apps.containsListingKey(listingKey)) {
        apps.remove(listingKey);
      }
    }

    final Set<String> removedKeys = listingKeys.toSet();
    final Set<String> packagesLosingLastListing =
        {
          for (final String listingKey in listingKeys)
            _packageIdForListingKey(listingKey),
        }..removeWhere(
          (String packageId) => apps
              .listingsForPackage(packageId)
              .any((listing) => !removedKeys.contains(listing.listingKey)),
        );
    // Listed asynchronously so a large APK cache doesn't stall the UI isolate
    // (upstream 8c33f251).
    final apkFiles = await apkDir.list().toList();
    await Future.wait(
      listingKeys.map((listingKey) async {
        final String packageId = _packageIdForListingKey(listingKey);
        // Upstream #3527 (v1.7.5 sync D-01): never build a path to delete from
        // an ID that could name one outside these folders; just forget it.
        if (!isValidAppId(listingKey) || !isValidAppId(packageId)) {
          unawaited(
            logs.add(
              'Refusing to delete files for unsafe app ID: $listingKey',
              level: LogLevel.warning,
            ),
          );
          forget(listingKey);
          return;
        }
        final bool lastListingForPackage = packagesLosingLastListing.contains(
          packageId,
        );
        final File listingFile = File('${appsDirectory.path}/$listingKey.json');
        if (listingFile.existsSync()) {
          deleteFile(listingFile);
        }
        await Future.wait(
          apkFiles
              .where((element) {
                final String base = _fileBasename(element.path);
                if (base.startsWith('$listingKey-')) return true;
                return lastListingForPackage && base.startsWith('$packageId-');
              })
              .map((element) => element.delete(recursive: true)),
        );
        if (lastListingForPackage) {
          final cachedIcon = File('${iconsCacheDir.path}/$packageId.png');
          if (cachedIcon.existsSync()) cachedIcon.deleteSync();
          final File deducedIcon = _deducedAppIconPngFile(packageId);
          if (deducedIcon.existsSync()) {
            deducedIcon.deleteSync();
            unawaited(
              removeMirroredIconFromIconsDir(packageId, isUserIcon: false),
            );
          }
        }
        forget(listingKey);
      }),
    );
    await appCheckStore?.remove(listingKeys);
    markAppsChanged();
    notify();
    scheduleAutoExport();
  }

  /// Android package behind [listingKey], read from the live listing when it is
  /// still tracked and otherwise recovered from the key itself.
  String _packageIdForListingKey(String listingKey) =>
      apps[listingKey]?.app.id ??
      listingKey.split(appListingKeySeparator).first;

  /// Expands caller-supplied IDs to exact listing keys. A package ID with
  /// several listings expands to all of them, matching the old behavior where
  /// removing an app removed everything tracked for that package.
  List<String> _listingKeysFromIds(List<String> ids) {
    final Set<String> listingKeys = {};
    for (final String id in ids) {
      if (apps.containsListingKey(id)) {
        listingKeys.add(id);
        continue;
      }
      final List<AppInMemory> packageListings = apps
          .listingsForPackage(id)
          .toList();
      if (packageListings.isEmpty) {
        listingKeys.add(id);
      } else {
        listingKeys.addAll(
          packageListings.map((listing) => listing.listingKey),
        );
      }
    }
    return listingKeys.toList();
  }

  /// Persists [updatedApp] under its new package ID, moving the listing stored
  /// under [previousListingKey].
  ///
  /// Only a listing keyed by its package ID (a package's sole listing) changes
  /// key here; one carrying an explicit [App.listingId] keeps its key, and so
  /// its record, throughout.
  Future<void> renameAppPackageId(
    String previousListingKey,
    App updatedApp,
  ) async {
    final String newPackageId = updatedApp.id.trim();
    final AppInMemory? previousEntry = apps[previousListingKey];
    if (newPackageId.isEmpty) {
      throw ObtainiumError(tr('invalidAndroidPackageId'));
    }
    if (previousEntry == null) {
      throw ObtainiumError(tr('unexpectedError'));
    }
    final String previousPackageId = previousEntry.app.id;
    // Keep the listing's stored identity: renaming the package must not move
    // this listing onto another store's record.
    final App renamedApp = updatedApp.copyWith(
      id: newPackageId,
      listingId: previousEntry.app.listingId,
    );
    if (newPackageId == previousPackageId) {
      await saveApps([renamedApp], updateInstalledInfo: false);
      return;
    }
    if (sameStoreListingIn(
          apps,
          renamedApp,
          ignoreKey: previousEntry.listingKey,
        ) !=
        null) {
      throw ObtainiumError(tr('appAlreadyAdded'));
    }
    if (previousEntry.downloadProgress != null) {
      throw ObtainiumError(tr('unexpectedError'));
    }

    // Icons are stored per package, so they may only follow the rename when no
    // other store's listing of the old package is left behind to use them.
    final bool iconsFollowRename =
        apps.listingsForPackage(previousPackageId).length <= 1;
    final File previousUserIcon = _userAppIconPngFile(previousPackageId);
    final File newUserIcon = _userAppIconPngFile(newPackageId);
    final File previousDeducedIcon = _deducedAppIconPngFile(previousPackageId);
    final File newDeducedIcon = _deducedAppIconPngFile(newPackageId);
    if (iconsFollowRename) {
      if (newUserIcon.existsSync()) {
        deleteFile(newUserIcon);
      }
      if (previousUserIcon.existsSync()) {
        previousUserIcon.renameSync(newUserIcon.path);
      }
      if (newDeducedIcon.existsSync()) {
        deleteFile(newDeducedIcon);
      }
      if (previousDeducedIcon.existsSync()) {
        previousDeducedIcon.renameSync(newDeducedIcon.path);
      }
    }

    try {
      await saveApps(
        [renamedApp],
        onlyIfExists: false,
        autoExportAfterSave: false,
      );
    } catch (_) {
      if (iconsFollowRename) {
        if (newUserIcon.existsSync() && !previousUserIcon.existsSync()) {
          newUserIcon.renameSync(previousUserIcon.path);
        }
        if (newDeducedIcon.existsSync() && !previousDeducedIcon.existsSync()) {
          newDeducedIcon.renameSync(previousDeducedIcon.path);
        }
      }
      rethrow;
    }

    if (iconsFollowRename) {
      unawaited(
        removeMirroredIconFromIconsDir(previousPackageId, isUserIcon: true),
      );
      unawaited(
        removeMirroredIconFromIconsDir(previousPackageId, isUserIcon: false),
      );
      if (newUserIcon.existsSync()) {
        unawaited(mirrorIconToIconsDir(newPackageId, isUserIcon: true));
      }
      if (newDeducedIcon.existsSync()) {
        unawaited(mirrorIconToIconsDir(newPackageId, isUserIcon: false));
      }
    }

    final String newListingKey = renamedApp.listingKey;
    final AppInMemory? newEntry = apps[newListingKey];
    if (newEntry != null) {
      apps[newListingKey] = AppInMemory(
        newEntry.app,
        previousEntry.downloadProgress,
        newEntry.installedInfo,
        previousEntry.icon,
        sourceType: previousEntry.sourceType,
        download: previousEntry.download,
      );
    }

    final AppPageError? pageError = appPageErrors.remove(previousListingKey);
    if (pageError != null) {
      appPageErrors[newListingKey] = pageError;
    }
    detailPageAutoChecksInFlight.remove(previousListingKey);
    lastDetailPageAutoCheckStartedAt.remove(previousListingKey);

    if (newListingKey != previousEntry.listingKey) {
      await removeApps([previousEntry.listingKey]);
    }
  }

  Future<RemoveAppsWithModalResult> removeAppsWithModal(
    BuildContext context,
    List<App> appsToAffect,
  ) async {
    final bool showUninstallOption = appsToAffect
        .where(
          (a) => a.installedVersion != null && !a.settings.getBool('trackOnly'),
        )
        .isNotEmpty;
    final Map<String, dynamic>? values = await showAppDialog(
      context: context,
      builder: (BuildContext ctx) {
        return GeneratedFormModal(
          primaryActionColour: Theme.of(context).colorScheme.error,
          title: plural('removeAppQuestion', appsToAffect.length),
          items: !showUninstallOption
              ? []
              : [
                  [
                    GeneratedFormSwitch(
                      'rmAppEntry',
                      label: tr('removeFromObtainX'),
                      value: true,
                    ),
                  ],
                  [
                    GeneratedFormSwitch(
                      'uninstallApp',
                      label: tr('uninstallFromDevice'),
                    ),
                  ],
                ],
          initValid: true,
        );
      },
    );
    if (values == null) {
      return RemoveAppsWithModalResult.cancelled;
    }
    final bool uninstall =
        values['uninstallApp'] == true && showUninstallOption;
    final bool removeFromObtainium =
        !showUninstallOption || values['rmAppEntry'] == true;
    if (!removeFromObtainium && !uninstall) {
      return RemoveAppsWithModalResult.cancelled;
    }
    final List<AppInMemory> rowSnapshots = [
      for (final App appEntry in appsToAffect)
        apps[appEntry.listingKey]?.deepCopy(),
    ].whereType<AppInMemory>().toList();
    if (uninstall) {
      for (final App appEntry in appsToAffect) {
        if (appEntry.installedVersion != null) {
          await uninstallApp(appEntry.id);
        }
      }
    }
    if (removeFromObtainium) {
      if (uninstall) {
        await removeApps(
          appsToAffect.map((appEntry) => appEntry.listingKey).toList(),
        );
        return const RemoveAppsWithModalResult._(
          confirmed: true,
          removedFromObtainiumImmediately: true,
          obtainiumEntryRemovedOrScheduled: true,
        );
      } else {
        await scheduleDeferredObtainiumRemovals(rowSnapshots);
        return RemoveAppsWithModalResult._(
          confirmed: true,
          deferredUndoAppIds: rowSnapshots.map((row) => row.listingKey).toSet(),
          obtainiumEntryRemovedOrScheduled: true,
        );
      }
    }
    if (uninstall) {
      // Uninstall-only: ACTION_DELETE opens Android's confirmation prompt and
      // returns immediately. Do not clear installedVersion here — if the user
      // cancels the system dialog, the app is still installed. Once Android
      // actually removes the package, ACTION_PACKAGE_REMOVED (and resume
      // reconciliation) clears installedVersion across all listings of the
      // package.
      for (final App appEntry in appsToAffect) {
        if (appEntry.installedVersion != null) {
          pendingInAppUninstallOnlyPackages.add(appEntry.id);
        }
      }
      return const RemoveAppsWithModalResult._(confirmed: true);
    }
    return RemoveAppsWithModalResult.cancelled;
  }

  Future<void> openAppSettings(String appId) async {
    // MainActivity.startActivity adds FLAG_ACTIVITY_NEW_TASK for all external
    // launches; FLAG_ACTIVITY_CLEAR_TOP ensures opening a second app's info
    // navigates to the new app even when the target task is already open.
    const List<int> infoFlags = <int>[Flag.FLAG_ACTIVITY_CLEAR_TOP];
    // When enabled, open the app's info in the App Manager app instead of the
    // system settings screen (parity with fork main). Falls back to system
    // settings if App Manager isn't installed or the launch fails.
    if (settingsProvider.openAppInfoInAppManager) {
      try {
        final AndroidIntent intent = AndroidIntent(
          action: 'android.intent.action.VIEW',
          data: 'app-manager://details?id=$appId',
          flags: infoFlags,
        );
        await intent.launch();
        return;
      } catch (_) {
        // Fall through to standard settings below.
      }
    }
    final AndroidIntent intent = AndroidIntent(
      action: 'action_application_details_settings',
      data: 'package:$appId',
      flags: infoFlags,
    );
    await intent.launch();
  }

  /// Strips every category outside [knownCategories] from every saved app, and
  /// rewrites [renamedFrom] to [renamedTo] where a deletion was really a rename.
  ///
  /// `categoryDeleteWarning` promises the user that deleting a category strips
  /// it from every app assigned to it, so this sweeps the durable records in
  /// [getAppsDir] rather than only the listings this isolate happens to hold.
  /// A record written by the background isolate, or one that arrived after the
  /// last load, would otherwise keep a tag that no longer exists anywhere in
  /// [SettingsProvider.categories] - and an orphaned tag is unreachable from
  /// the UI, because the category editor builds its chip list from the saved
  /// category map, so the user has no way to clear it by hand.
  ///
  /// The sweep is a reconcile against the whole map, not a diff against the
  /// names deleted in this one call, so tags orphaned by an earlier delete that
  /// did not reach every record are cleaned up on the next category write.
  ///
  /// Never throws: a failed sweep must not take down the settings write that
  /// triggered it.
  Future<void> reconcileAppCategories(
    Set<String> knownCategories, {
    String? renamedFrom,
    String? renamedTo,
  }) async {
    final bool isRename = renamedFrom != null && renamedTo != null;
    try {
      await waitForAppsToLoad();
      final Map<String, App> savedApps = {
        for (final AppInMemory listing in apps.values)
          listing.listingKey: listing.app,
      };
      final Directory appsDirectory = await getAppsDir();
      List<FileSystemEntity> appFiles = const [];
      try {
        appFiles = await appsDirectory.list().toList();
      } catch (err) {
        unawaited(
          logs.add(
            'Could not list app records while removing categories: $err',
            level: LogLevel.warning,
          ),
        );
      }
      for (final FileSystemEntity item in appFiles) {
        final String fileName = _fileBasename(item.path);
        if (!fileName.toLowerCase().endsWith('.json')) continue;
        final String listingKey = fileName.substring(
          0,
          fileName.length - '.json'.length,
        );
        if (savedApps.containsKey(listingKey)) continue;
        try {
          final json = jsonDecode(
            await File(item.path).readAsString(),
          ) as Map<String, dynamic>;
          savedApps[listingKey] = App.fromJson(json);
        } catch (err) {
          // A record this sweep cannot parse is left alone; loadApps owns
          // quarantining corrupt JSON.
          unawaited(
            logs.add(
              'Could not read $fileName while removing categories: $err',
              level: LogLevel.warning,
            ),
          );
        }
      }

      final List<App> changedApps = [];
      for (final App app in savedApps.values) {
        final List<String> nextCategories = [];
        bool changed = false;
        for (final String category in app.categories) {
          final String mapped = isRename && category == renamedFrom
              ? renamedTo
              : category;
          // A rename onto an existing category, or a duplicate already in the
          // record, collapses to one entry.
          final bool dropped =
              !knownCategories.contains(mapped) ||
              nextCategories.contains(mapped);
          if (dropped || mapped != category) changed = true;
          if (dropped) continue;
          nextCategories.add(mapped);
        }
        if (changed) changedApps.add(app.copyWith(categories: nextCategories));
      }
      if (changedApps.isEmpty) return;
      // [onlyIfExists] is false because the sweep deliberately reaches records
      // that are not in the in-memory map yet; they exist on disk, so the save
      // is an update, not a stray insert.
      await saveApps(
        changedApps,
        updateInstalledInfo: false,
        onlyIfExists: false,
      );
    } catch (err) {
      unawaited(
        logs.add(
          'Could not remove deleted categories from saved apps: $err',
          level: LogLevel.error,
        ),
      );
    }
  }

  String _fileBasename(String rawPath) {
    final int unix = rawPath.lastIndexOf('/');
    final int win = rawPath.lastIndexOf('\\');
    final int index = unix > win ? unix : win;
    return index < 0 ? rawPath : rawPath.substring(index + 1);
  }

  bool _appRecordFileMatchesPackageOrListing(String fileName, String id) {
    final String lowerName = fileName.toLowerCase();
    final String lowerId = id.toLowerCase();
    if (lowerName == '$lowerId.json') return true;
    if (lowerName.startsWith('$lowerId$appListingKeySeparator') &&
        lowerName.endsWith('.json')) {
      return true;
    }
    return lowerName == '$lowerId.json';
  }

  /// Deletes APK cache, icon files, and optionally the main app JSON under
  /// [getAppsDir] for the given app IDs.
  Future<void> deleteObtainiumAppDiskData(
    List<String> appIds, {
    bool deleteMainJson = true,
  }) async {
    await appCheckStore?.remove(appIds);
    final List<FileSystemEntity> apkFiles = apkDir.listSync();
    final Directory appsDirectory = await getAppsDir();
    await Future.wait(
      appIds.map((String appId) async {
        // v1.7.5 sync D-01, as in [removeApps].
        if (!isValidAppId(appId)) {
          unawaited(
            logs.add(
              'Refusing to delete files for unsafe app ID: $appId',
              level: LogLevel.warning,
            ),
          );
          return;
        }
        if (deleteMainJson) {
          final File mainJson = File('${appsDirectory.path}/$appId.json');
          if (mainJson.existsSync()) {
            deleteFile(mainJson);
          }
        }
        for (final FileSystemEntity element in apkFiles) {
          if (_fileBasename(element.path).startsWith('$appId-')) {
            element.deleteSync(recursive: true);
          }
        }
        final File standardIconCache = File('${iconsCacheDir.path}/$appId.png');
        if (standardIconCache.existsSync()) {
          deleteFile(standardIconCache);
        }
        final File deducedIconStored = _deducedAppIconPngFile(appId);
        if (deducedIconStored.existsSync()) {
          deleteFile(deducedIconStored);
          unawaited(removeMirroredIconFromIconsDir(appId, isUserIcon: false));
        }
        final File userIconStored = _userAppIconPngFile(appId);
        if (userIconStored.existsSync()) {
          deleteFile(userIconStored);
          unawaited(removeMirroredIconFromIconsDir(appId, isUserIcon: true));
        }
        final File legacyUserIconInCache = File(
          '${iconsCacheDir.path}/$appId.user.png',
        );
        if (legacyUserIconInCache.existsSync()) {
          deleteFile(legacyUserIconInCache);
        }
      }),
    );
  }

  Future<void> _moveAppJsonToPendingRemoval(String appId) async {
    final Directory appsDirectory = await getAppsDir();
    final Directory pendingDir = Directory(
      '${appsDirectory.path}/pending_removal',
    );
    if (!pendingDir.existsSync()) {
      pendingDir.createSync(recursive: true);
    }
    final File sourceJson = File('${appsDirectory.path}/$appId.json');
    if (!sourceJson.existsSync()) {
      return;
    }
    final File destinationJson = File('${pendingDir.path}/$appId.json');
    if (destinationJson.existsSync()) {
      deleteFile(destinationJson);
    }
    sourceJson.renameSync(destinationJson.path);
  }

  Future<void> _restoreAppJsonFromPendingRemoval(String appId) async {
    final Directory appsDirectory = await getAppsDir();
    final File pendingJson = File(
      '${appsDirectory.path}/pending_removal/$appId.json',
    );
    final File mainJson = File('${appsDirectory.path}/$appId.json');
    if (!pendingJson.existsSync()) {
      return;
    }
    if (mainJson.existsSync()) {
      deleteFile(pendingJson);
      return;
    }
    pendingJson.renameSync(mainJson.path);
  }

  /// Drops pending-removal JSON that no longer has an in-memory deferral (e.g.
  /// after a process restart).
  Future<void> _purgeStalePendingRemovalFilesWithoutLiveDeferral() async {
    final Directory appsDirectory = await getAppsDir();
    final Directory pendingDir = Directory(
      '${appsDirectory.path}/pending_removal',
    );
    if (!pendingDir.existsSync()) {
      return;
    }
    for (final FileSystemEntity entity in pendingDir.listSync()) {
      if (entity is! File) continue;
      if (!entity.path.toLowerCase().endsWith('.json')) continue;
      final String fileName = _fileBasename(entity.path);
      final String appId = fileName.substring(0, fileName.length - 5);
      if (deferredObtainiumSnapshots.containsKey(appId)) {
        continue;
      }
      deleteFile(entity);
      await deleteObtainiumAppDiskData([appId], deleteMainJson: false);
    }
  }

  /// Removes [rowSnapshots] from the UI immediately (stashing their JSON) and
  /// schedules a disk purge after a short delay unless the user undoes it.
  Future<void> scheduleDeferredObtainiumRemovals(
    List<AppInMemory> rowSnapshots,
  ) async {
    for (final AppInMemory row in rowSnapshots) {
      final String appId = row.listingKey;
      deferredObtainiumSnapshots[appId] = row.deepCopy();
      await _moveAppJsonToPendingRemoval(appId);
      apps.remove(appId);
      deferredObtainiumTimers[appId]?.cancel();
      deferredObtainiumTimers[appId] = Timer(const Duration(seconds: 5), () {
        _finalizeDeferredObtainiumRemoval(appId);
      });
    }
    markAppsChanged();
    notify();
    scheduleAutoExport();
  }

  /// Restores apps previously staged by [scheduleDeferredObtainiumRemovals].
  Future<void> undoDeferredObtainiumRemovals(Set<String> appIds) async {
    for (final String appId in appIds) {
      deferredObtainiumTimers[appId]?.cancel();
      deferredObtainiumTimers.remove(appId);
      final AppInMemory? snapshot = deferredObtainiumSnapshots.remove(appId);
      if (snapshot == null) continue;
      await _restoreAppJsonFromPendingRemoval(appId);
      final File mainJson = File('${(await getAppsDir()).path}/$appId.json');
      if (!mainJson.existsSync()) {
        await saveApps([snapshot.app], onlyIfExists: false);
      }
      apps[appId] = snapshot.deepCopy();
    }
    markAppsChanged();
    notify();
    scheduleAutoExport();
  }

  Future<void> _finalizeDeferredObtainiumRemoval(String appId) async {
    deferredObtainiumTimers.remove(appId)?.cancel();
    deferredObtainiumSnapshots.remove(appId);
    final Directory appsDirectory = await getAppsDir();
    final File mainJson = File('${appsDirectory.path}/$appId.json');
    if (mainJson.existsSync()) {
      final File stalePending = File(
        '${appsDirectory.path}/pending_removal/$appId.json',
      );
      if (stalePending.existsSync()) {
        deleteFile(stalePending);
      }
      return;
    }
    final File pendingJson = File(
      '${appsDirectory.path}/pending_removal/$appId.json',
    );
    if (pendingJson.existsSync()) {
      deleteFile(pendingJson);
    }
    await deleteObtainiumAppDiskData([appId], deleteMainJson: false);
    scheduleAutoExport();
    notify();
  }

  /// Renames a track-only app's package ID (used when the user learns the real
  /// package name for a track-only entry that was added with a placeholder).
  Future<void> changeTrackOnlyAppPackageId(
    String previousPackageId,
    String newPackageId,
  ) async {
    final trimmed = newPackageId.trim();
    if (!_androidApplicationIdPattern.hasMatch(trimmed)) {
      throw ObtainiumError(tr('invalidAndroidPackageId'));
    }
    final AppInMemory? previousEntry = apps[previousPackageId];
    if (previousEntry == null) {
      throw ObtainiumError(tr('unexpectedError'));
    }
    final existingApp = previousEntry.app;
    if (trimmed == existingApp.id) {
      return;
    }
    if (!existingApp.settings.getBool('trackOnly')) {
      throw ObtainiumError(tr('unexpectedError'));
    }
    final App renamed = existingApp.copyWith(id: trimmed);
    if (sameStoreListingIn(
          apps,
          renamed,
          ignoreKey: previousEntry.listingKey,
        ) !=
        null) {
      throw ObtainiumError(tr('appAlreadyAdded'));
    }
    final App updatedApp = renamed.copyWith(
      additionalSettings: {
        ...renamed.additionalSettings,
        'trackOnlyTemporaryPackageId': isTempId(renamed),
      },
    );
    await renameAppPackageId(previousPackageId, updatedApp);
  }

  /// Reconciles a newly added app with all smart folders. Prefer the live [App]
  /// from [apps] so post-save corrections apply to criteria matching.
  Future<void> assignMatchingFoldersToAppIfNeeded(App app) async {
    final sourceProvider = SourceProvider();
    final sourceIdentifier = sourceProvider
        .getSourceTemplate(app.url, overrideSource: app.overrideSource)
        .sourceIdentifier;
    final changed = reconcileAppFolderMemberships(
      app,
      settingsProvider.appFolders,
      sourceIdentifier: sourceIdentifier,
      isUpToDate: appIsUpToDateForFiltering(app),
    );
    if (changed) await saveApps([app]);
  }
}
