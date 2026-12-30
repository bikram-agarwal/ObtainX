import 'package:easy_localization/easy_localization.dart';
import 'package:easy_localization/src/localization.dart';
import 'package:easy_localization/src/translations.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/folders/app_folder.dart';
import 'package:obtainium/pages/apps.dart';
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeAppsProvider extends ChangeNotifier implements AppsProvider {
  @override
  final AppListings apps = AppListings();

  final List<String> cancelledDownloadKeys = <String>[];

  @override
  bool get loadingApps => false;

  @override
  bool get isForeground => false;

  @override
  int get appsListRevision => 0;

  @override
  int get pendingUpdateCount => 0;

  @override
  void cancelDownload(String appId) {
    cancelledDownloadKeys.add(appId);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    return super.noSuchMethod(invocation);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SettingsProvider settings;
  late _FakeAppsProvider appsProvider;
  late Uint8List appIconBytes;

  setUpAll(() async {
    final translations = (await const RootBundleAssetLoader().load(
      'assets/translations',
      const Locale('en'),
    ))!;
    Localization.load(
      const Locale('en'),
      translations: Translations(translations),
    );
    appIconBytes = (await rootBundle.load('assets/graphics/logo_remember.png'))
        .buffer
        .asUint8List();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'checkOnStart': false,
      'progressiveBlurEnabled': false,
      'useGradientBackground': false,
      'reduceVisualEffects': true,
    });
    settings = SettingsProvider()
      ..prefs = await SharedPreferences.getInstance();
    appsProvider = _FakeAppsProvider();
  });

  tearDown(() {
    appsProvider.dispose();
    settings.dispose();
  });

  void addTrackedApp({
    required String packageId,
    required String displayName,
    String author = 'Example Author',
    String? installedVersion = '1.0.0',
    String latestVersion = '1.0.0',
    List<String> folderIds = const <String>[],
    List<String> categories = const <String>[],
    double? downloadProgress,
    bool pendingRepoRename = false,
    bool isArchived = false,
    bool pinned = false,
  }) {
    final Map<String, dynamic> additionalSettings = <String, dynamic>{};
    if (folderIds.isNotEmpty) {
      additionalSettings['folderIds'] = folderIds;
    }
    final App app = App(
      id: packageId,
      url: 'https://github.com/example/$packageId',
      name: displayName,
      author: author,
      installedVersion: installedVersion,
      latestVersion: latestVersion,
      preferredApkIndex: 0,
      categories: categories,
      additionalSettings: additionalSettings,
      pinned: pinned,
      pendingRepoRenameUrl: pendingRepoRename
          ? 'https://github.com/example/${packageId}_renamed'
          : null,
      isArchived: isArchived,
    );
    appsProvider.apps[app.id] = AppInMemory(
      app,
      downloadProgress,
      null,
      appIconBytes,
    );
  }

  Future<void> pumpAppsPage(
    WidgetTester tester, {
    String? folderId,
    double textScale = 1.0,
    Size surfaceSize = const Size(412, 915),
    bool settle = true,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = surfaceSize;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppsProvider>.value(value: appsProvider),
          ChangeNotifierProvider<SettingsProvider>.value(value: settings),
        ],
        child: MaterialApp(
          theme: ThemeData(useMaterial3: true),
          home: MediaQuery(
            data: MediaQueryData(
              size: surfaceSize,
              textScaler: TextScaler.linear(textScale),
            ),
            child: AppsPage(folderId: folderId),
          ),
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(tester.takeException(), isNull);
  }

  group('resolveAppGridIconStatus', () {
    test('enforces status precedence order', () {
      expect(
        resolveAppGridIconStatus(
          isDownloading: true,
          needsAttention: true,
          hasUpdate: true,
          hasUncertainUpdate: true,
          skipActive: false,
          hasUpdateHealthIssue: true,
        ),
        AppGridIconStatus.downloading,
      );
      expect(
        resolveAppGridIconStatus(
          isDownloading: false,
          needsAttention: true,
          hasUpdate: true,
          hasUncertainUpdate: true,
          skipActive: false,
          hasUpdateHealthIssue: true,
        ),
        AppGridIconStatus.needsAttention,
      );
      expect(
        resolveAppGridIconStatus(
          isDownloading: false,
          needsAttention: false,
          hasUpdate: true,
          hasUncertainUpdate: true,
          skipActive: false,
          hasUpdateHealthIssue: true,
        ),
        AppGridIconStatus.updateAvailable,
      );
      expect(
        resolveAppGridIconStatus(
          isDownloading: false,
          needsAttention: false,
          hasUpdate: false,
          hasUncertainUpdate: true,
          skipActive: false,
          hasUpdateHealthIssue: true,
        ),
        AppGridIconStatus.uncertainUpdate,
      );
      expect(
        resolveAppGridIconStatus(
          isDownloading: false,
          needsAttention: false,
          hasUpdate: true,
          hasUncertainUpdate: false,
          skipActive: true,
          hasUpdateHealthIssue: true,
        ),
        AppGridIconStatus.updateHealth,
      );
      expect(
        resolveAppGridIconStatus(
          isDownloading: false,
          needsAttention: false,
          hasUpdate: false,
          hasUncertainUpdate: false,
          skipActive: false,
          hasUpdateHealthIssue: false,
        ),
        AppGridIconStatus.none,
      );
    });
  });

  group('per-folder layout settings and export', () {
    test('folder layout overrides global default independently per folder', () {
      expect(settings.appsListLayout, AppsListLayout.list);
      expect(settings.folderLayout('games'), AppsListLayout.list);

      settings.setFolderLayout('games', AppsListLayout.grid);
      expect(settings.appsListLayout, AppsListLayout.list);
      expect(settings.folderLayout('games'), AppsListLayout.grid);
      expect(settings.folderLayout('tools'), AppsListLayout.list);

      settings.appsListLayout = AppsListLayout.grid;
      expect(settings.folderLayout('tools'), AppsListLayout.grid);

      settings.setFolderLayout('tools', AppsListLayout.list);
      expect(settings.folderLayout('tools'), AppsListLayout.list);
      expect(settings.folderLayout('games'), AppsListLayout.grid);
    });

    test('appsListLayout stays in settingsObtainX during export', () {
      final SplitExportSettings split = splitSettingsForExport(
        <String, dynamic>{
          'appsListLayout': AppsListLayout.grid.name,
          'theme': ThemeSettings.dark.index,
        },
      );
      expect(split.settings.containsKey('appsListLayout'), isFalse);
      expect(split.settingsObtainX?['appsListLayout'], 'grid');
    });
  });

  group('AppsPage Grid View', () {
    testWidgets(
      'renders compact grid tiles with status cues, hides list metadata, and supports per-folder mode',
      (tester) async {
        settings.appFolders = const [AppFolder(id: 'games', name: 'Games')];
        settings.setFolderLayout('games', AppsListLayout.grid);
        settings.updateHealthArchivedEnabled = true;

        addTrackedApp(
          packageId: 'org.example.homeapp',
          displayName: 'Home List App',
          author: 'Home Author',
        );
        addTrackedApp(
          packageId: 'org.example.updated',
          displayName: 'Has Update App',
          author: 'Hidden Author',
          installedVersion: '1.0.0',
          latestVersion: '2.0.0',
          folderIds: const ['games'],
        );
        addTrackedApp(
          packageId: 'org.example.attention',
          displayName: 'Broken Repo App',
          author: 'Hidden Author',
          pendingRepoRename: true,
          folderIds: const ['games'],
        );
        addTrackedApp(
          packageId: 'org.example.archived',
          displayName: 'Archived App',
          author: 'Hidden Author',
          isArchived: true,
          folderIds: const ['games'],
        );
        addTrackedApp(
          packageId: 'org.example.plain',
          displayName: 'Up To Date App',
          author: 'Hidden Author',
          folderIds: const ['games'],
        );

        // Home remains in List mode.
        await pumpAppsPage(tester);
        expect(find.byType(SliverList), findsOneWidget);
        expect(find.byType(SliverGrid), findsNothing);
        expect(find.text(tr('byX', args: ['Home Author'])), findsOneWidget);

        // Games folder renders in Grid mode with icon + name only.
        await pumpAppsPage(tester, folderId: 'games');
        expect(find.byType(SliverGrid), findsWidgets);
        expect(find.text('Has Update App'), findsOneWidget);
        expect(find.text('Broken Repo App'), findsOneWidget);
        expect(find.text('Archived App'), findsOneWidget);
        expect(find.text('Up To Date App'), findsOneWidget);
        expect(find.text(tr('byX', args: ['Hidden Author'])), findsNothing);

        // Status corner badges appear for update, needs-attention, and archived
        // (update health), but not for an up-to-date healthy app.
        expect(
          find.byKey(const ValueKey('grid-status-badge-org.example.updated')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('grid-status-badge-org.example.attention')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('grid-status-badge-org.example.archived')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('grid-status-badge-org.example.plain')),
          findsNothing,
        );

        // All resting statuses are badge-only (no static rings) anchored at
        // bottom-right.
        Positioned badgePositionedFor(String packageId) {
          return tester.widget<Positioned>(
            find
                .ancestor(
                  of: find.byKey(ValueKey('grid-status-badge-$packageId')),
                  matching: find.byType(Positioned),
                )
                .first,
          );
        }

        for (final String packageId in const [
          'org.example.updated',
          'org.example.attention',
          'org.example.archived',
        ]) {
          expect(badgePositionedFor(packageId).bottom, isNotNull);
          expect(badgePositionedFor(packageId).top, isNull);
        }
      },
    );

    testWidgets(
      'supports long-press multi-selection and download progress cancel in Grid View',
      (tester) async {
        settings.appsListLayout = AppsListLayout.grid;
        addTrackedApp(
          packageId: 'org.example.selectme',
          displayName: 'Selectable App',
        );
        addTrackedApp(
          packageId: 'org.example.downloading',
          displayName: 'Downloading App',
          downloadProgress: 42.0,
        );

        await pumpAppsPage(tester, settle: false);

        // Long press enters multi-select and shows checkmark badge.
        await tester.longPress(
          find.byKey(const ValueKey('grid-tile-org.example.selectme')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          find.byKey(
            const ValueKey('grid-selected-badge-org.example.selectme'),
          ),
          findsOneWidget,
        );

        // Stop button inside the downloading grid tile cancels download.
        await tester.tap(find.byIcon(Icons.stop_rounded));
        await tester.pump();
        expect(
          appsProvider.cancelledDownloadKeys,
          contains('org.example.downloading'),
        );
      },
    );

    testWidgets(
      'renders grouped Grid View cleanly at large text scale without overflow',
      (tester) async {
        settings.appsListLayout = AppsListLayout.grid;
        settings.appsListGroupBy = AppsListGroupBy.category;
        addTrackedApp(
          packageId: 'org.example.alpha',
          displayName: 'Very Long Application Name That Wraps Cleanly',
          categories: const ['Utilities'],
        );
        addTrackedApp(
          packageId: 'org.example.beta',
          displayName: 'Second Utility App',
          categories: const ['Utilities'],
        );

        await pumpAppsPage(tester, textScale: 1.4);
        expect(find.byType(SliverGrid), findsOneWidget);
        expect(find.text('Utilities'), findsOneWidget);
        expect(
          find.text('Very Long Application Name That Wraps Cleanly'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'view options sheet toggles List and Grid per folder and hides Show info in Grid mode',
      (tester) async {
        settings.appFolders = const [AppFolder(id: 'work', name: 'Work')];
        addTrackedApp(
          packageId: 'org.example.workapp',
          displayName: 'Work App',
          folderIds: const ['work'],
        );

        await pumpAppsPage(tester, folderId: 'work');
        expect(settings.folderLayout('work'), AppsListLayout.list);

        showAppsViewOptionsSheet(
          tester.element(find.byType(AppsPage)),
          folderId: 'work',
        );
        await tester.pumpAndSettle();

        expect(find.text('Show info'), findsOneWidget);
        expect(find.text('Grid'), findsOneWidget);

        await tester.tap(find.text('Grid'));
        await tester.pumpAndSettle();

        expect(settings.folderLayout('work'), AppsListLayout.grid);
        expect(settings.appsListLayout, AppsListLayout.list);
        expect(find.text('Show info'), findsNothing);
      },
    );

    testWidgets(
      'centers icons consistently across a column regardless of app name width',
      (tester) async {
        settings.appsListLayout = AppsListLayout.grid;
        settings.sortColumn = SortColumnSettings.added;
        settings.sortOrder = SortOrderSettings.ascending;
        // 4 columns on 412dp width: index 1 (row 0, col 1) and index 5 (row 1, col 1)
        // share the same column with very different label lengths.
        const List<(String, String)> sampleApps = [
          ('org.example.c0r0', 'Alpha'),
          ('org.example.c1r0', 'InstallerX Revived'),
          ('org.example.c2r0', 'Gamma'),
          ('org.example.c3r0', 'Delta'),
          ('org.example.c0r1', 'Epsilon'),
          ('org.example.c1r1', 'A'),
        ];
        for (final (String packageId, String name) in sampleApps) {
          addTrackedApp(packageId: packageId, displayName: name);
        }

        await pumpAppsPage(tester, surfaceSize: const Size(412, 915));

        final Finder row0Col1Icon = find.descendant(
          of: find.byKey(const ValueKey('grid-tile-org.example.c1r0')),
          matching: find.byType(Image),
        );
        final Finder row1Col1Icon = find.descendant(
          of: find.byKey(const ValueKey('grid-tile-org.example.c1r1')),
          matching: find.byType(Image),
        );

        expect(
          tester.getCenter(row0Col1Icon).dx,
          moreOrLessEquals(tester.getCenter(row1Col1Icon).dx, epsilon: 0.01),
        );
      },
    );
  });
}
