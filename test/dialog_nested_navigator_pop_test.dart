import 'package:android_package_manager/android_package_manager.dart';
import 'package:easy_localization/easy_localization.dart';
// ignore: implementation_imports
import 'package:easy_localization/src/localization.dart';
// ignore: implementation_imports
import 'package:easy_localization/src/translations.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:obtainium/models/app.dart';
import 'package:obtainium/pages/app.dart';
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/update_history_provider.dart';
import 'package:obtainium/theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Regression test for the tablet split layout: an embedded AppPage lives in a
// nested Navigator while showDialog pushes its dialog on the root one. A
// dialog button that pops the *page* context pops the page and leaves the
// dialog on screen (the next tap then throws on a defunct context). Popping
// the dialog's own context closes the dialog and keeps the page.

class _EmptyUpdateHistory extends UpdateHistoryProvider {
  @override
  Future<List<UpdateHistoryEntry>> getEntries({
    String? query,
    String? packageId,
    String? listingKey,
    UpdateHistoryTrigger? trigger,
    UpdateHistoryEventType? eventType,
    int? limit,
  }) async => const <UpdateHistoryEntry>[];
}

class _Apps extends ChangeNotifier implements AppsProvider {
  @override
  final AppListings apps = AppListings();
  @override
  final Map<String, AppPageError> appPageErrors = {};
  @override
  late SettingsProvider settingsProvider;

  Future<void> saveApps(
    List<App> apps, {
    bool attemptToCorrectInstallStatus = true,
    bool onlyIfExists = true,
    bool updateInstalledInfo = true,
    bool autoExportAfterSave = true,
    Map<String, PackageInfo>? prefetchedInstalledInfo,
  }) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) {
    return super.noSuchMethod(invocation);
  }
}

App _app() => const App(
  id: 'org.example.app',
  url: 'https://github.com/example/app',
  author: 'Example',
  name: 'Example',
  installedVersion: null,
  latestVersion: '2.0',
  preferredApkIndex: 0,
  additionalSettings: {'versionDetection': 'auto', installStatusResetKey: true},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Uint8List icon;
  late SettingsProvider settings;
  late _Apps provider;

  setUpAll(() async {
    final translations = (await const RootBundleAssetLoader().load(
      'assets/translations',
      const Locale('en'),
    ))!;
    Localization.load(
      const Locale('en'),
      translations: Translations(translations),
    );
    icon = (await rootBundle.load('assets/graphics/logo_remember.png')).buffer
        .asUint8List();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'matchAppPageToIconColors': false,
      'checkUpdateOnDetailPage': false,
      'showAppWebpage': false,
      'updateButtonsAtTopOfAppPage': true,
    });
    settings = SettingsProvider()
      ..prefs = await SharedPreferences.getInstance();
    provider = _Apps()..settingsProvider = settings;
  });

  tearDown(() {
    provider.dispose();
    settings.dispose();
  });

  Future<void> openEmbeddedPage(WidgetTester tester) async {
    final App app = _app();
    provider.apps[app.id] = AppInMemory(app, null, null, icon);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(480, 1600);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppsProvider>.value(value: provider),
          ChangeNotifierProvider<SettingsProvider>.value(value: settings),
          ChangeNotifierProvider<UpdateHistoryProvider>(
            create: (_) => _EmptyUpdateHistory(),
          ),
        ],
        child: MaterialApp(
          theme: buildObtainiumTheme(const ColorScheme.light(), null),
          // AppPage sits in a nested navigator, as the tablet split layout in
          // apps.dart does. showDialog pushes on the MaterialApp's root
          // navigator, so its buttons must pop the dialog's own route.
          home: Navigator(
            onGenerateRoute: (RouteSettings route) => MaterialPageRoute<void>(
              builder: (BuildContext context) =>
                  AppPage(appId: app.id, isEmbedded: true),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> openMarkUpdatedDialog(WidgetTester tester) async {
    final Finder markUpdated = find.text(tr('markUpdated'));
    expect(markUpdated, findsOneWidget);
    await tester.ensureVisible(markUpdated);
    await tester.tap(markUpdated);
    await tester.pumpAndSettle();
    expect(find.text(tr('alreadyUpToDateQuestion')), findsOneWidget);
  }

  testWidgets('"No" closes the dialog and leaves the embedded AppPage', (
    WidgetTester tester,
  ) async {
    await openEmbeddedPage(tester);
    await openMarkUpdatedDialog(tester);

    await tester.tap(find.text(tr('no')));
    await tester.pumpAndSettle();

    expect(find.text(tr('alreadyUpToDateQuestion')), findsNothing);
    expect(find.byType(AppPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
