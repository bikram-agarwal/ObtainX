import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:obtainium/components/generated_form_model.dart';
import 'package:obtainium/custom_errors.dart';
import 'package:obtainium/folders/app_folder.dart';
import 'package:obtainium/http/source_request_session.dart';
import 'package:obtainium/models/progress_bar_state.dart';
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/providers/notifications_provider.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:obtainium/app_sources/github.dart';
import 'package:obtainium/services/bulk_import_service.dart';
import 'package:obtainium/services/bulk_scan_cache.dart';
import 'package:obtainium/services/store_icon_resolver.dart';
import 'package:obtainium/utils/min_update_age.dart';
import 'package:obtainium/utils/update_health.dart';
import 'package:obtainium/version/partial_download_version.dart';

// ── Bounded update-check parallelism (device-tuned) ─────────────────────────
// Start fast on capable devices, but keep a bounded worker pool so a large app
// list does not fan out unbounded HTTP + parse work.
// [AppsProviderUpdates._maxParallelUpdateChecksForDevice] lowers this on low-end
// devices using Android's low-RAM flag and total physical RAM.
const int _defaultParallelUpdateChecks = 8;
const int _modestDeviceParallelUpdateChecks = 4;
const int _lowEndDeviceParallelUpdateChecks = 2;
const int _lowEndRamThresholdMb = 3072;
const int _modestRamThresholdMb = 6144;

// ── Version-reasoning helpers (update detection) ────────────────────────────
// App-level update verdicts. The pure string primitives they build on (equality,
// ordering, reconciliation) live in lib/version/version_strings.dart.

// Kept for reading older records; new decisions are derived from observations.
const unreconciledVersionComparisonKey = 'unreconciledVersionComparison';

bool appHasUnreconciledVersionComparison(App app) {
  return app.installedVersion != null &&
      app.latestVersion.isNotEmpty &&
      app.versionDetectionMode == VersionDetectionMode.auto &&
      !app.usesVersionCodeAsOsVersion &&
      !app.settings.getBool('trackOnly') &&
      versionDecisionForApp(app).relation == VersionRelation.unknown;
}

bool versionCodeModeCannotCompare(App app) {
  return versionDecisionForApp(app).reason == 'codeNameMismatch';
}

bool isSkipActiveForCurrentLatest(App app) {
  final skipped = app.additionalSettings['skippedLatestVersion'];
  final bool versionMatches =
      skipped is String &&
      skipped.isNotEmpty &&
      (skipped == app.latestVersion ||
          compareVersionStrings(skipped, app.latestVersion).relation ==
              VersionRelation.same);
  if (!versionMatches) return false;
  if (effectiveTreatNewAssetSameVersionAsUpdate(app.additionalSettings)) {
    final Object? skippedAsset = app.additionalSettings[skippedLatestAssetKey];
    if (skippedAsset is String && skippedAsset.isNotEmpty) {
      return skippedAsset == selectedPreferredAssetIdentity(app);
    }
  }
  return true;
}

bool appIsUpToDateForFiltering(App app) {
  if (app.installedVersion == null) return false;
  if (isSkipActiveForCurrentLatest(app)) return true;
  final decision = versionDecisionForApp(app);
  return decision.relation == VersionRelation.same ||
      decision.relation == VersionRelation.newer;
}

App normalizeSkippedLatestVersion(App app) {
  final skipped = app.additionalSettings['skippedLatestVersion'];
  if (skipped is! String || skipped.isEmpty) return app;
  final decision = versionDecisionForApp(app);
  if (isSkipActiveForCurrentLatest(app) &&
      (app.installedVersion == null ||
          (decision.relation != VersionRelation.same &&
              decision.relation != VersionRelation.newer))) {
    return app;
  }
  return app.copyWith(
    additionalSettings: Map<String, dynamic>.from(app.additionalSettings)
      ..remove('skippedLatestVersion')
      ..remove(skippedLatestAssetKey),
  );
}

bool appHasActionableUpdate(App app) {
  if (app.installedVersion == null ||
      app.latestVersion.isEmpty ||
      isSkipActiveForCurrentLatest(app)) {
    return false;
  }
  return versionDecisionForApp(app).relation == VersionRelation.older;
}

/// The device runs a newer build than the source's latest release, and that
/// release exists: the app page's Downgrade action (#327), which installs it,
/// or for a track-only app opens its page as Update does. Never an update, so
/// lists, notifications and background installs, which go by
/// [appHasActionableUpdate], keep ignoring it.
bool appOffersDowngrade(App app) =>
    app.installedVersion != null &&
    app.latestVersion.isNotEmpty &&
    // Also reads as newer on device, but there is no release to go to.
    !appHasNoMatchingRelease(app) &&
    versionDecisionForApp(app).relation == VersionRelation.newer;

/// Records a by-hand downgrade of a track-only app whose package ObtainX can't
/// read, so its installed version is the user's own mark. Unlike a plain
/// [acknowledgeSourceRelease], which keeps a standard-detection app's installed
/// version, the mark moves down to the source's release.
App markTrackOnlyDowngraded(App app) {
  final App acknowledged = acknowledgeSourceRelease(app);
  return acknowledged.copyWith(
    installedVersion: app.latestVersion,
    additionalSettings:
        Map<String, dynamic>.from(acknowledged.additionalSettings)
          ..[trackOnlyUserMarkedInstalledKey] = true
          ..['trackOnlyUndeterminedInstalledVersion'] = false
          ..remove(installStatusResetKey),
  );
}

bool versionOrderUncertainUpdate(App app) {
  if (app.installedVersion == null ||
      app.latestVersion.isEmpty ||
      isSkipActiveForCurrentLatest(app)) {
    return false;
  }
  final relation = versionDecisionForApp(app).relation;
  return relation == VersionRelation.unknown ||
      relation == VersionRelation.sourceChanged;
}

bool appUpdateIsUserVisible(
  App app, {
  bool includeVersionOrderUncertain = false,
}) {
  if (isSkipActiveForCurrentLatest(app)) return false;
  if (app.installedVersion == null) return app.latestVersion.isNotEmpty;
  return appHasActionableUpdate(app) ||
      (includeVersionOrderUncertain && versionOrderUncertainUpdate(app));
}

bool installedVersionIsNewerOrEqual(String? installed, String latest) {
  if (installed == null) return false;
  final decision = compareVersionStrings(installed, latest);
  return decision.relation == VersionRelation.same ||
      decision.relation == VersionRelation.newer;
}

/// Stamps when [newApp]'s latest version changed (upstream #3407). With the
/// per-app `detectionDateAsReleaseDate` option on (#3453), that time also
/// stands in for the release date when the source gives none (direct APK
/// links, most HTML pages).
///
/// Runs after min-age suppression: a dateless release stamped first would
/// read as brand new, be held back, and be stamped again on every check.
App recordLatestVersionChange(App currentApp, App newApp, {DateTime? now}) {
  // An app added without a check (D10) carries a placeholder version, which
  // was never seen at the source: its first real check is a first
  // observation, so it doesn't date the release it finds.
  final bool assetChangedWithOption =
      effectiveTreatNewAssetSameVersionAsUpdate(newApp.additionalSettings) &&
      !samePreferredAssetAs(currentApp, newApp) &&
      !hasOnlyPlaceholderApks(currentApp);
  final bool versionChanged =
      (newApp.latestVersion != currentApp.latestVersion &&
          !hasOnlyPlaceholderApks(currentApp)) ||
      assetChangedWithOption;
  final bool firstObservation = currentApp.latestVersionChangedAt == null;
  final DateTime? changedAt = versionChanged || firstObservation
      ? (now ?? DateTime.now())
      : currentApp.latestVersionChangedAt;
  final bool useDetectionDate =
      newApp.releaseDate == null &&
      newApp.settings.getBool('detectionDateAsReleaseDate') &&
      (versionChanged || currentApp.releaseDate != null);
  return newApp.copyWith(
    latestVersionChangedAt: changedAt,
    releaseDate: useDetectionDate ? changedAt : newApp.releaseDate,
  );
}

/// The `preferredApkIndex` a fetched update is saved with.
///
/// The fetched one, which the source resolved from the index the request
/// started with (and #3473 may have moved to the ABI match), unless the user
/// picked another APK while the request ran: then theirs wins while it still
/// exists. Keeping the live index regardless (as before D12) undid #3473 on
/// every check.
int _mergedPreferredApkIndex(App requestedApp, App liveApp, App fetchedApp) =>
    liveApp.preferredApkIndex != requestedApp.preferredApkIndex &&
        liveApp.preferredApkIndex < fetchedApp.apkUrls.length
    ? liveApp.preferredApkIndex
    : fetchedApp.preferredApkIndex;

/// Track-only open URL: RSS release page when [App.changeLog] is http(s), else
/// [App.url].
String trackOnlyDownloadPageUrl(App app) {
  final changeLogValue = app.changeLog;
  if (changeLogValue != null &&
      (changeLogValue.startsWith('http://') ||
          changeLogValue.startsWith('https://'))) {
    final appUrl = Uri.tryParse(app.url);
    final changeLogUrl = Uri.tryParse(changeLogValue);
    if (appUrl?.host.contains('apkmirror.com') == true &&
        changeLogUrl?.host.contains('apkmirror.com') == true) {
      final trackedPath = appUrl!.path.endsWith('/')
          ? appUrl.path
          : '${appUrl.path}/';
      if (!changeLogUrl!.path.startsWith(trackedPath)) {
        return app.url;
      }
    }
    return changeLogValue;
  }
  return app.url;
}

/// Returns the exact apps visible in the list surface being manually refreshed.
/// Passing these IDs to [AppsProviderUpdates.checkUpdates] bypasses the normal
/// freshness interval while preserving the fork's on-demand-only boundary.
List<String> appIdsForManualRefresh({
  required Iterable<App> apps,
  required bool onDemandOnlyList,
  required String? folderId,
  required bool showFolderedAppsOnMainPage,
  required Set<String> existingFolderIds,
}) {
  return apps
      .where((App app) {
        final bool onDemandOnly = app.settings.getBool('onDemandOnly');
        if (onDemandOnlyList) {
          return onDemandOnly;
        }
        if (onDemandOnly) {
          return false;
        }
        if (folderId != null) {
          return folderIdsForApp(app).contains(folderId);
        }
        if (showFolderedAppsOnMainPage) {
          return true;
        }
        // Same rule the Home list uses, so an app opted back onto Home is
        // refreshed even though it also lives in a folder.
        return appShowsOnMainPage(app, existingFolderIds);
      })
      .map((App app) => app.listingKey)
      .toList();
}

/// Applies source-owned update fields to the latest live app row.
///
/// User-owned fields stay on [liveApp], so changes made while a network check
/// is running are not overwritten. A result is discarded when the URL or
/// source changed after the request started because it belongs to stale input.
App? mergeFetchedUpdateWithLiveState({
  required App requestedApp,
  required App? liveApp,
  required App fetchedApp,
}) {
  if (liveApp == null ||
      liveApp.url != requestedApp.url ||
      liveApp.overrideSource != requestedApp.overrideSource) {
    return null;
  }
  final int preferredApkIndex = _mergedPreferredApkIndex(
    requestedApp,
    liveApp,
    fetchedApp,
  );
  final bool malwareScanStillMatchesRelease =
      liveApp.latestVersion == fetchedApp.latestVersion &&
      samePreferredAssetAs(liveApp, fetchedApp);
  final settings = Map<String, dynamic>.from(liveApp.additionalSettings)
    ..remove(sourceVersionCodesKey)
    ..remove(sourceAssetMetadataKey)
    // This answer found a release.
    ..remove(noMatchingReleaseKey);
  clearNeedsAttentionCode(settings, needsAttentionVersionFilter);
  if (fetchedApp.additionalSettings[sourceVersionCodesKey] != null) {
    settings[sourceVersionCodesKey] =
        fetchedApp.additionalSettings[sourceVersionCodesKey];
  }
  if (fetchedApp.additionalSettings[sourceAssetMetadataKey] != null) {
    settings[sourceAssetMetadataKey] =
        fetchedApp.additionalSettings[sourceAssetMetadataKey];
  }
  settings.remove(sourceBuildComparisonKey);
  if (fetchedApp.additionalSettings[sourceBuildComparisonKey] != null) {
    settings[sourceBuildComparisonKey] =
        fetchedApp.additionalSettings[sourceBuildComparisonKey];
  }
  settings.remove('rawSelectedReleaseTitle');
  if (fetchedApp.additionalSettings['rawSelectedReleaseTitle'] != null) {
    settings['rawSelectedReleaseTitle'] =
        fetchedApp.additionalSettings['rawSelectedReleaseTitle'];
  }
  settings.remove(partialDownloadFingerprintKey);
  if (fetchedApp.additionalSettings[partialDownloadFingerprintKey] != null) {
    settings[partialDownloadFingerprintKey] =
        fetchedApp.additionalSettings[partialDownloadFingerprintKey];
  }
  // GitHub's 7-day throttle on the archived check (D8): source-owned, so it
  // comes from the fetch or the check repeats every time.
  settings.remove(repoArchivedCheckedAtKey);
  if (fetchedApp.additionalSettings[repoArchivedCheckedAtKey] != null) {
    settings[repoArchivedCheckedAtKey] =
        fetchedApp.additionalSettings[repoArchivedCheckedAtKey];
  }
  return normalizeSelectedSourceVersion(
    liveApp.copyWith(
      additionalSettings: settings,
      author: fetchedApp.author,
      name: fetchedApp.name,
      latestVersion: fetchedApp.latestVersion,
      apkUrls: fetchedApp.apkUrls,
      otherAssetUrls: fetchedApp.otherAssetUrls,
      preferredApkIndex: preferredApkIndex,
      lastUpdateCheck: fetchedApp.lastUpdateCheck,
      releaseDate: fetchedApp.releaseDate,
      changeLog: fetchedApp.changeLog,
      pendingRepoRenameUrl: fetchedApp.pendingRepoRenameUrl,
      iconUrl: fetchedApp.iconUrl,
      apkSizeBytes: fetchedApp.apkSizeBytes,
      rawLatestVersionFromSource: fetchedApp.rawLatestVersionFromSource,
      rawApkNamesFromSource: fetchedApp.rawApkNamesFromSource,
      rawReleaseTitlesFromSource: fetchedApp.rawReleaseTitlesFromSource,
      latestIsReproducible: fetchedApp.latestIsReproducible,
      latestReproducibleStatus: fetchedApp.latestReproducibleStatus,
      latestReproducibleVersionCode: fetchedApp.latestReproducibleVersionCode,
      latestAttestationStatus: fetchedApp.latestAttestationStatus,
      latestMalwareScanStatus: malwareScanStillMatchesRelease
          ? liveApp.latestMalwareScanStatus
          : null,
      latestMalwareScanDetail: malwareScanStillMatchesRelease
          ? liveApp.latestMalwareScanDetail
          : null,
      latestMalwareScanReportUrl: malwareScanStillMatchesRelease
          ? liveApp.latestMalwareScanReportUrl
          : null,
      // Update health's source-owned fields (D8). `updateHealthEnabled` and
      // `updateHealthDismissedVersion` are the user's (Ignore on the Update
      // health page), so they stay as the live row has them.
      latestVersionChangedAt: fetchedApp.latestVersionChangedAt,
      consecutiveFailedChecks: fetchedApp.consecutiveFailedChecks,
      isArchived: fetchedApp.isArchived,
      newerReleasesFilteredOut: fetchedApp.newerReleasesFilteredOut,
    ),
  );
}

/// Alternate store names from [BulkScanCache] that may become the tracked source.
/// Play Store is intentionally excluded.
const Set<String> swappableAlternateStoreNames = {
  'F-Droid',
  'APKPure',
  'APKMirror',
  'GitHub',
};

bool isSwappableGitHubRepoUrl(String url) {
  final Uri? parsed = Uri.tryParse(url.trim());
  if (parsed == null) return false;
  final String host = parsed.host.toLowerCase();
  if (host != 'github.com' && !host.endsWith('.github.com')) {
    return false;
  }
  final List<String> segments = parsed.pathSegments
      .where((String segment) => segment.isNotEmpty)
      .toList();
  if (segments.length < 2) return false;
  return segments[0].isNotEmpty && segments[1].isNotEmpty;
}

/// Persists a known GitHub repository URL as an alternate source without
/// running GitHub code search.
Future<void> preserveAlternateGitHubSourceInCache({
  required String packageId,
  required String githubUrl,
}) async {
  if (!isSwappableGitHubRepoUrl(githubUrl)) return;
  final String standardizedUrl = GitHub().standardizeUrl(githubUrl);
  await BulkScanCache.mergeStoreAndSave(
    <String, Map<String, String>>{},
    'GitHub',
    <String, String?>{packageId: standardizedUrl},
  );
}

bool isApkMirrorStoreSearchUrl(String url) {
  final Uri? parsed = Uri.tryParse(url);
  if (parsed == null) return false;
  return parsed.host.toLowerCase().contains('apkmirror.com') &&
      parsed.queryParameters['searchtype'] == 'apk';
}

/// Resolves a concrete listing URL for a store swap. Returns null when the app
/// cannot be found on that store.
Future<String?> resolveSwappableStoreListingUrl({
  required String storeName,
  required String packageId,
  String? candidateUrl,
}) async {
  if (!swappableAlternateStoreNames.contains(storeName)) {
    return null;
  }
  switch (storeName) {
    case 'APKMirror':
      if (candidateUrl != null &&
          candidateUrl.isNotEmpty &&
          !isApkMirrorStoreSearchUrl(candidateUrl)) {
        return candidateUrl;
      }
      return (await BulkImportService.checkApkMirror([packageId]))[packageId];
    case 'APKPure':
      if (candidateUrl != null &&
          candidateUrl.isNotEmpty &&
          isWellFormedApkPureUrl(candidateUrl)) {
        return candidateUrl;
      }
      return (await BulkImportService.checkApkPure([packageId]))[packageId];
    case 'F-Droid':
      if (candidateUrl != null && candidateUrl.isNotEmpty) {
        return candidateUrl;
      }
      return (await BulkImportService.checkFDroid([packageId]))[packageId] ??
          'https://f-droid.org/packages/$packageId/';
    case 'GitHub':
      if (candidateUrl != null &&
          candidateUrl.isNotEmpty &&
          isSwappableGitHubRepoUrl(candidateUrl)) {
        return GitHub().standardizeUrl(candidateUrl);
      }
      final Map<String, String>? cachedStores = await BulkScanCache.loadForApp(
        packageId,
      );
      final String? cachedGitHubUrl = cachedStores?['GitHub'];
      if (cachedGitHubUrl != null &&
          cachedGitHubUrl.isNotEmpty &&
          isSwappableGitHubRepoUrl(cachedGitHubUrl)) {
        return GitHub().standardizeUrl(cachedGitHubUrl);
      }
      return null;
    default:
      return null;
  }
}

/// Settings whose values are written against one store's file and release
/// names, so they cannot survive a move to another store.
///
/// A filter like `foss` picks the right asset out of a GitHub release and
/// matches nothing at all among APKPure's `<package>-<versionCode>-<arch>.apk`
/// names. An empty APK list after filtering is not a fallback - it is the
/// "no APK found" failure the user sees - so these are dropped and the
/// destination's defaults apply, exactly as when adding the app from that
/// store by hand.
const Set<String> storeShapedAppSettingKeys = {
  'apkFilterRegEx',
  'invertAPKFilter',
  'zippedApkFilterRegEx',
  'tarballedApkFilterRegEx',
  'versionExtractionRegEx',
  'matchGroupToUse',
};

App prepareAppForTrackedSourceSwap({
  required App app,
  required AppSource previousSource,
  required AppSource destinationSource,
  required String standardizedDestinationUrl,
}) {
  final Map<String, dynamic> settings = Map<String, dynamic>.from(
    app.additionalSettings,
  );
  for (final String metadataKey in <String>[
    sourceVersionCodesKey,
    sourceBuildComparisonKey,
    acknowledgedSourceReleaseKey,
    'rawSelectedReleaseTitle',
    partialDownloadFingerprintKey,
    'skippedLatestVersion',
    unreconciledVersionComparisonKey,
    // Describes the previous store's repository, as isArchived does.
    repoArchivedCheckedAtKey,
    ...storeShapedAppSettingKeys,
  ]) {
    settings.remove(metadataKey);
  }
  // Options the previous store owns are meaningless at the destination, and one
  // store's key can mean something different at another. Keys both stores offer
  // stay (same option, same semantics), as do keys that belong to neither form
  // - notably 'appId', which identifies the package rather than the store.
  final Set<String> destinationSettingKeys = destinationSource
      .flatCombinedFormItemsReadOnly
      .map((GeneratedFormItem item) => item.key)
      .toSet();
  for (final GeneratedFormItem previousSourceItem
      in previousSource.additionalSourceAppSpecificSettingFormItems.expand(
        (List<GeneratedFormItem> row) => row,
      )) {
    if (!destinationSettingKeys.contains(previousSourceItem.key)) {
      settings.remove(previousSourceItem.key);
    }
  }
  // Whatever the destination offers and the previous store never set has to
  // arrive at its default, not absent: APKPure's 'useFirstApkOfVersion'
  // defaults to on, and reading a missing key as off makes a swapped listing
  // behave unlike the same app added directly from APKPure.
  getDefaultValuesFromFormItems(
    destinationSource.combinedAppSpecificSettingFormItems,
  ).forEach((String key, dynamic defaultValue) {
    settings.putIfAbsent(key, () => defaultValue);
  });
  if (destinationSource.enforceTrackOnly) {
    settings['trackOnly'] = true;
  } else if (previousSource.enforceTrackOnly) {
    settings.remove('trackOnly');
  }
  syncVersionStringSourceSettings(settings);
  final List<MapEntry<String, String>> versionSourceOptions =
      destinationSource.versionStringSourceOptions;
  final String? selectedVersionSource = settings['versionStringSource']
      ?.toString();
  if (versionSourceOptions.length <= 1 ||
      selectedVersionSource == null ||
      !versionSourceOptions.any(
        (MapEntry<String, String> option) =>
            option.key == selectedVersionSource,
      )) {
    settings.remove('versionStringSource');
    syncVersionStringSourceSettings(settings);
  }
  return app.copyWith(
    url: standardizedDestinationUrl,
    overrideSource: null,
    pendingRepoRenameUrl: null,
    iconUrl: null,
    apkSizeBytes: null,
    rawLatestVersionFromSource: null,
    rawApkNamesFromSource: null,
    rawReleaseTitlesFromSource: null,
    latestIsReproducible: null,
    latestReproducibleStatus: null,
    latestReproducibleVersionCode: null,
    latestAttestationStatus: null,
    latestMalwareScanStatus: null,
    latestMalwareScanDetail: null,
    latestMalwareScanReportUrl: null,
    // Describes the previous store's project; getApp only overwrites it when
    // the destination reports it.
    isArchived: null,
    additionalSettings: settings,
  );
}

/// Merges a fetched release after a tracked-source swap. Unlike
/// [mergeFetchedUpdateWithLiveState], the live row still points at the previous
/// source until this merge commits the new URL and override.
App? mergeTrackedSourceSwap({
  required String originalUrl,
  required String? originalOverrideSource,
  required App? liveApp,
  required App requestedApp,
  required App fetchedApp,
}) {
  if (liveApp == null ||
      liveApp.url != originalUrl ||
      liveApp.overrideSource != originalOverrideSource) {
    return null;
  }
  final int preferredApkIndex = _mergedPreferredApkIndex(
    requestedApp,
    liveApp,
    fetchedApp,
  );
  final Map<String, dynamic> settings =
      Map<String, dynamic>.from(requestedApp.additionalSettings)
        ..remove(sourceVersionCodesKey)
        // The new source found a release.
        ..remove(noMatchingReleaseKey);
  clearNeedsAttentionCode(settings, needsAttentionVersionFilter);
  if (fetchedApp.additionalSettings[sourceVersionCodesKey] != null) {
    settings[sourceVersionCodesKey] =
        fetchedApp.additionalSettings[sourceVersionCodesKey];
  }
  settings.remove(sourceBuildComparisonKey);
  if (fetchedApp.additionalSettings[sourceBuildComparisonKey] != null) {
    settings[sourceBuildComparisonKey] =
        fetchedApp.additionalSettings[sourceBuildComparisonKey];
  }
  settings.remove('rawSelectedReleaseTitle');
  if (fetchedApp.additionalSettings['rawSelectedReleaseTitle'] != null) {
    settings['rawSelectedReleaseTitle'] =
        fetchedApp.additionalSettings['rawSelectedReleaseTitle'];
  }
  settings.remove(partialDownloadFingerprintKey);
  if (fetchedApp.additionalSettings[partialDownloadFingerprintKey] != null) {
    settings[partialDownloadFingerprintKey] =
        fetchedApp.additionalSettings[partialDownloadFingerprintKey];
  }
  // GitHub's 7-day throttle on the archived check (D8): source-owned, so it
  // comes from the fetch or the check repeats every time.
  settings.remove(repoArchivedCheckedAtKey);
  if (fetchedApp.additionalSettings[repoArchivedCheckedAtKey] != null) {
    settings[repoArchivedCheckedAtKey] =
        fetchedApp.additionalSettings[repoArchivedCheckedAtKey];
  }
  return normalizeSelectedSourceVersion(
    liveApp.copyWith(
      url: requestedApp.url,
      overrideSource: requestedApp.overrideSource,
      pendingRepoRenameUrl: null,
      additionalSettings: settings,
      author: fetchedApp.author,
      name: fetchedApp.name,
      latestVersion: fetchedApp.latestVersion,
      apkUrls: fetchedApp.apkUrls,
      otherAssetUrls: fetchedApp.otherAssetUrls,
      preferredApkIndex: preferredApkIndex,
      lastUpdateCheck: fetchedApp.lastUpdateCheck,
      releaseDate: fetchedApp.releaseDate,
      changeLog: fetchedApp.changeLog,
      iconUrl: fetchedApp.iconUrl,
      apkSizeBytes: fetchedApp.apkSizeBytes,
      rawLatestVersionFromSource: fetchedApp.rawLatestVersionFromSource,
      rawApkNamesFromSource: fetchedApp.rawApkNamesFromSource,
      rawReleaseTitlesFromSource: fetchedApp.rawReleaseTitlesFromSource,
      latestIsReproducible: fetchedApp.latestIsReproducible,
      latestReproducibleStatus: fetchedApp.latestReproducibleStatus,
      latestReproducibleVersionCode: fetchedApp.latestReproducibleVersionCode,
      latestAttestationStatus: fetchedApp.latestAttestationStatus,
      latestMalwareScanStatus: null,
      latestMalwareScanDetail: null,
      latestMalwareScanReportUrl: null,
      // As in [mergeFetchedUpdateWithLiveState]: the source-owned update
      // health fields from the fetch, the user's Ignore choices from the live
      // row.
      latestVersionChangedAt: fetchedApp.latestVersionChangedAt,
      consecutiveFailedChecks: fetchedApp.consecutiveFailedChecks,
      isArchived: fetchedApp.isArchived,
      newerReleasesFilteredOut: fetchedApp.newerReleasesFilteredOut,
    ),
  );
}

typedef _FetchedAppUpdate = ({App requestedApp, App fetchedApp});

/// Whether [error] means the source was reached and answered, just with
/// nothing usable: no release, APK or version matching the app's settings.
///
/// That still counts as a check, so it moves the app's check time. A network
/// failure, rate limit or anything unclassified doesn't: the source was never
/// heard from, and leaving the time alone keeps the app first in line for the
/// next check.
bool sourceAnsweredWithoutUpdate(Object error) =>
    error is NoReleasesError || error is NoAPKError || error is NoVersionError;

/// Whether a check failure is one a quick retry won't fix (v1.6.17 sync D10,
/// converging upstream #3187): a broken source or a rejected request, as
/// opposed to a network problem, a timeout, a rate limit or a server error.
///
/// A persistent failure still moves the app's check time, so a source that
/// always fails isn't re-asked on every 15-minute background wake, which also
/// keeps the cheap wake-up skip working. A transient one doesn't, keeping the
/// app first in line, and answers are left to [sourceAnsweredWithoutUpdate].
bool checkFailureIsPersistent(Object error) {
  if (sourceAnsweredWithoutUpdate(error)) return false;
  // Most sources wrap a network exception in an unexpected ObtainiumError
  // (rethrowOrWrapError); judge the exception itself.
  final Object? cause = error is ObtainiumError ? error.cause : null;
  if (cause != null && !checkFailureIsPersistent(cause)) return false;
  if (isTransientNetworkError(error) ||
      error is RateLimitError ||
      error is RepositoryRenamedError) {
    return false;
  }
  if (error is ObtainiumError && error.code == 'HTTP_ERROR') {
    final Object? statusCode = error.data['statusCode'];
    return !(statusCode is int &&
        (statusCode >= 500 || statusCode == 408 || statusCode == 429));
  }
  return true;
}

/// [app] as saved after its source answered with [error] (one that
/// [sourceAnsweredWithoutUpdate] accepts) at [checkedAt].
///
/// The answer counts as a failed check for update health (D8) unless
/// [countFailedCheck] is false: a background retry re-asks within the run
/// whose failure was already counted.
App appAfterAnswerWithoutUpdate(
  App app,
  Object error,
  DateTime checkedAt, {
  bool countFailedCheck = true,
}) {
  // A release exists and only its version couldn't be read, so keep what is
  // known instead of claiming the source has nothing.
  final App updated = error is NoVersionError
      ? app.copyWith(lastUpdateCheck: checkedAt)
      : appWithNoMatchingRelease(app, checkedAt);
  final Map<String, dynamic> settings = Map<String, dynamic>.from(
    updated.additionalSettings,
  );
  if (checkErrorNeedsAttention(app, error)) {
    setNeedsAttention(
      settings,
      needsAttentionVersionFilter,
      detail: releaseFilterFingerprint(app),
    );
  } else {
    clearNeedsAttentionCode(settings, needsAttentionVersionFilter);
  }
  return updated.copyWith(
    additionalSettings: settings,
    consecutiveFailedChecks: countFailedCheck && shouldCountFailedCheck(error)
        ? app.consecutiveFailedChecks + 1
        : app.consecutiveFailedChecks,
  );
}

/// How long Android 12+ holds back a new foreground service's notification.
/// A short check ends inside it and never shows one, so progress waits as well.
const Duration _foregroundServiceNotificationDelay = Duration(seconds: 10);

/// Spacing between progress updates to the foreground check's notification;
/// Android drops notification updates an app posts much faster than this.
const Duration _foregroundCheckProgressInterval = Duration(seconds: 1);

/// Runs [check] while UpdateCheckForegroundService keeps the process alive,
/// and shows its progress in that service's notification once the check has
/// run long enough to show one.
///
/// [check] gets the progress callback for [AppsProviderUpdates.checkUpdates],
/// or null when Android refused the service; the check then runs as it did
/// before the service existed. [elapsed] stands in for the real clock in tests.
///
/// The notification's progress posts carry a Stop action (v1.7.5 sync U1,
/// upstream #698), which reaches [AppsProvider.cancelUpdateCheck] through the
/// notifications channel. Tapping it switches the notification to "stopping"
/// natively; [isCancelled] then holds back this check's remaining progress, so
/// its last counts don't bring the Stop back while the in-flight apps finish.
Future<T> runUpdateCheckKeptAlive<T>(
  Future<T> Function(void Function(int completed, int total)? onProgress)
  check, {
  Duration Function()? elapsed,
  bool Function()? isCancelled,
}) async {
  // The background check's notification channel, so a user who silenced
  // that channel isn't shown this one either.
  final ObtainiumNotification channel = CheckingUpdatesNotification('');
  final bool keptAlive = await NativeFeatures.startUpdateCheckForegroundService(
    title: channel.title,
    channelCode: channel.channelCode,
    channelName: channel.channelName,
    channelDescription: channel.channelDescription,
  );
  final Stopwatch running = Stopwatch()..start();
  final Duration Function() sinceStart = elapsed ?? () => running.elapsed;
  Duration? lastPosted;
  void postProgress(int completed, int total) {
    if (isCancelled?.call() ?? false) return;
    final Duration now = sinceStart();
    if (now < _foregroundServiceNotificationDelay) return;
    // The last count always goes through, so the notification doesn't sit
    // at e.g. 47/50 while the results are saved.
    if (completed < total &&
        lastPosted != null &&
        now - lastPosted! < _foregroundCheckProgressInterval) {
      return;
    }
    lastPosted = now;
    // Unawaited, but sent on the same channel as the stop below, so it can't
    // land after it.
    unawaited(
      NativeFeatures.showUpdateCheckProgress(
        completed: completed,
        total: total,
      ),
    );
  }

  try {
    return await check(keptAlive ? postProgress : null);
  } finally {
    if (keptAlive) {
      await NativeFeatures.stopUpdateCheckForegroundService();
    }
  }
}

/// Update checking and pending-update bookkeeping for [AppsProvider].
extension AppsProviderUpdates on AppsProvider {
  /// Fetches the latest [App] metadata from its source WITHOUT persisting it.
  /// Returns null if the app is missing or has a pending repo rename.
  ///
  /// Keeping fetch and save separate lets [checkUpdates] batch many checks into
  /// a few [saveApps] calls instead of saving (and triggering a full UI
  /// rebuild) once per app.
  Future<_FetchedAppUpdate?> _fetchUpdateSnapshot(String appId) async {
    final App? currentApp = apps[appId]?.app;
    // Pause update checks until the user resolves a pending repo rename.
    if (currentApp == null || currentApp.hasPendingRepoRename) {
      return null;
    }
    final SourceProvider sourceProvider = SourceProvider();
    final AppSource source = sourceProvider.getSource(
      currentApp.url,
      overrideSource: currentApp.overrideSource,
    );
    App fetchedApp = await sourceProvider.getApp(
      source,
      currentApp.url,
      currentApp.additionalSettings,
      currentApp: currentApp,
    );
    if (await _minAgeHoldsReleaseBack(currentApp, fetchedApp)) {
      // Hold the update back until the release reaches the minimum update age
      // (supply-chain delay, upstream #3004/#3303). Before the size probe, so
      // a held-back release costs no extra request.
      fetchedApp = applyMinAgeSuppression(currentApp, fetchedApp);
    }
    // After the suppression (see [recordLatestVersionChange]). A successful
    // check ends a run of failed ones (D8).
    fetchedApp = recordLatestVersionChange(
      currentApp,
      fetchedApp.copyWith(consecutiveFailedChecks: 0),
    );
    fetchedApp = await _fillDownloadSizeIfUpdatePending(
      source,
      currentApp,
      fetchedApp,
    );
    return (requestedApp: currentApp, fetchedApp: fetchedApp);
  }

  /// Whether the app's minimum update age holds [fetchedApp]'s release back:
  /// it is younger than that age, or the sources' lookback (the newest release
  /// old enough) went below the installed version, which the Downgrade action
  /// would then offer until the newer release ages. Never when nothing new was
  /// fetched, or when the app has no matching release now: there is no current
  /// release to fall back to.
  Future<bool> _minAgeHoldsReleaseBack(App currentApp, App fetchedApp) async {
    final bool sameVersionAssetRebuild =
        fetchedApp.latestVersion == currentApp.latestVersion &&
        effectiveTreatNewAssetSameVersionAsUpdate(
          currentApp.additionalSettings,
        ) &&
        !samePreferredAssetAs(currentApp, fetchedApp) &&
        versionDecisionForApp(fetchedApp).reason == 'rebuiltAsset';
    if (fetchedApp.latestVersion == currentApp.latestVersion &&
        !sameVersionAssetRebuild) {
      return false;
    }
    if (appHasNoMatchingRelease(currentApp)) return false;
    final int minAgeDays = await effectiveMinUpdateAgeDays(
      currentApp.additionalSettings,
      settingsProvider: settingsProvider,
    );
    if (minAgeDays <= 0) return false;
    final DateTime? candidateReleaseDate = sameVersionAssetRebuild
        ? (DateTime.tryParse(selectedSourceAssetUploadedAt(fetchedApp) ?? '') ??
              fetchedApp.releaseDate)
        : fetchedApp.releaseDate;
    if (isReleaseTooYoung(candidateReleaseDate, minAgeDays)) return true;
    return versionDecisionForApp(fetchedApp).relation ==
            VersionRelation.newer &&
        versionDecisionForApp(currentApp).relation != VersionRelation.newer;
  }

  /// For sources that don't publish an APK size in their metadata (GitLab,
  /// SourceForge, SourceHut, direct-APK links, HTML), probe the preferred APK's
  /// Content-Length so the update button can still show a size — but ONLY when
  /// an update is actually pending. GitHub/stores/F-Droid already fill
  /// [APKDetails.apkSizeBytes], and getApp carries a known size across
  /// same-version checks, so this adds at most one request per new release and
  /// never fires for up-to-date or track-only apps.
  Future<App> _fillDownloadSizeIfUpdatePending(
    AppSource source,
    App currentApp,
    App fetchedApp,
  ) async {
    if (fetchedApp.apkSizeBytes != null) return fetchedApp;
    if (currentApp.settings.getBool('trackOnly')) return fetchedApp;
    // Only when there's something to download. Raw string inequality here probed
    // a Content-Length on every check for versions that merely reformat, and for
    // releases the user already skipped.
    if (!appUpdateIsUserVisible(
      fetchedApp,
      includeVersionOrderUncertain: true,
    )) {
      return fetchedApp;
    }
    if (fetchedApp.apkUrls.isEmpty) return fetchedApp;
    final int idx =
        (fetchedApp.preferredApkIndex >= 0 &&
            fetchedApp.preferredApkIndex < fetchedApp.apkUrls.length)
        ? fetchedApp.preferredApkIndex
        : 0;
    // A split set (base plus splits from separate URLs, upstream #3298) is
    // the sum of its parts; one part of unknown size leaves the total unknown.
    final List<String> urls = splitMultiApkUrl(fetchedApp.apkUrls[idx].value);
    if (urls.isEmpty) return fetchedApp;
    try {
      int totalSize = 0;
      for (final String url in urls) {
        // Resolve the real download URL first: sources like GitLab and Uptodown
        // rewrite the asset URL in assetUrlPrefetchModifier, so probing the
        // unresolved URL returns a wrong or missing Content-Length. The install
        // path already resolves before downloading; do the same here. (#3104)
        final String resolvedUrl = await source.assetUrlPrefetchModifier(
          url,
          currentApp.url,
          currentApp.additionalSettings,
        );
        if (resolvedUrl.isEmpty) return fetchedApp;
        final Map<String, String>? headers = await source.getRequestHeaders(
          currentApp.additionalSettings,
          resolvedUrl,
          forAPKDownload: true,
        );
        final int? size = await getDownloadSize(
          resolvedUrl,
          headers: headers,
          allowInsecure: currentApp.settings.getBool('allowInsecure'),
          allowInsecureRedirects: source.allowInsecureRedirects,
          certificatePinning: settingsProvider.enableCertificatePinning,
        );
        if (size == null || size <= 0) return fetchedApp;
        totalSize += size;
      }
      return fetchedApp.copyWith(apkSizeBytes: totalSize);
    } catch (_) {
      // Best-effort: leave the size unknown on any failure.
    }
    return fetchedApp;
  }

  Future<App?> fetchUpdate(String appId) async {
    return SourceRequestSession.run(() => _fetchUpdateInSession(appId));
  }

  Future<App?> _fetchUpdateInSession(String appId) async {
    final _FetchedAppUpdate? update = await _fetchUpdateSnapshot(appId);
    if (update == null) return null;
    return mergeFetchedUpdateWithLiveState(
      requestedApp: update.requestedApp,
      liveApp: apps[appId]?.app,
      fetchedApp: update.fetchedApp,
    );
  }

  Future<App?> checkUpdate(String appId) async {
    return SourceRequestSession.run(() => _checkUpdateInSession(appId));
  }

  Future<App?> _checkUpdateInSession(String appId) async {
    final _FetchedAppUpdate? update;
    try {
      update = await _fetchUpdateSnapshot(appId);
    } catch (error) {
      if (sourceAnsweredWithoutUpdate(error)) {
        final App? app = apps[appId]?.app;
        if (app != null) {
          await saveApps([
            appAfterAnswerWithoutUpdate(app, error, DateTime.now()),
          ], updateInstalledInfo: false);
        }
      }
      rethrow;
    }
    if (update == null) return null;
    final App? mergedApp = mergeFetchedUpdateWithLiveState(
      requestedApp: update.requestedApp,
      liveApp: apps[appId]?.app,
      fetchedApp: update.fetchedApp,
    );
    if (mergedApp == null) return null;
    await saveApps([mergedApp]);
    return mergedApp.latestVersion != update.requestedApp.latestVersion
        ? mergedApp
        : null;
  }

  /// Moves [appId] to [storeName] using [candidateUrl] when known, refreshes
  /// metadata from the destination source, and persists only after a successful
  /// fetch. Returns null when the app is missing or a concurrent edit wins.
  Future<App?> swapTrackedSource({
    required String appId,
    required String storeName,
    String? candidateUrl,
  }) {
    return SourceRequestSession.run(
      () => _swapTrackedSourceInSession(
        appId: appId,
        storeName: storeName,
        candidateUrl: candidateUrl,
      ),
    );
  }

  Future<App?> _swapTrackedSourceInSession({
    required String appId,
    required String storeName,
    String? candidateUrl,
  }) async {
    if (!swappableAlternateStoreNames.contains(storeName)) {
      throw ObtainiumError(tr('swapTrackedSourceUnsupportedStore'));
    }
    final AppInMemory? entry = apps[appId];
    if (entry == null) {
      return null;
    }
    if (entry.downloadProgress != null) {
      throw ObtainiumError(tr('unexpectedError'));
    }
    final App currentApp = entry.app;
    // [appId] identifies the listing being swapped, which is not the Android
    // package ID once a package is tracked from more than one store. The
    // store-availability cache is keyed by package, so it needs this.
    final String packageId = currentApp.id;
    final String originalUrl = currentApp.url;
    final String? originalOverrideSource = currentApp.overrideSource;
    final SourceProvider sourceProvider = SourceProvider();
    final AppSource previousSource = sourceProvider.getSource(
      currentApp.url,
      overrideSource: currentApp.overrideSource,
    );
    if (previousSource.sourceIdentifier == 'GitHub' ||
        isSwappableGitHubRepoUrl(originalUrl)) {
      await preserveAlternateGitHubSourceInCache(
        packageId: packageId,
        githubUrl: previousSource.standardizeUrl(originalUrl),
      );
    }
    final String? resolvedUrl = await resolveSwappableStoreListingUrl(
      storeName: storeName,
      packageId: packageId,
      candidateUrl: candidateUrl,
    );
    if (resolvedUrl == null || resolvedUrl.isEmpty) {
      throw NoAPKError()..url = candidateUrl ?? storeName;
    }
    final AppSource destinationSource = sourceProvider.getSource(resolvedUrl);
    final String standardizedUrl = destinationSource.standardizeUrl(
      resolvedUrl,
    );
    final App requestedApp = prepareAppForTrackedSourceSwap(
      app: currentApp,
      previousSource: previousSource,
      destinationSource: destinationSource,
      standardizedDestinationUrl: standardizedUrl,
    );
    // Swapping stores must obey the same rule as adding an app: one listing per
    // package per store. Without this, swapping a package's GitHub listing onto
    // F-Droid while it is already tracked from F-Droid leaves it tracked twice
    // from the same store. Checked before the fetch so it costs no request.
    if (sameStoreListingIn(apps, requestedApp, ignoreKey: entry.listingKey) !=
        null) {
      throw ObtainiumError(tr('appAlreadyAdded'));
    }
    App fetchedApp = await sourceProvider.getApp(
      destinationSource,
      standardizedUrl,
      requestedApp.additionalSettings,
      currentApp: requestedApp,
    );
    fetchedApp = recordLatestVersionChange(
      requestedApp,
      fetchedApp.copyWith(consecutiveFailedChecks: 0),
    );
    fetchedApp = await _fillDownloadSizeIfUpdatePending(
      destinationSource,
      requestedApp,
      fetchedApp,
    );
    final App? mergedApp = mergeTrackedSourceSwap(
      originalUrl: originalUrl,
      originalOverrideSource: originalOverrideSource,
      liveApp: apps[appId]?.app,
      requestedApp: requestedApp,
      fetchedApp: fetchedApp,
    );
    if (mergedApp == null) {
      return null;
    }
    // saveApps re-resolves the store from the app's new URL, so the listing
    // already reports the destination store here.
    await saveApps([mergedApp]);
    return mergedApp;
  }

  /// Returns app IDs sorted by last update check time, oldest first.
  /// When [forceAll] is false, only includes apps whose per-app lastUpdateCheck
  /// is older than the configured update interval (or null — never checked).
  /// When [forceAll] is true, includes all apps regardless of interval.
  List<String> getAppsSortedByUpdateCheckTime({
    bool onlyCheckInstalledOrTrackOnlyApps = false,
    bool forceAll = false,
  }) {
    final DateTime now = DateTime.now();
    final minAge = now.subtract(
      Duration(minutes: settingsProvider.updateInterval),
    );
    final Map<String, BgRateLimitBackoff> rateLimitBackoff = forceAll
        ? const <String, BgRateLimitBackoff>{}
        : settingsProvider.bgRateLimitBackoff;
    final List<String> appIds = apps.values
        .where((app) => !app.app.settings.getBool('onDemandOnly'))
        // Paused until the user resolves the rename (see
        // [_fetchUpdateSnapshot]): a check would skip it, and its old
        // lastUpdateCheck would keep it "due" on every wake-up.
        .where((app) => !app.app.hasPendingRepoRename)
        .where(
          (app) =>
              forceAll ||
              app.app.lastUpdateCheck == null ||
              app.app.lastUpdateCheck!.isBefore(minAge),
        )
        .where((app) {
          if (forceAll) return true;
          final BgRateLimitBackoff? backoff =
              rateLimitBackoff[app.app.listingKey];
          return backoff == null || !backoff.until.isAfter(now);
        })
        .where((app) {
          if (!onlyCheckInstalledOrTrackOnlyApps) {
            return true;
          } else {
            return app.app.installedVersion != null ||
                app.app.settings.getBool('trackOnly');
          }
        })
        .map((e) => e.listingKey)
        .toList();
    appIds.sort(
      (a, b) =>
          (apps[a]!.app.lastUpdateCheck ??
                  DateTime.fromMicrosecondsSinceEpoch(0))
              .compareTo(
                apps[b]!.app.lastUpdateCheck ??
                    DateTime.fromMicrosecondsSinceEpoch(0),
              ),
    );
    return appIds;
  }

  /// Earliest moment any tracked app becomes due for a check, or null when
  /// something is due already (or checking is disabled). Applies the same
  /// eligibility filters as [getAppsSortedByUpdateCheckTime], so a background
  /// wake-up can trust it to decide whether loading the app records is worth
  /// it at all.
  DateTime? earliestNextUpdateCheckDue() {
    final int intervalMinutes = settingsProvider.updateInterval;
    if (intervalMinutes <= 0) return null;
    final Duration interval = Duration(minutes: intervalMinutes);
    final DateTime now = DateTime.now();
    final Map<String, BgRateLimitBackoff> rateLimitBackoff =
        settingsProvider.bgRateLimitBackoff;
    DateTime? earliest;
    for (final listing in apps.values) {
      final App app = listing.app;
      if (app.settings.getBool('onDemandOnly')) continue;
      // Checks skip it until the rename is resolved, so its past due time
      // would make every wake-up load in full (#317).
      if (app.hasPendingRepoRename) continue;
      if (settingsProvider.onlyCheckInstalledOrTrackOnlyApps &&
          app.installedVersion == null &&
          !app.settings.getBool('trackOnly')) {
        continue;
      }
      final BgRateLimitBackoff? backoff = rateLimitBackoff[app.listingKey];
      final DateTime? backoffUntil =
          backoff != null && backoff.until.isAfter(now) ? backoff.until : null;
      final DateTime? checked = app.lastUpdateCheck;
      // Never checked means due now unless currently waiting out a rate limit.
      if (checked == null) {
        if (backoffUntil == null) return null;
        if (earliest == null || backoffUntil.isBefore(earliest)) {
          earliest = backoffUntil;
        }
        continue;
      }
      DateTime due = checked.add(interval);
      if (backoffUntil != null && backoffUntil.isAfter(due)) {
        due = backoffUntil;
      }
      if (earliest == null || due.isBefore(earliest)) earliest = due;
    }
    return earliest;
  }

  /// Runs update checks and returns the apps whose source [App.latestVersion]
  /// CHANGED during this run.
  ///
  /// That is deliberately not the same as "these apps have an update available":
  /// a version-string reformat, a re-tagged release or a source downgrade all
  /// change the string without putting the device behind. Callers that surface
  /// this to the user (notifications) or act on it (background install) must
  /// filter with [appUpdateIsUserVisible] so they agree with the app list.
  ///
  /// [retriedIds] are checked again by a background retry after failing
  /// earlier in the same background run, so a failure of theirs isn't
  /// counted toward update health's failed checks a second time.
  ///
  /// [onProgress] gets the checked and total app counts, at most every 250 ms.
  Future<List<App>> checkUpdates({
    bool throwErrorsForRetry = false,
    List<String>? specificIds,
    bool forceAll = false,
    SettingsProvider? sp,
    Set<String> retriedIds = const {},
    void Function(int completed, int total)? onProgress,
  }) {
    return SourceRequestSession.run(
      () => _checkUpdatesInSession(
        throwErrorsForRetry: throwErrorsForRetry,
        specificIds: specificIds,
        forceAll: forceAll,
        sp: sp,
        retriedIds: retriedIds,
        onProgress: onProgress,
      ),
    );
  }

  /// [checkUpdates] for a check the user started on screen (pull-to-refresh,
  /// check on start, obtainium://refresh). A foreground service keeps the
  /// process running so the check finishes if the user leaves the app (#360);
  /// see [runUpdateCheckKeptAlive].
  ///
  /// Background checks don't use this: they already run as WorkManager work
  /// or under the useFGService foreground task.
  Future<List<App>> checkUpdatesInForeground({
    List<String>? specificIds,
    bool forceAll = false,
  }) async {
    if (!refreshProgress.isActive) {
      refreshProgress = const ProgressStarting();
    }
    try {
      return await runUpdateCheckKeptAlive(
        (void Function(int completed, int total)? onProgress) => checkUpdates(
          specificIds: specificIds,
          forceAll: forceAll,
          onProgress: onProgress,
        ),
        // Batches never overlap, so while this one reports progress the token
        // is its own (see [_checkUpdatesInSession]).
        isCancelled: () => updateCheckCancellation?.isCancelled ?? false,
      );
    } catch (_) {
      // A failure before the batch started leaves no batch to finish it.
      if (updateCheckCompleter == null && refreshProgress is ProgressStarting) {
        refreshProgress = const ProgressFinished();
      }
      rethrow;
    }
  }

  Future<List<App>> _checkUpdatesInSession({
    bool throwErrorsForRetry = false,
    List<String>? specificIds,
    bool forceAll = false,
    SettingsProvider? sp,
    Set<String> retriedIds = const {},
    void Function(int completed, int total)? onProgress,
  }) async {
    final SettingsProvider settingsProvider = sp ?? this.settingsProvider;
    // A check already running may cover a different scope than this caller
    // asked for (a folder or on-demand refresh during the startup or background
    // check), so wait for it to finish and then run this one, instead of
    // returning the other check's result (upstream 5bd8be8a).
    while (updateCheckCompleter != null) {
      final Completer<List<App>> runningCheck = updateCheckCompleter!;
      await runningCheck.future.catchError((_) => <App>[]);
    }
    final completer = updateCheckCompleter = Completer<List<App>>();
    // This batch's own token (upstream #698): a Stop cancels only the check
    // running now, and one queued behind it then starts with a fresh token.
    final CancellationToken cancellation = updateCheckCancellation =
        CancellationToken();
    var completed = 0;
    var total = 0;
    DateTime lastProgressNotification = DateTime.fromMillisecondsSinceEpoch(0);
    updateCheckBatch++;
    refreshProgress = const ProgressStarting();
    void reportProgress({bool force = false}) {
      final DateTime now = DateTime.now();
      if (force ||
          now.difference(lastProgressNotification) >=
              const Duration(milliseconds: 250)) {
        lastProgressNotification = now;
        refreshProgress = ProgressRunning(completed: completed, total: total);
        onProgress?.call(completed, total);
      }
    }

    try {
      final List<App> updates = [];
      final MultiAppMultiError errors = MultiAppMultiError();
      List<String> appIds;
      if (specificIds != null) {
        // Keep only IDs that resolve to exactly one listing, so an ambiguous
        // package ID (tracked from two stores) can't null-crash below.
        appIds = specificIds.where((id) => apps[id] != null).toSet().toList();
        if (settingsProvider.onlyCheckInstalledOrTrackOnlyApps) {
          appIds.removeWhere((id) {
            final App app = apps[id]!.app;
            return app.installedVersion == null &&
                !app.settings.getBool('trackOnly');
          });
        }
        appIds.sort(
          (a, b) =>
              (apps[a]!.app.lastUpdateCheck ??
                      DateTime.fromMicrosecondsSinceEpoch(0))
                  .compareTo(
                    apps[b]!.app.lastUpdateCheck ??
                        DateTime.fromMicrosecondsSinceEpoch(0),
                  ),
        );
      } else {
        appIds = getAppsSortedByUpdateCheckTime(
          onlyCheckInstalledOrTrackOnlyApps:
              settingsProvider.onlyCheckInstalledOrTrackOnlyApps,
          forceAll: forceAll,
        );
      }
      total = appIds.length;
      refreshProgress = ProgressRunning(completed: 0, total: total);
      final List<_FetchedAppUpdate> pendingResults = [];
      // Checked, but the source had nothing usable (see
      // sourceAnsweredWithoutUpdate), keyed to that answer. Saved with the
      // next flush, the same as a found release.
      final Map<String, Object> pendingAnswered = {};
      // Failed in a way a retry won't fix (see checkFailureIsPersistent), keyed
      // to that failure: only their check time and failed-check count are
      // saved, with the next flush.
      final Map<String, Object> pendingPersistentFailures = {};
      // Update health counts only the failures a retry won't fix (D8), and
      // only in these save paths: D10 leaves transient failures unsaved.
      bool countsAsFailedCheck(String appId, Object error) =>
          !retriedIds.contains(appId) && shouldCountFailedCheck(error);
      DateTime lastSaveTime = DateTime.now();
      bool saveInProgress = false;
      const Duration saveInterval = Duration(seconds: 3);
      int nextIndex = 0;
      final int workerCount = min(
        total,
        await maxParallelUpdateChecksForDevice(),
      );

      Future<_FetchedAppUpdate?> fetchUpdateWithHandshakeRetry(
        String appId,
      ) async {
        try {
          return await _fetchUpdateSnapshot(appId);
        } on HandshakeException {
          // Concurrent TLS handshakes to the same host can fail on certain
          // devices or networks. Keep retries inside the bounded worker so
          // they cannot bypass the device-tuned concurrency limit.
          const int maxRetries = 2;
          final Random random = Random();
          for (int attempt = 0; attempt < maxRetries; attempt++) {
            await Future.delayed(
              Duration(milliseconds: 250 + random.nextInt(501)),
            );
            try {
              return await _fetchUpdateSnapshot(appId);
            } on HandshakeException {
              if (attempt == maxRetries - 1) rethrow;
            }
          }
          return null;
        }
      }

      Future<void> flushFetchedResults({bool force = false}) async {
        if (saveInProgress ||
            (pendingResults.isEmpty &&
                pendingAnswered.isEmpty &&
                pendingPersistentFailures.isEmpty)) {
          return;
        }
        final DateTime now = DateTime.now();
        if (!force && now.difference(lastSaveTime) < saveInterval) return;

        saveInProgress = true;
        final List<_FetchedAppUpdate> batch = List.from(pendingResults);
        pendingResults.clear();
        final Map<String, Object> answered = Map.from(pendingAnswered);
        pendingAnswered.clear();
        final Map<String, Object> failed = Map.from(pendingPersistentFailures);
        pendingPersistentFailures.clear();
        try {
          final List<App> failedCheckTimes = [
            for (final MapEntry<String, Object> failure in failed.entries)
              if (apps[failure.key]?.app case final App liveApp)
                liveApp.copyWith(
                  lastUpdateCheck: now,
                  consecutiveFailedChecks:
                      countsAsFailedCheck(failure.key, failure.value)
                      ? liveApp.consecutiveFailedChecks + 1
                      : liveApp.consecutiveFailedChecks,
                ),
          ];
          if (failedCheckTimes.isNotEmpty) {
            // Only the check time and the failure count move; nothing about
            // the install changed.
            await saveApps(
              failedCheckTimes,
              attemptToCorrectInstallStatus: false,
              updateInstalledInfo: false,
            );
          }
          final List<App> fetched = [];
          answered.forEach((String appId, Object error) {
            final App? liveApp = apps[appId]?.app;
            if (liveApp != null) {
              fetched.add(
                appAfterAnswerWithoutUpdate(
                  liveApp,
                  error,
                  now,
                  countFailedCheck: !retriedIds.contains(appId),
                ),
              );
            }
          });
          for (final _FetchedAppUpdate result in batch) {
            final App? mergedApp = mergeFetchedUpdateWithLiveState(
              requestedApp: result.requestedApp,
              liveApp: apps[result.requestedApp.listingKey]?.app,
              fetchedApp: result.fetchedApp,
            );
            if (mergedApp == null) continue;
            fetched.add(mergedApp);
            if (mergedApp.latestVersion != result.requestedApp.latestVersion) {
              updates.add(mergedApp);
            }
          }
          if (fetched.isNotEmpty) {
            // Reuse cached install info: this flush runs every few seconds for
            // the whole update check, and a refresh here costs a device-wide
            // package enumeration per flush (also in the background isolate).
            // Install state is refreshed by loadApps on launch and on every
            // foreground resume, which is where external installs get picked up.
            await saveApps(fetched, updateInstalledInfo: false);
          }
        } finally {
          lastSaveTime = DateTime.now();
          saveInProgress = false;
        }
      }

      Future<void> runWorker() async {
        // After a Stop the apps already being fetched finish and are saved;
        // the rest keep their lastUpdateCheck, so the next check takes them.
        while (nextIndex < total && !cancellation.isCancelled) {
          final String appId = appIds[nextIndex++];
          try {
            final _FetchedAppUpdate? update =
                await fetchUpdateWithHandshakeRetry(appId);
            if (update != null) {
              pendingResults.add(update);
            }
          } catch (e) {
            if ((e is RateLimitError ||
                    e is SocketException ||
                    e is HandshakeException) &&
                throwErrorsForRetry) {
              rethrow;
            }
            if (e is RepositoryRenamedError) {
              await updatePendingRepoRename(appId, e.newUrl);
            } else {
              errors.add(appId, e, appName: apps[appId]?.name);
              if (sourceAnsweredWithoutUpdate(e)) {
                pendingAnswered[appId] = e;
              } else if (checkFailureIsPersistent(e)) {
                pendingPersistentFailures[appId] = e;
              }
            }
          } finally {
            completed++;
            reportProgress();
          }
          await flushFetchedResults();
        }
      }

      await Future.wait(List.generate(workerCount, (_) => runWorker()));
      reportProgress(force: true);
      await flushFetchedResults(force: true);
      if (errors.idsByErrorString.isNotEmpty) {
        final ex = CheckUpdatesException(updates, errors);
        completer.completeError(ex);
        throw ex;
      }
      completer.complete(updates);
      return updates;
    } catch (e) {
      if (!completer.isCompleted) {
        completer.completeError(e);
      }
      rethrow;
    } finally {
      updateCheckCompleter = null;
      // A Stop that lands after this (a late tap on a notification that is
      // going away) has nothing to cancel; a queued check sets its own token.
      updateCheckCancellation = null;
      finishPendingAutoExport();
      refreshProgress = const ProgressFinished();
    }
  }

  /// Returns app ids with an installable or attention-needed update.
  ///
  /// When [includeVersionOrderUncertain] is false (default), only
  /// [appHasActionableUpdate] counts for installed apps so "update all" and
  /// background install do not treat ambiguous ordering as a known
  /// behind-latest case. When true, [versionOrderUncertainUpdate] apps are
  /// included too (e.g. the tab badge).
  List<String> findExistingUpdates({
    bool installedOnly = false,
    bool nonInstalledOnly = false,
    bool excludeOnDemandOnly = false,
    bool includeVersionOrderUncertain = false,
  }) {
    if (installedOnly && nonInstalledOnly) {
      return [];
    }
    final List<String> updateAppIds = [];
    for (final appInMemory in apps.values) {
      final app = appInMemory.app;
      if (excludeOnDemandOnly && app.settings.getBool('onDemandOnly')) {
        continue;
      }
      final installed = app.installedVersion;

      if (installed == null) {
        if (!(nonInstalledOnly || !installedOnly)) continue;
        // Never installed → always installable.
        updateAppIds.add(appInMemory.listingKey);
      } else {
        if (!(installedOnly || !nonInstalledOnly)) continue;
        if (appHasActionableUpdate(app) ||
            (includeVersionOrderUncertain &&
                versionOrderUncertainUpdate(app))) {
          updateAppIds.add(appInMemory.listingKey);
        }
      }
    }
    return updateAppIds;
  }

  /// After a successful foreground check, cancels the background task's
  /// update notifications that nothing pending is left for (upstream #3415):
  /// tapping one opened ObtainX to an app already up to date. ObtainX posts
  /// installable and track-only updates separately, so each is judged by its
  /// own apps. The pending set matches what the background task notifies:
  /// installed apps, uncertain version order included, on-demand-only apps
  /// excluded.
  Future<void> clearStaleUpdateNotifications(
    NotificationsProvider notificationsProvider,
  ) async {
    final List<String> pending = findExistingUpdates(
      installedOnly: true,
      excludeOnDemandOnly: true,
      includeVersionOrderUncertain: true,
    );
    bool isTrackOnly(String listingKey) =>
        apps[listingKey]?.app.settings.getBool('trackOnly') ?? false;
    await clearStaleUpdateNotification(
      notificationsProvider,
      pending.where((String key) => !isTrackOnly(key)).toList(),
    );
    await clearStaleUpdateNotification(
      notificationsProvider,
      pending.where(isTrackOnly).toList(),
      id: trackOnlyUpdateNotificationId,
    );
  }

  /// Device-tuned upper bound on how many update checks run in parallel. Low-RAM
  /// devices fan out less to avoid thrashing; capable devices keep the default.
  Future<int> maxParallelUpdateChecksForDevice() async {
    try {
      final androidInfo = await DeviceInfoPlugin().androidInfo;
      if (androidInfo.isLowRamDevice ||
          (androidInfo.physicalRamSize > 0 &&
              androidInfo.physicalRamSize <= _lowEndRamThresholdMb)) {
        return _lowEndDeviceParallelUpdateChecks;
      }
      if (androidInfo.physicalRamSize > 0 &&
          androidInfo.physicalRamSize <= _modestRamThresholdMb) {
        return _modestDeviceParallelUpdateChecks;
      }
    } catch (_) {
      // If device info is unavailable, prefer speed and keep the bounded
      // default rather than silently falling back to the slowest path.
    }
    return _defaultParallelUpdateChecks;
  }

  void _pruneStaleDetailPageAutoCheckStarts(DateTime now, Duration cooldown) {
    lastDetailPageAutoCheckStartedAt.removeWhere(
      (String appId, DateTime startedAt) =>
          !detailPageAutoChecksInFlight.contains(appId) &&
          now.difference(startedAt) >= cooldown,
    );
  }

  /// Reserves an auto-check slot for the detail page of [appId], returning true
  /// only when a check should actually start now (not recently run/started and
  /// not already in flight).
  bool tryBeginDetailPageAutoCheck({
    required String appId,
    required DateTime now,
    required Duration cooldown,
    required DateTime? lastUpdateCheckAt,
  }) {
    _pruneStaleDetailPageAutoCheckStarts(now, cooldown);
    final DateTime? lastStartedAt = lastDetailPageAutoCheckStartedAt[appId];
    final bool recentlyCompleted =
        lastUpdateCheckAt != null &&
        now.difference(lastUpdateCheckAt) < cooldown;
    final bool recentlyStarted =
        lastStartedAt != null && now.difference(lastStartedAt) < cooldown;
    if (recentlyCompleted ||
        recentlyStarted ||
        detailPageAutoChecksInFlight.contains(appId)) {
      return false;
    }
    detailPageAutoChecksInFlight.add(appId);
    lastDetailPageAutoCheckStartedAt[appId] = now;
    return true;
  }

  void finishDetailPageAutoCheck(String appId) {
    detailPageAutoChecksInFlight.remove(appId);
  }
}
