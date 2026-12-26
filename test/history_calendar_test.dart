import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/components/history_calendar.dart';
import 'package:obtainium/theme/app_segmented_button_theme.dart';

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

  test(
    'DD/MM/YYYY inserts slashes and rejects invalid days, months and years',
    () {
      const formatter = HistoryDateFormatter();
      TextEditingValue type(
        String text, [
        TextEditingValue old = TextEditingValue.empty,
      ]) => formatter.formatEditUpdate(
        old,
        TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        ),
      );
      var value = TextEditingValue.empty;
      for (final digit in '26012026'.split('')) {
        value = type(value.text + digit, value);
      }
      expect(value.text, '26/01/2026');
      expect(value.selection.baseOffset, 10);
      expect(type('2a6').text, '26/');
      expect(type('2601').text, '26/01/');
      expect(type('26/01', type('2601')).text, '26/0');
      expect(type('29022024').text, '29/02/2024');
      for (final invalid in [
        '00',
        '32',
        '0113',
        '3104',
        '29022025',
        '01010000',
        '260120261',
      ]) {
        expect(type(invalid).text, isEmpty, reason: invalid);
      }
      expect(HistoryDateFormatter.parse('29/02/2025'), isNull);
      expect(HistoryDateFormatter.parse('29/02/2024'), feb);
    },
  );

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

  final modes = find.descendant(
    of: find.byType(AppSegmentedButton<bool>),
    matching: find.byType(InkWell),
  );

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
    expect(find.byType(TextField), findsOneWidget);
    await tap(tester, find.text('3'));
    await tap(tester, find.text('2'));
    expect(selection, historySelection(null, march));
    await tap(tester, modes.last);
    expect(find.byType(TextField), findsNWidgets(2));
    expect(selection, isNull);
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

  testWidgets('numeric date fields validate, filter and clear independently', (
    tester,
  ) async {
    await mount(tester);
    await tap(tester, find.byIcon(Icons.expand_more_rounded));
    final fields = find.byType(TextField);
    final locale = MaterialLocalizations.of(tester.element(fields.first));
    await tester.enterText(fields.first, '2902');
    await tester.pump();
    expect(tester.widget<TextField>(fields.first).controller!.text, '29/02/');
    await tap(tester, find.byIcon(Icons.check_rounded));
    expect(find.text(locale.invalidDateFormatLabel), findsOneWidget);
    await tester.enterText(fields.first, '29022024');
    await tester.pump();
    expect(selection, historySelection(null, feb));
    await tap(tester, modes.last);
    await tester.enterText(fields.first, '02032024');
    await tester.enterText(fields.last, '29022024');
    await tester.pump();
    expect(find.text(locale.invalidDateRangeLabel), findsOneWidget);
    expect(selection, isNull);
    await tester.enterText(fields.first, '28022024');
    await tester.pump();
    expect(selection, historySelection(DateTime(2024, 2, 28), feb));
    await tap(tester, modes.first);
    expect(selection, isNull);
    expect(fields, findsOneWidget);
  });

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
