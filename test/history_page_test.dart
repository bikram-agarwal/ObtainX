import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/components/custom_app_bar.dart';
import 'package:obtainium/components/empty_state_illustration.dart';
import 'package:obtainium/components/history_calendar.dart';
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
  final List<UpdateHistoryEntry> rows = <UpdateHistoryEntry>[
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
        (UpdateHistoryEntry row) =>
            (query == null || row.appName.contains(query)) &&
            (packageId == null || row.packageId == packageId) &&
            (eventType == null || row.eventType == eventType) &&
            (trigger == null || row.trigger == trigger),
      )
      .toList();

  @override
  Future<int> deleteEntries(Set<int> ids) async {
    if (fail) throw StateError('Test database failure');
    confirmed = ids;
    final int before = rows.length;
    rows.removeWhere((UpdateHistoryEntry entry) => ids.contains(entry.id));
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
  final Finder fab = find.byIcon(Icons.delete_sweep_outlined);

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
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final SettingsProvider settings = SettingsProvider()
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
      await tester.tap(find.widgetWithText(FilterChip, 'Date'));
      await tester.pumpAndSettle();
    }
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  for (final bool lastRow in <bool>[false, true]) {
    testWidgets('deletion feedback stays anchored, lastRow=$lastRow', (
      WidgetTester tester,
    ) async {
      const double bottom = 24.0;
      tester.view.padding = const FakeViewPadding(bottom: bottom);
      tester.view.viewPadding = const FakeViewPadding(bottom: bottom);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      await mount(tester, calendar: true);
      if (!lastRow) {
        await tap(tester, find.text('29').first);
      }
      await tap(tester, fab);
      await tester.tap(find.text(lastRow ? 'Clear' : 'Delete').last);
      final Finder surface = find
          .descendant(
            of: find.byType(SnackBar),
            matching: find.byType(Material),
          )
          .first;
      final double safeBottom = tester.view.physicalSize.height - bottom;
      final double anchor = lastRow
          ? safeBottom
          : tester.getTopLeft(find.byType(FloatingActionButton)).dy;
      int samples = 0;
      for (int frameIndex = 0; frameIndex < 50; frameIndex++) {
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

  for (final bool calendar in <bool>[false, true]) {
    testWidgets('search and chips limit the snapshot, calendar=$calendar', (
      WidgetTester tester,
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
      expect(data.confirmed, <int>{1});
      expect(data.rows.map((UpdateHistoryEntry e) => e.id), <int>[4, 2, 3]);
      expect(find.text('Entries deleted · 1'), findsOneWidget);
    });
  }

  testWidgets('unselected calendar shows matches and confirms clear all', (
    WidgetTester tester,
  ) async {
    await mount(tester, calendar: true);
    expect(find.text('Alpha'), findsOneWidget);
    await tap(tester, fab);
    expect(find.text('Selected entries · 3'), findsOneWidget);
    await tap(tester, find.text('Clear').last);
    expect(data.confirmed, <int>{1, 2, 3});
    expect(find.byType(AppEmptyState), findsOneWidget);
    expect(find.byType(AppUpdateHistoryEmptyIllustration), findsOneWidget);
    expect(fab, findsNothing);
  });

  testWidgets(
    'selecting and clearing a date updates the top chip and delete scope',
    (WidgetTester tester) async {
      await mount(tester, calendar: true);

      // Drag from Feb 28 to Feb 29 selects a 2-day range and updates the top chip.
      final TestGesture drag = await tester.startGesture(
        tester.getCenter(find.text('28').first),
      );
      await drag.moveTo(tester.getCenter(find.text('29').first));
      await tester.pump();
      await drag.up();
      await tester.pumpAndSettle();

      expect(find.text('Feb 28–29, 2024'), findsOneWidget);
      expect(find.byIcon(Icons.close_rounded), findsOneWidget);

      // Tapping the chip clear icon resets the filter immediately.
      await tap(tester, find.byIcon(Icons.close_rounded));
      expect(find.text('Date'), findsOneWidget);
      expect(find.byIcon(Icons.close_rounded), findsNothing);

      // Single tap selects Feb 29 and scopes deletion to that day.
      await tap(tester, find.text('29').first);
      expect(find.text('Feb 29, 2024'), findsOneWidget);
      expect(find.text('Gamma'), findsNothing);
      await tap(tester, fab);
      expect(find.text('02/29/2024'), findsWidgets);
      expect(find.text('Selected entries · 2'), findsOneWidget);
      data.rows.removeWhere((UpdateHistoryEntry entry) => entry.id != 3);
      await tap(tester, find.text('Delete').last);
      expect(find.text('Entries deleted · 0'), findsOneWidget);
      expect(data.rows.single.id, 3);
      expect(find.byType(AppUpdateHistoryEmptyIllustration), findsOneWidget);
    },
  );

  testWidgets('failed deletion unlocks the page and permits retry', (
    WidgetTester tester,
  ) async {
    await mount(tester, calendar: true, app: 'Alpha');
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
    expect(data.confirmed, <int>{1});
    expect(data.rows, hasLength(2));
  });

  testWidgets('unmatched search uses the update history empty illustration', (
    WidgetTester tester,
  ) async {
    await mount(tester);
    await tap(tester, find.byIcon(Icons.search));
    await tester.enterText(find.byType(TextField).first, 'No match');
    await tester.pumpAndSettle();
    expect(find.byType(AppEmptyState), findsOneWidget);
    expect(find.byType(AppUpdateHistoryEmptyIllustration), findsOneWidget);
    expect(fab, findsNothing);
  });

  testWidgets('date filter chip toggles calendar without app bar button', (
    WidgetTester tester,
  ) async {
    await mount(tester);
    final Finder appBar = find.byType(CustomAppBar);
    final Finder dateChip = find.widgetWithText(FilterChip, 'Date');
    final Finder manualChip = find.widgetWithText(FilterChip, 'Manual');

    expect(find.byIcon(Icons.more_vert_rounded), findsNothing);
    expect(
      find.descendant(
        of: appBar,
        matching: find.byIcon(Icons.calendar_month_rounded),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: appBar,
        matching: find.byIcon(Icons.view_list_rounded),
      ),
      findsNothing,
    );
    expect(tester.widget<FilterChip>(dateChip).selected, isFalse);
    expect(find.byType(HistoryCalendar), findsNothing);

    // Date chip must inherit the same theme-colored FilterChip icon color as
    // its sibling filter chips (not InputChip's monochrome onSurfaceVariant).
    final IconThemeData dateUnselectedIconTheme = IconTheme.of(
      tester.element(
        find.descendant(
          of: dateChip,
          matching: find.byIcon(Icons.calendar_month_rounded),
        ),
      ),
    );
    final IconThemeData manualUnselectedIconTheme = IconTheme.of(
      tester.element(
        find.descendant(
          of: manualChip,
          matching: find.byIcon(Icons.touch_app_rounded),
        ),
      ),
    );
    final ColorScheme scheme = Theme.of(tester.element(dateChip)).colorScheme;
    expect(dateUnselectedIconTheme.color, scheme.primary);
    expect(dateUnselectedIconTheme.color, manualUnselectedIconTheme.color);
    expect(tester.widget<FilterChip>(manualChip).selected, isFalse);

    await tap(tester, dateChip);
    expect(tester.widget<FilterChip>(dateChip).selected, isTrue);
    expect(
      IconTheme.of(
        tester.element(
          find.descendant(
            of: dateChip,
            matching: find.byIcon(Icons.calendar_month_rounded),
          ),
        ),
      ).color,
      scheme.onSecondaryContainer,
    );
    expect(find.byType(HistoryCalendar), findsOneWidget);

    // Selecting a date keeps the chip active even when hiding the calendar card.
    await tap(tester, find.text('29').first);
    final Finder activeChip = find.widgetWithText(FilterChip, 'Feb 29, 2024');
    expect(activeChip, findsOneWidget);
    await tap(tester, find.text('Feb 29, 2024'));
    expect(find.byType(HistoryCalendar), findsNothing);
    expect(tester.widget<FilterChip>(activeChip).selected, isTrue);
    expect(find.text('Gamma'), findsNothing);

    // Clearing the chip removes the filter and returns to unselected "Date".
    await tap(tester, find.byIcon(Icons.close_rounded));
    expect(find.text('Date'), findsOneWidget);
    expect(tester.widget<FilterChip>(dateChip).selected, isFalse);
    expect(find.text('Gamma'), findsOneWidget);
    expect(find.text('February 29, 2024'), findsOneWidget);
    expect(find.byIcon(Icons.today_rounded), findsWidgets);
    expect(find.byIcon(Icons.calendar_today_rounded), findsNothing);
  });
}
