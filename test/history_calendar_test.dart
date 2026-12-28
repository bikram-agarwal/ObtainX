import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/components/history_calendar.dart';
import 'package:obtainium/date_time_format.dart';
import 'package:obtainium/pages/update_history.dart'
    show formatUpdateHistoryDayHeader;
import 'package:obtainium/theme/app_segmented_button_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    setSystemDateOrder('dMy');
    setSystemFirstDayOfWeek(null);
  });
  tearDown(() {
    setSystemDateOrder(null);
    setSystemFirstDayOfWeek(null);
  });

  final DateTime march = DateTime(2026, 3, 29);
  final DateTime april = DateTime(2026, 4, 2);

  test('range is inclusive, order independent and spans months', () {
    final DateTimeRange range = historySelection(april, march);
    expect(historySelection(march, april), range);
    expect(historyDayInRange(march, range), isTrue);
    expect(historyDayInRange(DateTime(2026, 4), range), isTrue);
    expect(historyDayInRange(april, range), isTrue);
    expect(historyDayInRange(DateTime(2026, 3, 28), range), isFalse);
    expect(historyDayInRange(DateTime(2026, 4, 3), range), isFalse);
    expect(
      historySelection(null, march),
      DateTimeRange(start: march, end: march),
    );
  });

  test('chipLabel formats single days and ranges compactly', () {
    final DateTime referenceNow = DateTime(2026, 12, 26);
    const Locale english = Locale('en');

    expect(
      HistoryDateFormatter.chipLabel(
        DateTimeRange(
          start: DateTime(2026, 12, 23),
          end: DateTime(2026, 12, 23),
        ),
        english,
        now: referenceNow,
      ),
      'Dec 23',
    );
    expect(
      HistoryDateFormatter.chipLabel(
        DateTimeRange(
          start: DateTime(2026, 12, 16),
          end: DateTime(2026, 12, 24),
        ),
        english,
        now: referenceNow,
      ),
      'Dec 16–24',
    );
    expect(
      HistoryDateFormatter.chipLabel(
        DateTimeRange(
          start: DateTime(2026, 11, 28),
          end: DateTime(2026, 12, 4),
        ),
        english,
        now: referenceNow,
      ),
      'Nov 28–Dec 4',
    );
    expect(
      HistoryDateFormatter.chipLabel(
        DateTimeRange(
          start: DateTime(2024, 12, 23),
          end: DateTime(2024, 12, 23),
        ),
        english,
        now: referenceNow,
      ),
      'Dec 23, 2024',
    );
    expect(
      HistoryDateFormatter.chipLabel(
        DateTimeRange(
          start: DateTime(2024, 12, 16),
          end: DateTime(2024, 12, 24),
        ),
        english,
        now: referenceNow,
      ),
      'Dec 16–24, 2024',
    );
    expect(
      HistoryDateFormatter.chipLabel(
        DateTimeRange(start: DateTime(2024, 12, 29), end: DateTime(2025, 1, 2)),
        english,
        now: referenceNow,
      ),
      'Dec 29, 2024–Jan 2, 2025',
    );
  });

  test('format and summary follow supported Android date orders', () {
    final DateTime leapDay = DateTime(2024, 2, 29);
    for (final MapEntry<String, String> sample in const <String, String>{
      'dMy': '29/02/2024',
      'Mdy': '02/29/2024',
      'yMd': '2024/02/29',
      'ydM': '2024/29/02',
      'dyM': '29/2024/02',
      'Myd': '02/2024/29',
    }.entries) {
      setSystemDateOrder(sample.key);
      expect(HistoryDateFormatter.format(leapDay), sample.value);
      expect(
        HistoryDateFormatter.summary(
          DateTimeRange(start: leapDay, end: leapDay),
        ),
        sample.value,
      );
    }
  });

  test('headers show Today, Yesterday, or descriptive month and day', () {
    final DateTime now = DateTime(2026, 12, 26);
    expect(formatUpdateHistoryDayHeader(now, now: now), 'Today');
    expect(
      formatUpdateHistoryDayHeader(DateTime(2026, 12, 25), now: now),
      'Yesterday',
    );
    expect(
      formatUpdateHistoryDayHeader(DateTime(2026, 12, 24), now: now),
      'December 24',
    );
    expect(
      formatUpdateHistoryDayHeader(DateTime(2025, 12, 24), now: now),
      'December 24, 2025',
    );
  });

  DateTimeRange? selection;
  Future<void> mount(
    WidgetTester tester, {
    double scale = 1,
    bool reduced = false,
    Map<DateTime, int>? counts,
    DateTimeRange? initialRange,
  }) async {
    selection = initialRange;

    await tester.pumpWidget(
      DeviceDateOrderScope(
        child: MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            body: CustomScrollView(
              slivers: <Widget>[
                SliverToBoxAdapter(
                  child: Builder(
                    builder: (BuildContext context) => MediaQuery(
                      data: MediaQuery.of(context)
                          .copyWith(textScaler: TextScaler.linear(scale)),
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: SizedBox(
                          width: 310,
                          child: StatefulBuilder(
                            builder:
                                (BuildContext context, StateSetter setState) {
                                  return HistoryCalendar(
                                    range: selection,
                                    counts:
                                        counts ??
                                        <DateTime, int>{april: 6, march: 127},
                                    reduceMotion: reduced,
                                    onChanged: (DateTimeRange? range) =>
                                        setState(() => selection = range),
                                  );
                                },
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SliverToBoxAdapter(child: SizedBox(height: 1200)),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.tap(target);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  testWidgets(
    'compact header removes redundant controls and shows footer hint',
    (WidgetTester tester) async {
      await mount(tester);
      expect(find.byType(AppSegmentedButton<bool>), findsNothing);
      expect(find.byType(TextField), findsNothing);
      expect(find.byIcon(Icons.clear_rounded), findsNothing);
      expect(find.byType(Badge), findsNothing);

      expect(find.text('April 2026'), findsOneWidget);
      expect(find.byIcon(Icons.chevron_left_rounded), findsOneWidget);
      expect(find.byIcon(Icons.chevron_right_rounded), findsOneWidget);
      expect(find.byIcon(Icons.expand_more_rounded), findsOneWidget);
      expect(find.text('Tap a date, or drag for a range.'), findsOneWidget);

      // Compact row height keeps the calendar tight with only the exact rows
      // needed by the month (April 2026 has 5 week rows, no blank 6th row).
      expect(find.text('6'), findsWidgets);
      expect(
        tester.getSize(find.byType(HistoryCalendar)).height,
        lessThan(300),
      );
      final Table dateTable = tester.widget<Table>(find.byType(Table).last);
      expect(dateTable.children, hasLength(5));

      // Day numbers are vertically centered inside their pills and aligned on
      // the exact same baseline whether or not a count badge overlays below.
      final Finder april2InkWell = find
          .ancestor(of: find.text('2'), matching: find.byType(InkWell))
          .first;
      final Finder april3InkWell = find
          .ancestor(of: find.text('3'), matching: find.byType(InkWell))
          .first;
      expect(
        tester.getCenter(find.text('2')).dy,
        closeTo(tester.getCenter(april2InkWell).dy, 0.5),
      );
      expect(
        tester.getCenter(find.text('3')).dy,
        closeTo(tester.getCenter(april3InkWell).dy, 0.5),
      );
      expect(
        tester.getCenter(find.text('2')).dy,
        closeTo(tester.getCenter(find.text('3')).dy, 0.01),
      );
      final Finder april2Count = find.descendant(
        of: april2InkWell,
        matching: find.text('6'),
      );
      expect(
        tester.getBottomLeft(april2Count).dy,
        lessThanOrEqualTo(tester.getBottomLeft(april2InkWell).dy - 1),
      );

      // Day tap ripple matches the squircle highlight shape rather than an oval.
      final Finder dayInkWell = find
          .ancestor(of: find.text('14'), matching: find.byType(InkWell))
          .first;
      expect(
        tester.widget<InkWell>(dayInkWell).customBorder,
        isA<RoundedSuperellipseBorder>(),
      );
      expect(tester.getSize(dayInkWell), const Size(36, 36));
    },
  );

  testWidgets(
    'single tap selects a date and dragging across cells selects range with haptics',
    (WidgetTester tester) async {
      final List<String> hapticCalls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (MethodCall methodCall) async {
          if (methodCall.method == 'HapticFeedback.vibrate') {
            hapticCalls.add('${methodCall.arguments}');
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      await mount(tester, counts: <DateTime, int>{DateTime(2026, 4, 2): 6});

      // Single tap selects immediately with no drag haptic.
      await tap(tester, find.text('14'));
      expect(
        selection,
        DateTimeRange(start: DateTime(2026, 4, 14), end: DateTime(2026, 4, 14)),
      );
      expect(hapticCalls, isEmpty);

      // Horizontal drag across the same week (14 -> 17) updates in real time.
      final Offset startCenter = tester.getCenter(find.text('14'));
      final Offset horizontalEndCenter = tester.getCenter(find.text('17'));
      final TestGesture horizontalGesture = await tester.startGesture(
        startCenter,
      );
      await horizontalGesture.moveTo(tester.getCenter(find.text('15')));
      await tester.pump();
      await horizontalGesture.moveTo(tester.getCenter(find.text('16')));
      await tester.pump();
      await horizontalGesture.moveTo(horizontalEndCenter);
      await tester.pump();
      await horizontalGesture.up();
      await tester.pumpAndSettle();

      expect(
        selection,
        DateTimeRange(start: DateTime(2026, 4, 14), end: DateTime(2026, 4, 17)),
      );
      expect(hapticCalls.length, greaterThanOrEqualTo(3));

      // Vertical drag across week rows inside CustomScrollView (14 -> 21 -> 28)
      // must select the range instead of scrolling the page.
      hapticCalls.clear();
      final TestGesture verticalGesture = await tester.startGesture(
        tester.getCenter(find.text('14')),
      );
      await verticalGesture.moveTo(tester.getCenter(find.text('21')));
      await tester.pump();
      await verticalGesture.moveTo(tester.getCenter(find.text('28')));
      await tester.pump();
      await verticalGesture.up();
      await tester.pumpAndSettle();

      expect(
        selection,
        DateTimeRange(start: DateTime(2026, 4, 14), end: DateTime(2026, 4, 28)),
      );
      expect(hapticCalls.length, greaterThanOrEqualTo(2));
    },
  );

  testWidgets(
    'collapse shrinks month grid into a 7-day week strip that supports tap and drag',
    (WidgetTester tester) async {
      await mount(
        tester,
        counts: <DateTime, int>{
          DateTime(2026, 4, 15): 4,
          DateTime(2026, 4, 17): 9,
        },
      );
      final double expandedHeight = tester
          .getSize(find.byType(HistoryCalendar))
          .height;
      // Expanded view shows the weekday labels row above the dates.
      expect(find.text('W'), findsOneWidget);

      await tap(tester, find.byIcon(Icons.expand_more_rounded));
      final double collapsedHeight = tester
          .getSize(find.byType(HistoryCalendar))
          .height;
      expect(collapsedHeight, lessThan(expandedHeight * 0.6));

      // Collapsed view hides the weekday labels row and shows only the 7 dates.
      expect(find.text('W'), findsNothing);
      expect(find.text('M'), findsNothing);
      expect(find.text('15'), findsOneWidget);
      expect(find.text('17'), findsOneWidget);
      expect(find.text('1'), findsNothing);
      expect(find.text('30'), findsNothing);

      // Single tap works in the collapsed week strip.
      await tap(tester, find.text('15'));
      expect(
        selection,
        DateTimeRange(start: DateTime(2026, 4, 15), end: DateTime(2026, 4, 15)),
      );

      // Horizontal drag works in the collapsed week strip.
      final TestGesture weekDrag = await tester.startGesture(
        tester.getCenter(find.text('15')),
      );
      await weekDrag.moveTo(tester.getCenter(find.text('16')));
      await tester.pump();
      await weekDrag.moveTo(tester.getCenter(find.text('17')));
      await tester.pump();
      await weekDrag.up();
      await tester.pumpAndSettle();
      expect(
        selection,
        DateTimeRange(start: DateTime(2026, 4, 15), end: DateTime(2026, 4, 17)),
      );

      // Stepping backward moves to the previous 7-day week.
      await tap(tester, find.byIcon(Icons.chevron_left_rounded));
      expect(find.text('8'), findsOneWidget);
      expect(find.text('15'), findsNothing);

      // Expanding returns to the full month grid and weekday labels row.
      await tap(tester, find.byIcon(Icons.expand_more_rounded));
      expect(find.text('W'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
      expect(find.text('30'), findsOneWidget);
    },
  );

  testWidgets('calendar follows system first day of week preference', (
    WidgetTester tester,
  ) async {
    // April 15, 2026 is a Wednesday.
    // Sunday-first week: Sun Apr 12 .. Sat Apr 18.
    // Monday-first week: Mon Apr 13 .. Sun Apr 19.
    setSystemFirstDayOfWeek(0);
    await mount(tester, counts: <DateTime, int>{DateTime(2026, 4, 15): 2});
    final double sundayFirstDay1X = tester.getCenter(find.text('1')).dx;
    expect(
      tester.getCenter(find.text('M')).dx,
      greaterThan(tester.getCenter(find.text('S').first).dx),
    );

    // Switch system first day of week to Monday (1) live.
    setSystemFirstDayOfWeek(1);
    await tester.pumpAndSettle();
    final double mondayFirstDay1X = tester.getCenter(find.text('1')).dx;
    expect(mondayFirstDay1X, lessThan(sundayFirstDay1X));
    expect(
      tester.getCenter(find.text('M')).dx,
      lessThan(tester.getCenter(find.text('S').first).dx),
    );

    // Collapsing respects Monday-first week bounds (Apr 13 .. Apr 19).
    await tap(tester, find.byIcon(Icons.expand_more_rounded));
    expect(find.text('12'), findsNothing);
    expect(find.text('13'), findsOneWidget);
    expect(find.text('19'), findsOneWidget);
  });

  testWidgets('navigation stops at local today and disables future dates', (
    WidgetTester tester,
  ) async {
    final DateTime today = DateUtils.dateOnly(DateTime.now());
    await mount(tester, counts: <DateTime, int>{today: 2});
    expect(
      tester
          .widget<IconButton>(
            find.widgetWithIcon(IconButton, Icons.chevron_right_rounded),
          )
          .onPressed,
      isNull,
    );
    await tap(tester, find.byIcon(Icons.chevron_left_rounded));
    expect(
      tester
          .widget<IconButton>(
            find.widgetWithIcon(IconButton, Icons.chevron_right_rounded),
          )
          .onPressed,
      isNotNull,
    );
  });

  testWidgets(
    'large text on a narrow screen keeps badges usable without overflow',
    (WidgetTester tester) async {
      await mount(tester, scale: 2, reduced: true);
      await tap(tester, find.byIcon(Icons.chevron_left_rounded));
      await tap(tester, find.text('127'));
      expect(selection, historySelection(null, march));
    },
  );
}
