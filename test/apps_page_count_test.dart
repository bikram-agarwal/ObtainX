import 'package:easy_localization/easy_localization.dart';
import 'package:easy_localization/src/localization.dart';
import 'package:easy_localization/src/translations.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/components/custom_app_bar.dart';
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

  @override
  bool get loadingApps => false;

  @override
  bool get isForeground => false;

  @override
  int get appsListRevision => 0;

  @override
  int get pendingUpdateCount => 0;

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
    List<String> folderIds = const <String>[],
    bool onDemandOnly = false,
  }) {
    final Map<String, dynamic> additionalSettings = <String, dynamic>{};
    if (folderIds.isNotEmpty) {
      additionalSettings['folderIds'] = folderIds;
    }
    if (onDemandOnly) {
      additionalSettings['onDemandOnly'] = true;
    }
    final App app = App(
      id: packageId,
      url: 'https://github.com/example/$packageId',
      name: displayName,
      author: 'Example',
      installedVersion: '1.0',
      latestVersion: '1.0',
      preferredApkIndex: 0,
      additionalSettings: additionalSettings,
    );
    appsProvider.apps[app.id] = AppInMemory(app, null, null, appIconBytes);
  }

  Future<void> pumpAppsPage(
    WidgetTester tester, {
    String? folderId,
    bool onDemandOnlyList = false,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(480, 1000);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppsProvider>.value(value: appsProvider),
          ChangeNotifierProvider<SettingsProvider>.value(value: settings),
        ],
        child: MaterialApp(
          theme: ThemeData(useMaterial3: true),
          home: AppsPage(
            folderId: folderId,
            onDemandOnlyList: onDemandOnlyList,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  testWidgets('hides app count on empty Home page', (tester) async {
    await pumpAppsPage(tester);
    expect(find.text('(0)'), findsNothing);
    expect(find.text('0'), findsNothing);
  });

  testWidgets('shows total count chip on Home when all apps are visible', (
    tester,
  ) async {
    for (int appIndex = 0; appIndex < 5; appIndex++) {
      addTrackedApp(
        packageId: 'org.example.home$appIndex',
        displayName: 'Home App $appIndex',
      );
    }

    await pumpAppsPage(tester);
    expect(
      find.descendant(of: find.byType(CustomAppBar), matching: find.text('5')),
      findsOneWidget,
    );
  });

  testWidgets(
    'shows visible/total chip on Home when apps are in folders or On-Demand, and Home-only matches when searching',
    (tester) async {
      settings.appFolders = const [AppFolder(id: 'foss', name: 'FOSS')];
      addTrackedApp(packageId: 'org.example.filehome', displayName: 'FilePipe');
      addTrackedApp(packageId: 'org.example.notes', displayName: 'Remember');
      addTrackedApp(
        packageId: 'org.example.filefoss',
        displayName: 'FileFoss',
        folderIds: const ['foss'],
      );
      addTrackedApp(
        packageId: 'org.example.otherfoss',
        displayName: 'OtherFoss',
        folderIds: const ['foss'],
      );
      addTrackedApp(
        packageId: 'org.example.ondemand',
        displayName: 'OnDemandApp',
        onDemandOnly: true,
      );

      await pumpAppsPage(tester);
      // 2 shown on Home out of 5 total tracked apps (2 Home + 2 FOSS + 1 On-Demand).
      expect(
        find.descendant(
          of: find.byType(CustomAppBar),
          matching: find.text('2/5'),
        ),
        findsOneWidget,
      );
      // Folder and On-Demand buttons also show count chips instead of "(N)".
      final Finder fossButton = find.ancestor(
        of: find.text('FOSS'),
        matching: find.byType(FilledButton),
      );
      expect(
        find.descendant(of: fossButton, matching: find.text('2')),
        findsOneWidget,
      );
      final Finder onDemandButton = find.ancestor(
        of: find.text(tr('onDemandOnly')),
        matching: find.byType(FilledButton),
      );
      expect(
        find.descendant(of: onDemandButton, matching: find.text('1')),
        findsOneWidget,
      );

      // Expand search and query "file": 1 match on Home, 1 match in FOSS.
      await tester.tap(find.byIcon(Icons.search));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(SearchBar), 'file');
      await tester.pumpAndSettle();

      // Inline search chip shows Home-only matches out of all tracked apps.
      expect(
        find.descendant(of: find.byType(SearchBar), matching: find.text('1/5')),
        findsOneWidget,
      );
      // Cross-folder section shows folder name + match count chip.
      final Finder crossFolderHeader = find.ancestor(
        of: find.text('FOSS'),
        matching: find.byType(InkWell),
      );
      expect(
        find.descendant(of: crossFolderHeader, matching: find.text('1')),
        findsOneWidget,
      );
    },
  );

  testWidgets('shows folder count chip and filtered chip inside a folder', (
    tester,
  ) async {
    settings.appFolders = const [AppFolder(id: 'foss', name: 'FOSS')];
    addTrackedApp(packageId: 'org.example.home', displayName: 'Home App');
    addTrackedApp(
      packageId: 'org.example.alpha',
      displayName: 'Alpha',
      folderIds: const ['foss'],
    );
    addTrackedApp(
      packageId: 'org.example.beta',
      displayName: 'Beta',
      folderIds: const ['foss'],
    );
    addTrackedApp(
      packageId: 'org.example.gamma',
      displayName: 'Gamma',
      folderIds: const ['foss'],
    );

    await pumpAppsPage(tester, folderId: 'foss');
    expect(
      find.descendant(of: find.byType(CustomAppBar), matching: find.text('3')),
      findsOneWidget,
    );

    await tester.tap(find.byIcon(Icons.search));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(SearchBar), 'alpha');
    await tester.pumpAndSettle();

    expect(
      find.descendant(of: find.byType(SearchBar), matching: find.text('1/3')),
      findsOneWidget,
    );
  });

  testWidgets(
    'shows On-Demand count chip and filtered chip on On-Demand page',
    (tester) async {
      addTrackedApp(packageId: 'org.example.home', displayName: 'Home App');
      addTrackedApp(
        packageId: 'org.example.od1',
        displayName: 'Alpha Demand',
        onDemandOnly: true,
      );
      addTrackedApp(
        packageId: 'org.example.od2',
        displayName: 'Beta Demand',
        onDemandOnly: true,
      );

      await pumpAppsPage(tester, onDemandOnlyList: true);
      expect(
        find.descendant(
          of: find.byType(CustomAppBar),
          matching: find.text('2'),
        ),
        findsOneWidget,
      );

      await tester.tap(find.byIcon(Icons.search));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(SearchBar), 'alpha');
      await tester.pumpAndSettle();

      expect(
        find.descendant(of: find.byType(SearchBar), matching: find.text('1/2')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'CustomAppBar keeps titleSuffix chip visible beside a long title',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 600);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ChangeNotifierProvider<SettingsProvider>.value(
          value: settings,
          child: MaterialApp(
            theme: ThemeData(useMaterial3: true),
            home: Scaffold(
              body: CustomScrollView(
                slivers: <Widget>[
                  CustomAppBar(
                    title: 'Very Long Custom Folder Name That Ellipsizes',
                    titleSuffix: const DecoratedBox(
                      decoration: ShapeDecoration(
                        color: Colors.grey,
                        shape: StadiumBorder(),
                      ),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        child: Text('12/99'),
                      ),
                    ),
                    compact: true,
                    onTitleTap: () {},
                    actions: <Widget>[
                      IconButton(
                        icon: const Icon(Icons.search),
                        onPressed: () {},
                      ),
                    ],
                  ),
                  const SliverToBoxAdapter(child: SizedBox(height: 800)),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('12/99'), findsOneWidget);
    },
  );
}
