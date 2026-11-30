import 'package:android_package_manager/android_package_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/providers/logs_provider.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/source_provider.dart';

const String _packageId = 'dev.bikram.filepipe.gh';
const String _fdroidUrl = 'https://f-droid.org/packages/dev.bikram.filepipe.gh';
const String _githubUrl = 'https://github.com/bikram-agarwal/FilePipe';
const String _githubListingKey = '$_packageId@GitHub';

class _FakePackageInfo extends Fake implements PackageInfo {
  _FakePackageInfo({
    required this.packageName,
    required this.versionName,
    required this.versionCode,
  });

  @override
  final String packageName;

  @override
  final String versionName;

  @override
  final int versionCode;
}

class _FakeLogsProvider extends Fake implements LogsProvider {
  @override
  Future<Log> add(String message, {LogLevel level = LogLevel.info}) async {
    return Log(message, level);
  }
}

App _buildListing({
  String? listingId,
  required String url,
  required String latestVersion,
  required String assetName,
  required String assetUrl,
  String? installedVersion,
}) {
  return App(
    id: _packageId,
    listingId: listingId,
    url: url,
    author: 'Bikram Agarwal',
    name: 'FilePipe',
    installedVersion: installedVersion,
    latestVersion: latestVersion,
    apkUrls: <MapEntry<String, String>>[MapEntry(assetName, assetUrl)],
    preferredApkIndex: 0,
    additionalSettings: <String, dynamic>{},
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'confirmed install of a secondary @Store listing updates both the installed listing and its sibling without leaking the release receipt',
    () {
      final PackageInfo installedInfo = _FakePackageInfo(
        packageName: _packageId,
        versionName: '3.12.0',
        versionCode: 31200,
      );
      final AppsProvider provider = AppsProvider(
        isBg: true,
        settingsProvider: SettingsProvider(),
        logsProvider: _FakeLogsProvider(),
      );
      addTearDown(provider.dispose);

      final App fdroidListing = _buildListing(
        url: _fdroidUrl,
        latestVersion: '3.12.0',
        assetName: 'dev.bikram.filepipe.gh_31200.apk',
        assetUrl: 'https://f-droid.org/repo/dev.bikram.filepipe.gh_31200.apk',
      );
      final App githubListing = _buildListing(
        listingId: _githubListingKey,
        url: _githubUrl,
        latestVersion: 'v3.12.0',
        assetName: 'filepipe-v3.12.0-github.apk',
        assetUrl:
            'https://api.github.com/repos/bikram-agarwal/FilePipe/releases/assets/1',
      );
      provider.apps[fdroidListing.listingKey] = AppInMemory(
        fdroidListing,
        null,
        null,
        null,
      );
      provider.apps[githubListing.listingKey] = AppInMemory(
        githubListing,
        null,
        null,
        null,
      );

      final InstallReleaseSnapshot githubRelease =
          InstallReleaseSnapshot.fromApp(
            githubListing,
          ).withPackage(installedInfo);

      final List<App> updatedApps = provider
          .recordConfirmedInstallForPackageListings(
            installedListingKey: _githubListingKey,
            release: githubRelease,
            packageInfo: installedInfo,
          );

      expect(updatedApps.length, 2);
      expect(provider.apps[_githubListingKey]?.app.installedVersion, '3.12.0');
      expect(
        provider
            .apps[_githubListingKey]
            ?.app
            .additionalSettings[confirmedInstallReleaseKey],
        isNotNull,
      );
      expect(provider.apps[_packageId]?.app.installedVersion, '3.12.0');
      expect(
        provider
            .apps[_packageId]
            ?.app
            .additionalSettings[confirmedInstallReleaseKey],
        isNull,
        reason:
            'sibling listing should get the installed version without adopting the other store receipt',
      );
    },
  );

  test(
    'updating an already-installed secondary @Store listing updates both listings to the new version',
    () {
      final PackageInfo updatedInfo = _FakePackageInfo(
        packageName: _packageId,
        versionName: '3.12.1-Preview-88',
        versionCode: 31201,
      );
      final AppsProvider provider = AppsProvider(
        isBg: true,
        settingsProvider: SettingsProvider(),
        logsProvider: _FakeLogsProvider(),
      );
      addTearDown(provider.dispose);

      final App fdroidListing = _buildListing(
        url: _fdroidUrl,
        installedVersion: '3.12.0',
        latestVersion: '3.12.0',
        assetName: 'dev.bikram.filepipe.gh_31200.apk',
        assetUrl: 'https://f-droid.org/repo/dev.bikram.filepipe.gh_31200.apk',
      );
      final App githubListing = _buildListing(
        listingId: _githubListingKey,
        url: _githubUrl,
        installedVersion: '3.12.0',
        latestVersion: 'v3.12.1-Preview-88',
        assetName: 'filepipe-v3.12.1-Preview-88-github.apk',
        assetUrl:
            'https://api.github.com/repos/bikram-agarwal/FilePipe/releases/assets/2',
      );
      provider.apps[fdroidListing.listingKey] = AppInMemory(
        fdroidListing,
        null,
        null,
        null,
      );
      provider.apps[githubListing.listingKey] = AppInMemory(
        githubListing,
        null,
        null,
        null,
      );

      final InstallReleaseSnapshot githubRelease =
          InstallReleaseSnapshot.fromApp(
            githubListing,
          ).withPackage(updatedInfo);

      final List<App> updatedApps = provider
          .recordConfirmedInstallForPackageListings(
            installedListingKey: _githubListingKey,
            release: githubRelease,
            packageInfo: updatedInfo,
          );

      expect(updatedApps.length, 2);
      expect(
        provider.apps[_githubListingKey]?.app.installedVersion,
        '3.12.1-Preview-88',
      );
      expect(
        provider.apps[_packageId]?.app.installedVersion,
        '3.12.1-Preview-88',
      );
    },
  );

  test(
    'confirmed package removal clears installed state across all multi-store listings',
    () {
      final AppsProvider provider = AppsProvider(
        isBg: true,
        settingsProvider: SettingsProvider(),
        logsProvider: _FakeLogsProvider(),
      );
      addTearDown(provider.dispose);

      final App fdroidListing = _buildListing(
        url: _fdroidUrl,
        installedVersion: '3.12.0',
        latestVersion: '3.12.0',
        assetName: 'dev.bikram.filepipe.gh_31200.apk',
        assetUrl: 'https://f-droid.org/repo/dev.bikram.filepipe.gh_31200.apk',
      );
      final App githubListing = _buildListing(
        listingId: _githubListingKey,
        url: _githubUrl,
        installedVersion: '3.12.0',
        latestVersion: 'v3.12.0',
        assetName: 'filepipe-v3.12.0-github.apk',
        assetUrl:
            'https://api.github.com/repos/bikram-agarwal/FilePipe/releases/assets/1',
      );
      provider.apps[fdroidListing.listingKey] = AppInMemory(
        fdroidListing,
        null,
        null,
        null,
      );
      provider.apps[githubListing.listingKey] = AppInMemory(
        githubListing,
        null,
        null,
        null,
      );

      final List<App> clearedApps = provider
          .clearInstalledStateForPackageListings(_packageId);

      expect(clearedApps.length, 2);
      expect(provider.apps[_packageId]?.app.installedVersion, isNull);
      expect(provider.apps[_githubListingKey]?.app.installedVersion, isNull);
    },
  );
}
