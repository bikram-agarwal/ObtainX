import 'package:easy_localization/easy_localization.dart';
// ignore: implementation_imports
import 'package:easy_localization/src/localization.dart';
// ignore: implementation_imports
import 'package:easy_localization/src/translations.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/components/custom_app_bar.dart';
import 'package:obtainium/pages/apps.dart';
import 'package:obtainium/pages/update_history.dart';
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:obtainium/providers/update_history_provider.dart';
import 'package:obtainium/theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestAppsProvider extends ChangeNotifier implements AppsProvider {
  @override
  final AppListings apps = AppListings();
  @override
  final Map<String, AppPageError> appPageErrors = <String, AppPageError>{};
  @override
  late SettingsProvider settingsProvider;
  @override
  bool get loadingApps => false;
  @override
  bool get isForeground => false;
  @override
  int appsListRevision = 0;
  @override
  int get pendingUpdateCount => 0;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    return super.noSuchMethod(invocation);
  }
}

class _TestHistoryProvider extends UpdateHistoryProvider {
  final List<UpdateHistoryEntry> rows = <UpdateHistoryEntry>[
    UpdateHistoryEntry(
      id: 1,
      packageId: 'org.example.alpha',
      listingKey: 'org.example.alpha',
      appName: 'AlphaApp',
      previousVersion: '1.0',
      newVersion: '2.0',
      eventType: UpdateHistoryEventType.update,
      trigger: UpdateHistoryTrigger.manual,
      installedAt: DateTime(2026, 2, 20),
    ),
    UpdateHistoryEntry(
      id: 2,
      packageId: 'org.example.beta',
      listingKey: 'org.example.beta',
      appName: 'BetaApp',
      previousVersion: '1.0',
      newVersion: '2.0',
      eventType: UpdateHistoryEventType.update,
      trigger: UpdateHistoryTrigger.manual,
      installedAt: DateTime(2026, 2, 20),
    ),
  ];

  @override
  int get revision => rows.length;

  @override
  Future<List<UpdateHistoryEntry>> getEntries({
    String? query,
    String? packageId,
    String? listingKey,
    UpdateHistoryTrigger? trigger,
    UpdateHistoryEventType? eventType,
    int? limit,
  }) async => rows
      .where(
        (UpdateHistoryEntry row) =>
            query == null ||
            query.trim().isEmpty ||
            row.appName.toLowerCase().contains(query.trim().toLowerCase()),
      )
      .toList();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    final translations = (await const RootBundleAssetLoader().load(
      'assets/translations',
      const Locale('en'),
    ))!;
    Localization.load(
      const Locale('en'),
      translations: Translations(translations),
    );
  });

  group('AppsPage inline search keyboard dismissal', () {
    late SettingsProvider settings;
    late _TestAppsProvider appsProvider;

    setUp(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'checkOnStart': false,
        'progressiveBlurEnabled': false,
        'useGradientBackground': false,
        'reduceVisualEffects': true,
      });
      settings = SettingsProvider()
        ..prefs = await SharedPreferences.getInstance();
      appsProvider = _TestAppsProvider()..settingsProvider = settings;
      final Uint8List icon = (await rootBundle.load(
        'assets/graphics/logo_remember.png',
      )).buffer.asUint8List();
      for (final String appName in const <String>[
        'AlphaApp',
        'Bahia',
        'Ballena',
      ]) {
        final String packageId = 'org.example.${appName.toLowerCase()}';
        final App app = App(
          id: packageId,
          url: 'https://github.com/example/$appName',
          name: appName,
          author: 'Example',
          installedVersion: '1.0',
          latestVersion: '1.0',
          preferredApkIndex: 0,
          additionalSettings: <String, dynamic>{},
        );
        appsProvider.apps[app.id] = AppInMemory(app, null, null, icon);
      }
    });

    tearDown(() {
      appsProvider.dispose();
      settings.dispose();
    });

    Future<void> mountAppsPage(
      WidgetTester tester, {
      Size physicalSize = const Size(480, 1000),
    }) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = physicalSize;
      addTearDown(tester.view.reset);
      final _TestHistoryProvider historyProvider = _TestHistoryProvider();
      addTearDown(historyProvider.dispose);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AppsProvider>.value(value: appsProvider),
            ChangeNotifierProvider<SettingsProvider>.value(value: settings),
            ChangeNotifierProvider<UpdateHistoryProvider>.value(
              value: historyProvider,
            ),
          ],
          child: MaterialApp(
            theme: buildObtainiumTheme(
              ColorScheme.fromSeed(seedColor: Colors.blue),
              null,
            ),
            home: const AppsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets(
      'dismissing keyboard via IME keeps non-empty search results visible and drops focus',
      (WidgetTester tester) async {
        await mountAppsPage(tester);

        await tester.tap(find.byIcon(Icons.search));
        await tester.pumpAndSettle();

        // Simulate the soft keyboard appearing while search is active.
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        await tester.pump();

        await tester.enterText(find.byType(TextField).first, 'Alpha');
        await tester.pumpAndSettle();

        expect(find.text('AlphaApp'), findsOneWidget);
        expect(find.text('Bahia'), findsNothing);
        expect(
          tester.widget<CustomAppBar>(find.byType(CustomAppBar)).searchExpanded,
          isTrue,
        );

        // Simulate manually dismissing the keyboard via the IME hide button
        // (viewInsets drops to 0 without firing onTapOutside).
        tester.view.resetViewInsets();
        await tester.pumpAndSettle();

        expect(
          tester.widget<CustomAppBar>(find.byType(CustomAppBar)).searchExpanded,
          isTrue,
        );
        expect(find.text('AlphaApp'), findsOneWidget);
        expect(find.text('Bahia'), findsNothing);
        expect(
          tester.widget<SearchBar>(find.byType(SearchBar)).focusNode?.hasFocus,
          isFalse,
        );
      },
    );

    testWidgets('dismissing keyboard via IME collapses empty search bar', (
      WidgetTester tester,
    ) async {
      await mountAppsPage(tester);

      await tester.tap(find.byIcon(Icons.search));
      await tester.pumpAndSettle();

      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pump();

      expect(
        tester.widget<CustomAppBar>(find.byType(CustomAppBar)).searchExpanded,
        isTrue,
      );

      tester.view.resetViewInsets();
      await tester.pumpAndSettle();

      expect(
        tester.widget<CustomAppBar>(find.byType(CustomAppBar)).searchExpanded,
        isFalse,
      );
    });

    testWidgets(
      'two-pane layout keeps search focus when typing switches the detail pane',
      (WidgetTester tester) async {
        await mountAppsPage(tester, physicalSize: const Size(1000, 800));

        await tester.tap(find.byIcon(Icons.search));
        await tester.pumpAndSettle();

        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        await tester.pump();

        final FocusNode? searchFocusNode = tester
            .widget<SearchBar>(find.byType(SearchBar))
            .focusNode;
        expect(searchFocusNode?.hasFocus, isTrue);

        // Typing 'b' filters out AlphaApp (the initial detail pane selection)
        // and switches the right pane to Bahia.
        await tester.enterText(find.byType(TextField).first, 'b');
        await tester.pumpAndSettle();

        expect(searchFocusNode?.hasFocus, isTrue);
        expect(
          tester.widget<CustomAppBar>(find.byType(CustomAppBar)).searchExpanded,
          isTrue,
        );
        expect(find.text('Bahia'), findsWidgets);
        expect(find.text('Ballena'), findsOneWidget);
        expect(find.text('AlphaApp'), findsNothing);

        // Continuing to type switches the right pane again (Bahia -> Ballena),
        // then to the empty state (Ballena -> null), then back (null -> Ballena)
        // without ever dropping search focus.
        await tester.enterText(find.byType(TextField).first, 'ball');
        await tester.pumpAndSettle();
        expect(searchFocusNode?.hasFocus, isTrue);
        expect(find.text('Ballena'), findsWidgets);
        expect(find.text('Bahia'), findsNothing);

        await tester.enterText(find.byType(TextField).first, 'ballx');
        await tester.pumpAndSettle();
        expect(searchFocusNode?.hasFocus, isTrue);
        expect(find.text('Ballena'), findsNothing);

        await tester.enterText(find.byType(TextField).first, 'ball');
        await tester.pumpAndSettle();
        expect(searchFocusNode?.hasFocus, isTrue);
        expect(find.text('Ballena'), findsWidgets);
      },
    );
  });

  group('UpdateHistoryPage inline search keyboard dismissal', () {
    Future<void> mountHistoryPage(WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 860);
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final SettingsProvider settings = SettingsProvider()
        ..prefs = await SharedPreferences.getInstance();
      addTearDown(settings.dispose);
      final _TestHistoryProvider historyProvider = _TestHistoryProvider();
      addTearDown(historyProvider.dispose);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<SettingsProvider>.value(value: settings),
            ChangeNotifierProvider<AppsProvider>(
              create: (_) => AppsProvider(isBg: true),
            ),
            ChangeNotifierProvider<UpdateHistoryProvider>.value(
              value: historyProvider,
            ),
          ],
          child: MaterialApp(
            theme: buildObtainiumTheme(
              ColorScheme.fromSeed(seedColor: Colors.blue),
              null,
            ),
            home: const UpdateHistoryPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets(
      'dismissing keyboard via IME keeps non-empty search results visible and drops focus',
      (WidgetTester tester) async {
        await mountHistoryPage(tester);

        await tester.tap(find.byIcon(Icons.search));
        await tester.pumpAndSettle();

        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        await tester.pump();

        await tester.enterText(find.byType(TextField).first, 'Alpha');
        await tester.pumpAndSettle();

        expect(find.text('AlphaApp'), findsOneWidget);
        expect(find.text('BetaApp'), findsNothing);
        expect(
          tester.widget<CustomAppBar>(find.byType(CustomAppBar)).searchExpanded,
          isTrue,
        );

        tester.view.resetViewInsets();
        await tester.pumpAndSettle();

        expect(
          tester.widget<CustomAppBar>(find.byType(CustomAppBar)).searchExpanded,
          isTrue,
        );
        expect(find.text('AlphaApp'), findsOneWidget);
        expect(find.text('BetaApp'), findsNothing);
        expect(
          tester.widget<SearchBar>(find.byType(SearchBar)).focusNode?.hasFocus,
          isFalse,
        );
      },
    );

    testWidgets('dismissing keyboard via IME collapses empty search bar', (
      WidgetTester tester,
    ) async {
      await mountHistoryPage(tester);

      await tester.tap(find.byIcon(Icons.search));
      await tester.pumpAndSettle();

      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pump();

      expect(
        tester.widget<CustomAppBar>(find.byType(CustomAppBar)).searchExpanded,
        isTrue,
      );

      tester.view.resetViewInsets();
      await tester.pumpAndSettle();

      expect(
        tester.widget<CustomAppBar>(find.byType(CustomAppBar)).searchExpanded,
        isFalse,
      );
    });
  });
}
