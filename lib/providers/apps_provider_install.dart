import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:android_intent_plus/android_intent.dart';
import 'package:android_intent_plus/flag.dart';
import 'package:android_package_manager/android_package_manager.dart';
import 'package:collection/collection.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart' show kDebugMode, visibleForTesting;
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_archive/flutter_archive.dart';
import 'package:flutter_fgbg/flutter_fgbg.dart';
import 'package:obtainium/app_sources/codeberg.dart';
import 'package:obtainium/app_sources/fdroid.dart';
import 'package:obtainium/app_sources/fdroidrepo.dart';
import 'package:obtainium/app_sources/github.dart';
import 'package:obtainium/app_sources/izzyondroid.dart';
import 'package:obtainium/components/app_detail_widgets.dart';
import 'package:obtainium/components/liquid_glass_surface.dart'
    show AppAlertDialog, showAppDialog;
import 'package:obtainium/core/logging/app_logger.dart';
import 'package:obtainium/custom_errors.dart';
import 'package:obtainium/installers/dhizuku_installer.dart';
import 'package:obtainium/installers/external_installer.dart';
import 'package:obtainium/installers/install_utils.dart';
import 'package:obtainium/installers/installer.dart';
import 'package:obtainium/installers/root_installer.dart';
import 'package:obtainium/installers/shizuku_installer.dart';
import 'package:obtainium/installers/stock_installer.dart';
import 'package:obtainium/main.dart';
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/providers/installer_provider.dart';
import 'package:obtainium/providers/logs_provider.dart';
import 'package:obtainium/providers/notifications_provider.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:obtainium/providers/update_history_provider.dart';
import 'package:obtainium/providers/virustotal_provider.dart';
import 'package:obtainium/services/app_check_store.dart';
import 'package:obtainium/services/app_update_coordinator.dart';
import 'package:obtainium/services/artifact_file_work.dart';
import 'package:obtainium/theme/app_dialog_theme.dart';
import 'package:obtainium/utils/app_id_utils.dart';
import 'package:obtainium/utils/signing_cert_utils.dart';
import 'package:obtainium/widgets/app_toast.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_storage/shared_storage.dart' as saf;

// NOTE: This provider extension is intentionally UX-coupled. Interactive calls
// use the app-level navigator for dialogs and receive an explicit interaction
// flag internally, so an async operation never retains a page BuildContext.

// Named constants for magic numbers and hardcoded values
const int _androidApiLevelR = 30;
// downloadProgress sentinels for the busy states the UI renders instead of a
// percentage: -1 "Installing", -2 "Scanning with VirusTotal", -3 "Flagged"
// (AppPage's download control reads all three; the list tile reads -1/-2).
const double _installingProgressSentinel = -1;
const double _scanningProgressSentinel = -2;
const double _flaggedProgressSentinel = -3;
// -4 "Installing", but for a third-party installer that accepted the APK without
// reporting a result. Rendered exactly like -1; kept distinct because it must not
// count as work in flight (see [AppsProviderInstall.areDownloadsRunning]).
const double _awaitingThirdPartyInstallSentinel = -4;
// How long that indicator survives without a confirming package broadcast. Purely
// cosmetic - the install is confirmed independently and never waits on this - so
// it only stops a dismissed installer from leaving the row spinning forever.
const Duration _awaitingThirdPartyInstallTimeout = Duration(seconds: 60);
const int _downloadCompleteProgress = 100;
const int _remainingStepsProgress = 90;

// A silent background install can't report completion synchronously — the
// platform install API's result never arrives while backgrounded (#896). The
// session still commits, so we poll (via waitForPackageInstall) for a short
// window to confirm the install actually landed.
const int _bgInstallConfirmAttempts = 20; // 20 × 500ms = 10 seconds

/// The #3255 install-confirmation race: poll for the package for about five
/// minutes, and give up on the install result after ten.
const int _installConfirmPollAttempts = 300;
const Duration _installConfirmTimeout = Duration(minutes: 10);

/// Whether installing [app] needs the user to pick one of its APKs, which
/// rules out a silent (background) install.
///
/// The arch filter keeps universal APKs next to the device's ABI build (D12 C,
/// upstream #3349). With only universal alternatives there is no real choice:
/// [AppsProviderInstall.confirmAppFileUrl] takes the ABI build without asking,
/// so those apps stay silently installable, as they were when the filter kept
/// only the ABI build.
bool needsManualApkChoice(App app) {
  if (app.apkUrls.length <= 1) return false;
  return !(app.settings.getBool('autoApkFilterByArch') &&
      ApkFilterService.onlyUniversalAlternatives(app.apkUrls));
}

@visibleForTesting
bool isCleartextDownloadUrl(String url) {
  return Uri.tryParse(url)?.scheme.toLowerCase() == 'http';
}

/// Whether a download refused with 401 is retried once without the token.
/// Codeberg and Forgejo too: their requests go through the GitHub source's
/// code, token handling included (D15).
@visibleForTesting
bool shouldRetryGitHubDownloadWithoutAuthorization({
  required AppSource source,
  required Map<String, String>? headers,
  required Object error,
}) {
  if ((source is! GitHub && source is! Codeberg) ||
      headers?[HttpHeaders.authorizationHeader]?.isNotEmpty != true ||
      error is! ObtainiumError) {
    return false;
  }
  return error.data['statusCode'] == HttpStatus.unauthorized;
}

/// Moves one downloaded part of a split set into [setDir] and returns the APKs
/// it added, a `base.apk` first. A plain APK moves as it is. Any other part is
/// a container (RuStore serves every part as a .zip, #3298): [unzip] extracts
/// it beside the set, and its APKs move in under the part's own name, so two
/// parts holding same-named files can't overwrite each other.
@visibleForTesting
Future<List<File>> addSplitSetPart(
  File part,
  Directory setDir, {
  required Future<void> Function(String zipPath, String destinationPath) unzip,
}) async {
  final String partName = part.uri.pathSegments.last;
  if (partName.toLowerCase().endsWith('.apk')) {
    return [part.renameSync('${setDir.path}/$partName')];
  }
  final Directory extracted = Directory('${part.path}-parts');
  try {
    if (extracted.existsSync()) extracted.deleteSync(recursive: true);
    await unzip(part.path, extracted.path);
    int baseFirst(File file) =>
        file.uri.pathSegments.last.toLowerCase() == 'base.apk' ? 0 : 1;
    final List<File> apks =
        extracted
            .listSync(recursive: true, followLinks: false)
            .whereType<File>()
            .where((File file) => file.path.toLowerCase().endsWith('.apk'))
            .toList()
          ..sort(
            (File a, File b) => baseFirst(a) == baseFirst(b)
                ? a.path.compareTo(b.path)
                : baseFirst(a) - baseFirst(b),
          );
    if (apks.isEmpty) throw NoAPKError();
    final int extensionStart = partName.lastIndexOf('.');
    final String stem = extensionStart > 0
        ? partName.substring(0, extensionStart)
        : partName;
    return [
      for (var i = 0; i < apks.length; i++)
        apks[i].renameSync(
          '${setDir.path}/$stem${apks.length == 1 ? '' : '.$i'}.apk',
        ),
    ];
  } finally {
    if (extracted.existsSync()) extracted.deleteSync(recursive: true);
    if (part.existsSync()) part.deleteSync();
  }
}

/// The installed [packageName]'s signer certificate hashes; empty when they
/// can't be read. Read here, fresh: loaded apps keep their package info
/// without signing certificates (the light read), so
/// [AppInMemory.certificateHashes] is empty for them.
@visibleForTesting
Future<Set<String>> installedSigningCertHashes(String packageName) async {
  final PackageInfo? info = await getInstalledInfo(
    packageName,
    light: false,
    printErr: false,
  );
  return certHashesFromSigningInfo(info?.signingInfo);
}

bool _isSelfUpdateListingKey(String listingKey) {
  final String packageId = listingKey.contains('|')
      ? listingKey.split('|').first
      : listingKey;
  return packageId == obtainiumId ||
      packageId == obtainiumTempId ||
      packageId == '$obtainiumId.fdroid' ||
      packageId == '$obtainiumId.debug';
}

/// Processes completed downloads one at a time, in the order they finish.
/// Entries selected by [deferUntilEnd] still download concurrently but are not
/// processed until every other entry has completed. This keeps app installs
/// serialized while avoiding a wait for the slowest download, and lets a
/// self-update remain last so it cannot terminate the rest of the batch.
@visibleForTesting
Future<void> processDownloadResultsAsReady<T>({
  required List<({String id, Future<T> result})> downloads,
  required bool Function(String id) deferUntilEnd,
  required Future<void> Function(T result) process,
}) async {
  Future<void> processChain = Future<void>.value();

  Future<void> processWhenReady(
    ({String id, Future<T> result}) download,
  ) async {
    final T result = await download.result;
    final Completer<void> processed = Completer<void>();
    processChain = processChain.then((_) async {
      try {
        await process(result);
        processed.complete();
      } catch (error, stackTrace) {
        processed.completeError(error, stackTrace);
      }
    });
    await processed.future;
  }

  final deferredDownloads = downloads.where(
    (download) => deferUntilEnd(download.id),
  );
  await Future.wait(
    downloads
        .where((download) => !deferUntilEnd(download.id))
        .map(processWhenReady),
  );
  for (final download in deferredDownloads) {
    await process(await download.result);
  }
}

// Outcome of the pre-install VirusTotal gate (see _handleMalwareScanResult).
enum _MalwareScanGateDecision { proceed, declined, retryScan }

class _InstallResult {
  final String id;
  final bool willBeSilent;
  final DownloadedApk? downloadedFile;
  final DownloadedDir? downloadedDir;
  const _InstallResult({
    required this.id,
    required this.willBeSilent,
    this.downloadedFile,
    this.downloadedDir,
  });
}

/// MANUAL TEST HOOK - flip to `true` to force every VirusTotal scan to resolve
/// as `flagged` (fake detail/report URL, no network call), so the flagged
/// dialog/skip/notification paths can be exercised without a real API key or a
/// real flagged APK. Gated on [kDebugMode] as a safety net. Revert to `false`.
const bool debugForceFlaggedMalwareScan = false;

// ── Build-verification enforcement (reproducible builds + GitHub attestation) ──
// Pure predicates/messages that decide whether an install must be blocked
// because the source did not meet an enabled verification requirement. The
// status constants, reproducibleBuildStatusFromBool() and
// reproducibleBuildStatusForEnforcement() live in source_provider.

bool reproducibleBuildVerificationApplies(AppSource source) {
  return source is FDroid || source is FDroidRepo || source is IzzyOnDroid;
}

bool reproducibleBuildEnforcementApplies(App app, AppSource source) {
  return app.additionalSettings['enforceReproducibleBuilds'] == true &&
      reproducibleBuildVerificationApplies(source);
}

bool reproducibleBuildEnforcementBlocksInstall(App app, AppSource source) {
  return reproducibleBuildEnforcementApplies(app, source) &&
      reproducibleBuildStatusForEnforcement(app) !=
          reproducibleBuildStatusVerified;
}

String reproducibleBuildEnforcedBlockedMessage() {
  return tr('reproducibleBuildEnforcedButBlocked');
}

bool githubAttestationEnforcementBlocksInstall(
  App app,
  AppSource source,
  SettingsProvider settingsProvider,
) {
  return source is GitHub &&
      source.shouldEnforceAttestations(
        app.additionalSettings,
        settingsProvider,
      ) &&
      app.latestAttestationStatus != githubAttestationStatusVerified;
}

String githubAttestationEnforcedBlockedMessage(String? attestationStatus) {
  return tr(
    attestationStatus == githubAttestationStatusUnsupported
        ? 'githubAttestationEnforcedButUnsupported'
        : 'githubAttestationEnforcedButFailed',
  );
}

bool buildVerificationEnforcementBlocksInstall(
  App app,
  AppSource source,
  SettingsProvider settingsProvider,
) {
  return reproducibleBuildEnforcementBlocksInstall(app, source) ||
      githubAttestationEnforcementBlocksInstall(app, source, settingsProvider);
}

String buildVerificationEnforcedBlockedMessage(
  App app,
  AppSource source,
  SettingsProvider settingsProvider,
) {
  if (reproducibleBuildEnforcementBlocksInstall(app, source)) {
    return reproducibleBuildEnforcedBlockedMessage();
  }
  return githubAttestationEnforcedBlockedMessage(app.latestAttestationStatus);
}

/// Sanitizes a proposed display name for a saved APK copy (SAF createFile).
String sanitizeApkSaveDisplayName(String raw) {
  final name = raw.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
  if (name.isEmpty) {
    return 'download.apk';
  }
  return name;
}

/// Same label as the release asset (e.g. GitHub attachment filename) when
/// possible, for the user-facing saved-APK copy.
String storeFacingDownloadDisplayNameForApp(
  App app, {
  InstallReleaseSnapshot? release,
}) {
  if (release != null) {
    app = app.copyWith(
      apkUrls: [MapEntry(release.assetName, release.assetUrl)],
      preferredApkIndex: 0,
    );
  }
  if (app.apkUrls.isEmpty) {
    return 'download.apk';
  }
  final int preferredIdx =
      app.preferredApkIndex >= 0 && app.preferredApkIndex < app.apkUrls.length
      ? app.preferredApkIndex
      : 0;
  String key = app.apkUrls[preferredIdx].key.trim();
  if (key.isEmpty) {
    try {
      final Uri uri = Uri.parse(app.apkUrls[preferredIdx].value);
      if (uri.pathSegments.isNotEmpty) {
        key = uri.pathSegments.last;
      }
    } catch (_) {
      key = 'download.apk';
    }
  }
  if (key.isEmpty) {
    key = 'download.apk';
  }
  return sanitizeApkSaveDisplayName(key);
}

/// True when the stock Android installer is being asked to install a lower
/// version code. Other installers are not pre-checked: a third-party installer
/// may be able to downgrade, and Shizuku/Dhizuku get Android's own refusal.
bool isStockInstallerDowngrade({
  required int? installedVersionCode,
  required int? newVersionCode,
  required String installerModeKey,
}) {
  return installerModeKey == 'system' &&
      installedVersionCode != null &&
      newVersionCode != null &&
      newVersionCode < installedVersionCode;
}

/// Package ids of LSPosed modules that lift Android's version-downgrade block:
/// Let Me Downgrade, and CorePatch under its legacy and "Core Patch N" ids
/// (#327). They patch the system package manager itself (root + LSPosed), so an
/// install needs nothing from ObtainX beyond skipping its own downgrade check.
/// CorePatch's other bypasses (mismatched signatures, modified APKs) need not
/// even that: Android decides, and ObtainX's own installed-signer check stands
/// aside while CorePatch is installed (see [signatureBypassModulePackageIds]).
const List<String> downgradeModulePackageIds = [
  'com.berdik.letmedowngrade',
  'com.coderstory.toolkit',
  'org.lsposed.corepatch',
];

/// Package ids of CorePatch (its legacy and "Core Patch N" ids), whose signature
/// bypass lets Android install an APK signed by another key over the installed
/// app. While one is installed, the pre-install comparison with the installed
/// app's signer is skipped; a pinned certificate is still enforced.
const List<String> signatureBypassModulePackageIds = [
  'com.coderstory.toolkit',
  'org.lsposed.corepatch',
];

/// Whether any of [signatureBypassModulePackageIds] is installed.
Future<bool> isSignatureBypassModuleInstalled() async {
  final List<PackageInfo?> modules = await Future.wait(
    signatureBypassModulePackageIds.map(getInstalledInfo),
  );
  return modules.any((PackageInfo? info) => info != null);
}

/// Whether two signer sets share a certificate. Overlap, not equality: a rotated
/// key's lineage also lists the previous certificate, and a lineage holding a
/// given certificate can only be produced with that certificate's key.
bool signingCertificatesOverlap(Set<String> first, Set<String> second) =>
    first.intersection(second).isNotEmpty;

/// Whether any of [downgradeModulePackageIds] is installed. Only installation
/// is visible from here: a module that is installed but not enabled in LSPosed
/// still counts, and Android then rejects the downgrade itself.
Future<bool> isDowngradeModuleInstalled() async {
  final List<PackageInfo?> modules = await Future.wait(
    downgradeModulePackageIds.map(getInstalledInfo),
  );
  return modules.any((PackageInfo? info) => info != null);
}

/// Whether the installer in [installerModeKey] can put an older version over a
/// newer one. A third-party installer decides for itself (a root one such as
/// InstallerX can), so ObtainX lets it try. The stock installer, Shizuku,
/// Dhizuku and Root (`pm install` without `-d`) never request a downgrade, so
/// Android refuses one unless a downgrade module is usable.
bool installerCanDowngrade({
  required String installerModeKey,
  required bool downgradeModuleUsable,
}) => installerModeKey == 'external' || downgradeModuleUsable;

/// Whether an install races its result against polling for the package to
/// land (upstream #3255, #3369, D15). Stock, Shizuku, Dhizuku and Root are
/// raced, so a lost result can't stall the install chain. Not raced: the
/// background stock workaround, whose result never arrives by design (#896),
/// and the external installer, which reports no result and is confirmed by
/// the native package-broadcast watcher instead. Keyed on [Installer.modeKey]
/// ('system', never upstream's 'stock').
bool shouldPollForInstallConfirmation(
  String installerModeKey, {
  required bool needsBGWorkaround,
}) {
  if (needsBGWorkaround) return false;
  return installerModeKey != 'external';
}

/// The installer mode for [app] (upstream #3457, D13): its own `installerMode`
/// setting when that names a known [InstallerMode] (the fork's set, Dhizuku
/// and Root included), otherwise [globalMode]. '' means "use the global
/// method".
String installerModeFor(App? app, String globalMode) {
  final String? own = app?.settings.getStringOrNull('installerMode');
  return own != null && InstallerMode.values.any((m) => m.name == own)
      ? own
      : globalMode;
}

/// Runs [extraction] of a downloaded archive into [destinationPath]. A
/// failure removes the partial extraction and [sourceFile], so a retry
/// downloads afresh rather than reusing a bad file, and surfaces as
/// `couldNotExtractArchive` instead of a raw FormatException or
/// PlatformException (upstream #3372).
@visibleForTesting
Future<void> extractArchiveOrThrow(
  Future<void> Function() extraction, {
  required String destinationPath,
  required File sourceFile,
  String? appUrl,
}) async {
  try {
    await extraction();
  } on ObtainiumError {
    rethrow;
  } catch (e) {
    AppLogger.info('Archive extraction failed: ${e.toString()}');
    final Directory destination = Directory(destinationPath);
    if (destination.existsSync()) {
      await destination.delete(recursive: true);
    }
    if (sourceFile.existsSync()) {
      await sourceFile.delete();
    }
    throw ObtainiumError(tr('couldNotExtractArchive'))..url = appUrl;
  }
}

final Expando<AppUpdateCoordinator> _updateCoordinators =
    Expando<AppUpdateCoordinator>('AppsProvider.updateCoordinator');

/// App download, install, and on-device package operations for [AppsProvider].
Future<void> _thirdPartyInstallBroadcastQueue = Future<void>.value();

/// See [listenForThirdPartyInstallResults].
extension AppsProviderInstall on AppsProvider {
  /// Coordinates overlapping parallel updates (per-app in-flight tracking,
  /// serialized interactive prompts, and a shared serial install queue) for
  /// this provider instance.
  AppUpdateCoordinator get updateCoordinator =>
      _updateCoordinators[this] ??= AppUpdateCoordinator();

  /// Starts recording third-party installs the moment the system confirms them.
  ///
  /// [ExternalInstaller] cannot learn its own result — the target app never
  /// reports one — so success is inferred natively from the
  /// PACKAGE_ADDED/PACKAGE_REPLACED broadcast plus a focus-regain heuristic. That
  /// inference is lossy: if this activity is destroyed while the installer app is
  /// in front, or focus returns before the broadcast lands, `installApk`'s
  /// success branch never runs and the app keeps reporting its old version
  /// (#222). The broadcast is itself proof that the install landed, so persist it
  /// as soon as it arrives rather than relying only on the session result.
  ///
  /// The native side forwards every PACKAGE_ADDED/PACKAGE_REPLACED, not just the
  /// package of the handoff in flight, because an installer told to "run in
  /// background" finishes after its handoff session has already ended (#301).
  /// [recordThirdPartyInstallBroadcast] ignores packages this install does not
  /// track, so unrelated package changes are a no-op.
  void listenForThirdPartyInstallResults() {
    registerThirdPartyInstallPackageChangedCallback(
      recordThirdPartyInstallBroadcast,
    );
    registerPackageRemovedCallback(recordPackageRemovedBroadcast);
  }

  void stopListeningForThirdPartyInstallResults() {
    registerThirdPartyInstallPackageChangedCallback(null);
    registerPackageRemovedCallback(null);
  }

  /// Shows the installing indicator for an app whose APK a third-party installer
  /// accepted without reporting a result, until [recordThirdPartyInstallBroadcast]
  /// confirms it or [_awaitingThirdPartyInstallTimeout] elapses.
  void _awaitThirdPartyInstallConfirmation(String appId) {
    thirdPartyInstallIndicatorTimers.remove(appId)?.cancel();
    final entry = apps[appId];
    if (entry == null) return;
    entry.downloadProgress = _awaitingThirdPartyInstallSentinel;
    thirdPartyInstallIndicatorTimers[appId] = Timer(
      _awaitingThirdPartyInstallTimeout,
      () {
        thirdPartyInstallIndicatorTimers.remove(appId);
        final timedOutEntry = apps[appId];
        if (timedOutEntry?.downloadProgress ==
            _awaitingThirdPartyInstallSentinel) {
          timedOutEntry!.downloadProgress = null;
        }
        notify();
      },
    );
    notify();
  }

  /// Clears the awaiting-third-party indicator for [appId] on the user's say-so.
  /// ObtainX cannot tell a background install from a dismissed installer, so the
  /// indicator is offered as dismissible rather than left to run out its timer on
  /// a row where nothing is happening. The install itself is untouched: if it is
  /// still running, [recordThirdPartyInstallBroadcast] records it either way.
  void dismissThirdPartyInstallIndicator(String appId) {
    thirdPartyInstallIndicatorTimers.remove(appId)?.cancel();
    final entry = apps[appId];
    if (entry?.downloadProgress != _awaitingThirdPartyInstallSentinel) return;
    entry!.downloadProgress = null;
    notify();
  }

  /// Whether [appId] is showing the awaiting-third-party indicator.
  bool isAwaitingThirdPartyInstall(String appId) =>
      apps[appId]?.downloadProgress == _awaitingThirdPartyInstallSentinel;

  /// Applies [recordConfirmedInstall] to the installed listing
  /// [installedListingKey] (with its [release] receipt) and refreshes any
  /// sibling listings of the same Android package so multi-store entries stay
  /// in sync.
  @visibleForTesting
  List<App> recordConfirmedInstallForPackageListings({
    required String installedListingKey,
    required InstallReleaseSnapshot? release,
    required PackageInfo packageInfo,
  }) {
    final AppInMemory? primary = apps[installedListingKey];
    if (primary == null) return const <App>[];
    primary.app = recordConfirmedInstall(primary.app, release, packageInfo);
    final List<App> updated = <App>[primary.app];
    final String packageId = primary.app.id;
    for (final AppInMemory sibling in apps.listingsForPackage(packageId)) {
      if (sibling.listingKey == primary.listingKey) continue;
      sibling.app = recordConfirmedInstall(sibling.app, null, packageInfo);
      updated.add(sibling.app);
    }
    return updated;
  }

  /// Records a confirmed APK installation/update/downgrade in update history.
  Future<void> recordInstallHistoryEntry({
    required App appBeforeInstall,
    required App appAfterInstall,
    required PackageInfo packageInfo,
    InstallReleaseSnapshot? release,
    bool? isBackgroundOverride,
    int? previousVersionCodeOverride,
  }) async {
    final String? previousVersion =
        release?.previousVersion ?? appBeforeInstall.installedVersion;
    final Object? observedPrevCode =
        appBeforeInstall.additionalSettings[observedVersionCodeKey];
    final int? previousVersionCode =
        previousVersionCodeOverride ??
        release?.previousVersionCode ??
        (observedPrevCode is int ? observedPrevCode : null);
    final String newVersion =
        appAfterInstall.installedVersion ??
        release?.version ??
        packageInfo.versionName ??
        packageInfo.versionCode?.toString() ??
        '';
    if (newVersion.isEmpty) return;
    final int? newVersionCode = packageInfo.versionCode ?? release?.versionCode;
    final bool isBackground =
        isBackgroundOverride ?? release?.isBackground ?? false;
    final UpdateHistoryEventType eventType = classifyUpdateHistoryEventType(
      isTrackOnly: false,
      previousVersion: previousVersion,
      newVersion: newVersion,
      previousVersionCode: previousVersionCode,
      newVersionCode: newVersionCode,
    );
    final String? recordedChangeLog =
        (release != null || appAfterInstall.latestVersion == newVersion)
        ? (appAfterInstall.changeLog ?? appBeforeInstall.changeLog)
        : null;
    await updateHistory.record(
      UpdateHistoryEntry(
        packageId: appAfterInstall.id,
        listingKey: appAfterInstall.listingKey,
        appName: appAfterInstall.finalName,
        previousVersion: previousVersion,
        newVersion: newVersion,
        previousVersionCode: previousVersionCode,
        newVersionCode: newVersionCode,
        eventType: eventType,
        trigger: isBackground
            ? UpdateHistoryTrigger.background
            : UpdateHistoryTrigger.manual,
        installedAt: resolveInstallTimestamp(packageInfo.lastUpdateTime),
        changeLog: recordedChangeLog,
      ),
    );
  }

  /// Records a user/background track-only mark in update history.
  Future<void> recordTrackOnlyHistoryEntry({
    required App appBefore,
    required App appAfter,
    bool isBackground = false,
  }) async {
    final String newVersion =
        appAfter.installedVersion ?? appAfter.latestVersion;
    if (newVersion.isEmpty) return;
    await updateHistory.record(
      UpdateHistoryEntry(
        packageId: appAfter.id,
        listingKey: appAfter.listingKey,
        appName: appAfter.finalName,
        previousVersion: appBefore.installedVersion,
        newVersion: newVersion,
        eventType: UpdateHistoryEventType.trackOnly,
        trigger: isBackground
            ? UpdateHistoryTrigger.background
            : UpdateHistoryTrigger.manual,
        installedAt: DateTime.now(),
        changeLog: appAfter.changeLog ?? appBefore.changeLog,
      ),
    );
  }

  /// Reads the latest saved record for [listingKey] from disk so that a
  /// package-change broadcast arriving in the UI isolate never clobbers a
  /// pending/confirmed install or update check written by a background isolate
  /// (ObtainX#479). Returns null when the record is absent or unreadable
  /// (e.g. an in-memory test double).
  Future<App?> _readSavedAppRecord(String listingKey) async {
    if (!isValidAppId(listingKey)) return null;
    try {
      final Directory appsDirectory = await getAppsDir();
      final File file = File('${appsDirectory.path}/$listingKey.json');
      if (!await file.exists()) return null;
      final Object? decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return null;
      final Map<String, dynamic> json = Map<String, dynamic>.from(decoded);
      final AppCheckStore? checks = appCheckStore;
      if (checks != null) {
        try {
          final Map<String, Map<String, Object?>> checkTimes = await checks
              .read(singleId: listingKey);
          checks.apply(json, checkTimes);
        } catch (_) {
          // Timestamp checkpoint is optional; the JSON record is durable.
        }
      }
      App app = App.fromJson(json);
      if (listingKey != app.listingKey) {
        app = app.copyWith(
          listingId: listingKey == app.id ? null : listingKey,
        );
      }
      return app;
    } catch (_) {
      return null;
    }
  }

  /// See [listenForThirdPartyInstallResults].
  Future<void> recordThirdPartyInstallBroadcast(String packageName) async {
    // Checked before the platform query: this now runs for every package change
    // on the device, and most of them are for apps ObtainX does not track.
    if (apps.listingsForPackage(packageName).isEmpty) return;
    final Future<void> previous = _thirdPartyInstallBroadcastQueue;
    final Completer<void> done = Completer<void>();
    _thirdPartyInstallBroadcastQueue = done.future;
    try {
      await previous;
      final List<String> listingKeys = apps
          .listingsForPackage(packageName)
          .map((AppInMemory entry) => entry.listingKey)
          .toList();
      if (listingKeys.isEmpty) return;
      final installedInfo = await getInstalledInfo(packageName);
      if (installedInfo == null) return;
      final List<App> updatedApps = <App>[];
      final List<String> iconRefreshKeys = <String>[];
      bool inMemoryUpdated = false;
      for (final String listingKey in listingKeys) {
        final AppInMemory? entry = apps[listingKey];
        if (entry == null) continue;
        thirdPartyInstallIndicatorTimers.remove(listingKey)?.cancel();
        if (entry.downloadProgress == _awaitingThirdPartyInstallSentinel) {
          entry.downloadProgress = null;
          inMemoryUpdated = true;
        }
        // Background silent installs (WorkManager) write pendingInstallRelease
        // before installing and the confirmed version/receipt afterwards in a
        // separate isolate. Reading the on-disk record avoids overwriting that
        // state with this isolate's stale pre-update snapshot — which left
        // pseudo-versioned apps stuck in an install loop (#479).
        final App? diskApp = await _readSavedAppRecord(listingKey);
        final App appBefore = diskApp ?? entry.app;
        final InstallReleaseSnapshot? pendingFromKey =
            InstallReleaseSnapshot.fromJson(
              appBefore.additionalSettings[pendingInstallReleaseKey],
            );
        final InstallReleaseSnapshot? pending =
            pendingFromKey ??
            InstallReleaseSnapshot.fromJson(
              appBefore.additionalSettings[confirmedInstallReleaseKey],
            );
        final App confirmedApp = recordConfirmedInstall(
          appBefore,
          pending,
          installedInfo,
        );
        final bool diskAlreadyMatches =
            diskApp != null &&
            confirmedApp.installedVersion == diskApp.installedVersion &&
            const DeepCollectionEquality().equals(
              confirmedApp.additionalSettings,
              diskApp.additionalSettings,
            );
        if (!diskAlreadyMatches) {
          entry.app = confirmedApp;
          updatedApps.add(confirmedApp);
        } else {
          final bool installedInfoChanged =
              entry.installedInfo?.packageName != installedInfo.packageName ||
              entry.installedInfo?.versionName != installedInfo.versionName ||
              entry.installedInfo?.versionCode != installedInfo.versionCode ||
              entry.installedInfo?.lastUpdateTime !=
                  installedInfo.lastUpdateTime;
          apps[listingKey] = AppInMemory(
            confirmedApp,
            entry.downloadProgress,
            installedInfo,
            entry.icon,
            sourceType: entry.sourceType,
            download: entry.download,
          );
          inMemoryUpdated = true;
          if (installedInfoChanged) {
            iconRefreshKeys.add(listingKey);
          }
        }
        // Only record history for listings with an ObtainX-initiated pending
        // install that matches the package that actually landed (ignores
        // external Play Store / sideload updates).
        if (pendingFromKey != null &&
            pendingFromKey.belongsTo(appBefore) &&
            pendingFromKey.matchesPackage(installedInfo)) {
          unawaited(
            recordInstallHistoryEntry(
              appBeforeInstall: appBefore,
              appAfterInstall: confirmedApp,
              packageInfo: installedInfo,
              release: pendingFromKey,
            ),
          );
        }
      }
      if (updatedApps.isNotEmpty) {
        await saveApps(updatedApps, attemptToCorrectInstallStatus: false);
      } else if (inMemoryUpdated) {
        markAppsChanged();
        notify();
        for (final String listingKey in iconRefreshKeys) {
          unawaited(
            updateAppIcon(listingKey).catchError((Object _) {
              // Icon dirs may not be ready yet during early startup; the next
              // list build will refresh the icon once init completes.
            }),
          );
        }
      }
    } finally {
      done.complete();
    }
  }

  /// Clears installed state on all listings of [packageName] once Android
  /// confirms the package was actually removed via `ACTION_PACKAGE_REMOVED`.
  Future<void> recordPackageRemovedBroadcast(String packageName) async {
    final List<AppInMemory> listings = apps
        .listingsForPackage(packageName)
        .toList();
    if (listings.isEmpty) return;
    final bool wasInAppUninstallOnly = pendingInAppUninstallOnlyPackages.remove(
      packageName,
    );
    if (settingsProvider.removeOnExternalUninstall && !wasInAppUninstallOnly) {
      // Let resume reconciliation apply the removeOnExternalUninstall policy
      // for genuine external uninstalls.
      return;
    }
    final PackageInfo? installedInfo = await getInstalledInfo(packageName);
    if (installedInfo != null) return;
    final List<App> clearedApps = clearInstalledStateForPackageListings(
      packageName,
    );
    if (clearedApps.isNotEmpty) {
      await saveApps(clearedApps, attemptToCorrectInstallStatus: false);
    }
  }

  /// Clears installed state across every listing of [packageName] in memory and
  /// returns the updated [App] records to persist.
  @visibleForTesting
  List<App> clearInstalledStateForPackageListings(String packageName) {
    final List<App> updatedApps = <App>[];
    for (final AppInMemory entry in apps.listingsForPackage(packageName)) {
      thirdPartyInstallIndicatorTimers.remove(entry.listingKey)?.cancel();
      if (entry.downloadProgress == _awaitingThirdPartyInstallSentinel) {
        entry.downloadProgress = null;
      }
      if (entry.app.installedVersion == null && entry.installedInfo == null) {
        continue;
      }
      final App cleared = entry.app.copyWith(
        installedVersion: null,
        additionalSettings: Map<String, dynamic>.from(
          entry.app.additionalSettings,
        )..remove(trackOnlyUserMarkedInstalledKey),
      );
      entry.app = cleared;
      updatedApps.add(cleared);
    }
    return updatedApps;
  }

  Future<void> _recordPendingInstall(
    String appId,
    InstallReleaseSnapshot? release,
  ) async {
    final entry = apps[appId];
    if (entry == null || release == null || !release.belongsTo(entry.app)) {
      return;
    }
    entry.app = recordPendingInstall(entry.app, release);
    await saveApps([entry.app], attemptToCorrectInstallStatus: false);
  }

  Future<void> _clearPendingInstall(
    String appId,
    InstallReleaseSnapshot? release,
  ) async {
    final entry = apps[appId];
    if (entry == null || release == null) return;
    final corrected = discardPendingInstall(entry.app, release);
    if (identical(corrected, entry.app)) return;
    entry.app = corrected;
    await saveApps([entry.app], attemptToCorrectInstallStatus: false);
  }

  /// Installs via [installer] while racing its result against polling for the
  /// package to land; the first conclusive outcome wins, and the overall wait
  /// is capped, so a lost install result can never stall the install chain
  /// (upstream #3255, #3369). The polling compares version codes when the
  /// baseline has no update time, so it can't confirm early.
  ///
  /// When the race settles without the installer's own result, the installer
  /// is told so it can free what its pending call holds: Shizuku and Dhizuku
  /// hold the exclusive plugin queue, and a stalled call there would hang
  /// every later install (D15 a; see `ShizukuPluginCall.releaseIfStalled`).
  Future<InstallResult> _installWithPollConfirmation(
    Installer installer,
    List<String> apkPaths,
    String listingKey,
    Map<String, dynamic> installOptions,
  ) async {
    final String packageId = apps[listingKey]?.app.id ?? listingKey;
    final baseline = await captureInstallBaseline(packageId);
    final intentCompleter = Completer<InstallResult>();
    final pollCompleter = Completer<InstallResult>();
    unawaited(
      installer
          .installApk(
            apkPaths,
            appId: packageId,
            installOptions: installOptions,
          )
          .then(
            (result) {
              if (!intentCompleter.isCompleted) {
                intentCompleter.complete(result);
              }
            },
            onError: (Object e, StackTrace st) {
              if (!intentCompleter.isCompleted) {
                intentCompleter.completeError(e, st);
              }
            },
          ),
    );
    // Settled either way (the installer answered, or the poll did): stop
    // polling. Every mode but external races now (D15), and in the
    // background engine each poll lists every installed package.
    bool raceSettled() =>
        intentCompleter.isCompleted || pollCompleter.isCompleted;
    unawaited(
      waitForPackageInstall(
        packageId,
        baseline,
        attempts: _installConfirmPollAttempts,
        interval: const Duration(seconds: 1),
        shouldStop: raceSettled,
      ).then((confirmed) {
        if (raceSettled()) return;
        if (confirmed) {
          if (!pollCompleter.isCompleted) {
            pollCompleter.complete(InstallResult.success());
          }
        } else if (isForeground) {
          // Nothing landed while the app was in the foreground - the install
          // result was lost (or the session stalled); fail rather than wait.
          if (!pollCompleter.isCompleted) {
            pollCompleter.completeError(
              ObtainiumError(tr('installConfirmationError')),
            );
          }
        }
        // Backgrounded and unconfirmed: the user may still be at a system
        // prompt, so keep awaiting the intent result until the overall cap.
      }),
    );
    try {
      return await Future.any([intentCompleter.future, pollCompleter.future])
          .timeout(_installConfirmTimeout);
    } on TimeoutException {
      unawaited(
        logs.add(
          'Install confirmation timed out for $packageId after $_installConfirmTimeout.',
          level: LogLevel.warning,
        ),
      );
      throw ObtainiumError(tr('installConfirmationError'))
        ..url = apps[listingKey]?.app.url;
    } finally {
      if (!intentCompleter.isCompleted) {
        unawaited(installer.releaseStalledInstall());
      }
    }
  }

  /// The APK files in [dir]'s extracted directory.
  List<File> _extractedApkFiles(DownloadedDir dir) => dir.extracted.existsSync()
      ? dir.extracted
            .listSync(recursive: true, followLinks: false)
            .whereType<File>()
            .where((File file) => file.path.toLowerCase().endsWith('.apk'))
            .toList()
      : <File>[];

  /// For a split set, the files besides its base APK, which VirusTotal scans
  /// as well; nothing for a container, whose own file is what gets scanned.
  List<File> _splitScanFiles(DownloadedDir dir, List<File> apkFiles) =>
      dir.type == DownloadedDirType.splitApks
      ? apkFiles.where((File file) => file.path != dir.file.path).toList()
      : const <File>[];

  /// A split set's APKs with its base ([DownloadedDir.file]) first, the order
  /// installers expect.
  List<File> _splitSetBaseFirst(DownloadedDir dir, List<File> apkFiles) => [
    dir.file,
    ...apkFiles.where((File file) => file.path != dir.file.path),
  ];

  /// Starts a background install without awaiting it - the stock installer's
  /// await never returns in the background - and confirms it by polling the
  /// installed package. An error the install throws is logged rather than
  /// escaping unhandled (upstream 00372b20); verification already ran.
  Future<bool> _awaitBackgroundInstall(
    String id,
    AppInMemory appEntry,
    Future<bool> Function() install,
  ) async {
    final baseline = await captureInstallBaseline(id);
    unawaited(
      install().catchError((Object e) {
        unawaited(
          logs.add(
            'Background install threw for $id: ${e.toString()}',
            level: LogLevel.warning,
          ),
        );
        return false;
      }),
    );
    final bool sayInstalled = await waitForPackageInstall(
      id,
      baseline,
      attempts: _bgInstallConfirmAttempts,
    );
    unawaited(
      logs.add(
        sayInstalled
            ? 'BG install confirmed for $id via polling'
            : 'BG install poll timed out for $id after $_bgInstallConfirmAttempts attempts',
        level: sayInstalled ? LogLevel.info : LogLevel.warning,
      ),
    );
    if (!sayInstalled) {
      final latestInfo = await getInstalledInfo(id);
      unawaited(
        logs.add(
          'BG install final state for $id: wasInstalled=${baseline.wasInstalled}, '
          'baselineUpdateTime=${baseline.updateTime}, '
          'currentUpdateTime=${latestInfo?.lastUpdateTime}, '
          'latestVersion=${appEntry.app.latestVersion}',
          level: LogLevel.warning,
        ),
      );
    }
    return sayInstalled;
  }

  /// Returns the [Installer] strategy for [app]'s own install method, or for
  /// the global installer mode when the app sets none (upstream #3457, D13).
  /// Pass the app wherever one is known: silent-install eligibility, the
  /// downgrade checks and the permission prompt all follow its method.
  Installer getInstaller([App? app]) {
    switch (installerModeFor(app, settingsProvider.installerMode)) {
      case 'shizuku':
        return ShizukuInstaller(settingsProvider);
      case 'dhizuku':
        return DhizukuInstaller(settingsProvider);
      // Third-party installer. Value matches upstream Obtainium's
      // InstallerMode.external.name.
      case 'external':
        return ExternalInstaller(settingsProvider);
      case 'root':
        return RootInstaller(settingsProvider);
      default:
        return StockInstaller(settingsProvider);
    }
  }

  Future<void> _rememberBlockingAttention(
    String listingKey,
    String code, {
    String? detail,
  }) async {
    final AppInMemory? listing = apps[listingKey];
    if (listing == null) return;
    final Map<String, dynamic> settings = Map<String, dynamic>.from(
      listing.app.additionalSettings,
    );
    setNeedsAttention(settings, code, detail: detail);
    listing.app = listing.app.copyWith(additionalSettings: settings);
    await saveApps(
      [listing.app],
      attemptToCorrectInstallStatus: false,
      updateInstalledInfo: false,
    );
  }

  /// Whether [app]'s current release already failed a pre-install check that
  /// fails the same way every time, with that check still on. Background runs
  /// leave such an app in Needs attention rather than download the release
  /// again just to fail again; an update started by hand still runs the check.
  @visibleForTesting
  bool verificationWouldBlockAgain(App app) {
    if (!appHasBlockingAttention(app)) return false;
    AppSource source() =>
        SourceProvider().getSource(app.url, overrideSource: app.overrideSource);
    return switch (app.additionalSettings[needsAttentionCodeKey]) {
      needsAttentionMalwareFlagged => willScanApkWithVirusTotal(app),
      needsAttentionNotReproducible =>
        reproducibleBuildEnforcementBlocksInstall(app, source()),
      needsAttentionNoAttestation => githubAttestationEnforcementBlocksInstall(
        app,
        source(),
        settingsProvider,
      ),
      // Recorded against a release only by the pre-install signing check
      // (Android's own conflict has no release attached), so it is that check
      // which would block the same release again, while a signing check is on.
      needsAttentionInstallConflict =>
        needsAttentionIsForCurrentRelease(app) &&
            (settingsProvider.verifySigningCertHashes ||
                parseAllowedSigningCertHashes(
                  app.settings.getStringOrNull('allowedSigningCertHashes'),
                ).isNotEmpty),
      _ => false,
    };
  }

  Future<Never> _throwRecordedInstallError(
    String listingKey,
    int errorCode,
  ) async {
    // Matched on the status code: the message is the enum's name
    // ('failureIncompatible'), which a search for 'INCOMPATIBLE' never found.
    final String? attentionCode = installFailureNeedsAttentionCode(errorCode);
    if (attentionCode != null) {
      await _rememberBlockingAttention(listingKey, attentionCode);
    }
    throw InstallError(errorCode);
  }

  /// Returns the renamed file and the resolved app; callers must use the
  /// returned app's ID since [App] is immutable.
  Future<(File, App)> handleAPKIDChange(
    App app,
    PackageInfo newInfo,
    File downloadedFile,
    String downloadUrl,
  ) async {
    // If the APK package ID is different from the App ID, it is either new (using a placeholder ID) or the ID has changed
    // The former case should be handled (give the App its real ID), the latter is a security issue
    final isTempIdBool = isTempId(app);
    final actualPackageName = newInfo.packageName;
    if (app.id != actualPackageName) {
      if (actualPackageName == null) {
        throw ObtainiumError(tr('couldNotGetIdFromApk'))..url = app.url;
      }
      if (apps[app.listingKey] != null && !isTempIdBool && !app.allowIdChange) {
        await _rememberBlockingAttention(
          app.listingKey,
          needsAttentionIdChanged,
          detail: actualPackageName,
        );
        throw IDChangedError(actualPackageName)..url = app.url;
      }
      final idChangeWasAllowed = app.allowIdChange;
      final originalListingKey = app.listingKey;
      app = app.copyWith(id: actualPackageName, allowIdChange: false);
      downloadedFile = downloadedFile.renameSync(
        '${downloadedFile.parent.path}/${app.listingKey}-${downloadReleaseCacheKey(InstallReleaseSnapshot.fromApp(app))}.${downloadedFile.path.split('.').last}',
      );
      if (apps[originalListingKey] != null) {
        await removeApps([originalListingKey]);
        await saveApps([
          app,
        ], onlyIfExists: !isTempIdBool && !idChangeWasAllowed);
      }
    }
    return (downloadedFile, app);
  }

  Future<void> updatePendingRepoRename(String appId, String? newUrl) async {
    final AppInMemory? listing = apps[appId];
    if (listing == null) return;
    listing.app = listing.app.copyWith(pendingRepoRenameUrl: newUrl);
    await saveApps([listing.app]);
  }

  /// Applies a detected repository rename: adopts [newUrl] and clears the
  /// pending-rename flag so update checks resume.
  Future<void> acceptRepoRename(String appId, String newUrl) async {
    final AppInMemory? listing = apps[appId];
    if (listing == null) return;
    listing.app = listing.app.copyWith(url: newUrl, pendingRepoRenameUrl: null);
    await saveApps([listing.app]);
  }

  /// Downloads the preferred APK for [app], returning a [DownloadedApk] or [DownloadedDir].
  Future<Object> downloadApp(
    App app, {
    bool allowUserInteraction = false,
    NotificationsProvider? notificationsProvider,
    bool useExisting = true,
    void Function(double? progress, int? received, int? total)? onProgress,
  }) async {
    final initialNotification = DownloadNotification(
      app.finalName,
      0,
      appId: app.listingKey,
      idKey: app.listingKey,
    );
    final notifId = initialNotification.id;
    var nativeDownloadServiceStarted = false;
    final cancellationToken = registerDownloadCancellation(app.listingKey);
    try {
      if (apps[app.listingKey] != null) {
        apps[app.listingKey]!.downloadProgress = 0;
        apps[app.listingKey]!.downloadReceivedBytes = null;
        apps[app.listingKey]!.downloadTotalBytes = null;
        notify();
      }
      if (app.apkUrls.isEmpty) throw NoAPKError();
      // Added without a check (D10) and not checked successfully since: its
      // APK URLs are placeholders, so there is nothing to download yet.
      if (hasOnlyPlaceholderApks(app)) {
        throw ObtainiumError(tr('appNotCheckedYet'))..url = app.url;
      }
      if (app.preferredApkIndex >= app.apkUrls.length) {
        app = app.copyWith(preferredApkIndex: app.apkUrls.length - 1);
      }
      if (app.preferredApkIndex < 0) app = app.copyWith(preferredApkIndex: 0);
      final downloadRelease = InstallReleaseSnapshot.fromApp(
        app,
        isBackground: !allowUserInteraction,
      );
      if (apps[app.listingKey] != null) apps[app.listingKey]!.app = app;
      final AppSource source = SourceProvider().getSource(
        app.url,
        overrideSource: app.overrideSource,
      );
      final additionalSettingsPlusSourceConfig = await source
          .buildMergedSettings(app.additionalSettings, settingsProvider);
      // One apkUrls value can hold a base APK plus split APKs from separate
      // URLs (upstream #3298; only RuStore produces them). Each is resolved and
      // downloaded, and the set is installed together.
      final List<String> apkUrlValues = splitMultiApkUrl(
        app.apkUrls[app.preferredApkIndex].value,
      );
      if (apkUrlValues.isEmpty) throw NoAPKError();
      final List<String> downloadUrls = [
        for (final String apkUrlValue in apkUrlValues)
          await source.assetUrlPrefetchModifier(
            await source.generalReqPrefetchModifier(
              apkUrlValue,
              additionalSettingsPlusSourceConfig,
            ),
            app.url,
            additionalSettingsPlusSourceConfig,
          ),
      ];
      final String downloadUrl = downloadUrls.first;
      final bool multipleApks = downloadUrls.length > 1;
      if (allowUserInteraction && downloadUrls.any(isCleartextDownloadUrl)) {
        final bool? proceed = await updateCoordinator.runInteractive(() async {
          final NavigatorState? navigator = globalNavigatorKey.currentState;
          if (navigator == null || !navigator.mounted) {
            throw ObtainiumError(tr('cancelled'));
          }
          return showAppDialog<bool>(
            context: navigator.context,
            barrierDismissible: false,
            builder: (BuildContext dialogContext) => AppAlertDialog(
              title: Text(tr('insecureDownloadUrl')),
              contentPadding: appDialogContentPadding,
              content: Text(tr('cleartextDownloadWarningExplanation')),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(false),
                  child: Text(tr('cancel')),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(dialogContext).pop(true),
                  child: Text(tr('continue')),
                ),
              ],
            ),
          );
        });
        if (proceed != true) {
          throw ObtainiumError(tr('cancelled'));
        }
      }
      if (notificationsProvider != null) {
        await notificationsProvider.cancel(notifId);
      }
      nativeDownloadServiceStarted =
          await NativeFeatures.startDownloadForegroundService(
            id: initialNotification.id,
            appId: app.listingKey,
            title: initialNotification.title,
            message: initialNotification.message,
            channelCode: initialNotification.channelCode,
            channelName: initialNotification.channelName,
            channelDescription: initialNotification.channelDescription,
            cancelLabel: tr('cancel'),
          );
      var notif = initialNotification;
      if (!nativeDownloadServiceStarted) {
        unawaited(notificationsProvider?.notify(notif));
      }
      int? prevProg;
      final String setFileNameNoExt =
          '${app.listingKey}-${downloadReleaseCacheKey(downloadRelease)}';
      var fileNameNoExt = setFileNameNoExt;
      if (source.urlsAlwaysHaveExtension) {
        fileNameNoExt =
            '$fileNameNoExt.${app.apkUrls[app.preferredApkIndex].key.split('.').last}';
      }
      final headers = await source.getRequestHeaders(
        app.additionalSettings,
        downloadUrl,
        forAPKDownload: true,
      );
      // Files of a split set download one after another, each reporting 0-100,
      // so each is scaled into the progress of the whole set.
      int completedDownloads = 0;
      void updateDownloadProgress(
        double? fileProgress, [
        int? received,
        int? total,
      ]) {
        final double? progress = fileProgress == null
            ? null
            : (completedDownloads * 100 + fileProgress) / downloadUrls.length;
        onProgress?.call(progress, received, total);
        final int? prog = progress?.ceil();
        if (apps[app.listingKey] != null) {
          apps[app.listingKey]!.downloadReceivedBytes = received;
          apps[app.listingKey]!.downloadTotalBytes = total;
          apps[app.listingKey]!.downloadProgress = progress;
          // Only rebuild listeners when the displayed (integer) percent
          // actually changes, to avoid redundant whole-page rebuilds on
          // every sub-percent download tick.
          if (prevProg != prog) {
            notify();
          }
        }
        notif = DownloadNotification(
          app.finalName,
          prog ?? _downloadCompleteProgress,
          // Only foreground downloads are cancellable from the notification;
          // the background isolate's token isn't reachable from the main
          // isolate that handles the action tap.
          appId: isBg ? null : app.listingKey,
          idKey: app.listingKey,
          receivedBytes: received,
          totalBytes: total,
        );
        if (prog != null &&
            (prevProg == null ||
                (prog - prevProg!).abs() >= 5 ||
                prog == 100)) {
          if (nativeDownloadServiceStarted) {
            unawaited(
              NativeFeatures.showDownloadProgressNotification(
                id: notif.id,
                appId: app.listingKey,
                title: notif.title,
                message: notif.message,
                channelCode: notif.channelCode,
                progressPercent: prog,
                indeterminate: false,
                cancelLabel: tr('cancel'),
                shortCriticalText: '$prog%',
              ),
            );
          } else {
            unawaited(notificationsProvider?.notify(notif));
          }
          prevProg = prog;
        }
      }

      Future<File> runDownload(
        Map<String, String>? requestHeaders, {
        String? url,
        String? fileName,
        bool? fileNameHasExt,
      }) {
        return downloadFileWithRetry(
          url ?? downloadUrl,
          fileName ?? fileNameNoExt,
          fileNameHasExt ?? source.urlsAlwaysHaveExtension,
          updateDownloadProgress,
          this.apkDir.path,
          useExisting: useExisting,
          headers: requestHeaders,
          allowInsecure: app.settings.getBool('allowInsecure'),
          allowInsecureRedirects: source.allowInsecureRedirects,
          certificatePinning: settingsProvider.enableCertificatePinning,
          logs: logs,
          cancellationToken: cancellationToken,
          // Upstream #2894: hold a retry until the app is back on screen, but
          // only when the native download service (which keeps network access
          // in the background) didn't start, and never for WorkManager.
          holdRetry: !nativeDownloadServiceStarted && !isBg,
        );
      }

      File downloadedFile;
      try {
        downloadedFile = await runDownload(headers);
      } catch (error) {
        if (!shouldRetryGitHubDownloadWithoutAuthorization(
          source: source,
          headers: headers,
          error: error,
        )) {
          rethrow;
        }
        final Map<String, String> unauthenticatedHeaders =
            Map<String, String>.from(headers!)
              ..remove(HttpHeaders.authorizationHeader);
        unawaited(
          logs.add(
            '${source.name} asset download returned 401 with the stored token. Retrying without authentication.',
            level: LogLevel.warning,
          ),
        );
        downloadedFile = await runDownload(unauthenticatedHeaders);
      }
      final List<File> splitFiles = [];
      for (var i = 1; i < downloadUrls.length; i++) {
        completedDownloads = i;
        final String splitUrl = downloadUrls[i];
        splitFiles.add(
          await runDownload(
            await source.getRequestHeaders(
              app.additionalSettings,
              splitUrl,
              forAPKDownload: true,
            ),
            url: splitUrl,
            fileName: '$setFileNameNoExt-$i',
            fileNameHasExt: false,
          ),
        );
      }
      completedDownloads = downloadUrls.length;
      if (apps[app.listingKey] != null) {
        apps[app.listingKey]!.downloadProgress = _remainingStepsProgress
            .toDouble();
        notify();
        notif = DownloadNotification(
          app.finalName,
          _remainingStepsProgress,
          idKey: app.listingKey,
        );
        if (nativeDownloadServiceStarted) {
          unawaited(
            NativeFeatures.showDownloadProgressNotification(
              id: notif.id,
              appId: app.listingKey,
              title: notif.title,
              message: notif.message,
              channelCode: notif.channelCode,
              progressPercent: _remainingStepsProgress,
              indeterminate: true,
              cancelLabel: tr('cancel'),
            ),
          );
        } else {
          unawaited(notificationsProvider?.notify(notif));
        }
      }
      onProgress?.call(_remainingStepsProgress.toDouble(), null, null);
      PackageInfo? newInfo;
      // The archive [newInfo] came from, kept so its icon can be salvaged too.
      String? parsedArchivePath;
      final originalAssetName = app.apkUrls[app.preferredApkIndex].key
          .toLowerCase();
      var isAPK = downloadedFile.path.toLowerCase().endsWith('.apk');
      final isXAPK = downloadedFile.path.toLowerCase().endsWith('.xapk');
      final isTarball =
          originalAssetName.endsWith('.tar.gz') ||
          originalAssetName.endsWith('.tgz') ||
          originalAssetName.endsWith('.tar.bz2') ||
          originalAssetName.endsWith('.tar.xz');
      Directory? apkDir;
      if (multipleApks) {
        // A split set: one directory holds every part, base first, so they
        // install together. A part that isn't an APK is extracted, as
        // upstream does: RuStore serves every part as a .zip.
        final Directory setDir = Directory('${downloadedFile.path}-dir');
        if (setDir.existsSync()) setDir.deleteSync(recursive: true);
        setDir.createSync(recursive: true);
        // A part that won't extract is reported as such (upstream #3372).
        Future<void> unzipPart(String zipPath, String destinationPath) =>
            extractArchiveOrThrow(
              () => unzipFile(zipPath, destinationPath),
              destinationPath: destinationPath,
              sourceFile: File(zipPath),
              appUrl: app.url,
            );
        try {
          downloadedFile = (await addSplitSetPart(
            downloadedFile,
            setDir,
            unzip: unzipPart,
          )).first;
          for (final File splitFile in splitFiles) {
            await addSplitSetPart(splitFile, setDir, unzip: unzipPart);
          }
        } catch (_) {
          setDir.deleteSync(recursive: true);
          for (final File splitFile in splitFiles) {
            if (splitFile.existsSync()) splitFile.deleteSync();
          }
          rethrow;
        }
        apkDir = setDir;
        parsedArchivePath = downloadedFile.path;
        newInfo = await packageManager.getPackageArchiveInfo(
          archiveFilePath: downloadedFile.path,
        );
      } else if (isAPK) {
        newInfo = await packageManager.getPackageArchiveInfo(
          archiveFilePath: downloadedFile.path,
        );
        if (newInfo != null) {
          parsedArchivePath = downloadedFile.path;
        } else {
          // Not readable as an APK although it is named like one: an APK URL
          // that redirects to a ZIP. Extract it like any container (upstream
          // #3372).
          isAPK = false;
        }
      }
      if (!isAPK && !multipleApks) {
        final String apkDirPath = '${downloadedFile.path}-dir';
        final String archivePath = downloadedFile.path;
        await extractArchiveOrThrow(
          () => isTarball
              ? extractTarballFile(archivePath, apkDirPath)
              : unzipFile(archivePath, apkDirPath),
          destinationPath: apkDirPath,
          sourceFile: downloadedFile,
          appUrl: app.url,
        );
        apkDir = Directory(apkDirPath);
        var apks = apkDir
            .listSync(recursive: true)
            .where((e) => AppSource.isApkOrContainerFile(e.path))
            .toList();

        apks = _preferMatchingApk(apks, app.id);

        String? filterRegEx;
        if (isTarball &&
            app.settings
                    .getStringOrNull('tarballedApkFilterRegEx')
                    ?.isNotEmpty ==
                true) {
          filterRegEx = app.settings.getStringOrNull('tarballedApkFilterRegEx');
        } else if (!isTarball &&
            app.settings.getStringOrNull('zippedApkFilterRegEx')?.isNotEmpty ==
                true) {
          filterRegEx = app.settings.getStringOrNull('zippedApkFilterRegEx');
        }
        if (filterRegEx != null) {
          final reg = RegExp(filterRegEx);
          apks.removeWhere((apk) {
            final relativePath = apk.path.substring(apkDir!.path.length + 1);
            final shouldDelete = !reg.hasMatch(relativePath);
            if (shouldDelete) {
              apk.delete();
            }
            return shouldDelete;
          });
        }

        if (apks.isEmpty) {
          throw NoAPKError();
        }

        for (var i = 0; i < apks.length; i++) {
          try {
            newInfo = await packageManager.getPackageArchiveInfo(
              archiveFilePath: apks[i].path,
            );
            if (newInfo != null) {
              parsedArchivePath = apks[i].path;
              break;
            }
          } catch (e) {
            if (i == apks.length - 1) {
              rethrow;
            }
          }
        }
      }
      if (newInfo == null) {
        unawaited(downloadedFile.delete());
        if (apkDir != null && apkDir.existsSync()) {
          apkDir.deleteSync(recursive: true);
        }
        throw ObtainiumError(tr('couldNotGetIdFromApk'))..url = app.url;
      }
      final (renamedFile, resolvedApp) = await handleAPKIDChange(
        app,
        newInfo,
        downloadedFile,
        downloadUrl,
      );
      downloadedFile = renamedFile;
      final String resolvedAppId = resolvedApp.id;
      final String resolvedListingKey = resolvedApp.listingKey;
      // handleAPKIDChange renames a bare APK (or a split set's base) once the
      // real package id is known.
      if (isAPK || multipleApks) {
        parsedArchivePath = downloadedFile.path;
      }
      // Deduced icons are only ever read for apps that aren't installed yet, so
      // skip the extraction cost entirely on ordinary updates to installed apps.
      if (parsedArchivePath != null &&
          apps[resolvedListingKey]?.installedInfo == null) {
        await storeIconFromApkArchive(resolvedAppId, parsedArchivePath);
      }
      // Delete older versions of the file if any (keyed to the listing, so a
      // secondary multi-store listing does not delete its sibling's download).
      // In the download folder: a split set's base sits in the set's own
      // directory, beside parts that must stay.
      final Directory downloadFolder = multipleApks
          ? Directory(this.apkDir.path)
          : downloadedFile.parent;
      for (var file in downloadFolder.listSync()) {
        final fn = file.path.split('/').last;
        if (fn.startsWith('$resolvedListingKey-') &&
            FileSystemEntity.isFileSync(file.path) &&
            file.path != downloadedFile.path) {
          unawaited(file.delete(recursive: true));
        }
      }
      if (isAPK && !multipleApks) {
        return DownloadedApk(
          resolvedListingKey,
          downloadedFile,
          release: downloadRelease.withPackage(newInfo),
        );
      } else {
        DownloadedDirType dirType;
        if (multipleApks) {
          dirType = DownloadedDirType.splitApks;
        } else if (isXAPK) {
          dirType = DownloadedDirType.xapk;
        } else if (isTarball) {
          dirType = DownloadedDirType.tarball;
        } else {
          dirType = DownloadedDirType.zip;
        }
        return DownloadedDir(
          resolvedListingKey,
          downloadedFile,
          apkDir!,
          dirType,
          release: downloadRelease.withPackage(newInfo),
        );
      }
    } finally {
      clearDownloadCancellation(app.listingKey);
      if (nativeDownloadServiceStarted) {
        await NativeFeatures.stopDownloadForegroundService();
      }
      unawaited(notificationsProvider?.cancel(notifId));
      if (apps[app.listingKey] != null) {
        apps[app.listingKey]!.downloadProgress = null;
        apps[app.listingKey]!.downloadReceivedBytes = null;
        apps[app.listingKey]!.downloadTotalBytes = null;
        notify();
      }
    }
  }

  /// Whether [listingKey] is currently in flight (resolving, downloading,
  /// waiting to install, or installing). Excludes the awaiting-third-party
  /// indicator for the same reason as [areDownloadsRunning].
  bool isAppUpdateInProgress(String listingKey) {
    if (updateCoordinator.isAppActive(listingKey)) {
      return true;
    }
    final double? progress = apps[listingKey]?.downloadProgress;
    return progress != null && progress != _awaitingThirdPartyInstallSentinel;
  }

  /// Whether a new update/install can be started for [listingKey].
  ///
  /// With parallel downloads enabled, other apps can join the running work as
  /// long as [listingKey] itself is not already in flight. With parallel
  /// downloads disabled, any active download/update blocks starting another.
  bool canStartUpdateForApp(String listingKey, {bool? parallelDownloads}) {
    final bool allowParallel =
        parallelDownloads ?? settingsProvider.parallelDownloads;
    if (allowParallel) {
      return !isAppUpdateInProgress(listingKey);
    }
    return !areDownloadsRunning();
  }

  // Gates global update/maintenance actions, so the awaiting-third-party
  // indicator is deliberately excluded: that row is waiting on another app's
  // installer, not occupying ObtainX, and counting it would disable actions
  // for the life of the indicator.
  bool areDownloadsRunning() =>
      updateCoordinator.hasActiveApps ||
      apps.values.any(
        (element) =>
            element.downloadProgress != null &&
            element.downloadProgress != _awaitingThirdPartyInstallSentinel,
      );

  /// Whether [app] can be installed without a user prompt, based only on
  /// device/app capability (single APK plus the active installer's own rules).
  /// Independent of the background-update setting.
  Future<bool> canInstallSilently(App app) async {
    if (needsManualApkChoice(app)) {
      unawaited(
        logs.add(
          'App will not be installed silently: multiple APK URLs require manual selection: ${app.id}',
        ),
      );
      return false; // Manual API selection means silent install is not possible
    }
    // Installer-specific eligibility (target SDK, installer of record, OS
    // version, Shizuku, etc.) is delegated to the app's installer strategy,
    // so background-silent gating follows a per-app install method too.
    return getInstaller(app).canInstallSilently(app);
  }

  /// Whether [app] should be installed silently in the background: the
  /// background-update policy (global toggle + per-app exemption) on top of
  /// [canInstallSilently]. Foreground installs must not use this.
  Future<bool> canInstallSilentlyInBackground(App app) async {
    if (!settingsProvider.enableBackgroundUpdates) {
      unawaited(
        logs.add(
          'App will not be installed in the background: background updates are disabled: ${app.id}',
        ),
      );
      return false;
    }
    if (app.settings.getBool('exemptFromBackgroundUpdates')) {
      unawaited(
        logs.add(
          'App will not be installed in the background: exempted from background updates: ${app.id}',
        ),
      );
      return false;
    }
    return canInstallSilently(app);
  }

  Future<void> waitForUserToReturnToForeground(
    NotificationsProvider notificationsProvider,
  ) async {
    if (!isForeground) {
      await notificationsProvider.notify(
        completeInstallationNotification,
        cancelExisting: true,
      );
      await FGBGEvents.instance.stream
          .firstWhere((t) => t == FGBGType.foreground)
          .timeout(
            const Duration(minutes: 5),
            onTimeout: () => FGBGType.foreground,
          );
      await notificationsProvider.cancel(completeInstallationNotification.id);
    }
  }

  /// Whether a stock-installer downgrade should go to Android rather than be
  /// blocked up front. The settings switch is ObtainX-only and an upstream sync
  /// once dropped it from here, leaving the switch dead; keep both checks.
  Future<bool> canDowngradeApps() async =>
      settingsProvider.enableDowngradeModules &&
      await isDowngradeModuleInstalled();

  Future<void> unzipFile(String filePath, String destinationPath) async {
    await ZipFile.extractToDirectory(
      zipFile: File(filePath),
      destinationDir: Directory(destinationPath),
    );
  }

  Future<void> extractTarballFile(
    String filePath,
    String destinationPath,
  ) async {
    await extractTarballOffIsolate(filePath, destinationPath);
  }

  Future<bool> installApkDir(
    DownloadedDir dir,
    NotificationsProvider? firstInstallNotificationsProvider, {
    bool needsBGWorkaround = false,
    Map<String, dynamic> installOptions = const {},
    bool skipPreInstallVerification = false,
    ThemeData? toastTheme,

    /// See [installApk]'s param of the same name. Verification/scanning runs
    /// once here against the container before any split part is installed.
    bool showMalwareScanDialog = false,
  }) async {
    // Verify + scan the container once up front; the split-APK installApk calls
    // below pass skipMalwareScan so it is not repeated per part.
    if (!skipPreInstallVerification) {
      final List<File> extractedApks = _extractedApkFiles(dir);
      final bool proceedAfterVerification = await _runPreInstallVerification(
        appId: dir.appId,
        primaryFile: dir.file,
        showMalwareScanDialog: showMalwareScanDialog,
        toastTheme: toastTheme,
        signingApkFiles: extractedApks,
        additionalScanFiles: _splitScanFiles(dir, extractedApks),
        cleanupOnSkip: () {
          try {
            if (dir.file.existsSync()) dir.file.deleteSync();
            if (dir.extracted.existsSync()) {
              dir.extracted.deleteSync(recursive: true);
            }
          } catch (_) {}
        },
      );
      if (!proceedAfterVerification) return false;
    }
    // Try installing all APKs; succeed if at least one installed.
    var somethingInstalled = false;
    final String packageId = apps[dir.appId]?.app.id ?? dir.appId;
    final installer = getInstaller(apps[dir.appId]?.app);
    try {
      final MultiAppMultiError errors = MultiAppMultiError();
      List<File> apkFiles = [];
      for (var file
          in dir.extracted
              .listSync(recursive: true, followLinks: false)
              .whereType<File>()) {
        if (file.path.toLowerCase().endsWith('.apk')) {
          apkFiles.add(file);
        } else if (file.path.toLowerCase().endsWith('.obb')) {
          await moveObbFile(file, packageId);
        }
      }

      if (installer.wantsContainerHandoff) {
        // Hand off the original bundle file (XAPK/ZIP) to the third-party
        // installer rather than the extracted split APKs. Split sets have no
        // outer container, and most third-party installers cannot open raw
        // tarballs (.tar.gz/.tar.bz2/.tar.xz), so both hand over their APKs.
        InstallReleaseSnapshot? release;
        try {
          // A split set is read from its base. The one-match preference would
          // also empty [apkFiles] (every part starts with the app id), which
          // the set's handoff below still needs.
          final List<File> candidates = dir.type == DownloadedDirType.splitApks
              ? [dir.file]
              : _preferMatchingApk(apkFiles, packageId).cast<File>().toList();
          if (candidates.isEmpty) throw NoAPKError();
          final packageInfo = await packageManager.getPackageArchiveInfo(
            archiveFilePath: candidates.first.path,
          );
          if (packageInfo == null) throw NoAPKError();
          release = dir.release?.withPackage(packageInfo);
          await _recordPendingInstall(dir.appId, release);
          // A split set has no container, so it goes over as its APKs, base
          // first (the native handoff passes several files as ClipData).
          // Tarballs likewise hand over the extracted APK(s) rather than the
          // raw archive.
          final List<String> handoffPaths =
              dir.type == DownloadedDirType.splitApks
              ? _splitSetBaseFirst(dir, apkFiles).map((f) => f.path).toList()
              : dir.type == DownloadedDirType.tarball
              ? candidates.map((f) => f.path).toList()
              : [dir.file.path];
          final result = await installer.installApk(
            handoffPaths,
            appId: packageId,
            installOptions: installOptions,
          );
          if (result.isError || result.isCancelled) {
            await _clearPendingInstall(dir.appId, release);
          }
          if (result.isHandedOff) {
            _awaitThirdPartyInstallConfirmation(dir.appId);
          }
          if (result.isError) {
            await _throwRecordedInstallError(dir.appId, result.errorCode ?? -1);
          }
          if (result.isSuccess) {
            somethingInstalled = true;
            final App? appBefore = apps[dir.appId]?.app;
            final List<App> appsToSave =
                recordConfirmedInstallForPackageListings(
                  installedListingKey: dir.appId,
                  release: release,
                  packageInfo: packageInfo,
                );
            await saveApps(appsToSave, attemptToCorrectInstallStatus: false);
            if (appBefore != null && appsToSave.isNotEmpty) {
              final PackageInfo liveInfo =
                  await getInstalledInfo(packageId) ?? packageInfo;
              unawaited(
                recordInstallHistoryEntry(
                  appBeforeInstall: appBefore,
                  appAfterInstall: appsToSave.first,
                  packageInfo: liveInfo,
                  release: release,
                ),
              );
            }
          }
          unawaited(_disposeDownloadedBundle(dir, somethingInstalled));
        } catch (e) {
          await _clearPendingInstall(dir.appId, release);
          unawaited(
            logs.add(
              'Could not install container from ${dir.type}: ${e.toString()}',
            ),
          );
          errors.add(dir.appId, e, appName: apps[dir.appId]?.name);
        }
        if (errors.idsByErrorString.isNotEmpty) {
          throw errors;
        }
        return somethingInstalled;
      }

      // Every file of a split set starts with the app id, so the one-match
      // preference would drop all but one split; order it base first instead.
      apkFiles = dir.type == DownloadedDirType.splitApks
          ? _splitSetBaseFirst(dir, apkFiles)
          : _preferMatchingApk(apkFiles, packageId).cast<File>().toList();

      if (apkFiles.isEmpty) {
        throw NoAPKError();
      }

      try {
        final wasInstalled = await installApk(
          DownloadedApk(dir.appId, apkFiles[0], release: dir.release),
          firstInstallNotificationsProvider,
          needsBGWorkaround: needsBGWorkaround,
          installOptions: installOptions,
          additionalAPKs: apkFiles
              .sublist(1)
              .map((a) => DownloadedApk(dir.appId, a, release: dir.release))
              .toList(),
          // Container already verified/scanned above.
          skipMalwareScan: true,
          toastTheme: toastTheme,
          // The bundle itself is what gets saved (below); don't also persist
          // the extracted primary APK under the same release asset name.
          skipApkSaveFolderPersistForPrimaryApk: true,
        );
        somethingInstalled = somethingInstalled || wasInstalled;
        unawaited(_disposeDownloadedBundle(dir, somethingInstalled));
      } catch (e) {
        unawaited(
          logs.add(
            'Could not install APKs for ${dir.appId} from ${dir.type}: ${e.toString()}',
          ),
        );
        errors.add(dir.appId, e, appName: apps[dir.appId]?.name);
      }
      if (errors.idsByErrorString.isNotEmpty) {
        throw errors;
      }
    } finally {
      unawaited(dir.extracted.delete(recursive: true));
    }
    return somethingInstalled;
  }

  /// Installs a downloaded APK file, with optional auxiliary split APKs and Shizuku support.
  Future<bool> installApk(
    DownloadedApk file,
    NotificationsProvider? firstInstallNotificationsProvider, {
    bool needsBGWorkaround = false,
    Map<String, dynamic> installOptions = const {},
    List<DownloadedApk> additionalAPKs = const [],

    /// Whether a build-verification/VirusTotal result can be shown as a dialog
    /// (someone's watching) or must skip the app and notify (background/silent).
    bool showMalwareScanDialog = false,
    ThemeData? toastTheme,

    /// Set by [installApkDir] for a split APK — the container was already
    /// verified/scanned once, so re-running per part would waste effort and the
    /// VirusTotal rate limit.
    bool skipMalwareScan = false,

    /// Set by [installApkDir] for the extracted primary split APK: the outer
    /// bundle ([DownloadedDir.file]) is what gets persisted to the save folder,
    /// so the extracted APK must not be copied again under the same asset name.
    bool skipApkSaveFolderPersistForPrimaryApk = false,
  }) async {
    // Resolve the "Save downloaded APK copies" target once, up front (matches
    // main). Only touched when the feature is on and this isn't the extracted
    // primary of a bundle install; feature-off leaves this null (no behavior
    // change, no extra SAF access).
    final bool saveApkCopiesRequested =
        settingsProvider.saveDownloadedApkCopies &&
        !skipApkSaveFolderPersistForPrimaryApk;
    final Uri? apkSaveTreeUri = (Platform.isAndroid && saveApkCopiesRequested)
        ? await settingsProvider.getApkSaveDir(warnIfInaccessible: true)
        : null;
    if (!skipMalwareScan) {
      final bool proceed = await _runPreInstallVerification(
        appId: file.appId,
        primaryFile: file.file,
        showMalwareScanDialog: showMalwareScanDialog,
        toastTheme: toastTheme,
        cleanupOnSkip: () {
          try {
            if (file.file.existsSync()) file.file.deleteSync();
            for (final a in additionalAPKs) {
              if (a.file.existsSync()) a.file.deleteSync();
            }
          } catch (_) {}
        },
      );
      if (!proceed) return false;
    }
    if (firstInstallNotificationsProvider != null) {
      await _shareWithVerifiedApps(
        file,
        firstInstallNotificationsProvider,
        toastTheme: toastTheme,
      );
    }
    final newInfo = await packageManager.getPackageArchiveInfo(
      archiveFilePath: file.file.path,
    );
    if (newInfo == null) {
      try {
        deleteFile(file.file);
        for (var a in additionalAPKs) {
          deleteFile(a.file);
        }
      } catch (e) {
        unawaited(
          logs.add(
            'Failed to delete bad download files for ${file.appId}: ${e.toString()}',
          ),
        );
      }
      throw ObtainiumError(tr('badDownload'))..url = apps[file.appId]?.app.url;
    }
    final PackageInfo? appInfo = await getInstalledInfo(
      apps[file.appId]!.app.id,
    );
    unawaited(
      logs.add(
        'Installing "${newInfo.packageName}" version "${newInfo.versionName}" versionCode "${newInfo.versionCode}"${appInfo != null ? ' (from existing version "${appInfo.versionName}" versionCode "${appInfo.versionCode}")' : ''}',
      ),
    );
    final newVersionCode = newInfo.versionCode;
    final oldVersionCode = appInfo?.versionCode;
    // The app's own install method (D13) decides both the stock-downgrade
    // pre-check and the install itself.
    final Installer installer = getInstaller(apps[file.appId]?.app);
    if (isStockInstallerDowngrade(
          installedVersionCode: oldVersionCode,
          newVersionCode: newVersionCode,
          installerModeKey: installer.modeKey,
        ) &&
        !(await canDowngradeApps()) &&
        settingsProvider.showAppDowngradeError) {
      try {
        file.file.deleteSync();
      } catch (e) {
        unawaited(
          logs.add(
            'Failed to delete downgraded APK file: $e',
            level: LogLevel.error,
          ),
        );
      }
      throw DowngradeError(oldVersionCode!, newVersionCode!);
    }
    // Persist intent before handoff. A broadcast or later device observation can
    // confirm it even if this background isolate never resumes after install.
    final installedRelease = file.release?.withPackage(newInfo);
    final allAPKs = [file.file.path];
    allAPKs.addAll(additionalAPKs.map((a) => a.file.path));
    final String packageId = apps[file.appId]?.app.id ?? file.appId;
    Directory lockDirectory;
    try {
      lockDirectory = apkDir;
    } catch (_) {
      lockDirectory = file.file.parent;
    }
    final InstallResult result = await runWithPackageInstallLock(
      lockDirectory: lockDirectory,
      packageId: packageId,
      action: () async {
        // Re-check installed state inside the lock: if a concurrent isolate
        // (e.g. WorkManager background update + foreground update) just
        // finished installing this exact version while we waited, skip the
        // duplicate PackageInstaller session instead of colliding with
        // STATUS_FAILURE_CONFLICT (ObtainX#443).
        final PackageInfo? installedBeforeSession = await getInstalledInfo(
          packageId,
        );
        if (didTargetPackageInstallLand(
          before: appInfo,
          target: newInfo,
          after: installedBeforeSession,
        )) {
          unawaited(
            logs.add(
              'Skipping duplicate install of "$packageId" version '
              '"${newInfo.versionName}" (${newInfo.versionCode}): already '
              'installed while waiting for concurrent install.',
            ),
          );
          return InstallResult.success();
        }
        await _recordPendingInstall(file.appId, installedRelease);
        try {
          // Every install but the background stock workaround and the external
          // installer races its result against polling for the package, so a lost
          // result can't stall the install chain (upstream #3255, #3369, D15).
          return shouldPollForInstallConfirmation(
                installer.modeKey,
                needsBGWorkaround: needsBGWorkaround,
              )
              ? await _installWithPollConfirmation(
                  installer,
                  allAPKs,
                  file.appId,
                  installOptions,
                )
              : await installer.installApk(
                  allAPKs,
                  appId: packageId,
                  installOptions: installOptions,
                );
        } catch (_) {
          await _clearPendingInstall(file.appId, installedRelease);
          rethrow;
        }
      },
    );
    bool installed = result.isSuccess;
    if (!installed && result.isError) {
      final PackageInfo? installedAfterError = await getInstalledInfo(
        packageId,
      );
      if (didTargetPackageInstallLand(
        before: appInfo,
        target: newInfo,
        after: installedAfterError,
      )) {
        unawaited(
          logs.add(
            'Install of "$packageId" reported error ${result.errorCode} '
            'but target version "${newInfo.versionName}" '
            '(${newInfo.versionCode}) is now installed; treating as succeeded.',
            level: LogLevel.warning,
          ),
        );
        installed = true;
      }
    }
    if (!installed && (result.isError || result.isCancelled)) {
      await _clearPendingInstall(file.appId, installedRelease);
    }
    if (result.isHandedOff) {
      _awaitThirdPartyInstallConfirmation(file.appId);
    }
    final App? appBeforeInstall = apps[file.appId]?.app;
    if (installed) {
      apps[file.appId]!.app = recordConfirmedInstall(
        apps[file.appId]!.app,
        installedRelease,
        newInfo,
      );
    }
    // Dispose the downloaded APK for EVERY outcome (parity with main's
    // _disposeInstalledApkFilesAfterSession): copy it into the save folder if
    // that feature is on (regardless of success — so a cancelled/pending
    // install still yields a saved copy), then delete only when the install
    // succeeded or the version was skipped. A failed/cancelled/pending install
    // with no skip keeps the file so a retry can reuse it without re-download.
    if (saveApkCopiesRequested && apkSaveTreeUri != null) {
      await _saveInstalledApkCopyThenMaybeDelete(
        appId: file.appId,
        primaryFile: file.file,
        installReportedOk: installed,
        apkSaveTreeUri: apkSaveTreeUri,
        release: file.release,
      );
    } else {
      final App? appRef = apps[file.appId]?.app;
      final bool skipLatest =
          appRef != null && isSkipActiveForCurrentLatest(appRef);
      if (installed || skipLatest) {
        try {
          await file.file.delete(recursive: true);
        } catch (e) {
          unawaited(
            logs.add('Failed to delete APK after install: ${e.toString()}'),
          );
        }
      }
    }
    if (!installed && result.isError) {
      await _throwRecordedInstallError(file.appId, result.errorCode!);
    }
    if (installed) {
      // Re-apply the recorded version rather than trusting the in-memory entry to
      // still carry the assignment made above. Handing off to a third-party
      // installer sends this app to the background, and coming back fires
      // loadApps(silent: true), which rebuilds every entry from the (still stale)
      // JSON on disk — that can land inside the file/SAF work above and drop the
      // version this install just recorded (#222). Also refresh any sibling
      // multi-store listings of the same package so they stay in sync.
      final List<App> appsToSave = recordConfirmedInstallForPackageListings(
        installedListingKey: file.appId,
        release: installedRelease,
        packageInfo: newInfo,
      );
      await saveApps(appsToSave, attemptToCorrectInstallStatus: false);
      if (appBeforeInstall != null && appsToSave.isNotEmpty) {
        final PackageInfo liveInfo =
            await getInstalledInfo(packageId) ?? newInfo;
        unawaited(
          recordInstallHistoryEntry(
            appBeforeInstall: appBeforeInstall,
            appAfterInstall: appsToSave.first,
            packageInfo: liveInfo,
            release: installedRelease,
            previousVersionCodeOverride: oldVersionCode,
          ),
        );
      }
    } else {
      await saveApps([
        apps[file.appId]!.app,
      ], attemptToCorrectInstallStatus: true);
    }
    return installed;
  }

  Future<void> _shareWithVerifiedApps(
    DownloadedApk file,
    NotificationsProvider notificationsProvider, {
    ThemeData? toastTheme,
  }) async {
    if (!settingsProvider.beforeNewInstallsShareToAppVerifier) return;
    // Intentionally does NOT gate on whether a known verifier app is installed.
    // Package-visibility rules (Android 11+) hide those packages from
    // getInstalledInfo unless each is declared in a <queries> block, so an
    // installed-check silently suppresses the share sheet for everyone (the
    // regression this restores). The user already opted in via the setting; the
    // share sheet itself lets them pick the verifier. Do not reintroduce a
    // getInstalledInfo()-based gate here.
    final XFile f = XFile(
      file.file.path,
      mimeType: 'application/vnd.android.package-archive',
    );
    showAppToast(
      tr('appVerifierInstructionToast'),
      type: ToastType.info,
      duration: const Duration(seconds: 4),
      theme: toastTheme,
    );
    try {
      await SharePlus.instance.share(ShareParams(files: [f]));
      // The share sheet pulls the user out to the verifier app; wait for them to
      // return before continuing to the actual install prompt.
      await waitForUserToReturnToForeground(notificationsProvider);
    } catch (e) {
      unawaited(logs.add('Share to App Verifier failed: ${e.toString()}'));
    }
  }

  Future<String> getStorageRootPath() async {
    try {
      return '/${(await getAppStorageDir()).uri.pathSegments.sublist(0, 3).join('/')}';
    } catch (_) {
      return '/storage/emulated/0';
    }
  }

  Future<void> moveObbFile(File file, String appId) async {
    if (!file.path.toLowerCase().endsWith('.obb')) return;

    final sdkInt = (await DeviceInfoPlugin().androidInfo).version.sdkInt;
    if (sdkInt >= _androidApiLevelR) {
      try {
        final obbDir = await saf.openDocumentTree(
          initialUri: Uri.parse('${await getStorageRootPath()}/Android/obb'),
        );
        if (obbDir == null) return;
        final appSpecificObbDoc = await saf.child(obbDir, appId);
        if (appSpecificObbDoc == null) return;
        final obbFileName = file.path.split('/').last;
        final obbDestPath =
            '${await getStorageRootPath()}/Android/obb/$appId/$obbFileName';
        await Directory('${await getStorageRootPath()}/Android/obb/$appId')
            .create(recursive: true);
        await file.copy(obbDestPath);
        unawaited(
          logs.add(
            'Copied OBB file $obbFileName for $appId via direct file access',
          ),
        );
      } catch (e) {
        unawaited(
          logs.add('Failed to place OBB file for $appId: ${e.toString()}'),
        );
      }
    } else {
      await Permission.storage.request();
      final String obbDirPath =
          '${await getStorageRootPath()}/Android/obb/$appId';
      Directory(obbDirPath).createSync(recursive: true);
      final String obbFileName = file.path.split('/').last;
      await file.copy('$obbDirPath/$obbFileName');
      unawaited(
        logs.add(
          'Copied OBB file $obbFileName for $appId via direct file access',
        ),
      );
    }
  }

  Future<void> uninstallApp(String appId) async {
    final intent = AndroidIntent(
      action: 'android.intent.action.DELETE',
      data: 'package:$appId',
      flags: <int>[Flag.FLAG_ACTIVITY_NEW_TASK],
      package: 'vnd.android.package-archive',
    );
    await intent.launch();
  }

  Future<MapEntry<String, String>?> confirmAppFileUrl(
    App app,
    bool pickAnyAsset, {
    bool allowUserInteraction = false,
    bool evenIfSingleChoice = false,
    ThemeData? dialogTheme,
  }) async {
    var urlsToSelectFrom = app.apkUrls;
    if (pickAnyAsset) {
      urlsToSelectFrom = [...urlsToSelectFrom, ...app.otherAssetUrls];
    }
    // If the App has more than one APK, the user should pick one (if context provided)
    MapEntry<String, String>? appFileUrl;
    if (urlsToSelectFrom.isNotEmpty) {
      final int selectedApkIndex =
          app.preferredApkIndex >= 0 &&
              app.preferredApkIndex < urlsToSelectFrom.length
          ? app.preferredApkIndex
          : 0;
      appFileUrl = urlsToSelectFrom[selectedApkIndex];
    }
    // When picking any asset, use the APK filter regex to pre-select the best matching
    // asset by default, without hiding other assets from the user.
    if (pickAnyAsset &&
        app.settings.getStringOrNull('apkFilterRegEx')?.isNotEmpty == true) {
      final matching = filterApks(
        urlsToSelectFrom,
        app.settings.getStringOrNull('apkFilterRegEx'),
        app.settings.getBool('invertAPKFilter'),
        matchUrl: SourceProvider()
            .getSource(app.url, overrideSource: app.overrideSource)
            .apkFilterMatchesLinkUrl,
      );
      if (matching.isNotEmpty) {
        appFileUrl = matching.first;
      }
    }
    final List<String> archs =
        (await DeviceInfoPlugin().androidInfo).supportedAbis;

    // The arch filter keeps universal APKs next to the ABI build (upstream
    // #3349). When they are the only alternatives there is no real choice to
    // offer, so the ABI build is taken without the picker rather than asking
    // on every update (D12 C; upstream #3473 resolves a universal choice to
    // the ABI build the same way).
    final bool onlyUniversalAlternatives =
        !pickAnyAsset &&
        !evenIfSingleChoice &&
        app.settings.getBool('autoApkFilterByArch') &&
        ApkFilterService.onlyUniversalAlternatives(urlsToSelectFrom);
    if (onlyUniversalAlternatives) {
      appFileUrl = urlsToSelectFrom.firstWhere(
        (apk) => !ApkFilterService.isUniversalApkName(apk.key),
      );
    }

    String? getHost(String url) {
      if (url == 'placeholder') {
        return null;
      }
      final temp = Uri.parse(url).host.split('.');
      if (temp.length < 2) return temp.first;
      return temp.sublist(temp.length - 2).join('.');
    }

    // A source can name the CDN hosts its APKs come from (e.g. Huawei's
    // dbankcloud), which then don't count as a different origin (#3217).
    List<String> trustedApkHosts = const [];
    try {
      trustedApkHosts = SourceProvider()
          .getSource(app.url, overrideSource: app.overrideSource)
          .trustedApkHosts;
    } on ObtainiumError {
      // No source for the URL: compare against the app's own host only.
    }

    if (allowUserInteraction) {
      final bool needsPicker =
          !onlyUniversalAlternatives &&
          (urlsToSelectFrom.length > 1 || evenIfSingleChoice);
      final bool mightWarnOrigin =
          !settingsProvider.hideAPKOriginWarning &&
          (needsPicker ||
              (appFileUrl != null &&
                  ![
                    getHost(app.url),
                    'placeholder',
                    ...trustedApkHosts,
                  ].contains(getHost(appFileUrl.value))));
      if (needsPicker || mightWarnOrigin) {
        appFileUrl = await updateCoordinator.runInteractive(() async {
          MapEntry<String, String>? chosen = appFileUrl;
          final NavigatorState? navigator = globalNavigatorKey.currentState;
          if (needsPicker && navigator != null && navigator.mounted) {
            chosen = await showAppDialog(
              context: navigator.context,
              builder: (BuildContext ctx) {
                final Widget picker = AppFilePicker(
                  app: app,
                  initVal: chosen,
                  archs: archs,
                  pickAnyAsset: pickAnyAsset,
                );
                return dialogTheme == null
                    ? picker
                    : Theme(data: dialogTheme, child: picker);
              },
            );
          }
          // If the picked APK comes from an origin different from the source,
          // get user confirmation (if context provided).
          if (chosen != null &&
              ![
                getHost(app.url),
                'placeholder',
                ...trustedApkHosts,
              ].contains(getHost(chosen.value)) &&
              navigator != null &&
              navigator.mounted) {
            if (!settingsProvider.hideAPKOriginWarning &&
                await showAppDialog(
                      context: navigator.context,
                      builder: (BuildContext ctx) {
                        return APKOriginWarningDialog(
                          sourceUrl: app.url,
                          apkUrl: chosen!.value,
                        );
                      },
                    ) !=
                    true) {
              chosen = null;
            }
          }
          return chosen;
        });
      }
    }
    return appFileUrl;
  }

  // Filters app IDs into those that can be installed and those that are track-only,
  // refreshing stale data and confirming file URLs before returning.
  Future<(List<String>, List<String>)> _resolveAppsToInstall(
    List<String> appIds,
    bool allowUserInteraction,
    MultiAppMultiError errors, {
    ThemeData? dialogTheme,
  }) async {
    final List<String> appsToInstall = [];
    final List<String> trackOnlyAppsToUpdate = [];
    for (var id in appIds) {
      if (apps[id] == null) {
        throw ObtainiumError(tr('appNotFound'));
      }
      MapEntry<String, String>? apkUrl;
      final trackOnly = apps[id]!.app.settings.getBool('trackOnly');
      final refreshBeforeDownload = apps[id]!.needsRefreshBeforeDownload;
      if (refreshBeforeDownload) {
        // One app's failed refresh is recorded for that app and skips it,
        // rather than aborting the whole batch (upstream 00372b20).
        try {
          await checkUpdate(id);
        } catch (e) {
          errors.add(id, e, appName: apps[id]?.name);
          continue;
        }
      }
      // Added without a check (D10) and still not checked successfully: there
      // is no release to download, install or mark as installed yet.
      if (hasOnlyPlaceholderApks(apps[id]!.app)) {
        errors.add(
          id,
          ObtainiumError(tr('appNotCheckedYet'))..url = apps[id]!.app.url,
          appName: apps[id]?.name,
        );
        continue;
      }
      if (!trackOnly) {
        apkUrl = await confirmAppFileUrl(
          apps[id]!.app,
          false,
          allowUserInteraction: allowUserInteraction,
          dialogTheme: dialogTheme,
        );
      }
      if (apkUrl != null) {
        final url = apkUrl.value;
        final int urlInd = apps[id]!.app.apkUrls.indexWhere(
          (e) => e.value == url,
        );
        if (urlInd >= 0 && urlInd != apps[id]!.app.preferredApkIndex) {
          apps[id]!.app = apps[id]!.app.copyWith(preferredApkIndex: urlInd);
          await saveApps([apps[id]!.app]);
        }
        if (!allowUserInteraction &&
            verificationWouldBlockAgain(apps[id]!.app)) {
          unawaited(
            logs.add(
              'Skipping background update of $id: this release already failed '
              'a pre-install check (${apps[id]!.app.additionalSettings[needsAttentionCodeKey]}).',
            ),
          );
        } else if (allowUserInteraction ||
            await canInstallSilentlyInBackground(apps[id]!.app)) {
          appsToInstall.add(id);
        }
      }
      if (trackOnly) {
        trackOnlyAppsToUpdate.add(id);
      }
    }
    return (appsToInstall, trackOnlyAppsToUpdate);
  }

  /// Downloads APKs for [appIds] and installs them, silently when possible.
  /// Without a BuildContext, apps requiring user interaction are skipped
  /// and a notification is sent instead. Returns IDs of successfully downloaded apps.
  Future<List<String>> downloadAndInstallLatestApps(
    List<String> appIds,
    BuildContext? context, {
    NotificationsProvider? notificationsProvider,
    bool forceParallelDownloads = false,
    bool useExisting = true,
    ThemeData? dialogTheme,
  }) async {
    final List<String> claimedAppIds = updateCoordinator.claimApps(
      appIds,
      isDeferred: _isSelfUpdateListingKey,
    );
    if (claimedAppIds.isEmpty) {
      return const <String>[];
    }
    notify();

    final bool allowUserInteraction = context != null;
    if (notificationsProvider == null && allowUserInteraction) {
      final BuildContext? appContext = globalNavigatorKey.currentContext;
      if (appContext != null) {
        notificationsProvider = appContext.read<NotificationsProvider>();
      }
    }

    final MultiAppMultiError errors = MultiAppMultiError();
    final List<String> installedIds = [];
    final List<({String appName, String status, String? detail})>
    malwareScanSkips = [];

    try {
      var (appsToInstall, trackOnlyAppsToUpdate) = await _resolveAppsToInstall(
        claimedAppIds,
        allowUserInteraction,
        errors,
        dialogTheme: dialogTheme,
      );

      // Release claimed IDs that were skipped, cancelled, or errored during
      // resolution (track-only apps are released right after saving below).
      final Set<String> stillNeededIds = <String>{
        ...appsToInstall,
        ...trackOnlyAppsToUpdate,
      };
      final List<String> resolvedOutIds = claimedAppIds
          .where((id) => !stillNeededIds.contains(id))
          .toList();
      if (resolvedOutIds.isNotEmpty) {
        updateCoordinator.releaseApps(resolvedOutIds);
        notify();
      }

      // Mark all specified track-only apps as latest. Recorded as an explicit user
      // mark and saved without install-status correction: the user asked for this,
      // and correction would otherwise wipe the version right back out within this
      // same save for any track-only app whose package is absent from the device.
      if (trackOnlyAppsToUpdate.isNotEmpty) {
        final List<({App before, App after})> trackOnlyPairs =
            <({App before, App after})>[];
        final List<App> updatedTrackOnlyApps = trackOnlyAppsToUpdate.map((e) {
          final App before = apps[e]!.app;
          var a = acknowledgeSourceRelease(before);
          a = a.copyWith(
            additionalSettings: Map<String, dynamic>.from(a.additionalSettings)
              ..[trackOnlyUserMarkedInstalledKey] = true
              ..['trackOnlyUndeterminedInstalledVersion'] = false
              // Retire the legacy 2.9.7 reset sentinel, as the mass-mark action
              // does: its migration restores the device version (null here) and
              // would undo this mark on the next reconcile.
              ..remove(installStatusResetKey),
          );
          trackOnlyPairs.add((before: before, after: a));
          return a;
        }).toList();
        await saveApps(
          updatedTrackOnlyApps,
          attemptToCorrectInstallStatus: false,
        );
        for (final pair in trackOnlyPairs) {
          unawaited(
            recordTrackOnlyHistoryEntry(
              appBefore: pair.before,
              appAfter: pair.after,
              isBackground: !allowUserInteraction,
            ),
          );
        }
        updateCoordinator.releaseApps(trackOnlyAppsToUpdate);
        notify();
      }

      // Move Obtainium to the end of the line (let all other apps update first)
      appsToInstall = moveStrToEnd(
        appsToInstall,
        obtainiumId,
        strB: obtainiumTempId,
      );
      appsToInstall = moveStrToEnd(appsToInstall, '$obtainiumId.fdroid');
      appsToInstall = moveStrToEnd(appsToInstall, '$obtainiumId.debug');

      // Acquire install privileges once per distinct installer mode in this
      // request, serialized through the interactive prompt lock so overlapping
      // parallel update calls never race permission prompts (ObtainX#283).
      if (appsToInstall.isNotEmpty) {
        final Map<String, List<String>> idsByInstallerMode = {};
        for (final id in appsToInstall) {
          idsByInstallerMode
              .putIfAbsent(
                installerModeFor(apps[id]?.app, settingsProvider.installerMode),
                () => [],
              )
              .add(id);
        }
        final Set<String> refusedIds = {};
        for (final List<String> ids in idsByInstallerMode.values) {
          try {
            await updateCoordinator.runInteractive(
              () =>
                  getInstaller(apps[ids.first]?.app)
                      .ensurePermission(toastTheme: dialogTheme),
            );
          } catch (error) {
            for (final id in ids) {
              errors.add(id, error, appName: apps[id]?.name);
            }
            refusedIds.addAll(ids);
          }
        }
        if (refusedIds.isNotEmpty) {
          updateCoordinator.releaseApps(refusedIds);
          notify();
          appsToInstall = appsToInstall
              .where((id) => !refusedIds.contains(id))
              .toList();
          if (appsToInstall.isEmpty) throw errors;
        }
      }

      Future<void> installDownloadResult(_InstallResult result) async {
        if ((result.downloadedFile == null && result.downloadedDir == null) ||
            errors.appIdNames.containsKey(result.id)) {
          return;
        }
        try {
          final App? currentApp = apps[result.id]?.app;
          if (currentApp != null) {
            final installer = getInstaller(currentApp);
            // The stock installer and a third-party installer both need an
            // activity on screen: the system install prompt, or the other
            // app's own UI. Android blocks activity starts from the
            // background, so after a download that finished in the background,
            // post the "complete installation" notification and wait for the
            // user to come back first (#376). Running this inside the serial
            // install queue avoids stacking duplicate notifications when
            // multiple downloads finish while backgrounded.
            if (!result.willBeSilent &&
                allowUserInteraction &&
                notificationsProvider != null &&
                (installer.modeKey == 'system' ||
                    installer.modeKey == 'external')) {
              await waitForUserToReturnToForeground(notificationsProvider);
            }
          }
          await _installDownloadedApp(
            result.id,
            result.willBeSilent,
            result.downloadedFile,
            result.downloadedDir,
            installedIds,
            errors,
            allowUserInteraction,
            notificationsProvider,
            dialogTheme,
          );
        } on MalwareScanBlockedError catch (error) {
          malwareScanSkips.add((
            appName: apps[result.id]?.name ?? result.id,
            status: error.status,
            detail: error.detail,
          ));
        } catch (error) {
          errors.add(result.id, error, appName: apps[result.id]?.name);
        }
      }

      Future<void> runSingleApp(String id) async {
        String resolvedId = id;
        try {
          final _InstallResult result = await _downloadAppForInstall(
            id,
            allowUserInteraction,
            notificationsProvider,
            useExisting,
            errors,
            dialogTheme,
          );
          resolvedId = result.id;
          if ((result.downloadedFile == null && result.downloadedDir == null) ||
              errors.appIdNames.containsKey(result.id)) {
            return;
          }
          await updateCoordinator.enqueueInstall(
            () => installDownloadResult(result),
            deferUntilNonDeferredDone: _isSelfUpdateListingKey(id),
          );
        } finally {
          if (apps[id]?.downloadProgress !=
              _awaitingThirdPartyInstallSentinel) {
            apps[id]?.downloadProgress = null;
          }
          if (resolvedId != id &&
              apps[resolvedId]?.downloadProgress !=
                  _awaitingThirdPartyInstallSentinel) {
            apps[resolvedId]?.downloadProgress = null;
          }
          updateCoordinator.releaseApp(id);
          notify();
        }
      }

      if (!forceParallelDownloads && !settingsProvider.parallelDownloads) {
        for (final id in appsToInstall) {
          await runSingleApp(id);
        }
      } else {
        await Future.wait(appsToInstall.map(runSingleApp));
      }
    } finally {
      // Safety net: ensure no claimed app or progress indicator leaks if an
      // unexpected exception aborted the flow early.
      for (final String id in claimedAppIds) {
        if (apps[id]?.downloadProgress != _awaitingThirdPartyInstallSentinel) {
          apps[id]?.downloadProgress = null;
        }
      }
      updateCoordinator.releaseApps(claimedAppIds);
      notify();
    }

    if (malwareScanSkips.isNotEmpty && notificationsProvider != null) {
      unawaited(
        notificationsProvider.notify(
          MalwareScanSkippedNotification(malwareScanSkips),
        ),
      );
    }

    if (errors.idsByErrorString.isNotEmpty) {
      throw errors;
    }

    return installedIds;
  }

  Future<List<String>> downloadAppAssets(
    List<String> appIds, {
    bool forceParallelDownloads = false,
    ThemeData? dialogTheme,
  }) async {
    final BuildContext? appContext = globalNavigatorKey.currentContext;
    if (appContext == null) {
      throw ObtainiumError(tr('unknown'));
    }
    final NotificationsProvider notificationsProvider = appContext
        .read<NotificationsProvider>();
    final List<MapEntry<MapEntry<String, String>, App>> filesToDownload = [];
    for (var id in appIds) {
      if (apps[id] == null) {
        throw ObtainiumError(tr('appNotFound'));
      }
      MapEntry<String, String>? fileUrl;
      final refreshBeforeDownload = apps[id]!.needsRefreshBeforeDownload;
      if (refreshBeforeDownload) {
        await checkUpdate(id);
      }
      // Added without a check (D10) and still not checked successfully.
      if (hasOnlyPlaceholderApks(apps[id]!.app)) {
        throw ObtainiumError(tr('appNotCheckedYet'))..url = apps[id]!.app.url;
      }
      if (apps[id]!.app.apkUrls.isNotEmpty ||
          apps[id]!.app.otherAssetUrls.isNotEmpty) {
        final MapEntry<String, String>? tempFileUrl = await confirmAppFileUrl(
          apps[id]!.app,
          true,
          allowUserInteraction: true,
          evenIfSingleChoice: true,
          dialogTheme: dialogTheme,
        );
        if (tempFileUrl != null) {
          final s = SourceProvider().getSource(
            apps[id]!.app.url,
            overrideSource: apps[id]!.app.overrideSource,
          );
          final additionalSettingsPlusSourceConfig = await s
              .buildMergedSettings(
                apps[id]!.app.additionalSettings,
                settingsProvider,
              );
          fileUrl = MapEntry(
            tempFileUrl.key,
            await s.assetUrlPrefetchModifier(
              await s.generalReqPrefetchModifier(
                tempFileUrl.value,
                additionalSettingsPlusSourceConfig,
              ),
              apps[id]!.app.url,
              additionalSettingsPlusSourceConfig,
            ),
          );
        }
      }
      if (fileUrl != null) {
        filesToDownload.add(MapEntry(fileUrl, apps[id]!.app));
      }
    }

    // Prepare to download+install Apps
    final MultiAppMultiError errors = MultiAppMultiError();
    final List<String> downloadedIds = [];

    if (!forceParallelDownloads && !settingsProvider.parallelDownloads) {
      for (var urlWithApp in filesToDownload) {
        await _downloadAssetFile(
          urlWithApp.key,
          urlWithApp.value,
          errors,
          downloadedIds,
          notificationsProvider,
        );
      }
    } else {
      await Future.wait(
        filesToDownload.map(
          (urlWithApp) => _downloadAssetFile(
            urlWithApp.key,
            urlWithApp.value,
            errors,
            downloadedIds,
            notificationsProvider,
          ),
        ),
      );
    }
    if (errors.idsByErrorString.isNotEmpty) {
      throw errors;
    }
    return downloadedIds;
  }

  List<FileSystemEntity> _preferMatchingApk(
    List<FileSystemEntity> apks,
    String appId,
  ) {
    FileSystemEntity? temp;
    apks.removeWhere((element) {
      final bool res = element.uri.pathSegments.last.startsWith(appId);
      if (res) {
        temp = element;
      }
      return res;
    });
    if (temp != null) {
      apks = [temp!, ...apks];
    }
    return apks;
  }

  Future<void> _installDownloadedApp(
    String id,
    bool willBeSilent,
    DownloadedApk? downloadedFile,
    DownloadedDir? downloadedDir,
    List<String> installedIds,
    MultiAppMultiError errors,
    bool allowUserInteraction,
    NotificationsProvider? notificationsProvider,
    ThemeData? toastTheme,
  ) async {
    final appEntry = apps[id];
    if (appEntry == null) return;
    // Nothing to install (e.g. the download was cancelled): skip silently.
    if (downloadedFile == null && downloadedDir == null) return;
    // Installation has actually begun: show an indeterminate busy indicator
    // rather than a frozen percentage. If a VirusTotal scan will run first, lead
    // with "Scanning" so the indicator doesn't flash "Installing" before the scan
    // (the scan step later flips this to "Flagged"/"Installing" as appropriate).
    appEntry.downloadProgress = willScanApkWithVirusTotal(appEntry.app)
        ? _scanningProgressSentinel
        : _installingProgressSentinel;
    notify();
    try {
      bool sayInstalled = true;
      final NotificationsProvider? firstInstallNotificationsProvider =
          appEntry.installedInfo == null && allowUserInteraction
          ? notificationsProvider
          : null;
      final String installerModeKey = getInstaller(appEntry.app).modeKey;
      // Only the stock session-based installer needs the background-completion
      // workaround (its install await never returns in the background).
      final bool needBGWorkaround =
          willBeSilent && !allowUserInteraction && installerModeKey == 'system';
      // One option set for every install path, background ones included
      // (INST-29): the installer of record (D14; Shizuku and Root read it,
      // Dhizuku ignores it) and update ownership for a first install
      // (upstream #3445; Shizuku and Dhizuku).
      final Map<String, dynamic> installOptions = {
        'installerPackageName': installerPackageNameForApp(
          appEntry.app,
          googlePlayDefault: settingsProvider.shizukuPretendToBeGooglePlay,
        ),
        'requestUpdateOwnership': appEntry.installedInfo == null,
      };
      if (downloadedFile != null) {
        if (needBGWorkaround) {
          final bool proceedAfterVerification =
              await _runPreInstallVerification(
                appId: id,
                primaryFile: downloadedFile.file,
                showMalwareScanDialog: false,
                cleanupOnSkip: () {
                  try {
                    if (downloadedFile.file.existsSync()) {
                      downloadedFile.file.deleteSync();
                    }
                  } catch (_) {}
                },
              );
          if (!proceedAfterVerification) return;
          sayInstalled = await _awaitBackgroundInstall(
            id,
            appEntry,
            () => installApk(
              downloadedFile,
              null,
              needsBGWorkaround: true,
              installOptions: installOptions,
              skipMalwareScan: true,
            ),
          );
        } else {
          sayInstalled = await installApk(
            downloadedFile,
            firstInstallNotificationsProvider,
            installOptions: installOptions,
            showMalwareScanDialog: allowUserInteraction,
            toastTheme: toastTheme,
          );
        }
      } else {
        if (needBGWorkaround) {
          final List<File> extractedApks = _extractedApkFiles(downloadedDir!);
          final bool proceedAfterVerification =
              await _runPreInstallVerification(
                appId: id,
                primaryFile: downloadedDir.file,
                showMalwareScanDialog: false,
                signingApkFiles: extractedApks,
                additionalScanFiles: _splitScanFiles(
                  downloadedDir,
                  extractedApks,
                ),
                cleanupOnSkip: () {
                  try {
                    if (downloadedDir.file.existsSync()) {
                      downloadedDir.file.deleteSync();
                    }
                    if (downloadedDir.extracted.existsSync()) {
                      downloadedDir.extracted.deleteSync(recursive: true);
                    }
                  } catch (_) {}
                },
              );
          if (!proceedAfterVerification) return;
          sayInstalled = await _awaitBackgroundInstall(
            id,
            appEntry,
            () => installApkDir(
              downloadedDir,
              null,
              needsBGWorkaround: true,
              installOptions: installOptions,
              skipPreInstallVerification: true,
            ),
          );
        } else {
          sayInstalled = await installApkDir(
            downloadedDir!,
            firstInstallNotificationsProvider,
            installOptions: installOptions,
            showMalwareScanDialog: allowUserInteraction,
            toastTheme: toastTheme,
          );
        }
      }
      if (willBeSilent && !allowUserInteraction) {
        if (installerModeKey == 'system' && !sayInstalled) {
          // Stock background install couldn't be confirmed within the polling
          // window, so report it as a best-effort attempt rather than a result.
          unawaited(
            notificationsProvider?.notify(
              SilentUpdateAttemptNotification([appEntry.app], id: id.hashCode),
            ),
          );
        } else {
          unawaited(
            notificationsProvider?.notify(
              SilentUpdateNotification(
                [appEntry.app],
                sayInstalled,
                id: id.hashCode,
              ),
            ),
          );
        }
      }
      if (sayInstalled) {
        installedIds.add(id);
        // Dismiss the update notification since the app was successfully installed
        unawaited(notificationsProvider?.cancel(updateNotificationId));
      }
    } finally {
      // Leave the awaiting-third-party indicator alone; it outlives the handoff
      // on purpose and clears itself on the package broadcast or its own timer.
      if (appEntry.downloadProgress != _awaitingThirdPartyInstallSentinel) {
        appEntry.downloadProgress = null;
      }
      notify();
    }
  }

  Future<_InstallResult> _downloadAppForInstall(
    String id,
    bool allowUserInteraction,
    NotificationsProvider? notificationsProvider,
    bool useExisting,
    MultiAppMultiError errors,
    ThemeData? toastTheme,
  ) async {
    bool willBeSilent = false;
    DownloadedApk? downloadedFile;
    DownloadedDir? downloadedDir;
    try {
      final downloadedArtifact = await downloadApp(
        apps[id]!.app,
        allowUserInteraction: allowUserInteraction,
        notificationsProvider: notificationsProvider,
        useExisting: useExisting,
      );
      if (downloadedArtifact is DownloadedApk) {
        downloadedFile = downloadedArtifact;
      } else if (downloadedArtifact is DownloadedDir) {
        downloadedDir = downloadedArtifact;
      } else {
        throw ObtainiumError(tr('downloadFailed'))..url = apps[id]?.app.url;
      }
      id = downloadedFile?.appId ?? downloadedDir?.appId ?? id;
      // Bridge download-to-install gap so the Dismissible stays disabled.
      // Use 100 (download complete) rather than -1 (installing) so the UI
      // doesn't report "Installing" before installation actually begins.
      apps[id]?.downloadProgress = _downloadCompleteProgress.toDouble();
      notify();
      willBeSilent = await canInstallSilently(apps[id]!.app);
    } catch (e) {
      // A user-cancelled download is not an error; skip it silently.
      if (e is! CancellationException) {
        errors.add(id, e, appName: apps[id]?.name);
      }
      downloadedFile = null;
      downloadedDir = null;
      if (apps[id] != null) {
        apps[id]!.downloadProgress = null;
        notify();
      }
    }
    return _InstallResult(
      id: id,
      willBeSilent: willBeSilent,
      downloadedFile: downloadedFile,
      downloadedDir: downloadedDir,
    );
  }

  Future<void> _downloadAssetFile(
    MapEntry<String, String> fileUrl,
    App app,
    MultiAppMultiError errors,
    List<String> downloadedIds,
    NotificationsProvider notificationsProvider,
  ) async {
    final AppSource source = SourceProvider().getSource(
      app.url,
      overrideSource: app.overrideSource,
    );
    // One entry can hold a split APK set (base first, then splits; upstream
    // #3298), so each URL is saved as its own file. Only a lone file offers
    // the Install action: half a split set can't be installed.
    final List<String> urls = splitMultiApkUrl(fileUrl.value);
    for (var i = 0; i < urls.length; i++) {
      final String url = urls[i];
      final String fileName = i == 0
          ? fileUrl.key
          : (Uri.tryParse(url)?.pathSegments.lastOrNull ??
                '${fileUrl.key}-split$i');
      // Keyed to the listing and URL, so two listings' downloads, or two
      // assets with one display name, never share a notification.
      final String notificationKey = '${app.listingKey}|$url';
      try {
        final String downloadPath = '${await getStorageRootPath()}/Download';
        final File downloadedFile = await downloadFileWithRetry(
          url,
          fileName,
          true,
          (double? progress, [int? received, int? total]) {
            unawaited(
              notificationsProvider.notify(
                DownloadNotification(
                  fileName,
                  progress?.ceil() ?? 0,
                  idKey: notificationKey,
                  receivedBytes: received,
                  totalBytes: total,
                ),
              ),
            );
          },
          downloadPath,
          headers: await source.getRequestHeaders(
            app.additionalSettings,
            url,
            forAPKDownload: AppSource.isApkOrContainerFile(fileName),
          ),
          useExisting: false,
          allowInsecure: app.settings.getBool('allowInsecure'),
          allowInsecureRedirects: source.allowInsecureRedirects,
          certificatePinning: settingsProvider.enableCertificatePinning,
          logs: logs,
          // No native download service covers asset downloads (#2894).
          holdRetry: !isBg,
        );
        unawaited(
          notificationsProvider.notify(
            DownloadedNotification(
              fileName,
              url,
              installFilePath:
                  urls.length == 1 &&
                      AppSource.isApkOrContainerFile(
                        downloadedFile.path,
                        includeArchives: true,
                        includeTarballs: true,
                      )
                  ? downloadedFile.path
                  : null,
              appId: app.listingKey,
            ),
          ),
        );
        downloadedIds.add(fileName);
      } catch (e) {
        if (e is! CancellationException) {
          errors.add(fileName, e);
        }
      } finally {
        unawaited(
          notificationsProvider.cancel(
            DownloadNotification.idForKey(notificationKey),
          ),
        );
      }
    }
  }

  /// Hands a file downloaded to the public Download folder off to the device's
  /// default handler for it, driven by the Install action on the
  /// download-complete notification. This is the same outcome as the user
  /// tapping the file in a file manager: ObtainX plays no part in resolving,
  /// extracting, verifying, or installing it, and takes no further part once
  /// the handoff intent is launched.
  Future<void> installDownloadedAssetFile(String filePath) async {
    if (!File(filePath).existsSync()) {
      unawaited(
        LogsProvider().add(
          'Install notification tapped for missing file: $filePath',
          level: LogLevel.error,
        ),
      );
      return;
    }
    await viewInstallableFile(filePath);
  }

  /// Verifies a downloaded GitHub artifact's SHA-256 against its build
  /// attestation. Returns a [githubAttestationStatus*] value, or null when the
  /// app's source is not GitHub.
  Future<String?> verifyGitHubAttestation(
    App app,
    File file, {
    Future<String> Function()? calculateDigest,
  }) async {
    final AppSource source = SourceProvider().getSource(
      app.url,
      overrideSource: app.overrideSource,
    );
    if (source is! GitHub) {
      return null;
    }
    try {
      final String standardizedUrl = source.standardizeUrl(app.url);
      final String sha256Digest =
          await (calculateDigest?.call() ?? sha256FileOffIsolate(file.path));
      return await source.getAttestationStatusForSha256Digest(
        standardizedUrl,
        sha256Digest,
        app.additionalSettings,
      );
    } catch (e) {
      unawaited(
        logs.add('Error verifying GitHub attestation: ${e.toString()}'),
      );
    }
    return githubAttestationStatusError;
  }

  /// Whether a VirusTotal scan will actually run for [app]'s next install: the
  /// global feature toggle is on with a validated API key, AND this app has not
  /// been excluded by switching its per-app [enableVirusTotalScanKey] off. The
  /// per-app exclusion exists for apps whose source already publishes its own
  /// scan results, and for APKs too large to be worth uploading (VirusTotal caps
  /// uploads at 650MB even via the upload_url flow).
  ///
  /// `defaultValue: true` is load-bearing - see [enableVirusTotalScanKey]. This is
  /// the only place the key is read.
  ///
  /// The per-app check deliberately comes before the debug force so the exclusion
  /// can be exercised in debug builds.
  bool willScanApkWithVirusTotal(App app) {
    if (!app.settings.getBool(enableVirusTotalScanKey, defaultValue: true)) {
      return false;
    }
    if (kDebugMode && debugForceFlaggedMalwareScan) {
      return true;
    }
    return virusTotalScanningAvailable(settingsProvider);
  }

  /// Scans a downloaded APK with VirusTotal, when scanning is enabled and an API
  /// key is configured. A null `status` means no scan was attempted (feature off
  /// or unconfigured) — callers must treat that as a no-op, distinct from a real
  /// [malwareScanStatusError]. Unlike the pre-immutability fork version this no
  /// longer mutates [app]; the caller applies the returned detail/reportUrl via
  /// copyWith.
  Future<({String? status, String? detail, String? reportUrl})>
  scanApkWithVirusTotal(
    App app,
    File file, {
    Future<String> Function()? calculateDigest,
  }) async {
    if (!willScanApkWithVirusTotal(app)) {
      return (status: null, detail: null, reportUrl: null);
    }
    if (kDebugMode && debugForceFlaggedMalwareScan) {
      final hash =
          await (calculateDigest?.call() ?? sha256FileOffIsolate(file.path));
      return (
        status: malwareScanStatusFlagged,
        detail:
            '3/70 security vendors flagged this file (TEST result - '
            'debugForceFlaggedMalwareScan is on)',
        reportUrl: 'https://www.virustotal.com/gui/file/$hash',
      );
    }
    final String apiKey = settingsProvider.getSettingString(
      virusTotalApiKeyKey,
    )!;
    try {
      final hash =
          await (calculateDigest?.call() ?? sha256FileOffIsolate(file.path));
      final result = await VirusTotalScanner().scan(
        file,
        hash.toString(),
        apiKey,
      );
      return (
        status: result.status,
        detail: result.detail,
        reportUrl: result.reportUrl,
      );
    } catch (e) {
      unawaited(
        logs.add('Error scanning APK with VirusTotal: ${e.toString()}'),
      );
      return (
        status: malwareScanStatusError,
        detail: tr('virusTotalErrorGeneric', args: [e.toString()]),
        reportUrl: null,
      );
    }
  }

  /// [scanApkWithVirusTotal] with the "Scanning with VirusTotal" busy state
  /// showing while it works. Also used for a user-requested rescan, where the
  /// previous round left the "Flagged" state on screen.
  Future<({String? status, String? detail, String? reportUrl})>
  _scanApkWithVirusTotalShowingProgress(
    String appId,
    App app,
    File primaryFile, {
    Future<String> Function()? calculateDigest,
  }) async {
    if (willScanApkWithVirusTotal(app)) {
      apps[appId]?.downloadProgress = _scanningProgressSentinel;
      notify();
    }
    return scanApkWithVirusTotal(
      app,
      primaryFile,
      calculateDigest: calculateDigest,
    );
  }

  /// Acts on a [scanApkWithVirusTotal] result: `clean` never interrupts;
  /// `flagged`/`error` pause with a decision dialog when someone is watching
  /// ([showMalwareScanDialog]), or skip the app (throwing
  /// [MalwareScanBlockedError]) when there is no one to ask.
  ///
  /// [cleanupOnSkip] deletes whatever was downloaded, but it only runs for a
  /// `flagged` verdict. An `error` status means VirusTotal never returned a
  /// verdict at all (offline, rate limited, key rejected, VT still analyzing
  /// past our poll window) — the APK is then no more suspect than one downloaded
  /// with scanning switched off, so deleting it buys no safety while costing the
  /// user a full re-download (see issue #240). Keeping it makes a retry nearly
  /// free: [downloadFile]'s `useExisting` path returns the cached APK, and
  /// VirusTotal's by-hash lookup usually has a finished analysis by then.
  ///
  /// Returns [_MalwareScanGateDecision.proceed] to install,
  /// [_MalwareScanGateDecision.declined] when the watching user cancelled (a
  /// deliberate choice, not a failure — callers must return quietly rather than
  /// throw), or [_MalwareScanGateDecision.retryScan] when they asked to scan the
  /// same file again (only offered for `error`).
  Future<_MalwareScanGateDecision> _handleMalwareScanResult({
    required App app,
    required String status,
    String? detail,
    String? reportUrl,
    required bool showMalwareScanDialog,
    ThemeData? toastTheme,
    required void Function() cleanupOnSkip,
  }) async {
    if (status == malwareScanStatusClean) {
      if (showMalwareScanDialog) {
        showAppToast(
          tr('malwareScanCleanToast', args: [app.finalName]),
          type: ToastType.success,
          theme: toastTheme,
        );
      }
      return _MalwareScanGateDecision.proceed;
    }
    final bool deleteDownloadOnSkip = status == malwareScanStatusFlagged;
    if (showMalwareScanDialog) {
      final NavigatorState? navigator = globalNavigatorKey.currentState;
      if (navigator == null || !navigator.mounted) {
        return _MalwareScanGateDecision.proceed;
      }
      final ThemeData dialogTheme = Theme.of(navigator.context);
      final MalwareScanDialogChoice? choice =
          await showAppDialog<MalwareScanDialogChoice>(
            context: navigator.context,
            barrierDismissible: false,
            builder: (BuildContext ctx) => Theme(
              data: dialogTheme,
              child: MalwareScanWarningDialog(
                appName: app.finalName,
                status: status,
                detail: detail,
                reportUrl: reportUrl,
              ),
            ),
          );
      if (choice == MalwareScanDialogChoice.installAnyway) {
        return _MalwareScanGateDecision.proceed;
      }
      if (choice == MalwareScanDialogChoice.retryScan) {
        return _MalwareScanGateDecision.retryScan;
      }
      if (deleteDownloadOnSkip) cleanupOnSkip();
      return _MalwareScanGateDecision.declined;
    }
    if (deleteDownloadOnSkip) cleanupOnSkip();
    // A flagged APK is flagged again on every background retry, so without this
    // the app silently stops updating. A scan that only failed to finish isn't
    // recorded: the next try can get a verdict.
    if (status == malwareScanStatusFlagged) {
      await _rememberBlockingAttention(
        app.listingKey,
        needsAttentionMalwareFlagged,
        detail: app.latestVersion,
      );
    }
    throw MalwareScanBlockedError(status, detail, appName: app.finalName);
  }

  Uri? _documentUriFromSafPluginResult(dynamic pluginResult) {
    if (pluginResult == null) return null;
    if (pluginResult is Map) {
      return Uri.parse(
        Map<String, dynamic>.from(pluginResult)['uri'] as String,
      );
    }
    return (pluginResult as dynamic).uri as Uri?;
  }

  /// Writes [source] into the SAF tree as [displayName] without loading the
  /// whole file into memory. Replaces an existing document with the same name.
  ///
  /// The copy runs off the Android main thread
  /// ([NativeFeatures.copyFileToDocument]). The background worker's engine
  /// can't reach that, so there the file goes through the plugin a chunk at a
  /// time, each write on the main thread.
  Future<bool> _chunkedCopyApkToSafTree(
    File source,
    Uri treeUri,
    String displayName, {
    String? mimeType,
  }) async {
    final String resolvedMime =
        mimeType ??
        (displayName.toLowerCase().endsWith('.apk')
            ? 'application/vnd.android.package-archive'
            : (displayName.toLowerCase().endsWith('.zip')
                  ? 'application/zip'
                  : (displayName.toLowerCase().endsWith('.json')
                        ? 'application/json'
                        : '*/*')));
    try {
      return await NativeFeatures.copyFileToDocument(
        source,
        treeUri,
        displayName,
        mimeType: resolvedMime,
      );
    } on MissingPluginException {
      // The background worker: copy with the plugin below.
    }
    final Uri? existingUri = await NativeFeatures.findDocument(
      treeUri,
      displayName,
    );
    if (existingUri != null) {
      await NativeFeatures.deleteDocument(
        existingUri,
        allowPluginFallback: isBg,
      );
    }
    Uri? documentUri;
    var isFirstChunk = true;
    await for (final List<int> chunk in source.openRead()) {
      final Uint8List bytes = Uint8List.fromList(chunk);
      if (isFirstChunk) {
        final dynamic created = await saf.createFile(
          treeUri,
          mimeType: resolvedMime,
          displayName: displayName,
          bytes: bytes,
        );
        isFirstChunk = false;
        documentUri = _documentUriFromSafPluginResult(created);
        if (documentUri == null) {
          return false;
        }
      } else {
        await saf.writeToFile(
          documentUri!,
          bytes: bytes,
          mode: FileMode.append,
        );
      }
    }
    if (isFirstChunk) {
      final dynamic created = await saf.createFile(
        treeUri,
        mimeType: resolvedMime,
        displayName: displayName,
        bytes: Uint8List(0),
      );
      return _documentUriFromSafPluginResult(created) != null;
    }
    return true;
  }

  /// Bundle SAF copy + delete for XAPK/ZIP/tarball installs (off the critical
  /// path). Ports main's `_finalizeDownloadedDirDisposition` bundle handling to
  /// this branch's split-file [installApkDir]: when "Save downloaded APK copies"
  /// is on and a folder resolves, [DownloadedDir.file] is copied to the save
  /// folder BEFORE it is deleted, and the delete is gated on a successful copy.
  /// When the feature is off, the bundle is deleted exactly as before.
  /// ([DownloadedDir.extracted] is disposed separately by [installApkDir]'s
  /// finally.)
  Future<void> _disposeDownloadedBundle(
    DownloadedDir dir,
    bool somethingInstalled,
  ) async {
    // A split set has no bundle file: [dir.file] is its base APK, inside the
    // extracted directory [installApkDir] removes with every part. Half a set
    // is neither worth keeping for a retry nor installable from the APK save
    // folder, so there is nothing to keep or copy.
    if (dir.type == DownloadedDirType.splitApks) return;
    // Feature OFF (or non-Android): keep the bundle after a failed install so a
    // retry can reuse it — delete only when something installed or the version
    // was skipped (parity with main's !saveApkCopies branch). With no save
    // folder ever picked, the feature is off too, as the Import/Export page
    // shows it; keeping bundles for recovery is for a folder that can't be
    // reached.
    if (!Platform.isAndroid ||
        !settingsProvider.saveDownloadedApkCopies ||
        await settingsProvider.getApkSaveDir(requireAccess: false) == null) {
      final App? appForSave = apps[dir.appId]?.app;
      final bool skipLatest =
          appForSave != null && isSkipActiveForCurrentLatest(appForSave);
      if (somethingInstalled || skipLatest) {
        unawaited(dir.file.delete());
      }
      return;
    }
    try {
      final App? appForSave = apps[dir.appId]?.app;
      final bool saveApkCopiesEnabled =
          settingsProvider.saveDownloadedApkCopies;
      final Uri? resolvedApkSaveUri = saveApkCopiesEnabled
          ? await settingsProvider.getApkSaveDir(warnIfInaccessible: true)
          : null;
      var bundleCopiedOk = false;
      if (saveApkCopiesEnabled &&
          appForSave != null &&
          resolvedApkSaveUri != null &&
          dir.file.existsSync()) {
        try {
          bundleCopiedOk = await _chunkedCopyApkToSafTree(
            dir.file,
            resolvedApkSaveUri,
            storeFacingDownloadDisplayNameForApp(
              appForSave,
              release: dir.release,
            ),
          );
        } catch (exception, stackTrace) {
          unawaited(
            logs.add(
              'APK save folder copy failed: ${exception.toString()}\n$stackTrace',
              level: LogLevel.error,
            ),
          );
          showError(
            tr('apkSaveFolderCopyFailed'),
            fixTarget: AppFixTarget.backupApkSaveFolder,
          );
        }
      }
      final bool skipLatest =
          appForSave != null && isSkipActiveForCurrentLatest(appForSave);
      final bool shouldDeleteBundle;
      if (!saveApkCopiesEnabled) {
        shouldDeleteBundle = somethingInstalled || skipLatest;
      } else if (resolvedApkSaveUri != null &&
          appForSave != null &&
          dir.file.existsSync()) {
        // A configured, reachable save folder: only delete once the copy landed.
        shouldDeleteBundle =
            bundleCopiedOk && (somethingInstalled || skipLatest);
      } else {
        // Feature on but folder unreachable: keep the bundle after a successful
        // install (so the user can still recover it), delete only when skipped.
        shouldDeleteBundle = somethingInstalled ? false : skipLatest;
      }
      if (shouldDeleteBundle && dir.file.existsSync()) {
        try {
          dir.file.deleteSync();
        } catch (_) {}
      }
    } catch (exception, stackTrace) {
      unawaited(
        logs.add(
          'Post-install bundle disposition failed: ${exception.toString()}\n$stackTrace',
          level: LogLevel.error,
        ),
      );
    }
  }

  /// Per-APK SAF copy + delete after a successful single-APK install (off the
  /// critical path). Ports main's `_disposeInstalledApkFilesAfterSession`
  /// primary-file handling: the installed APK is copied to the save folder
  /// BEFORE it is deleted, and the delete is gated on a successful copy. Only
  /// invoked when the save-copies feature is on and a folder resolved; the
  /// feature-off delete happens inline at the call site, unchanged.
  Future<void> _saveInstalledApkCopyThenMaybeDelete({
    required String appId,
    required File primaryFile,
    required bool installReportedOk,
    required Uri apkSaveTreeUri,
    InstallReleaseSnapshot? release,
  }) async {
    try {
      final App? appRef = apps[appId]?.app;
      final bool skipLatest =
          appRef != null && isSkipActiveForCurrentLatest(appRef);
      var copiedOk = false;
      if (appRef != null && primaryFile.existsSync()) {
        try {
          copiedOk = await _chunkedCopyApkToSafTree(
            primaryFile,
            apkSaveTreeUri,
            storeFacingDownloadDisplayNameForApp(appRef, release: release),
          );
        } catch (exception, stackTrace) {
          unawaited(
            logs.add(
              'APK save folder copy failed: ${exception.toString()}\n$stackTrace',
              level: LogLevel.error,
            ),
          );
          showError(
            tr('apkSaveFolderCopyFailed'),
            fixTarget: AppFixTarget.backupApkSaveFolder,
          );
        }
      }
      // hasSaveFolder is always true here (caller only invokes with a resolved
      // save URI), so mirror main's hasSaveFolder branch directly.
      final bool deletePrimary = copiedOk && (installReportedOk || skipLatest);
      if (deletePrimary && primaryFile.existsSync()) {
        try {
          primaryFile.deleteSync();
        } catch (_) {}
      }
    } catch (exception, stackTrace) {
      unawaited(
        logs.add(
          'Post-install APK disposition failed: ${exception.toString()}\n$stackTrace',
          level: LogLevel.error,
        ),
      );
    }
  }

  /// Runs the pre-install verification gauntlet for [appId]: reproducible-build
  /// enforcement, GitHub attestation verify/enforce, and VirusTotal scanning.
  /// Persists attestation/malware status via copyWith + saveApps. Returns true
  /// to proceed, false when a watching user declined a flagged/errored scan;
  /// throws [ObtainiumError] for an enforcement block and
  /// [MalwareScanBlockedError] for a silent (background) skip.
  Future<bool> _runPreInstallVerification({
    required String appId,
    required File primaryFile,
    required bool showMalwareScanDialog,
    ThemeData? toastTheme,
    required void Function() cleanupOnSkip,

    /// The APKs whose signing certificates are checked: [primaryFile] when
    /// null. [installApkDir] passes a container's extracted APKs here.
    List<File>? signingApkFiles,

    /// Further files the VirusTotal scan covers too: the splits of a split
    /// set downloaded from separate URLs (v1.6.17 sync D6).
    List<File> additionalScanFiles = const [],
  }) async {
    final AppInMemory? appInMemory = apps[appId];
    if (appInMemory == null) return true;
    App app = appInMemory.app;

    // Signing certificate (v1.6.17 sync D5). Local and cheap, so before the
    // network checks: a blocked APK costs no VirusTotal request.
    if (!await _verifySigningCertificates(
      appInMemory: appInMemory,
      app: app,
      apkFiles: signingApkFiles ?? [primaryFile],
      interactive: showMalwareScanDialog,
      cleanupOnSkip: cleanupOnSkip,
    )) {
      return false;
    }
    // Both checks verify the same artifact. Keep this cache local to this
    // verification attempt; a user-requested retry computes a fresh digest.
    Future<String>? pendingDigest;
    Future<String> calculateDigest() {
      return pendingDigest ??= sha256FileOffIsolate(primaryFile.path);
    }

    final AppSource source = SourceProvider().getSource(
      app.url,
      overrideSource: app.overrideSource,
    );

    // Reproducible-build enforcement. Only a "not reproducible" verdict is
    // final for this release; no data yet, or a failed lookup, can pass later.
    if (reproducibleBuildEnforcementBlocksInstall(app, source)) {
      cleanupOnSkip();
      if (reproducibleBuildStatusForEnforcement(app) ==
          reproducibleBuildStatusNotReproducible) {
        await _rememberBlockingAttention(
          appId,
          needsAttentionNotReproducible,
          detail: app.latestVersion,
        );
      }
      throw ObtainiumError(reproducibleBuildEnforcedBlockedMessage());
    }

    // GitHub attestation verification (+ optional enforcement).
    if (source is GitHub &&
        source.shouldVerifyAttestations(
          app.additionalSettings,
          settingsProvider,
        )) {
      final String? attestationStatus = await verifyGitHubAttestation(
        app,
        primaryFile,
        calculateDigest: calculateDigest,
      );
      app = app.copyWith(latestAttestationStatus: attestationStatus);
      if (apps[appId] != null) {
        apps[appId]!.app = app;
      }
      await saveApps([app], updateInstalledInfo: false);
      if (source.shouldEnforceAttestations(
            app.additionalSettings,
            settingsProvider,
          ) &&
          attestationStatus != githubAttestationStatusVerified) {
        cleanupOnSkip();
        // No attestation for this file stays that way; a lookup that failed
        // can succeed next time.
        if (attestationStatus == githubAttestationStatusUnsupported) {
          await _rememberBlockingAttention(
            appId,
            needsAttentionNoAttestation,
            detail: app.latestVersion,
          );
        }
        throw ObtainiumError(
          githubAttestationEnforcedBlockedMessage(attestationStatus),
        );
      }
    }

    // VirusTotal malware scan. Surface "Scanning with VirusTotal" while it runs
    // (the caller set "Installing"/"Scanning" up front, but the scan is the part
    // that actually takes time), then reflect a flagged/errored result as
    // "Flagged" before prompting the user to decide. "Retry scan" loops back
    // through the same scan → persist → prompt cycle against the same file: the
    // by-hash lookup usually finds a finished analysis on the second pass, which
    // is exactly why a merely-failed scan keeps the APK instead of deleting it.
    // Every file of a split set is scanned, each through the same prompt. A
    // file's newest result (a retry) replaces its earlier one; the release
    // keeps the worst final result across files.
    int worstFinishedSeverity = -1;
    for (final File scanFile in [primaryFile, ...additionalScanFiles]) {
      var scan = await _scanApkWithVirusTotalShowingProgress(
        appId,
        app,
        scanFile,
        calculateDigest: identical(scanFile, primaryFile)
            ? calculateDigest
            : null,
      );
      int fileSeverity = -1;
      while (scan.status != null) {
        fileSeverity = _malwareScanSeverity(scan.status);
        if (fileSeverity >= worstFinishedSeverity) {
          app = app.copyWith(
            latestMalwareScanStatus: scan.status,
            latestMalwareScanDetail: scan.detail,
            latestMalwareScanReportUrl: scan.reportUrl,
          );
          if (apps[appId] != null) {
            apps[appId]!.app = app;
          }
          await saveApps([app], updateInstalledInfo: false);
        }
        apps[appId]?.downloadProgress = scan.status != malwareScanStatusClean
            ? _flaggedProgressSentinel
            : _installingProgressSentinel;
        notify();
        final _MalwareScanGateDecision decision =
            await _handleMalwareScanResult(
              app: app,
              status: scan.status!,
              detail: scan.detail,
              reportUrl: scan.reportUrl,
              showMalwareScanDialog: showMalwareScanDialog,
              toastTheme: toastTheme,
              cleanupOnSkip: cleanupOnSkip,
            );
        if (decision == _MalwareScanGateDecision.declined) return false;
        if (decision == _MalwareScanGateDecision.retryScan) {
          scan = await _scanApkWithVirusTotalShowingProgress(
            appId,
            app,
            scanFile,
          );
          continue;
        }
        if (showMalwareScanDialog && scan.status != malwareScanStatusClean) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
        }
        break;
      }
      if (fileSeverity > worstFinishedSeverity) {
        worstFinishedSeverity = fileSeverity;
      }
    }
    // Scan cleared (or was skipped) and we're proceeding — hand back to the
    // installer as "Installing" so a lingering "Scanning"/"Flagged" state clears.
    apps[appId]?.downloadProgress = _installingProgressSentinel;
    notify();
    return true;
  }

  /// Signing-certificate checks before install (v1.6.17 sync D5, adapted from
  /// upstream #2922), run once per install by [_runPreInstallVerification].
  ///
  /// - The per-app `allowedSigningCertHashes` pin list is a hard block, first
  ///   installs included: an APK signed by none of the pinned certificates, or
  ///   one whose signer can't be read, is refused.
  /// - Unless turned off, an APK signed by none of the installed app's signers
  ///   is caught here, before it reaches an installer (a third-party one may
  ///   offer to uninstall first, losing data). Skipped while CorePatch is
  ///   installed, since its signature bypass lets Android accept the install,
  ///   and when either side's signer can't be read (Android then decides).
  ///
  /// In the foreground the installed-signer case asks; declining returns false.
  /// In the background, or for a pin, the release is recorded as Needs
  /// attention ("signed with a different key") and the APK removed, so a
  /// background run doesn't download it again.
  Future<bool> _verifySigningCertificates({
    required AppInMemory appInMemory,
    required App app,
    required List<File> apkFiles,
    required bool interactive,
    required void Function() cleanupOnSkip,
  }) async {
    final Set<String> pinned = parseAllowedSigningCertHashes(
      app.settings.getStringOrNull('allowedSigningCertHashes'),
    );
    final bool checkInstalled =
        settingsProvider.verifySigningCertHashes &&
        appInMemory.installedInfo != null;
    if (pinned.isEmpty && !checkInstalled) return true;
    final Set<String> apkHashes = await apkFilesSigningCertHashes(
      apkFiles.map((File file) => file.path),
    );

    Future<bool?> showMismatch({
      required Set<String> expected,
      required bool hardBlock,
    }) async {
      if (!interactive) return false;
      final NavigatorState? navigator = globalNavigatorKey.currentState;
      if (navigator == null || !navigator.mounted) return false;
      final ThemeData dialogTheme = Theme.of(navigator.context);
      return showAppDialog<bool>(
        context: navigator.context,
        barrierDismissible: false,
        builder: (BuildContext ctx) => Theme(
          data: dialogTheme,
          child: SigningCertMismatchDialog(
            appName: app.finalName,
            expectedHashes: expected.toList(),
            actualHashes: apkHashes.toList(),
            hardBlock: hardBlock,
          ),
        ),
      );
    }

    Future<Never> block({
      required Set<String> expected,
      required bool hardBlock,
    }) async {
      cleanupOnSkip();
      await _rememberBlockingAttention(
        app.listingKey,
        needsAttentionInstallConflict,
        detail: app.latestVersion,
      );
      throw SigningCertMismatchError(
        hardBlock: hardBlock,
        expected: expected,
        actual: apkHashes,
      );
    }

    if (pinned.isNotEmpty &&
        (apkHashes.isEmpty || !signingCertificatesOverlap(apkHashes, pinned))) {
      await showMismatch(expected: pinned, hardBlock: true);
      await block(expected: pinned, hardBlock: true);
    }
    if (!checkInstalled || apkHashes.isEmpty) return true;
    final Set<String> installed = await installedSigningCertHashes(app.id);
    if (installed.isEmpty || signingCertificatesOverlap(apkHashes, installed)) {
      return true;
    }
    if (await isSignatureBypassModuleInstalled()) {
      unawaited(
        logs.add(
          'Signing certificate of ${app.id} differs from the installed app; '
          'installing anyway because a signature bypass module is installed.',
        ),
      );
      return true;
    }
    if (interactive) {
      if (await showMismatch(expected: installed, hardBlock: false) == true) {
        return true;
      }
      cleanupOnSkip();
      return false;
    }
    await block(expected: installed, hardBlock: false);
  }
}

/// Orders VirusTotal results by how bad they are, so a split set keeps its
/// worst: flagged, then a scan that couldn't finish, then clean.
int _malwareScanSeverity(String? status) => switch (status) {
  malwareScanStatusFlagged => 2,
  malwareScanStatusError => 1,
  malwareScanStatusClean => 0,
  _ => -1,
};
