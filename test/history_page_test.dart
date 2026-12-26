import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/components/empty_state_illustration.dart';
import 'package:obtainium/date_time_format.dart';
import 'package:obtainium/main.dart' show scaffoldMessengerKey;
import 'package:obtainium/pages/update_history.dart';
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/update_history_provider.dart';
import 'package:obtainium/theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

UpdateHistoryEntry _entry(int id, int day, String name, {bool manual = true}) =>
    UpdateHistoryEntry(
      id: id,
      packageId: name,
      listingKey: name,
      appName: name,
      previousVersion: '1',
      newVersion: '2',
      eventType: UpdateHistoryEventType.update,
      trigger: manual
          ? UpdateHistoryTrigger.manual
          : UpdateHistoryTrigger.background,
      installedAt: DateTime(2024, 2, day),
    );

class _History extends UpdateHistoryProvider {
  final rows = [
    _entry(1, 29, 'Alpha'),
    _entry(2, 29, 'Beta', manual: false),
    _entry(3, 28, 'Gamma'),
  ];
  Set<int>? confirmed;
  bool fail = false;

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
        (r) =>
            (query == null || r.appName.contains(query)) &&
            (packageId == null || r.packageId == packageId) &&
            (eventType == null || r.eventType == eventType) &&
            (trigger == null || r.trigger == trigger),
      )
      .toList();

  @override
  Future<int> deleteEntries(Set<int> ids) async {
    if (fail) throw StateError('Test database failure');
    confirmed = ids;
    final before = rows.length;
    rows.removeWhere((e) => ids.contains(e.id));
    notifyListeners();
    return before - rows.length;
  }

  @override
  Future<int> clear({String? packageId, String? listingKey}) async =>
      throw StateError('A selection must use row IDs');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _History data;
  final fab = find.byIcon(Icons.delete_sweep_outlined);
  final expand = find.byIcon(Icons.expand_more_rounded);

  Future<void> mount(
    WidgetTester tester, {
    bool calendar = false,
    String? app,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 860);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    setSystemDateOrder('Mdy');
    addTearDown(() => setSystemDateOrder(null));
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsProvider()
      ..prefs = await SharedPreferences.getInstance();
    data = _History();
    await tester.pumpWidget(
      DeviceDateOrderScope(
        child: MultiProvider(
          providers: [
            ChangeNotifierProvider<SettingsProvider>.value(value: settings),
            ChangeNotifierProvider<AppsProvider>(
              create: (_) => AppsProvider(isBg: true),
            ),
            ChangeNotifierProvider<UpdateHistoryProvider>.value(value: data),
          ],
          child: MaterialApp(
            theme: buildObtainiumTheme(
              ColorScheme.fromSeed(seedColor: Colors.blue),
              null,
            ),
            scaffoldMessengerKey: scaffoldMessengerKey,
            home: UpdateHistoryPage(filterPackageId: app, filterAppName: app),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (calendar) {
      await tester.tap(find.byIcon(Icons.more_vert_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.calendar_month_rounded).last);
      await tester.pumpAndSettle();
    }
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  for (final lastRow in [false, true]) {
    testWidgets('deletion feedback stays anchored, lastRow=$lastRow', (
      tester,
    ) async {
      const bottom = 24.0;
      tester.view.padding = const FakeViewPadding(bottom: bottom);
      tester.view.viewPadding = const FakeViewPadding(bottom: bottom);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      await mount(tester, calendar: true);
      if (!lastRow) {
        await tap(tester, expand);
        await tap(tester, find.text('29').first);
      }
      await tap(tester, fab);
      await tester.tap(find.text(lastRow ? 'Clear' : 'Delete').last);
      final surface = find
          .descendant(
            of: find.byType(SnackBar),
            matching: find.byType(Material),
          )
          .first;
      final safeBottom = tester.view.physicalSize.height - bottom;
      final anchor = lastRow
          ? safeBottom
          : tester.getTopLeft(find.byType(FloatingActionButton)).dy;
      var samples = 0;
      for (var i = 0; i < 50; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        if (find.byType(SnackBar).evaluate().isEmpty) continue;
        expect(tester.getBottomLeft(surface).dy, closeTo(anchor - 8, 0.1));
        samples++;
      }
      expect(samples, greaterThan(5));
      expect(fab, lastRow ? findsNothing : findsOneWidget);
      await tester.pumpAndSettle();
    });
  }

  for (final calendar in [false, true]) {
    testWidgets('search and chips limit the snapshot, calendar=$calendar', (
      tester,
    ) async {
      await mount(tester, calendar: calendar);
      expect(fab, findsOneWidget);
      await tap(tester, find.text('Manual').first);
      await tap(tester, find.byIcon(Icons.search));
      await tester.enterText(find.byType(TextField).first, 'Alpha');
      await tester.pumpAndSettle();
      await tap(tester, fab);
      expect(find.textContaining('“Alpha”'), findsOneWidget);
      expect(find.text('Filter · Manual'), findsOneWidget);
      expect(find.text('Selected entries · 1'), findsOneWidget);
      await tap(tester, find.text('Cancel').last);
      expect(data.confirmed, isNull);
      await tap(tester, fab);
      data.rows.insert(0, _entry(4, 29, 'Alpha'));
      data.notifyListeners();
      await tester.pumpAndSettle();
      await tap(tester, find.text('Delete').last);
      expect(data.confirmed, {1});
      expect(data.rows.map((e) => e.id), [4, 2, 3]);
      expect(find.text('Entries deleted · 1'), findsOneWidget);
    });
  }

  testWidgets('unselected calendar shows matches and confirms clear all', (
    tester,
  ) async {
    await mount(tester, calendar: true);
    expect(find.text('Alpha'), findsOneWidget);
    await tap(tester, fab);
    expect(find.text('Selected entries · 3'), findsOneWidget);
    await tap(tester, find.text('Clear').last);
    expect(data.confirmed, {1, 2, 3});
    expect(find.byType(AppEmptyState), findsOneWidget);
    expect(find.byType(AppUpdateHistoryEmptyIllustration), findsOneWidget);
    expect(fab, findsNothing);
  });

  testWidgets(
    'a partial range cannot delete, a rejected edit preserves the applied scope',
    (tester) async {
      await mount(tester, calendar: true);
      await tap(tester, expand);
      await tap(tester, find.text('Date range'));
      await tap(tester, find.text('29').first);
      expect(fab, findsNothing);
      await tap(tester, find.text('29').first);
      await tester.enterText(find.byType(TextField).first, '02312024');
      await tester.pumpAndSettle();
      expect(find.text('Alpha'), findsOneWidget);
      expect(fab, findsOneWidget);
      await tap(tester, expand);
      await tap(tester, fab);
      expect(find.text('02/29/2024'), findsWidgets);
      expect(find.text('Selected entries · 2'), findsOneWidget);
      data.rows.removeWhere((e) => e.id != 3);
      await tap(tester, find.text('Delete').last);
      expect(find.text('Entries deleted · 0'), findsOneWidget);
      expect(data.rows.single.id, 3);
      expect(find.byType(AppFilterEmptyIllustration), findsOneWidget);
    },
  );

  testWidgets('failed deletion unlocks the page and permits retry', (
    tester,
  ) async {
    await mount(tester, calendar: true, app: 'Alpha');
    await tap(tester, expand);
    await tap(tester, find.text('29').first);
    data.fail = true;
    await tap(tester, fab);
    expect(find.text('App · Alpha'), findsOneWidget);
    await tap(tester, find.text('Delete').last);
    expect(fab, findsOneWidget);
    expect(data.rows, hasLength(3));
    data.fail = false;
    await tap(tester, fab);
    await tap(tester, find.text('Delete').last);
    expect(data.confirmed, {1});
    expect(data.rows, hasLength(2));
  });

  testWidgets('unmatched search uses the shared filter illustration', (
    tester,
  ) async {
    await mount(tester);
    await tap(tester, find.byIcon(Icons.search));
    await tester.enterText(find.byType(TextField).first, 'No match');
    await tester.pumpAndSettle();
    expect(find.byType(AppEmptyState), findsOneWidget);
    expect(find.byType(AppFilterEmptyIllustration), findsOneWidget);
    expect(fab, findsNothing);
  });
}
