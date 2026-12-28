import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:obtainium/app_sources/codeberg.dart';
import 'package:obtainium/app_sources/fdroid.dart';
import 'package:obtainium/app_sources/fdroidrepo.dart';
import 'package:obtainium/app_sources/github.dart';
import 'package:obtainium/app_sources/gitlab.dart';
import 'package:obtainium/app_sources/huaweiappgallery.dart';
import 'package:obtainium/app_sources/izzyondroid.dart';
import 'package:obtainium/components/generated_form_model.dart';
import 'package:obtainium/installers/dhizuku_installer.dart';
import 'package:obtainium/installers/installer.dart';
import 'package:obtainium/installers/shizuku_installer.dart';
import 'package:obtainium/layout_breakpoints.dart';
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shizuku_apk_installer/shizuku_apk_installer_platform_interface.dart';

class _RecordingShizukuPlatform extends ShizukuApkInstallerPlatform {
  String? selectedInstallerMode;
  String permissionResult = 'services_not_found';
  String? receivedFakeInstallSource;
  bool? receivedRequestUpdateOwnership;

  @override
  Future<void> setInstallerMode(String mode) async {
    selectedInstallerMode = mode;
  }

  @override
  Future<String?> checkPermission() async {
    return permissionResult;
  }

  // shizuku_apk_installer 1.4.0 (447d88a0) signature (INST-H9).
  @override
  Future<int?> installAPKs(
    List<String> apkFilesURIs,
    String fakeInstallSource, {
    String? packageName,
    bool requestUpdateOwnership = false,
  }) async {
    receivedFakeInstallSource = fakeInstallSource;
    receivedRequestUpdateOwnership = requestUpdateOwnership;
    return installSuccessCode;
  }
}

/// An [AppsProvider] carrying only settings, for extension methods that read
/// nothing else; the real constructor starts storage and package setup.
class _SettingsOnlyAppsProvider implements AppsProvider {
  _SettingsOnlyAppsProvider(this.settingsProvider);

  @override
  SettingsProvider settingsProvider;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

App _buildTestApp({
  required String id,
  String url = 'https://example.com/app',
  String author = 'Author',
  String name = 'Example App',
  String? installedVersion,
  String latestVersion = '1.0',
  List<MapEntry<String, String>> apkUrls = const [],
  int preferredApkIndex = 0,
  Map<String, dynamic> additionalSettings = const {},
  DateTime? lastUpdateCheck,
  bool pinned = false,
  List<String> categories = const [],
  DateTime? releaseDate,
  String? changeLog,
  String? overrideSource,
  String? iconUrl,
  int? apkSizeBytes,
  String? rawLatestVersionFromSource,
  String? latestReproducibleStatus,
  int? latestReproducibleVersionCode,
  String? latestAttestationStatus,
  String? latestMalwareScanStatus,
  String? latestMalwareScanDetail,
  String? latestMalwareScanReportUrl,
}) {
  return App(
    id: id,
    url: url,
    author: author,
    name: name,
    installedVersion: installedVersion,
    latestVersion: latestVersion,
    apkUrls: apkUrls,
    preferredApkIndex: preferredApkIndex,
    additionalSettings: additionalSettings,
    lastUpdateCheck: lastUpdateCheck,
    pinned: pinned,
    categories: categories,
    releaseDate: releaseDate,
    changeLog: changeLog,
    overrideSource: overrideSource,
    iconUrl: iconUrl,
    apkSizeBytes: apkSizeBytes,
    rawLatestVersionFromSource: rawLatestVersionFromSource,
    latestReproducibleStatus: latestReproducibleStatus,
    latestReproducibleVersionCode: latestReproducibleVersionCode,
    latestAttestationStatus: latestAttestationStatus,
    latestMalwareScanStatus: latestMalwareScanStatus,
    latestMalwareScanDetail: latestMalwareScanDetail,
    latestMalwareScanReportUrl: latestMalwareScanReportUrl,
  );
}

void main() {
  test('App.copyWith can explicitly clear nullable source metadata', () {
    final App app = _buildTestApp(
      id: 'copy',
      iconUrl: 'https://example.com/icon.png',
      apkSizeBytes: 123,
      latestReproducibleStatus: reproducibleBuildStatusVerified,
      latestReproducibleVersionCode: 31,
      latestAttestationStatus: githubAttestationStatusVerified,
      latestMalwareScanStatus: malwareScanStatusFlagged,
      latestMalwareScanDetail: 'Detected',
      latestMalwareScanReportUrl: 'https://example.com/report',
    );

    final App cleared = app.copyWith(
      iconUrl: null,
      apkSizeBytes: null,
      latestReproducibleStatus: null,
      latestReproducibleVersionCode: null,
      latestAttestationStatus: null,
      latestMalwareScanStatus: null,
      latestMalwareScanDetail: null,
      latestMalwareScanReportUrl: null,
    );

    expect(cleared.iconUrl, isNull);
    expect(cleared.apkSizeBytes, isNull);
    expect(cleared.latestReproducibleStatus, isNull);
    expect(cleared.latestReproducibleVersionCode, isNull);
    expect(cleared.latestAttestationStatus, isNull);
    expect(cleared.latestMalwareScanStatus, isNull);
    expect(cleared.latestMalwareScanDetail, isNull);
    expect(cleared.latestMalwareScanReportUrl, isNull);
  });

  test('fetched updates preserve concurrent live app state', () {
    final App requestedApp = _buildTestApp(
      id: 'merge',
      installedVersion: '1.0',
      apkUrls: const [MapEntry('old.apk', 'https://example.com/old.apk')],
      additionalSettings: const {'trackOnly': false},
      apkSizeBytes: 123,
    );
    final App liveApp = requestedApp.copyWith(
      installedVersion: '1.1',
      latestVersion: '2.0',
      apkUrls: const [MapEntry('new.apk', 'https://example.com/new.apk')],
      pinned: true,
      categories: const ['Live category'],
      additionalSettings: const {
        'trackOnly': false,
        'skippedLatestVersion': '2.0',
      },
      latestMalwareScanStatus: malwareScanStatusFlagged,
      latestMalwareScanDetail: 'Detected while refresh was running',
      latestMalwareScanReportUrl: 'https://example.com/live-report',
    );
    final DateTime fetchedAt = DateTime.utc(2026, 7, 14);
    final App fetchedApp = _buildTestApp(
      id: 'merge',
      author: 'Updated author',
      name: 'Updated name',
      latestVersion: '2.0',
      apkUrls: const [MapEntry('new.apk', 'https://example.com/new.apk')],
      additionalSettings: requestedApp.additionalSettings,
      lastUpdateCheck: fetchedAt,
      changeLog: 'Changes',
      rawLatestVersionFromSource: 'v2.0',
      latestReproducibleStatus: reproducibleBuildStatusVerified,
      latestReproducibleVersionCode: 31,
      latestAttestationStatus: githubAttestationStatusVerified,
    );

    final App? merged = mergeFetchedUpdateWithLiveState(
      requestedApp: requestedApp,
      liveApp: liveApp,
      fetchedApp: fetchedApp,
    );

    expect(merged, isNotNull);
    expect(merged!.latestVersion, '2.0');
    expect(merged.author, 'Updated author');
    expect(merged.name, 'Updated name');
    expect(merged.apkUrls.single.key, 'new.apk');
    expect(merged.lastUpdateCheck, fetchedAt);
    expect(merged.apkSizeBytes, isNull);
    expect(merged.latestReproducibleVersionCode, 31);
    expect(merged.installedVersion, '1.1');
    expect(merged.pinned, isTrue);
    expect(merged.categories, const ['Live category']);
    expect(merged.additionalSettings['skippedLatestVersion'], '2.0');
    expect(merged.latestMalwareScanStatus, malwareScanStatusFlagged);
    expect(
      merged.latestMalwareScanDetail,
      'Detected while refresh was running',
    );
    expect(
      merged.latestMalwareScanReportUrl,
      'https://example.com/live-report',
    );
  });

  test('a newly discovered release clears stale malware scan metadata', () {
    final App requestedApp = _buildTestApp(
      id: 'new-release',
      latestMalwareScanStatus: malwareScanStatusFlagged,
      latestMalwareScanDetail: 'Old release detection',
      latestMalwareScanReportUrl: 'https://example.com/old-report',
    );
    final App fetchedApp = requestedApp.copyWith(latestVersion: '2.0');

    final App? merged = mergeFetchedUpdateWithLiveState(
      requestedApp: requestedApp,
      liveApp: requestedApp,
      fetchedApp: fetchedApp,
    );

    expect(merged, isNotNull);
    expect(merged!.latestMalwareScanStatus, isNull);
    expect(merged.latestMalwareScanDetail, isNull);
    expect(merged.latestMalwareScanReportUrl, isNull);
  });

  test('fetched update is discarded after URL or source changes', () {
    final App requestedApp = _buildTestApp(id: 'stale');
    final App fetchedApp = requestedApp.copyWith(latestVersion: '2.0');

    expect(
      mergeFetchedUpdateWithLiveState(
        requestedApp: requestedApp,
        liveApp: requestedApp.copyWith(url: 'https://example.com/moved'),
        fetchedApp: fetchedApp,
      ),
      isNull,
    );
    expect(
      mergeFetchedUpdateWithLiveState(
        requestedApp: requestedApp,
        liveApp: requestedApp.copyWith(overrideSource: 'HTML'),
        fetchedApp: fetchedApp,
      ),
      isNull,
    );
  });

  test('manual refresh IDs match the visible list surface', () {
    final List<App> apps = [
      _buildTestApp(id: 'main'),
      _buildTestApp(
        id: 'foldered',
        additionalSettings: const {
          'folderIds': ['folder'],
        },
      ),
      _buildTestApp(
        id: 'on-demand',
        additionalSettings: const {
          'onDemandOnly': true,
          'folderIds': ['folder'],
        },
      ),
    ];

    expect(
      appIdsForManualRefresh(
        apps: apps,
        onDemandOnlyList: false,
        folderId: null,
        showFolderedAppsOnMainPage: false,
        existingFolderIds: const {'folder'},
      ),
      const ['main'],
    );
    expect(
      appIdsForManualRefresh(
        apps: apps,
        onDemandOnlyList: false,
        folderId: null,
        showFolderedAppsOnMainPage: true,
        existingFolderIds: const {'folder'},
      ),
      const ['main', 'foldered'],
    );
    expect(
      appIdsForManualRefresh(
        apps: apps,
        onDemandOnlyList: false,
        folderId: 'folder',
        showFolderedAppsOnMainPage: false,
        existingFolderIds: const {'folder'},
      ),
      const ['foldered'],
    );
    expect(
      appIdsForManualRefresh(
        apps: apps,
        onDemandOnlyList: true,
        folderId: null,
        showFolderedAppsOnMainPage: false,
        existingFolderIds: const {'folder'},
      ),
      const ['on-demand'],
    );
  });

  test('only the stock installer is blocked for a downgrade', () {
    expect(
      isStockInstallerDowngrade(
        installedVersionCode: 10,
        newVersionCode: 9,
        installerModeKey: 'system',
      ),
      isTrue,
    );
    for (final String installerMode in ['shizuku', 'dhizuku', 'external']) {
      expect(
        isStockInstallerDowngrade(
          installedVersionCode: 10,
          newVersionCode: 9,
          installerModeKey: installerMode,
        ),
        isFalse,
      );
    }
    expect(
      isStockInstallerDowngrade(
        installedVersionCode: 10,
        newVersionCode: 10,
        installerModeKey: 'system',
      ),
      isFalse,
    );
    expect(
      isStockInstallerDowngrade(
        installedVersionCode: null,
        newVersionCode: 9,
        installerModeKey: 'system',
      ),
      isFalse,
    );
  });

  // The v1.6.8 sync restored upstream's LMD-only canDowngradeApps, which
  // silently dropped the ObtainX settings switch (#327 added CorePatch).
  test(
    'any downgrade module lifts the downgrade block while its switch is on',
    () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final SettingsProvider settings = SettingsProvider()
        ..prefs = await SharedPreferences.getInstance();
      final AppsProvider appsProvider = _SettingsOnlyAppsProvider(settings);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('dev.imranr.obtainium/device_apps');
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      String? installedModule;
      messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
        if (call.method != 'getInstalledPackageInfo') return null;
        final Object? packageName = (call.arguments as Map)['packageName'];
        return packageName == installedModule
            ? <String, Object?>{'packageName': packageName}
            : null;
      });

      expect(await appsProvider.canDowngradeApps(), isFalse);
      for (final String module in const [
        'com.berdik.letmedowngrade',
        'com.coderstory.toolkit',
        'org.lsposed.corepatch',
      ]) {
        installedModule = module;
        settings.enableDowngradeModules = true;
        expect(await appsProvider.canDowngradeApps(), isTrue, reason: module);
        settings.enableDowngradeModules = false;
        expect(await appsProvider.canDowngradeApps(), isFalse, reason: module);
      }
    },
  );

  test(
    'privileged installers select and configure their own backend',
    () async {
      final ShizukuApkInstallerPlatform originalPlatform =
          ShizukuApkInstallerPlatform.instance;
      final _RecordingShizukuPlatform recordingPlatform =
          _RecordingShizukuPlatform();
      ShizukuApkInstallerPlatform.instance = recordingPlatform;
      addTearDown(() {
        ShizukuApkInstallerPlatform.instance = originalPlatform;
      });

      final SettingsProvider settingsProvider = SettingsProvider();
      final ShizukuInstaller shizukuInstaller = ShizukuInstaller(
        settingsProvider,
      );
      final DhizukuInstaller dhizukuInstaller = DhizukuInstaller(
        settingsProvider,
      );

      recordingPlatform.permissionResult = 'granted_adb';
      expect(await shizukuInstaller.checkPermission(), isTrue);
      expect(recordingPlatform.selectedInstallerMode, 'shizuku');

      recordingPlatform.permissionResult = 'granted_owner';
      expect(await dhizukuInstaller.checkPermission(), isTrue);
      expect(recordingPlatform.selectedInstallerMode, 'dhizuku');

      // One `installerPackageName` contract for every installer (D14).
      await shizukuInstaller.installApk(
        const ['test.apk'],
        appId: 'dev.example.app',
        installOptions: const {
          'installerPackageName': 'com.android.vending',
          'requestUpdateOwnership': true,
        },
      );
      expect(recordingPlatform.selectedInstallerMode, 'shizuku');
      expect(
        recordingPlatform.receivedFakeInstallSource,
        'com.android.vending',
      );
      expect(recordingPlatform.receivedRequestUpdateOwnership, isTrue);

      await dhizukuInstaller.installApk(
        const ['test.apk'],
        appId: 'dev.example.app',
        installOptions: const {'installerPackageName': 'com.android.vending'},
      );
      expect(recordingPlatform.selectedInstallerMode, 'dhizuku');
      expect(recordingPlatform.receivedFakeInstallSource, isEmpty);
      expect(recordingPlatform.receivedRequestUpdateOwnership, isFalse);
    },
  );

  test('only HTTP download URLs require a cleartext warning', () {
    expect(isCleartextDownloadUrl('http://example.com/app.apk'), isTrue);
    expect(isCleartextDownloadUrl('HTTP://example.com/app.apk'), isTrue);
    expect(isCleartextDownloadUrl('https://example.com/app.apk'), isFalse);
    expect(
      isCleartextDownloadUrl('https://example.com/?next=http://insecure.test'),
      isFalse,
    );
  });

  test('parallel downloads install as ready, serialize installs, and defer self-update', () async {
    final Completer<String> slowDownload = Completer<String>();
    final Completer<String> fastDownload = Completer<String>();
    final Completer<String> selfUpdateDownload = Completer<String>();
    final Completer<void> fastInstallStarted = Completer<void>();
    final Completer<void> releaseFastInstall = Completer<void>();
    final List<String> installOrder = [];
    var activeInstalls = 0;
    var maxActiveInstalls = 0;

    final Future<void> processing = processDownloadResultsAsReady<String>(
      downloads: [
        (id: 'slow', result: slowDownload.future),
        (id: 'fast', result: fastDownload.future),
        (id: 'self', result: selfUpdateDownload.future),
      ],
      deferUntilEnd: (String id) => id == 'self',
      process: (String result) async {
        activeInstalls++;
        if (activeInstalls > maxActiveInstalls) {
          maxActiveInstalls = activeInstalls;
        }
        installOrder.add(result);
        if (result == 'fast') {
          fastInstallStarted.complete();
          await releaseFastInstall.future;
        }
        activeInstalls--;
      },
    );

    selfUpdateDownload.complete('self');
    fastDownload.complete('fast');
    await fastInstallStarted.future;
    slowDownload.complete('slow');
    await Future<void>.delayed(Duration.zero);

    expect(installOrder, const ['fast']);
    expect(maxActiveInstalls, 1);

    releaseFastInstall.complete();
    await processing;

    expect(installOrder, const ['fast', 'slow', 'self']);
    expect(maxActiveInstalls, 1);
  });

  test('F-Droid-style verification controls retain their help tooltip', () {
    for (final AppSource source in [FDroid(), FDroidRepo(), IzzyOnDroid()]) {
      final GeneratedFormSwitch verificationSwitch = source
          .additionalSourceAppSpecificSettingFormItems
          .expand((row) => row)
          .whereType<GeneratedFormSwitch>()
          .singleWhere((item) => item.key == 'enforceReproducibleBuilds');

      expect(
        verificationSwitch.labelTooltip,
        isNotEmpty,
        reason: '${source.name} must explain build verification enforcement',
      );
    }
  });

  test('settings-without-secrets excludes all known credential keys', () {
    expect(isSecretSettingKey(GitHub.githubCredsKey), isTrue);
    expect(isSecretSettingKey('gitlab-creds'), isTrue);
    expect(isSecretSettingKey(GitHub.validatedPATFingerprintKey), isTrue);
    expect(isSecretSettingKey(GitLab.validatedPATFingerprintKey), isTrue);
    expect(isSecretSettingKey('virustotal-api-key'), isTrue);
    expect(
      isSecretSettingKey('virustotal-api-key-validated-fingerprint'),
      isTrue,
    );
    expect(isSecretSettingKey(HuaweiAppGallery.sessionPrefsKey), isTrue);
    // Codeberg/Forgejo token and its validation fingerprint (the fingerprint
    // is ObtainX-only too: Obtainium has no Codeberg validation).
    expect(isSecretSettingKey(Codeberg.tokenKey), isTrue);
    expect(isSecretSettingKey(Codeberg.validatedTokenFingerprintKey), isTrue);
    expect(
      isObtainXOnlySettingKey(Codeberg.validatedTokenFingerprintKey),
      isTrue,
    );
    expect(isSecretSettingKey('updateInterval'), isFalse);
    expect(isSecretSettingKey(GitHub.githubReqPrefixKey), isFalse);
  });

  test('always-use-phone-layout overrides every breakpoint', () {
    expect(isLargeScreenLayout(800, Orientation.portrait), isTrue);
    expect(
      isLargeScreenLayout(
        800,
        Orientation.portrait,
        alwaysUsePhoneLayout: true,
      ),
      isFalse,
    );
    expect(
      isLargeScreenLayout(
        650,
        Orientation.landscape,
        alwaysUsePhoneLayout: true,
      ),
      isFalse,
    );
  });
}
