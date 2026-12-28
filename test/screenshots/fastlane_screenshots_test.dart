// Fastlane screenshot generator for ObtainX.
//
// Renders the 16 store screenshots in `fastlane/metadata/android/en-US/images/
// phoneScreenshots/` with `flutter test` (no emulator, no pubspec changes — the
// F-Droid build stays reproducible). Driven by `capture_screenshots.ps1` in the
// workspace root.

import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/components/generated_form_renderer.dart'
    show CategoryEditorFields;
import 'package:obtainium/folders/app_folder.dart';
import 'package:obtainium/main.dart' show homePageKey;
import 'package:obtainium/pages/app.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/theme/app_theme_accent.dart';

import 'screenshot_harness.dart';

void main() {
  final ScreenshotHarness harness = ScreenshotHarness();
  harness.registerLifecycleHooks();

  // -------------------------------------------------------------------------
  // Phone shots
  // -------------------------------------------------------------------------

  group('ObtainX Fastlane phone screenshots', () {
    harness.shot(
      '01_apps',
      () => ScreenshotScene(
        isTablet: false,
        theme: ThemeSettings.dark,
        accent: AppAccentColorSource.presetLime,
        apps: <DemoApp>[
          demoRemember(release: demoDate(7, 24, 18)),
          demoFilePipe(
            installed: '3.8.8',
            latest: 'v3.8.9',
            release: demoDate(7, 24, 9),
          ),
          demoVlc(),
          ...demoFillerApps('APKPure', 12),
          ...demoFillerApps('GitHub', 13, offset: 3),
          ...demoFillerApps('GitLab', 1, offset: 9),
          ...demoFillerApps('IzzyOnDroid', 2, offset: 11),
          ...demoFillerApps('GitHub', 10, offset: 40, installed: false),
          ...demoGoogleApps(),
        ],
        folders: <AppFolder>[demoGoogleFolderAuthorOnly],
        prefs: demoViewPrefs(
          collapsed: <String>[
            'src:APKPure',
            'src:GitHub',
            'src:GitLab',
            'src:IzzyOnDroid',
            '__nonInstalled__',
          ],
        ),
      ),
      (WidgetTester tester) async {},
    );

    harness.shot(
      '02_view_opts',
      () => ScreenshotScene(
        isTablet: false,
        theme: ThemeSettings.dark,
        accent: AppAccentColorSource.presetEmerald,
        apps: <DemoApp>[
          demoRemember(
            installed: '1.2.2',
            latest: 'v1.2.3',
            release: demoDate(8, 1),
          ),
          demoFilePipe(
            installed: '3.9.6',
            latest: 'v3.9.7',
            release: demoDate(7, 28),
          ),
          demoVlc(),
          ...demoFillerApps('APKPure', 12),
          ...demoFillerApps('GitHub', 13, offset: 3),
        ],
        prefs: <String, Object>{
          ...demoViewPrefs(collapsed: <String>['src:APKPure', 'src:GitHub']),
          'liquidGlassEnabled': true,
        },
      ),
      (WidgetTester tester) async {
        await tester.tap(find.byIcon(Icons.tune).first);
        await harness.settle(tester);
      },
    );

    harness.shot(
      '03_filters',
      () => ScreenshotScene(
        isTablet: false,
        theme: ThemeSettings.dark,
        accent: AppAccentColorSource.presetTeal,
        apps: <DemoApp>[
          demoFilePipe(
            installed: '3.9.0',
            latest: 'v3.9.1',
            release: demoDate(7, 14),
          ),
          demoRemember(installed: '1.1.8', release: demoDate(7, 13)),
          demoVlc(),
          ...demoFillerApps(
            'GitHub',
            13,
            offset: 3,
            categories: <String>['Productivity'],
          ),
        ],
        prefs: const <String, Object>{'liquidGlassEnabled': true},
      ),
      (WidgetTester tester) async {
        // The filter sheet first opens from the search bar's "App name" pill.
        await tester.tap(find.byIcon(Icons.search).first);
        await harness.settle(tester);
        await harness.tapText(tester, tr('appName'));
        // The sheet is the topmost route, so its chips are the last matches.
        // Status chips: tap once = must be (+), twice = exclude (x).
        await harness.tapText(
          tester,
          tr('visibilityFilterUpToDate'),
          last: true,
        );
        await harness.tapText(
          tester,
          tr('visibilityFilterUpToDate'),
          last: true,
        );
        await harness.tapText(
          tester,
          tr('visibilityFilterInstalled'),
          last: true,
        );
        await harness.tapText(tester, 'Productivity', last: true);
        // App source dropdown ("Any" is the first "Any" in the sheet; the
        // categories Any/All toggle comes later), then GitHub in its menu.
        await harness.tapText(tester, 'Any');
        await tester.ensureVisible(find.text('GitHub').last);
        await harness.settle(tester);
        await harness.tapText(tester, 'GitHub', last: true);
        // Close it and let the empty search bar collapse, so the page shows the
        // title + active-filter chips as in the original, then reopen the
        // sheet from the filter row's funnel button.
        await tester.tapAt(const Offset(200, 120));
        await harness.settle(tester);
        FocusManager.instance.primaryFocus?.unfocus();
        await harness.settle(tester);
        await tester.tap(find.byTooltip(tr('filterApps')).first);
        await harness.settle(tester);
        await tester.enterText(find.byType(TextField).last, 'My App Updates');
        await harness.settle(tester);
      },
      keepFocus: true,
    );

    harness.shot(
      '04_app',
      () => ScreenshotScene(
        isTablet: false,
        theme: ThemeSettings.dark,
        accent: AppAccentColorSource.materialYou,
        apps: <DemoApp>[
          demoRemember(installed: '1.1.6', release: demoDate(7, 13, 14, 51)),
        ],
      ),
      (WidgetTester tester) async {},
      home: () => const AppPage(appId: 'dev.bikram.remember.gh'),
    );

    harness.shot(
      '05_edit',
      () => ScreenshotScene(
        isTablet: false,
        theme: ThemeSettings.dark,
        accent: AppAccentColorSource.custom,
        customSeedHex: customDeepPurpleHex,
        apps: <DemoApp>[
          demoFilePipe(categories: const <String>['Productivity']),
        ],
      ),
      (WidgetTester tester) async {},
      home: () =>
          const AppPage(appId: 'dev.bikram.filepipe.gh', openInEditMode: true),
    );

    harness.shot(
      '06_import_export',
      () => ScreenshotScene(
        isTablet: false,
        theme: ThemeSettings.light,
        accent: AppAccentColorSource.appDefault,
        apps: <DemoApp>[demoRemember(), demoFilePipe()],
        prefs: const <String, Object>{
          'exportDir': 'content://com.android.externalstorage.documents/tree/primary%3ADownload%2FBackups%2FObtainX',
          'apkSaveDir': 'content://com.android.externalstorage.documents/tree/primary%3ADownload%2FBackups%2FObtainX',
          'iconsDir': 'content://com.android.externalstorage.documents/tree/primary%3ADownload%2FBackups%2FObtainX',
          'saveDownloadedApkCopies': false,
          'autoExportOnChanges': true,
        },
      ),
      (WidgetTester tester) async {
        await homePageKey.currentState!.switchToPage(2);
        await harness.settle(tester);
      },
    );

    harness.shot(
      '07_add_apps',
      () => ScreenshotScene(
        isTablet: false,
        theme: ThemeSettings.dark,
        accent: AppAccentColorSource.presetEmerald,
        apps: <DemoApp>[demoRemember(), demoFilePipe()],
        prefs: const <String, Object>{'liquidGlassEnabled': true},
      ),
      (WidgetTester tester) async {
        await homePageKey.currentState!.switchToPage(1);
        await harness.settle(tester);
        await tester.tap(find.byType(TextField).first);
        await harness.settle(tester);
      },
      keepFocus: true,
    );

    harness.shot(
      '08_bulk_add',
      () => ScreenshotScene(
        isTablet: false,
        theme: ThemeSettings.dark,
        accent: AppAccentColorSource.presetAmber,
        apps: <DemoApp>[demoRemember(), demoFilePipe()],
        deviceApps: demoPhoneDeviceApps(),
      ),
      (WidgetTester tester) async {
        await homePageKey.currentState!.switchToPage(1);
        await harness.settle(tester);
        await harness.tapText(tester, tr('bulkSearchDeviceApps'));
        await tester.pump(const Duration(milliseconds: 500));
        await harness.settle(tester);
        await harness.tapText(tester, tr('selectAll'));
      },
    );

    harness.shot(
      '09_settings',
      () => ScreenshotScene(
        isTablet: false,
        theme: ThemeSettings.dark,
        accent: AppAccentColorSource.presetTeal,
        apps: <DemoApp>[demoRemember(), demoFilePipe()],
        prefs: const <String, Object>{'liquidGlassEnabled': true},
      ),
      (WidgetTester tester) async {
        await homePageKey.currentState!.switchToPage(3);
        await harness.settle(tester);
        await harness.tapText(tester, tr('settingsThemesSection'));
        // Today's settings list has an extra card ("Update health"); scroll so
        // the Themes header sits where it does in the original.
        await Scrollable.ensureVisible(
          tester.element(find.text(tr('settingsThemesSection')).first),
          alignment: 0.37,
        );
        await harness.settle(tester);
        await harness.openAccentColorPanel(tester);
      },
    );

    harness.shot(
      '10_BulkEdit',
      () => ScreenshotScene(
        isTablet: false,
        theme: ThemeSettings.dark,
        accent: AppAccentColorSource.materialYou,
        apps: <DemoApp>[
          DemoApp(
            id: demoInstallerX.id,
            name: demoInstallerX.name,
            author: demoInstallerX.author,
            url: demoInstallerX.url,
            installed: demoInstallerX.installed,
            latest: demoInstallerX.latest,
            categories: demoInstallerX.categories,
            release: demoDate(7, 16),
          ),
          demoFilePipe(
            installed: '3.8.8',
            latest: 'v3.8.9',
            release: demoDate(7, 14),
            categories: const <String>['Productivity'],
          ),
          demoRemember(
            installed: '1.1.6',
            release: demoDate(7, 13),
            categories: const <String>['Productivity'],
          ),
          ...demoFillerApps('APKPure', 7),
          demoAppManager,
        ],
        // This shot predates the "Fdroid" category.
        categoryColors: <String, Color>{
          for (final MapEntry<String, Color> entry
              in phoneCategoryColors.entries)
            if (entry.key != 'Fdroid') entry.key: entry.value,
        },
        prefs: demoViewPrefs(collapsed: <String>['src:APKPure']),
      ),
      (WidgetTester tester) async {
        await tester.longPress(find.text('InstallerX Revived').first);
        await harness.settle(tester);
        await tester.tap(find.text('App Manager').first);
        await harness.settle(tester);
        await tester.tap(find.byIcon(Icons.checklist).first);
        await harness.settle(tester);
        await harness.tapText(tester, tr('categorize'));
        // Both selected apps are Verified, so one tap = remove from all (x).
        await harness.tapText(tester, 'Verified', last: true);
        await harness.tapText(tester, tr('addCategory'), last: true);
        await tester.enterText(find.byType(TextField).last, 'Installer');
        await harness.settle(tester);
        // The suggested colour is random; pin the original's.
        tester
            .widget<CategoryEditorFields>(find.byType(CategoryEditorFields))
            .onColorHexChanged('#6B8D4E');
        await harness.settle(tester);
      },
      keepFocus: true,
    );

    harness.shot(
      '11_folders',
      () => ScreenshotScene(
        isTablet: false,
        theme: ThemeSettings.light,
        accent: AppAccentColorSource.presetEmerald,
        apps: <DemoApp>[
          demoRemember(),
          demoFilePipe(),
          demoVlc(),
          ...demoGoogleApps(),
        ],
        folders: <AppFolder>[demoGoogleFolderFullRule],
      ),
      (WidgetTester tester) async {
        final Finder manageFolders = find.text(tr('manageFolders'));
        await tester.scrollUntilVisible(
          manageFolders,
          220,
          scrollable: find.byType(Scrollable).first,
        );
        await harness.settle(tester);
        await tester.tap(manageFolders.first);
        await harness.settle(tester);
        final Finder editFolder = find.byTooltip(tr('editFolder'));
        if (editFolder.evaluate().isNotEmpty) {
          await tester.tap(editFolder.first);
          await harness.settle(tester);
        }
        // The original was mid-edit: Root exclusion not saved yet (so the
        // summary reads "+4" and Save is enabled). Tap twice = exclude (x).
        await harness.tapText(tester, 'Root', last: true);
        await harness.tapText(tester, 'Root', last: true);
      },
    );

    harness.shot(
      '12_installer_choice',
      () => ScreenshotScene(
        isTablet: false,
        theme: ThemeSettings.light,
        accent: AppAccentColorSource.presetAmber,
        use24HourClock: true,
        apps: <DemoApp>[demoRemember(), demoFilePipe()],
        prefs: const <String, Object>{
          'installMethod': 'external',
          'externalInstallerPackage': 'io.github.muntashirakon.AppManager',
          'externalInstallerComponent': 'io.github.muntashirakon.AppManager.apk.installer.PackageInstallerActivity',
        },
      ),
      (WidgetTester tester) async {
        await homePageKey.currentState!.switchToPage(3);
        await harness.settle(tester);
        await harness.tapText(tester, tr('integrations'));
        final Finder chooseInstaller = find.text(tr('chooseExternalInstaller'));
        await Scrollable.ensureVisible(
          tester.element(chooseInstaller.first),
          alignment: 0.1,
        );
        await harness.settle(tester);
        await tester.tap(chooseInstaller.first);
        await harness.settle(tester);
        // Expand App Manager's activities in the picker sheet (topmost).
        await harness.tapText(tester, 'App Manager', last: true);
      },
    );
  });

  // -------------------------------------------------------------------------
  // Tablet shots
  // -------------------------------------------------------------------------

  List<DemoApp> tabletApps() => <DemoApp>[
    demoFilePipe(
      installed: '3.9.0',
      latest: 'v3.9.1',
      release: demoDate(7, 14),
      categories: const <String>['Productivity'],
      lastCheck: demoDate(7, 18, 12, 40),
    ),
    demoRemember(
      installed: '1.1.8',
      release: demoDate(7, 13, 14, 51),
      categories: const <String>['Productivity', 'Personal'],
      lastCheck: demoDate(7, 18, 13, 2),
    ),
    demoVlc(installed: '3.7.1'),
    demoAuroraStoreNotInstalled,
    ...demoFillerApps('APKPure', 9),
    ...demoFillerApps('GitHub', 21, offset: 4),
  ];

  group('ObtainX Fastlane tablet screenshots', () {
    harness.shot(
      'tablet_01_apps',
      () => ScreenshotScene(
        isTablet: true,
        theme: ThemeSettings.dark,
        accent: AppAccentColorSource.materialYou,
        use24HourClock: true,
        apps: tabletApps(),
        prefs: demoViewPrefs(
          groupNonInstalled: false,
          collapsed: <String>['src:APKPure', 'src:GitHub'],
        ),
      ),
      (WidgetTester tester) async {
        await harness.tapText(tester, 'Remember');
      },
    );

    harness.shot(
      'tablet_02_view_opts',
      () => ScreenshotScene(
        isTablet: true,
        theme: ThemeSettings.light,
        accent: AppAccentColorSource.materialYou,
        use24HourClock: true,
        apps: tabletApps(),
        prefs: <String, Object>{
          ...demoViewPrefs(
            categoriesBadge: true,
            sort: SortColumnSettings.lastUpdateCheck,
            order: SortOrderSettings.ascending,
            groupNonInstalled: false,
            groupTrackOnly: true,
            collapsed: <String>['src:APKPure', 'src:GitHub'],
          ),
          'liquidGlassEnabled': true,
        },
      ),
      (WidgetTester tester) async {
        await harness.tapText(tester, 'Remember');
        await tester.tap(find.byIcon(Icons.tune).first);
        await harness.settle(tester);
      },
    );

    harness.shot(
      'tablet_03_add',
      () => ScreenshotScene(
        isTablet: true,
        theme: ThemeSettings.dark,
        accent: AppAccentColorSource.appDefault,
        apps: <DemoApp>[
          demoRemember(),
          demoFilePipe(),
          demoVlc(),
          demoAppManager,
        ],
        deviceApps: demoTabletDeviceApps,
      ),
      (WidgetTester tester) async {
        await homePageKey.currentState!.switchToPage(1);
        await harness.settle(tester);
        await harness.tapText(tester, tr('bulkSearchDeviceApps'));
        await tester.pump(const Duration(milliseconds: 500));
        await harness.settle(tester);
        await harness.tapText(tester, tr('excludeAlreadyTrackedApps'));
        await harness.tapText(tester, 'MiXplorer');
        await harness.tapText(tester, 'Obtainium');
      },
    );

    harness.shot(
      'tablet_04_settings',
      () => ScreenshotScene(
        isTablet: true,
        theme: ThemeSettings.system,
        accent: AppAccentColorSource.presetAmber,
        useBlackTheme: true,
        apps: <DemoApp>[demoRemember(), demoFilePipe()],
        prefs: const <String, Object>{
          'matchAppPageToIconColors': false,
          'liquidGlassEnabled': true,
        },
      ),
      (WidgetTester tester) async {
        await homePageKey.currentState!.switchToPage(3);
        await harness.settle(tester);
        await harness.tapText(tester, tr('settingsThemesSection'));
        await harness.openAccentColorPanel(tester);
      },
    );
  });
}
