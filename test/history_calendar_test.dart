import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/components/history_calendar.dart';
import 'package:obtainium/theme/app_segmented_button_theme.dart';

void main() {
  final march = DateTime(2026, 3, 29);
  final april = DateTime(2026, 4, 2);

  test('range is inclusive, order independent and spans months', () {
    final range = historySelection(april, march);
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

  test(
    'DD/MM/YYYY inserts slashes and rejects invalid days, months and years',
    () {
      final formatter = HistoryDateFormatter(today: DateTime(2026, 12, 26));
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
      for (final digit in '26042026'.split('')) {
        value = type(value.text + digit, value);
      }
      expect(value.text, '26/04/2026');
      expect(value.selection.baseOffset, 10);
      expect(type('2a6').text, '26/');
      expect(type('2601').text, '26/01/');
      expect(type('26/01', type('2601')).text, '26/0');
      expect(type('06032026').text, '06/03/2026');
      expect(type('26122026').text, '26/12/2026');
      final prefix = type('1112');
      expect(type('11/12/5', prefix), prefix);
      expect(type('11/12/5666', prefix), prefix);
      expect(type('11/12/2027', type('11/12/2026')).text, '11/12/2026');
      final leap = HistoryDateFormatter(today: DateTime(2028, 3));
      expect(
        leap
            .formatEditUpdate(
              TextEditingValue.empty,
              const TextEditingValue(text: '29022028'),
            )
            .text,
        '29/02/2028',
      );
      for (final invalid in [
        '05032026',
        '01012026',
        '27122026',
        '31125666',
        '1112566',
        '29022024',
        '06032027',
        '00',
        '32',
        '0113',
        '3104',
        '29022025',
        '01010000',
        '260420261',
      ]) {
        expect(type(invalid).text, isEmpty, reason: invalid);
      }
      expect(HistoryDateFormatter.parse('29/02/2025'), isNull);
      expect(HistoryDateFormatter.parse('29/02/2024'), DateTime(2024, 2, 29));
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
                      counts: {april: 6, march: 127},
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
    expect(selection, historySelection(null, april));
    await tap(tester, modes.last);
    expect(find.byType(TextField), findsNWidgets(2));
    expect(selection, isNull);
    expect(
      find.descendant(of: find.byType(Badge), matching: find.text('6')),
      findsOneWidget,
    );
    await tap(tester, find.text('2'));
    expect(selection, historySelection(null, april));
    await tap(tester, find.byIcon(Icons.chevron_left_rounded));
    expect(find.text('127'), findsOneWidget);
    await tap(tester, find.text('29'));
    expect(selection, historySelection(march, april));
    await tap(tester, find.byIcon(Icons.expand_more_rounded));
    expect(find.text('127'), findsNothing);
    expect(selection, historySelection(march, april));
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
    await tester.enterText(fields.first, '2903');
    await tester.pump();
    expect(tester.widget<TextField>(fields.first).controller!.text, '29/03/');
    await tap(tester, find.byIcon(Icons.check_rounded));
    expect(find.text(locale.invalidDateFormatLabel), findsOneWidget);
    await tester.enterText(fields.first, '29032026');
    await tester.pump();
    expect(selection, historySelection(null, march));
    await tap(tester, modes.last);
    await tester.enterText(fields.first, '02042026');
    await tester.enterText(fields.last, '29032026');
    await tester.pump();
    expect(find.text(locale.invalidDateRangeLabel), findsOneWidget);
    expect(selection, isNull);
    await tester.enterText(fields.first, '28032026');
    await tester.pump();
    expect(selection, historySelection(DateTime(2026, 3, 28), march));
    await tap(tester, modes.first);
    expect(selection, isNull);
    expect(fields, findsOneWidget);
  });

  testWidgets('both modes enforce the first release and local today', (
    tester,
  ) async {
    await mount(tester);
    await tap(tester, find.byIcon(Icons.expand_more_rounded));
    final fields = find.byType(TextField);
    final today = DateUtils.dateOnly(DateTime.now());
    final tomorrow = DateTime(today.year, today.month, today.day + 1);
    Future<void> enter(Finder field, String input) async {
      await tester.enterText(field, input);
      await tester.pumpAndSettle();
    }

    await enter(fields.first, '11125666');
    expect(selection, isNull);
    await enter(fields.first, '05032026');
    expect(selection, isNull);
    await enter(fields.first, '06032026');
    expect(selection, historySelection(null, firstHistoryDay));
    expect(
      tester
          .widget<IconButton>(
            find.widgetWithIcon(IconButton, Icons.chevron_left_rounded),
          )
          .onPressed,
      isNull,
    );
    await tap(tester, find.text('5'));
    expect(selection, historySelection(null, firstHistoryDay));
    await tap(tester, modes.last);
    await enter(fields.first, '31125666');
    expect(tester.widget<TextField>(fields.first).controller!.text, isEmpty);
    await enter(fields.first, '06032026');
    await enter(fields.last, HistoryDateFormatter.format(tomorrow));
    expect(selection, isNull);
    await enter(fields.last, HistoryDateFormatter.format(today));
    expect(selection, historySelection(firstHistoryDay, today));
    await tap(tester, modes.first);
    await enter(fields.first, HistoryDateFormatter.format(today));
    expect(
      tester
          .widget<IconButton>(
            find.widgetWithIcon(IconButton, Icons.chevron_right_rounded),
          )
          .onPressed,
      isNull,
    );
    expect(selection, historySelection(null, today));
  });

  testWidgets('large text on a narrow screen keeps badges and fields usable', (
    tester,
  ) async {
    await mount(tester, scale: 2, reduced: true);
    await tap(tester, find.byIcon(Icons.expand_more_rounded));
    await tap(tester, find.byIcon(Icons.chevron_left_rounded));
    await tap(tester, find.text('127'));
    expect(selection, historySelection(null, march));
  });
}
