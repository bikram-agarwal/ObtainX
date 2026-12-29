import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/providers/logs_provider.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const String _deviceAppsChannelName = 'dev.imranr.obtainium/device_apps';
const String _pathProviderChannelName = 'plugins.flutter.io/path_provider';
const String _packageId = 'com.nokoprint';
const String _repoUrl = 'https://github.com/Datokina/rvx-builds';
const String _oldVersion = 'Build-2026.12.26-21.16.55';
const String _newVersion = 'Build-2026.12.27-19.11.07';
const String _oldAssetName =
    'Renokoprint-Version5.32.0-PatchVersionv1.39.0-output.apk';
const String _newAssetName =
    'Renokoprint-Version5.32.0-PatchVersionv1.39.2-output.apk';
const String _oldAssetUrl =
    'https://github.com/Datokina/rvx-builds/releases/download/$_oldVersion/$_oldAssetName';
const String _newAssetUrl =
    'https://github.com/Datokina/rvx-builds/releases/download/$_newVersion/$_newAssetName';

class _FakeLogsProvider extends Fake implements LogsProvider {
  @override
  Future<Log> add(String message, {LogLevel level = LogLevel.info}) async {
    return Log(message, level);
  }
}

Map<String, dynamic> _devicePackageInfoMap({
  required String packageName,
  required String versionName,
  required int versionCode,
  required int lastUpdateTime,
}) {
  return <String, dynamic>{
    'packageName': packageName,
    'versionName': versionName,
    'versionCode': versionCode,
    'lastUpdateTime': lastUpdateTime,
    'firstInstallTime': 1700000000000,
  };
}

App _buildPseudoApp({
  required String installedVersion,
  required String latestVersion,
  required String assetName,
  required String assetUrl,
  Map<String, dynamic>? extraSettings,
}) {
  return App(
    id: _packageId,
    url: _repoUrl,
    author: 'Datokina',
    name: 'NokoPrint',
    installedVersion: installedVersion,
    latestVersion: latestVersion,
    apkUrls: <MapEntry<String, String>>[MapEntry(assetName, assetUrl)],
    preferredApkIndex: 0,
    additionalSettings: <String, dynamic>{
      'versionDetection': 'pseudo',
      observedPackageIdKey: _packageId,
      observedVersionNameKey: '5.32.0',
      observedVersionCodeKey: 53200,
      ...?extraSettings,
    },
  );
}

void _writeAppJson(Directory appsDir, App app) {
  final File file = File('${appsDir.path}/${app.listingKey}.json');
  file.writeAsStringSync(jsonEncode(app.toJson()), flush: true);
}

App _readAppJson(Directory appsDir, String listingKey) {
  final File file = File('${appsDir.path}/$listingKey.json');
  return App.fromJson(
    jsonDecode(file.readAsStringSync()) as Map<String, dynamic>,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel deviceAppsChannel = MethodChannel(
    _deviceAppsChannelName,
  );
  const MethodChannel pathProviderChannel = MethodChannel(
    _pathProviderChannelName,
  );
  late Directory tempAppsDir;
  late Map<String, dynamic> currentDevicePackage;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tempAppsDir = Directory.systemTemp.createTempSync(
      'obtainx_pseudo_broadcast_test_',
    );
    currentDevicePackage = _devicePackageInfoMap(
      packageName: _packageId,
      versionName: '5.32.0',
      versionCode: 53200,
      lastUpdateTime: 1798500000000,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          pathProviderChannel,
          (MethodCall call) async => tempAppsDir.path,
        );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(deviceAppsChannel, (MethodCall call) async {
          if (call.method == 'getInstalledPackageInfo') {
            final Map<dynamic, dynamic>? args =
                call.arguments as Map<dynamic, dynamic>?;
            if (args?['packageName'] == _packageId) {
              return currentDevicePackage;
            }
            return null;
          }
          if (call.method == 'getInstalledPackageInfos') {
            return <Map<String, dynamic>>[currentDevicePackage];
          }
          if (call.method == 'getAppIcon') {
            return null;
          }
          return null;
        });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(deviceAppsChannel, null);
    if (tempAppsDir.existsSync()) {
      tempAppsDir.deleteSync(recursive: true);
    }
  });

  Future<AppsProvider> createUiProvider(App initialInMemoryApp) async {
    final SettingsProvider settingsProvider = SettingsProvider()
      ..prefs = await SharedPreferences.getInstance();
    final AppsProvider provider = AppsProvider(
      isBg: true,
      settingsProvider: settingsProvider,
      logsProvider: _FakeLogsProvider(),
    );
    provider.cachedAppsDir = tempAppsDir;
    provider.apps[initialInMemoryApp.listingKey] = AppInMemory(
      initialInMemoryApp,
      null,
      null,
      null,
    );
    return provider;
  }

  test(
    'UI isolate package-replaced broadcast does not clobber a background '
    'isolate confirmed pseudo-version install on disk (#479)',
    () async {
      final InstallReleaseSnapshot oldReceipt = InstallReleaseSnapshot.fromApp(
        _buildPseudoApp(
          installedVersion: _oldVersion,
          latestVersion: _oldVersion,
          assetName: _oldAssetName,
          assetUrl: _oldAssetUrl,
        ),
      );
      final App staleUiApp = _buildPseudoApp(
        installedVersion: _oldVersion,
        latestVersion: _newVersion,
        assetName: _newAssetName,
        assetUrl: _newAssetUrl,
        extraSettings: <String, dynamic>{
          confirmedInstallReleaseKey: <String, dynamic>{
            ...oldReceipt.toJson(),
            'versionName': '5.32.0',
            'versionCode': 53200,
          },
        },
      );

      // Background WorkManager isolate has already installed the new release
      // (same OS versionName 5.32.0 / versionCode 53200) and persisted the
      // confirmed pseudo-version to disk.
      final InstallReleaseSnapshot newReceipt = InstallReleaseSnapshot.fromApp(
        staleUiApp,
        isBackground: true,
      );
      final App bgConfirmedApp = _buildPseudoApp(
        installedVersion: _newVersion,
        latestVersion: _newVersion,
        assetName: _newAssetName,
        assetUrl: _newAssetUrl,
        extraSettings: <String, dynamic>{
          confirmedInstallReleaseKey: <String, dynamic>{
            ...newReceipt.toJson(),
            'versionName': '5.32.0',
            'versionCode': 53200,
          },
        },
      );
      _writeAppJson(tempAppsDir, bgConfirmedApp);

      final AppsProvider uiProvider = await createUiProvider(staleUiApp);
      addTearDown(uiProvider.dispose);

      // Android delivers PACKAGE_REPLACED to MainActivity while the UI isolate
      // still holds staleUiApp in memory.
      await uiProvider.recordThirdPartyInstallBroadcast(_packageId);

      // Disk must retain the background isolate's confirmed pseudo-version,
      // and UI memory must advance to it so no update loop occurs.
      final App diskAfter = _readAppJson(tempAppsDir, _packageId);
      expect(diskAfter.installedVersion, _newVersion);
      expect(appHasActionableUpdate(diskAfter), isFalse);
      expect(uiProvider.apps[_packageId]?.app.installedVersion, _newVersion);
      expect(
        appHasActionableUpdate(uiProvider.apps[_packageId]!.app),
        isFalse,
      );
    },
  );

  test(
    'UI isolate package-replaced broadcast confirms background isolate '
    'pendingInstallRelease from disk when broadcast lands before BG save (#479)',
    () async {
      final App staleUiApp = _buildPseudoApp(
        installedVersion: _oldVersion,
        latestVersion: _newVersion,
        assetName: _newAssetName,
        assetUrl: _newAssetUrl,
      );

      // Background WorkManager isolate wrote pendingInstallRelease before
      // invoking Shizuku, and the broadcast arrives before BG's final saveApps.
      final InstallReleaseSnapshot pendingRelease =
          InstallReleaseSnapshot.fromApp(staleUiApp, isBackground: true);
      final App bgPendingApp = staleUiApp.copyWith(
        additionalSettings: <String, dynamic>{
          ...staleUiApp.additionalSettings,
          pendingInstallReleaseKey: <String, dynamic>{
            ...pendingRelease.toJson(),
            'versionName': '5.32.0',
            'versionCode': 53200,
          },
        },
      );
      _writeAppJson(tempAppsDir, bgPendingApp);

      final AppsProvider uiProvider = await createUiProvider(staleUiApp);
      addTearDown(uiProvider.dispose);

      // Simulate back-to-back PACKAGE_ADDED + PACKAGE_REPLACED broadcasts.
      await Future.wait<void>(<Future<void>>[
        uiProvider.recordThirdPartyInstallBroadcast(_packageId),
        uiProvider.recordThirdPartyInstallBroadcast(_packageId),
      ]);

      final App diskAfter = _readAppJson(tempAppsDir, _packageId);
      expect(diskAfter.installedVersion, _newVersion);
      expect(diskAfter.additionalSettings[pendingInstallReleaseKey], isNull);
      expect(
        InstallReleaseSnapshot.fromJson(
          diskAfter.additionalSettings[confirmedInstallReleaseKey],
        )?.version,
        _newVersion,
      );
      expect(appHasActionableUpdate(diskAfter), isFalse);
      expect(uiProvider.apps[_packageId]?.app.installedVersion, _newVersion);
    },
  );

  test(
    'UI isolate package-replaced broadcast preserves rebuilt-asset receipt '
    'written by background isolate when OS versionName/versionCode are unchanged',
    () async {
      const String oldDigest = 'sha256:olddigest';
      const String newDigest = 'sha256:newdigest';
      final App staleUiApp = App(
        id: _packageId,
        url: _repoUrl,
        author: 'Datokina',
        name: 'NokoPrint',
        installedVersion: '5.32.0',
        latestVersion: '5.32.0',
        apkUrls: const <MapEntry<String, String>>[
          MapEntry(_newAssetName, _newAssetUrl),
        ],
        preferredApkIndex: 0,
        additionalSettings: <String, dynamic>{
          'versionDetection': 'standard',
          treatNewAssetSameVersionAsUpdateKey: 'on',
          observedPackageIdKey: _packageId,
          observedVersionNameKey: '5.32.0',
          observedVersionCodeKey: 53200,
          sourceAssetMetadataKey: <String, dynamic>{
            'sourceUrl': _repoUrl,
            'overrideSource': null,
            'version': '5.32.0',
            'assetUrls': <String, String>{_newAssetName: _newAssetUrl},
            'digests': <String, String>{_newAssetName: newDigest},
          },
          confirmedInstallReleaseKey: <String, dynamic>{
            ...InstallReleaseSnapshot.fromApp(
              const App(
                id: _packageId,
                url: _repoUrl,
                author: 'Datokina',
                name: 'NokoPrint',
                installedVersion: '5.32.0',
                latestVersion: '5.32.0',
                apkUrls: <MapEntry<String, String>>[
                  MapEntry(_newAssetName, _newAssetUrl),
                ],
                preferredApkIndex: 0,
                additionalSettings: <String, dynamic>{
                  'versionDetection': 'standard',
                },
              ),
            ).toJson(),
            'assetDigest': oldDigest,
            'versionName': '5.32.0',
            'versionCode': 53200,
          },
        },
      );
      expect(appHasActionableUpdate(staleUiApp), isTrue);

      final InstallReleaseSnapshot newReceipt = InstallReleaseSnapshot.fromApp(
        staleUiApp,
        isBackground: true,
      );
      final App bgConfirmedApp = staleUiApp.copyWith(
        additionalSettings: <String, dynamic>{
          ...staleUiApp.additionalSettings,
          confirmedInstallReleaseKey: <String, dynamic>{
            ...newReceipt.toJson(),
            'versionName': '5.32.0',
            'versionCode': 53200,
          },
        },
      );
      expect(appHasActionableUpdate(bgConfirmedApp), isFalse);
      _writeAppJson(tempAppsDir, bgConfirmedApp);

      final AppsProvider uiProvider = await createUiProvider(staleUiApp);
      addTearDown(uiProvider.dispose);

      await uiProvider.recordThirdPartyInstallBroadcast(_packageId);

      final App diskAfter = _readAppJson(tempAppsDir, _packageId);
      expect(
        InstallReleaseSnapshot.fromJson(
          diskAfter.additionalSettings[confirmedInstallReleaseKey],
        )?.assetDigest,
        newDigest,
      );
      expect(appHasActionableUpdate(diskAfter), isFalse);
      expect(
        appHasActionableUpdate(uiProvider.apps[_packageId]!.app),
        isFalse,
      );
    },
  );
}
