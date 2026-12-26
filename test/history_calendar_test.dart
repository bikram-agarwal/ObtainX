import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/components/history_calendar.dart';

void main() {
  final feb = DateTime(2024, 2, 29);
  final march = DateTime(2024, 3, 2);

  test('range is inclusive, order independent and spans leap day', () {
    final range = historySelection(march, feb);
    expect(historySelection(feb, march), range);
    expect(historyDayInRange(feb, range), isTrue);
    expect(historyDayInRange(DateTime(2024, 3), range), isTrue);
    expect(historyDayInRange(march, range), isTrue);
    expect(historyDayInRange(DateTime(2024, 2, 28), range), isFalse);
    expect(historyDayInRange(DateTime(2024, 3, 3), range), isFalse);
    expect(historySelection(null, feb), DateTimeRange(start: feb, end: feb));
  });

  DateTimeRange? selection;
  Future<void> mount(
    WidgetTester tester, {
    double scale = 1,
    bool reduced = false,
  }) async {
    selection = null;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: SizedBox(
                width: 310,
                child: StatefulBuilder(
                  builder: (context, setState) {
                    return HistoryCalendar(
                      range: selection,
                      counts: {march: 6, feb: 127},
                      reduceMotion: reduced,
                      onChanged: (range) => setState(() => selection = range),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  testWidgets('collapsed initially, tap one day then extend across months', (
    tester,
  ) async {
    await mount(tester);
    expect(find.byType(Badge), findsNothing);
    await tap(tester, find.byIcon(Icons.expand_more_rounded));
    expect(
      find.descendant(of: find.byType(Badge), matching: find.text('6')),
      findsOneWidget,
    );
    await tap(tester, find.text('2'));
    expect(selection, historySelection(null, march));
    await tap(tester, find.byIcon(Icons.chevron_left_rounded));
    expect(find.text('127'), findsOneWidget);
    await tap(tester, find.text('29'));
    expect(selection, historySelection(feb, march));
    await tap(tester, find.byIcon(Icons.expand_more_rounded));
    expect(find.text('127'), findsNothing);
    expect(selection, historySelection(feb, march));
    await tap(tester, find.byIcon(Icons.clear_rounded));
    expect(selection, isNull);
  });

  testWidgets(
    'date input rejects invalid and reversed ranges and allows a single date',
    (tester) async {
      await mount(tester);
      final fields = find.byType(TextField);
      final locale = MaterialLocalizations.of(tester.element(fields.first));
      await tester.enterText(fields.first, '99/99/2024');
      await tester.pump();
      await tap(tester, find.byIcon(Icons.check_rounded));
      expect(find.text(locale.invalidDateFormatLabel), findsOneWidget);
      expect(selection, isNull);
      await tester.enterText(fields.first, locale.formatCompactDate(march));
      await tester.enterText(fields.last, locale.formatCompactDate(feb));
      await tester.pump();
      await tap(tester, find.byIcon(Icons.check_rounded));
      expect(find.text(locale.invalidDateRangeLabel), findsOneWidget);
      expect(selection, isNull);
      await tester.enterText(fields.last, '');
      await tester.pump();
      await tap(tester, find.byIcon(Icons.check_rounded));
      expect(selection, historySelection(null, march));
      await tester.enterText(fields.first, locale.formatCompactDate(feb));
      await tester.enterText(fields.last, locale.formatCompactDate(march));
      await tester.pump();
      await tap(tester, find.byIcon(Icons.check_rounded));
      expect(selection, historySelection(feb, march));
    },
  );

  testWidgets('large text on a narrow screen keeps badges and fields usable', (
    tester,
  ) async {
    await mount(tester, scale: 2, reduced: true);
    await tap(tester, find.byIcon(Icons.expand_more_rounded));
    await tap(tester, find.byIcon(Icons.chevron_left_rounded));
    await tap(tester, find.text('127'));
    expect(selection, historySelection(null, feb));
  });
}
