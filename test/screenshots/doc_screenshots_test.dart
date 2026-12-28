// Documentation screenshot generator for ObtainX.
//
// Renders the 18 ObtainX screenshots in `assets/screenshots/` (referenced by
// `docs/Difference_with_Obtainium.md`) with `flutter test` (no emulator, no
// pubspec changes — the F-Droid build stays reproducible). Driven by
// `capture_screenshots.ps1 -Suite docs` (or `-Suite all`, or `-Shots <name>`).
//
// Upstream Obtainium comparison screenshots (`Compare_*_1.webp`) and
// `obtainium.psd` are untouched.

import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/app_sources/github.dart';
import 'package:obtainium/components/bulk_add_widget.dart';
import 'package:obtainium/main.dart' show homePageKey;
import 'package:obtainium/pages/add_app.dart';
import 'package:obtainium/pages/app.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:obtainium/services/bulk_import_service.dart';
import 'package:obtainium/theme/app_theme_accent.dart';

import 'screenshot_harness.dart';

void main() {
  final ScreenshotHarness harness = ScreenshotHarness();
  harness.registerLifecycleHooks();

  // -------------------------------------------------------------------------
  // App detail status variants (6 shots)
  // -------------------------------------------------------------------------

  group('ObtainX doc screenshots — App status variants', () {
    harness.shot(
      'App_Update',
      () => ScreenshotScene(
        isTablet: false,
        theme: ThemeSettings.dark,
        accent: AppAccentColorSource.materialYou,
        apps: <DemoApp>[
          demoRemember(
            installed: '1.1.6',
            latest: 'v1.1.9',
            release: demoDate(7, 13, 14, 51),
            categories: const <String>['Productivity'],
            lastCheck: demoDate(7, 17, 19, 17),
            downloadProgress: 57.0,
            downloadTotalBytes: 8 << 20,
          ),
        ],
      ),
      (WidgetTester tester) async {},
      home: () => const AppPage(appId: 'dev.bikram.remember.gh'),
    );

    harness.shot(
      'App_Up_to_Date',
      () => ScreenshotScene(
        isTablet: false,
        theme: ThemeSettings.dark,
        accent: AppAccentColorSource.materialYou,
        apps: <DemoApp>[
          demoFilePipe(
            installed: 'v3.9.1',
            latest: 'v3.9.1',
            release: demoDate(7, 14, 18, 11),
            categories: const <String>['Productivity'],
            lastCheck: demoDate(7, 18, 14, 55),
            apkSizeMb: 5,
          ),
        ],
      ),
      (WidgetTester tester) async {},
      home: () => const AppPage(appId: 'dev.bikram.filepipe.gh'),
    );

    harness.shot(
      'App_Newer',
      () => ScreenshotScene(
        isTablet: false,
        theme: ThemeSettings.dark,
        accent: AppAccentColorSource.materialYou,
        apps: <DemoApp>[
          demoVlc(
            installed: '3.7.2 Beta 1',
            latest: '3.7.1',
            apkFileName: 'org.videolan.vlc_13070108.apk',
            apkSizeMb: 47,
            lastCheck: demoDate(7, 18, 14, 55),
          ),
        ],
        signingCerts: <Uint8List>[
          Uint8List.fromList(utf8.encode('vlc-release-signer-primary')),
          Uint8List.fromList(utf8.encode('vlc-release-signer-secondary')),
        ],
        bulkScanCache: const <String, Map<String, String>>{
          'org.videolan.vlc': <String, String>{
            'PlayStore': 'https://play.google.com/store/apps/details?id=org.videolan.vlc',
            'APKPure': 'https://apkpure.com/vlc/org.videolan.vlc',
            'APKMirror': 'https://www.apkmirror.com/apk/videolabs/vlc/',
          },
        },
      ),
      (WidgetTester tester) async {},
      home: () => const AppPage(appId: 'org.videolan.vlc'),
    );

    harness.shot(
      'App_Same_Build',
      () => ScreenshotScene(
        isTablet: false,
        theme: ThemeSettings.dark,
        accent: AppAccentColorSource.materialYou,
        apps: <DemoApp>[
          DemoApp(
            id: 'com.wmods.wppenhacer',
            name: 'Wa Enhancer',
            author: 'Dev4Mod',
            url: 'https://github.com/Dev4Mod/WaEnhancer',
            installed: '1.5.5 (DEB58E60)',
            latest: '1.5.5-deb58e60',
            release: demoDate(7, 17, 8, 3),
            changeLog: 'Build metadata alignment and bug fixes.',
            apkCount: 1,
            apkFileName: 'WaEnhancer-1.5.5.DEB58E60.apk',
            apkSizeMb: 12,
            lastCheck: demoDate(7, 18, 15, 5),
            attestationStatus: githubAttestationStatusUnsupported,
            malwareClean: true,
            confirmedInstallReceipt: true,
            categories: const <String>['Modifiers', 'Root', 'Bad Versioning'],
          ),
        ],
      ),
      (WidgetTester tester) async {},
      home: () => const AppPage(appId: 'com.wmods.wppenhacer'),
    );

    harness.shot(
      'App_Uncertain',
      () => ScreenshotScene(
        isTablet: false,
        theme: ThemeSettings.dark,
        accent: AppAccentColorSource.materialYou,
        apps: <DemoApp>[
          DemoApp(
            id: 'com.rosan.installer.x.revived',
            name: 'InstallerX Revived',
            author: 'wxxsfxyzm',
            url: 'https://github.com/wxxsfxyzm/InstallerX-Revived',
            installed: '26.07.a048293',
            latest: '26.07.221af84',
            release: demoDate(7, 16, 5, 25),
            changeLog: 'CI build 26.07.221af84.',
            apkCount: 1,
            apkFileName: 'InstallerX-Revived-online-26.07.221af84.apk',
            apkSizeMb: 5,
            lastCheck: demoDate(7, 18, 15, 3),
            attestationStatus: githubAttestationStatusUnsupported,
            malwareClean: true,
            categories: const <String>[
              'App Managers',
              'Root',
              'Bad Versioning',
            ],
          ),
        ],
      ),
      (WidgetTester tester) async {},
      home: () => const AppPage(appId: 'com.rosan.installer.x.revived'),
    );

    harness.shot(
      'App_Not_Installed',
      () => ScreenshotScene(
        isTablet: false,
        theme: ThemeSettings.dark,
        accent: AppAccentColorSource.materialYou,
        apps: <DemoApp>[
          DemoApp(
            id: 'org.adaway',
            name: 'AdAway',
            author: 'AdAway',
            url: 'https://github.com/AdAway/AdAway',
            installed: null,
            latest: 'v6.1.4',
            release: DateTime(2024, 10, 27, 7, 19),
            changeLog: 'AdAway v6.1.4 release.',
            apkCount: 1,
            apkFileName: 'AdAway-6.1.4-20241027.apk',
            apkSizeMb: 13,
            lastCheck: demoDate(7, 18, 14, 59),
            attestationStatus: githubAttestationStatusUnsupported,
            malwareClean: true,
            categories: const <String>['Root'],
          ),
        ],
        bulkScanCache: const <String, Map<String, String>>{
          'org.adaway': <String, String>{
            'F-Droid': 'https://f-droid.org/packages/org.adaway',
            'APKPure': 'https://apkpure.com/adaway/org.adaway',
            'APKMirror': 'https://www.apkmirror.com/apk/adaway/adaway/',
          },
        },
      ),
      (WidgetTester tester) async {},
      home: () => const AppPage(appId: 'org.adaway'),
    );
  });

  // -------------------------------------------------------------------------
  // Feature comparison shots (9 shots)
  // -------------------------------------------------------------------------

  group('ObtainX doc screenshots — Feature comparisons', () {
    harness.shot(
      'Category_Badges',
      () => ScreenshotScene(
        isTablet: false,
        theme: ThemeSettings.dark,
        accent: AppAccentColorSource.presetAmber,
        categoryColors: <String, Color>{
          ...phoneCategoryColors,
          'Productivity': const Color(0xFFCDDC39),
          'Verified': const Color(0xFF42A5F5),
        },
        apps: <DemoApp>[
          demoRemember(
            installed: '1.1.8',
            latest: 'v1.1.9',
            release: demoDate(7, 24),
            categories: const <String>['Fdroid', 'Productivity', 'Verified'],
          ),
          demoFilePipe(
            installed: '3.8.8',
            latest: 'v3.8.9',
            release: demoDate(7, 24),
            categories: const <String>['Fdroid', 'Productivity', 'Verified'],
          ),
          DemoApp(
            id: 'dev.bikram.obtainx',
            name: 'ObtainX',
            author: 'bikram-agarwal',
            url: 'https://github.com/bikram-agarwal/ObtainX',
            installed: '2.9.6',
            latest: '2.9.6',
            release: demoDate(7, 20),
            categories: const <String>['App Managers', 'Verified'],
          ),
          DemoApp(
            id: 'com.wmods.wppenhacer',
            name: 'Wa Enhancer',
            author: 'Dev4Mod',
            url: 'https://github.com/Dev4Mod/WaEnhancer',
            installed: '1.5.5 (DEB58E60)',
            latest: '1.5.5 (DEB58E60)',
            release: demoDate(7, 17),
            categories: const <String>['Modifiers', 'Root', 'Bad Versioning'],
          ),
          DemoApp(
            id: 'com.rosan.installer.x.revived',
            name: 'InstallerX Revived',
            author: 'wxxsfxyzm',
            url: 'https://github.com/wxxsfxyzm/InstallerX-Revived',
            installed: '26.07.221af84',
            latest: '26.07.221af84',
            release: demoDate(7, 16),
            categories: const <String>[
              'App Managers',
              'Root',
              'Bad Versioning',
            ],
          ),
          DemoApp(
            id: 'com.aload0.applock',
            name: 'App Lock',
            author: 'aload0',
            url: 'https://github.com/aload0/AppLock',
            installed: '2.5.1',
            latest: '2.5.1',
            release: demoDate(7, 8),
          ),
          DemoApp(
            id: 'xyz.nextalone.nagram',
            name: 'Nagram X',
            author: 'risin42',
            url: 'https://github.com/risin42/NagramX',
            installed: '1254',
            latest: '1254',
            release: demoDate(7, 7),
            categories: const <String>['Modifiers'],
          ),
          DemoApp(
            id: 'ru.tech.imageresizershrinker',
            name: 'Image Toolbox',
            author: 'T8RIN',
            url: 'https://github.com/T8RIN/ImageToolbox',
            installed: '4.1.0',
            latest: '4.1.0',
            release: demoDate(7, 5),
          ),
          ...List<DemoApp>.generate(16, (int index) {
            final String name =
                demoFillerNames[(8 + index) % demoFillerNames.length];
            final String slug = name.toLowerCase().replaceAll(
              RegExp('[^a-z0-9]'),
              '',
            );
            return DemoApp(
              id: 'demo.github.badges.$slug$index',
              name: name,
              author: 'demo-$slug',
              url: 'https://github.com/demo-$slug/$slug',
              installed: '2.${index % 9}.0',
              latest: '2.${index % 9}.0',
              release: DateTime(2025, 1, 1 + (index % 27)),
            );
          }),
        ],
        prefs: demoViewPrefs(
          categoriesBadge: true,
          groupUpdates: false,
          groupNonInstalled: false,
        ),
      ),
      (WidgetTester tester) async {},
    );

    harness.shot(
      'Compare_Bulk_Update_2',
      () => ScreenshotScene(
        isTablet: false,
        theme: ThemeSettings.dark,
        accent: AppAccentColorSource.presetAmber,
        apps: <DemoApp>[
          DemoApp(
            id: 'com.android.chrome',
            name: 'Chrome',
            author: 'Google LLC',
            url: 'https://www.apkmirror.com/apk/google-inc/chrome/',
            installed: '145.0.7632.218',
            latest: '150.0.7871.128',
            release: demoDate(7, 25),
          ),
          demoFilePipe(
            installed: '3.9.4',
            latest: 'v3.9.5',
            release: demoDate(7, 24),
          ),
          DemoApp(
            id: 'com.google.android.apps.bard',
            name: 'Gemini',
            author: 'Google LLC',
            url: 'https://www.apkmirror.com/apk/google-inc/google-gemini/',
            installed: '1.0.751104895',
            latest: '1.0.939743211',
            release: demoDate(7, 23),
          ),
          demoRemember(
            installed: '1.2.0',
            latest: 'v1.2.1',
            release: demoDate(7, 22),
          ),
          demoVlc(installed: '3.7.1', latest: '3.7.1'),
          DemoApp(
            id: 'xyz.nextalone.nagram',
            name: 'Nagram X',
            author: 'risin42',
            url: 'https://github.com/risin42/NagramX',
            installed: '1254',
            latest: '1254',
            release: demoDate(7, 7),
          ),
          DemoApp(
            id: 'io.github.muntashirakon.AppManager',
            name: 'App Manager',
            author: 'MuntashirAkon',
            url: 'https://github.com/MuntashirAkon/AppManager',
            installed: '4.1.0',
            latest: '4.1.0',
            release: demoDate(6, 28),
          ),
          ...demoFillerApps('GitHub', 1, offset: 12),
          ...demoFillerApps('APKPure', 30, offset: 0, installed: false),
        ],
        prefs: demoViewPrefs(
          collapsed: <String>['__updates__', '__nonInstalled__'],
        ),
      ),
      (WidgetTester tester) async {
        await tester.tap(find.byIcon(Icons.file_download_outlined).first);
        await harness.settle(tester);
      },
    );

    testWidgets('Compare_Chanelog_2', (WidgetTester tester) async {
      if (!harness.shouldRunShot('Compare_Chanelog_2', isTablet: false)) return;
      debugDisableShadows = false;
      try {
        // First capture a real live light-mode ObtainX Settings screenshot so
        // the inline release-note image is an authentic app render.
        final previewMounted = await harness.mountScene(
          tester,
          ScreenshotScene(
            isTablet: false,
            theme: ThemeSettings.light,
            accent: AppAccentColorSource.materialYou,
            apps: <DemoApp>[demoRemember(), demoFilePipe()],
          ),
        );
        await homePageKey.currentState!.switchToPage(3);
        await harness.settle(tester);
        late String settingsDataUri;
        await tester.runAsync(() async {
          final RenderRepaintBoundary boundary =
              previewMounted.repaintKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final ui.Image fullImg = await boundary.toImage(pixelRatio: 1.0);
          final int cropHeight = (fullImg.height * 0.30).round();
          final ui.PictureRecorder recorder = ui.PictureRecorder();
          final Canvas canvas = Canvas(recorder);
          canvas.drawImageRect(
            fullImg,
            Rect.fromLTWH(
              0,
              0,
              fullImg.width.toDouble(),
              cropHeight.toDouble(),
            ),
            Rect.fromLTWH(
              0,
              0,
              fullImg.width.toDouble(),
              cropHeight.toDouble(),
            ),
            Paint()..filterQuality = FilterQuality.high,
          );
          final ui.Image croppedImg = await recorder.endRecording().toImage(
            fullImg.width,
            cropHeight,
          );
          fullImg.dispose();
          final ByteData? pngBytes = await croppedImg.toByteData(
            format: ui.ImageByteFormat.png,
          );
          croppedImg.dispose();
          settingsDataUri =
              'data:image/png;base64,${base64Encode(pngBytes!.buffer.asUint8List())}';
        });

        // Now mount ObtainX's AppPage with that real Settings image embedded in
        // its Markdown changelog and open the changelog sheet.
        final mounted = await harness.mountScene(
          tester,
          ScreenshotScene(
            isTablet: false,
            theme: ThemeSettings.dark,
            accent: AppAccentColorSource.presetTeal,
            prefs: const <String, Object>{'matchAppPageToIconColors': false},
            apps: <DemoApp>[
              DemoApp(
                id: 'dev.bikram.obtainx',
                name: 'ObtainX',
                author: 'bikram-agarwal',
                url: 'https://github.com/bikram-agarwal/ObtainX',
                installed: 'v2.9.2',
                latest: 'v2.9.2',
                release: demoDate(7, 20, 14, 30),
                changeLog:
                    '''
## 🗣️ Translations

| Language | Done by | Pull Request |
| --- | --- | --- |
| Russian (`ru.json`) | @Merennor | [#129](https://github.com/bikram-agarwal/ObtainX/pull/129) |
| Chinese | @You236929 | [#126](https://github.com/bikram-agarwal/ObtainX/pull/126), [#146](https://github.com/bikram-agarwal/ObtainX/pull/146) |
| Japanese | @rain2542 | [#131](https://github.com/bikram-agarwal/ObtainX/pull/131) |
| Huawei App Gallery (all locales) | @You236929 | [#144](https://github.com/bikram-agarwal/ObtainX/pull/144) |

## ✨ New Features

- **VirusTotal malware scanning.** Optionally scan each APK against VirusTotal right after download and before it installs. Turn it on in Settings and add your VirusTotal API key. If an app is flagged, you get a warning with options to view the full report, cancel, or install anyway; background updates skip flagged apps and notify you. Scan results show as a colored badge on the app page that opens the VirusTotal report.

![Settings]($settingsDataUri)
''',
              ),
            ],
          ),
          home: const AppPage(appId: 'dev.bikram.obtainx'),
        );
        await tester.tap(find.textContaining('07-20').first);
        await harness.settle(tester);
        await harness.capture(
          tester,
          mounted.repaintKey,
          'Compare_Chanelog_2',
          isTablet: false,
        );
      } finally {
        debugDisableShadows = true;
      }
    });

    harness.shot(
      'Compare_Additional_Options_2',
      () => ScreenshotScene(
        isTablet: false,
        theme: ThemeSettings.dark,
        accent: AppAccentColorSource.materialYou,
        apps: <DemoApp>[
          demoRemember(
            categories: const <String>['Productivity'],
            extraAdditionalSettings: <String, dynamic>{
              'verifyLatestTag': true,
              GitHub.buildVerificationModeKey: GitHub.buildVerificationEnforce,
            },
          ),
        ],
      ),
      (WidgetTester tester) async {
        // Open the Additional options page from AppPage's bottom bar.
        await tester.tap(find.byIcon(Icons.tune).first);
        await harness.settle(tester);
        // Scroll slightly so "Verify the 'latest' tag" through "TRACKING BEHAVIOR"
        // fills the viewport like the original comparison shot.
        await tester.drag(find.byType(Scrollable).first, const Offset(0, -140));
        await harness.settle(tester);
      },
      home: () => const AppPage(appId: 'dev.bikram.remember.gh'),
    );

    harness.shot(
      'Compare_add_app_url_2',
      () => ScreenshotScene(
        isTablet: false,
        theme: ThemeSettings.dark,
        accent: AppAccentColorSource.presetEmerald,
        useBlackTheme: true,
        apps: <DemoApp>[demoFilePipe()],
      ),
      (WidgetTester tester) async {
        await homePageKey.currentState!.switchToPage(1);
        await harness.settle(tester);
        await tester.enterText(
          find.byType(TextField).first,
          'https://github.com/bikram-agarwal/Remember',
        );
        // Let the URL debounce settle and open the GitHub additional options form.
        await tester.pump(const Duration(milliseconds: 500));
        await harness.settle(tester);
        // Set GitHub Build Verification to Enforce.
        await harness.tapText(tester, tr('githubBuildVerificationOff'));
        await harness.tapText(
          tester,
          tr('githubBuildVerificationEnforce'),
          last: true,
        );
        // Scroll slightly so the expanded "Add app" SliverAppBar title collapses
        // next to the back arrow while keeping the URL field clearly visible.
        await tester.drag(find.byType(Scrollable).first, const Offset(0, -56));
        await harness.settle(tester);
      },
    );

    harness.shot(
      'Compare_Add_App_Search_2',
      () => ScreenshotScene(
        isTablet: false,
        theme: ThemeSettings.dark,
        accent: AppAccentColorSource.presetAmber,
        apps: <DemoApp>[demoRemember(), demoFilePipe()],
      ),
      (WidgetTester tester) async {
        await homePageKey.currentState!.switchToPage(1);
        await harness.settle(tester);
        await harness.tapText(tester, tr('searchSourcesAddApp'));
        await tester.enterText(find.byType(TextField).first, 'Gallery');
        await harness.settle(tester);
        // Match the selected store chips in the original comparison shot:
        // F-Droid official, Codeberg, GitLab, CoolApk, Tencent App Store.
        await harness.tapText(tester, 'F-Droid official');
        await harness.tapText(tester, 'Codeberg');
        await harness.tapText(tester, 'GitLab');
        await harness.tapText(tester, 'CoolApk');
        await harness.tapText(tester, 'Tencent App Store');
      },
    );

    harness.shot(
      'Compare_Add_App_Search_Result_2',
      () => ScreenshotScene(
        isTablet: false,
        theme: ThemeSettings.dark,
        accent: AppAccentColorSource.presetAmber,
        apps: <DemoApp>[demoRemember(), demoFilePipe()],
      ),
      (WidgetTester tester) async {
        AddAppPage.searchOverrideForTesting =
            (String sourceIdentifier, String query) async {
              return switch (sourceIdentifier) {
                'CoolApk' => <String, SearchResultDetails>{
                  'https://www.coolapk.com/apk/com.libv.study':
                      const SearchResultDetails(
                        subtitleLines: <String>['Right now', 'Jalor_'],
                      ),
                },
                'FDroid' => <String, SearchResultDetails>{
                  'https://f-droid.org/en/packages/com.adeeteya.fontgallery':
                      const SearchResultDetails(
                        subtitleLines: <String>[
                          'Font Gallery',
                          'An App to display how different fonts families and typography look',
                        ],
                      ),
                  'https://f-droid.org/en/packages/com.aks_labs.tulsi':
                      const SearchResultDetails(
                        subtitleLines: <String>[
                          'Tulsi Gallery',
                          'A sweet looking photos gallery app for android!',
                        ],
                      ),
                },
                'Codeberg' => <String, SearchResultDetails>{
                  'https://codeberg.org/KarupoegPuhh/11ty-photo-gallery':
                      const SearchResultDetails(
                        subtitleLines: <String>[
                          'KarupoegPuhh/11ty-photo-gallery',
                          'github (old): null',
                        ],
                        starCount: 42,
                      ),
                },
                'GitLab' => <String, SearchResultDetails>{
                  'https://gitlab.com/DanCS1995/mikf_gallery-dl':
                      const SearchResultDetails(
                        subtitleLines: <String>[
                          'DanCS1995 / mikf_gallery-dl',
                          'Command-line program to download image galleries',
                        ],
                        starCount: 128,
                      ),
                },
                _ => const <String, SearchResultDetails>{},
              };
            };
        await homePageKey.currentState!.switchToPage(1);
        await harness.settle(tester);
        await harness.tapText(tester, tr('searchSourcesAddApp'));
        await tester.enterText(find.byType(TextField).first, 'Gallery');
        await harness.settle(tester);
        await harness.tapText(tester, 'F-Droid official');
        await harness.tapText(tester, 'Codeberg');
        await harness.tapText(tester, 'GitLab');
        await harness.tapText(tester, 'CoolApk');
        await harness.tapText(tester, 'Tencent App Store');
        await tester.tap(find.byIcon(Icons.search).last);
        await harness.settle(tester);
      },
    );

    harness.shot(
      'Compare_Settings_2',
      () => ScreenshotScene(
        isTablet: false,
        theme: ThemeSettings.dark,
        accent: AppAccentColorSource.presetSlate,
        apps: <DemoApp>[demoRemember(), demoFilePipe()],
      ),
      (WidgetTester tester) async {
        await homePageKey.currentState!.switchToPage(3);
        await harness.settle(tester);
        await harness.tapText(tester, tr('about'));
      },
    );

    harness.shot(
      'Compare_Tablet_MultiSelect_2',
      () => ScreenshotScene(
        isTablet: true,
        theme: ThemeSettings.light,
        accent: AppAccentColorSource.materialYou,
        apps: <DemoApp>[
          demoRemember(
            installed: '1.1.8',
            latest: 'v1.1.9',
            release: demoDate(7, 13),
          ),
          demoFilePipe(
            installed: '3.9.0',
            latest: 'v3.9.1',
            release: demoDate(7, 14),
          ),
          ...demoFillerApps('APKPure', 10),
          demoVlc(installed: '3.7.1', latest: '3.7.1'),
          DemoApp(
            id: 'io.github.muntashirakon.AppManager',
            name: 'App Manager',
            author: 'MuntashirAkon',
            url: 'https://github.com/MuntashirAkon/AppManager',
            installed: '4.1.0',
            latest: '4.1.0',
            release: demoDate(6, 28),
          ),
          DemoApp(
            id: 'dev.bikram.obtainx',
            name: 'ObtainX',
            author: 'bikram-agarwal',
            url: 'https://github.com/bikram-agarwal/ObtainX',
            installed: '2.9.3',
            latest: '2.9.3',
            release: demoDate(7, 9),
          ),
          DemoApp(
            id: 'org.adaway',
            name: 'AdAway',
            author: 'AdAway',
            url: 'https://github.com/AdAway/AdAway',
            installed: null,
            latest: 'v6.1.4',
            release: DateTime(2024, 10, 27),
          ),
          ...List<DemoApp>.generate(20, (int index) {
            final String name =
                demoFillerNames[(6 + index) % demoFillerNames.length];
            final String slug = name.toLowerCase().replaceAll(
              RegExp('[^a-z0-9]'),
              '',
            );
            return DemoApp(
              id: 'demo.github.tablet.$slug$index',
              name: name,
              author: 'demo-$slug',
              url: 'https://github.com/demo-$slug/$slug',
              installed: '2.${index % 9}.0',
              latest: '2.${index % 9}.0',
              release: DateTime(2024, 1, 1 + (index % 27)),
            );
          }),
        ],
        prefs: <String, Object>{
          ...demoViewPrefs(
            groupNonInstalled: false,
            collapsed: <String>['src:APKPure'],
          ),
          'buryNonInstalled': false,
        },
      ),
      (WidgetTester tester) async {
        await tester.longPress(find.text('Remember').first);
        await harness.settle(tester);
        await tester.tap(find.text('FilePipe').first);
        await harness.settle(tester);
        await tester.tap(find.text('ObtainX').first);
        await harness.settle(tester);
        await tester.tap(find.text('AdAway').first);
        await harness.settle(tester);
      },
    );
  });

  // -------------------------------------------------------------------------
  // Bulk device-app import flow (3 shots)
  // -------------------------------------------------------------------------

  List<BulkFoundApp> buildBulkFoundApps() {
    BulkFoundApp item(String pkg, String name, Map<String, String> sources) =>
        BulkFoundApp(
          info: InstalledAppInfo(
            packageName: pkg,
            name: name,
            isSystemApp: false,
          ),
          sources: sources,
        );

    final List<BulkFoundApp> visible = <BulkFoundApp>[
      item('com.onepassword.android', '1Password', <String, String>{
        'APKPure': 'https://apkpure.com/1password/com.onepassword.android',
        'APKMirror': 'https://www.apkmirror.com/apk/agilebits/1password/',
      }),
      item('com.tplink.aginet', 'Aginet', <String, String>{
        'APKPure': 'https://apkpure.com/aginet/com.tplink.aginet',
        'APKMirror': 'https://www.apkmirror.com/apk/tp-link/aginet/',
      }),
      item('com.amazon.mp3', 'Amazon Music', <String, String>{
        'APKPure': 'https://apkpure.com/amazon-music/com.amazon.mp3',
        'APKMirror': 'https://www.apkmirror.com/apk/amazon/amazon-music/',
      }),
      item('com.americanexpress.android.acctsvcs.us', 'Amex', <String, String>{
        'APKPure':
            'https://apkpure.com/amex/com.americanexpress.android.acctsvcs.us',
        'GitHub': 'https://github.com/example/amex',
      }),
      item('com.anod.appwatcher', 'App Watcher', <String, String>{
        'APKPure': 'https://apkpure.com/app-watcher/com.anod.appwatcher',
        'APKMirror': 'https://www.apkmirror.com/apk/anod/app-watcher/',
        'GitHub': 'https://github.com/anod/AppWatcher',
      }),
      item('net.tsapps.appsales', 'AppSales', <String, String>{
        'APKPure': 'https://apkpure.com/appsales/net.tsapps.appsales',
        'APKMirror': 'https://www.apkmirror.com/apk/ts-apps/appsales/',
      }),
      item('com.audible.application', 'Audible', <String, String>{
        'APKPure': 'https://apkpure.com/audible/com.audible.application',
        'APKMirror': 'https://www.apkmirror.com/apk/audible/audible/',
        'GitHub': 'https://github.com/example/audible',
      }),
      item('deckers.thibault.aves', 'Aves', <String, String>{
        'IzzyOnDroid':
            'https://apt.izzysoft.de/fdroid/index/apk/deckers.thibault.aves',
        'APKPure': 'https://apkpure.com/aves/deckers.thibault.aves',
        'APKMirror': 'https://www.apkmirror.com/apk/thibault-deckers/aves/',
        'GitHub': 'https://github.com/deckerst/aves',
      }),
      item('com.backdrops.wallpapers', 'Backdrops', <String, String>{
        'APKPure': 'https://apkpure.com/backdrops/com.backdrops.wallpapers',
        'APKMirror': 'https://www.apkmirror.com/apk/backdrops/backdrops/',
      }),
      item('com.creativemobile.beholderfree', 'Beholder', <String, String>{
        'APKPure':
            'https://apkpure.com/beholder/com.creativemobile.beholderfree',
      }),
      item('com.alawar.beholder2.free', 'Beholder 2', <String, String>{
        'APKPure': 'https://apkpure.com/beholder-2/com.alawar.beholder2.free',
      }),
      item('com.microsoft.bing', 'Bing', <String, String>{
        'APKPure': 'https://apkpure.com/bing/com.microsoft.bing',
        'APKMirror': 'https://www.apkmirror.com/apk/microsoft/bing/',
      }),
    ];
    final List<BulkFoundApp> filler = List<BulkFoundApp>.generate(
      138 - visible.length,
      (int index) {
        final String name = demoFillerNames[index % demoFillerNames.length];
        final String pkg = 'demo.found.app$index';
        return item(pkg, '$name ${index + 1}', <String, String>{
          'APKPure': 'https://apkpure.com/app/$pkg',
        });
      },
    );
    return <BulkFoundApp>[...visible, ...filler];
  }

  List<InstalledAppInfo> buildDummyApps(String prefix, int count) =>
      List<InstalledAppInfo>.generate(
        count,
        (int index) => InstalledAppInfo(
          packageName: 'demo.$prefix.app$index',
          name: 'App $index',
          isSystemApp: false,
        ),
      );

  group('ObtainX doc screenshots — Bulk import flow', () {
    harness.shot(
      'Bulk_Add_2',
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

        final BulkAddWidgetState bulkState = tester.state<BulkAddWidgetState>(
          find.byType(BulkAddWidget),
        );
        bulkState.setScanningStateForTesting(
          selectedStores: const <String>{
            'APKMirror',
            'APKPure',
            'F-Droid',
            'IzzyOnDroid',
            'GitHub',
          },
          scanStatus: tr('scanningStore', args: const <String>['F-Droid']),
          apkMirrorDone: 165,
          apkMirrorTotal: 165,
          apkPureDone: 165,
          apkPureTotal: 165,
          fdroidDone: 100,
          fdroidTotal: 165,
        );
        // Pump a deterministic frame (infinite wavy/expressive loaders).
        await tester.pump(const Duration(milliseconds: 400));
      },
      settleAnimations: false,
    );

    harness.shot(
      'Bulk_Add_3',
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

        final BulkAddWidgetState bulkState = tester.state<BulkAddWidgetState>(
          find.byType(BulkAddWidget),
        );
        bulkState.setResultsStateForTesting(
          foundApps: buildBulkFoundApps(),
          notFoundApps: buildDummyApps('notfound', 12),
          cancelledApps: buildDummyApps('cancelled', 15),
        );
        await tester.pump(const Duration(milliseconds: 500));
        await harness.settle(tester);

        // Open the per-app store-picker popup menu on "Aves" by tapping left of
        // its title (over its store badges / icon).
        final Offset avesPos = tester.getTopLeft(find.text('Aves').first);
        await tester.tapAt(Offset(avesPos.dx - 24, avesPos.dy + 12));
        await harness.settle(tester);
      },
    );

    harness.shot(
      'Bulk_Add_4',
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

        final BulkAddWidgetState bulkState = tester.state<BulkAddWidgetState>(
          find.byType(BulkAddWidget),
        );
        bulkState.setResultsStateForTesting(
          foundApps: buildBulkFoundApps(),
          notFoundApps: buildDummyApps('notfound', 12),
          cancelledApps: buildDummyApps('cancelled', 15),
          selectedNewFoundPackages: const <String>{
            'com.onepassword.android',
            'com.anod.appwatcher',
            'deckers.thibault.aves',
          },
          addingApps: true,
          addingTotal: 3,
          addedCount: 1,
          addingStatus: tr('addingApp', args: const <String>['App Watcher']),
        );
        await tester.pump(const Duration(milliseconds: 500));
        await harness.settle(tester);
      },
    );
  });
}
