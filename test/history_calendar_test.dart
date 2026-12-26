import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/components/history_calendar.dart';
import 'package:obtainium/pages/update_history.dart'
    show formatUpdateHistoryDayHeader;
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

  test('deletion and replacement stay within the edited segment', () {
    final f = HistoryDateFormatter(today: DateTime(2026, 12, 26));
    TextEditingValue edit(String old, int start, int end, String insert) {
      final before = TextEditingValue(
        text: old,
        selection: TextSelection(baseOffset: start, extentOffset: end),
      );
      return f.formatEditUpdate(
        before,
        TextEditingValue(
          text: old.replaceRange(start, end, insert),
          selection: TextSelection.collapsed(offset: start + insert.length),
        ),
      );
    }

    const full = '06/04/2026';
    final deleted = edit(full, 4, 5, '');
    expect(deleted.text, '06/0/2026');
    expect(deleted.selection.extentOffset, 4);
    expect(edit(deleted.text, 4, 4, '5').text, '06/05/2026');
    expect(edit(full, 3, 5, '').text, '06//2026');
    expect(edit(full, 3, 5, '11').text, '06/11/2026');
    expect(edit(full, 1, 2, '').text, '0/04/2026');
    expect(edit(full, 7, 8, '').text, '06/04/226');
    expect(edit(full, 0, 10, '24052026').text, '24/05/2026');
    expect(edit(full, 0, 10, '').text, isEmpty);
  });

  test('Gregorian day limits and leap years through 2076 and century boundaries', () {
    final f = HistoryDateFormatter(today: DateTime(2100, 12, 31));
    for (final year in [for (int y = 2026; y <= 2076; y++) y, 2100]) {
      for (int month = 1; month <= 12; month++) {
        final last = DateTime.utc(year, month + 1, 0).day;
        for (int day = 1; day <= 31; day++) {
          final text =
              '${day.toString().padLeft(2, '0')}/${month.toString().padLeft(2, '0')}/$year';
          final result = f.formatEditUpdate(
            TextEditingValue.empty,
            TextEditingValue(text: text),
          );
          expect(
            result.text.isNotEmpty,
            day <= last &&
                !DateTime(year, month, day).isBefore(firstHistoryDay),
            reason: text,
          );
        }
      }
    }
    expect(HistoryDateFormatter.parse('29/02/2000'), DateTime(2000, 2, 29));
    expect(HistoryDateFormatter.parse('29/02/2100'), isNull);
  });

  test(
    'invalid dates provide specific feedback before checking future dates',
    () {
      String? key;
      final formatter = HistoryDateFormatter(
        today: DateTime(2026, 12, 26),
        onInvalid: (e) => key = e.key,
      );
      for (final example in {
        '29022027': 'historyLeap',
        '29022028': 'historyFuture',
        '30022026': 'historyMonthDays',
        '31042026': 'historyMonthDays',
        '00082026': 'historyDayLimit',
        '01132026': 'historyMonthLimit',
        '11125666': 'historyFuture',
        '05032026': 'historyEarliest',
      }.entries) {
        key = null;
        final value = formatter.formatEditUpdate(
          TextEditingValue.empty,
          TextEditingValue(text: example.key),
        );
        expect(key, example.value, reason: example.key);
        expect(value.text, isEmpty);
      }
    },
  );

  test('year is always shown except on today and yesterday', () {
    final now = DateTime(2026, 12, 26);
    expect(formatUpdateHistoryDayHeader(now, now: now), 'Today');
    expect(
      formatUpdateHistoryDayHeader(DateTime(2026, 12, 25), now: now),
      'Yesterday',
    );
    expect(
      formatUpdateHistoryDayHeader(DateTime(2026, 12, 24), now: now),
      '24-12-2026',
    );
    expect(
      formatUpdateHistoryDayHeader(DateTime(2025, 12, 24), now: now),
      '24-12-2025',
    );
  });

  DateTimeRange? selection;
  bool draft = false;
  Future<void> mount(
    WidgetTester tester, {
    double scale = 1,
    bool reduced = false,
  }) async {
    selection = null;
    draft = false;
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
                      onDraftChanged: (value) => draft = value,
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
    final circle = find
        .ancestor(of: find.text('2'), matching: find.byType(Container))
        .first;
    final count = find.ancestor(
      of: find.text('6'),
      matching: find.byType(Badge),
    );
    expect(
      tester.getTopLeft(count).dy - tester.getBottomLeft(circle).dy,
      greaterThanOrEqualTo(4),
    );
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

  testWidgets('a partial range is never a confirmed single day', (
    tester,
  ) async {
    await mount(tester);
    final toggle = find.byIcon(Icons.expand_more_rounded);
    await tap(tester, toggle);
    await tap(tester, modes.last);
    await tap(tester, find.text('2'));
    expect(draft, isTrue);
    await tap(tester, toggle);
    expect(selection, isNull);
    expect(draft, isFalse);
    await tap(tester, toggle);
    await tap(tester, find.text('2'));
    await tap(tester, find.text('2'));
    expect(draft, isFalse);
    expect(selection, historySelection(null, april));
    await tester.enterText(find.byType(TextField).last, '020420');
    await tester.pumpAndSettle();
    expect(draft, isTrue);
    await tap(tester, toggle);
    expect(selection, isNull);
  });

  testWidgets('numeric date fields validate, filter and clear independently', (
    tester,
  ) async {
    await mount(tester);
    await tap(tester, find.byIcon(Icons.expand_more_rounded));
    final fields = find.byType(TextField);
    await tester.enterText(fields.first, '2903');
    await tester.pump();
    expect(tester.widget<TextField>(fields.first).controller!.text, '29/03/');
    expect(
      tester
          .widget<IconButton>(
            find.widgetWithIcon(IconButton, Icons.check_rounded),
          )
          .onPressed,
      isNull,
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('Enter a four-digit year'), findsOneWidget);
    await tester.enterText(fields.first, '29032026');
    await tester.pump();
    expect(selection, historySelection(null, march));
    await tap(tester, modes.last);
    await tester.enterText(fields.first, '02042026');
    await tester.enterText(fields.last, '29032026');
    await tester.pump();
    expect(
      find.text('End date must be on or after start date'),
      findsOneWidget,
    );
    expect(selection, isNull);
    await tester.enterText(fields.first, '28032026');
    await tester.pump();
    expect(selection, historySelection(DateTime(2026, 3, 28), march));
    await tap(tester, modes.first);
    expect(selection, isNull);
    expect(fields, findsOneWidget);
  });

  testWidgets(
    'keyboard month corrections preserve the year and the other field',
    (tester) async {
      await mount(tester);
      await tap(tester, find.byIcon(Icons.expand_more_rounded));
      await tap(tester, modes.last);
      final fields = find.byType(TextField);
      await tester.enterText(fields.first, '06042026');
      await tester.pumpAndSettle();
      await tester.enterText(fields.last, '09052026');
      await tester.pumpAndSettle();
      await tester.showKeyboard(fields.first);
      final start = tester.widget<TextField>(fields.first).controller!;
      start.selection = const TextSelection.collapsed(offset: 5);
      await tester.pump();
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '06/0/2026',
          selection: TextSelection.collapsed(offset: 4),
        ),
      );
      await tester.pumpAndSettle();
      expect(start.text, '06/0/2026');
      expect(start.selection.extentOffset, 4);
      expect(
        tester.widget<TextField>(fields.last).controller!.text,
        '09/05/2026',
      );
      expect(selection!.start, DateTime(2026, 4, 6));
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '06/05/2026',
          selection: TextSelection.collapsed(offset: 5),
        ),
      );
      await tester.pumpAndSettle();
      expect(selection!.start, DateTime(2026, 5, 6));
      expect(selection!.end, DateTime(2026, 5, 9));
    },
  );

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
