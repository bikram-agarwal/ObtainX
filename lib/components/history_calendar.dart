import 'dart:async';

import 'package:easy_localization/easy_localization.dart' show tr;
import 'package:flutter/services.dart' show TextInputFormatter;
import 'package:obtainium/theme/app_segmented_button_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/theme/app_form_field_styles.dart';
import 'package:obtainium/theme/m3e_expressive_list.dart';

/// Local calendar boundaries for the history filter only. Keep all records
/// in storage, including imported entries outside the selectable window.
final firstHistoryDay = DateTime(2026, 3, 6);

bool selectableHistoryDay(DateTime day, DateTime today) =>
    !day.isBefore(firstHistoryDay) && !day.isAfter(today);

/// Fixed numeric input for this page only. Keep the cursor anchored to digits
/// when the separators are inserted, including after paste or selection edits.
class HistoryDateFormatter extends TextInputFormatter {
  const HistoryDateFormatter({required this.today, this.onInvalid});

  final DateTime today;
  final VoidCallback? onInvalid;

  // Only allow a year prefix if the entered day and month could still
  // produce a real date within the selectable window.
  bool _hasValidYear(String digits) {
    final day = int.parse(digits.substring(0, 2));
    final month = int.parse(digits.substring(2, 4));
    final prefix = digits.substring(4);
    final low = int.parse(prefix.padRight(4, '0'));
    final high = int.parse(prefix.padRight(4, '9'));
    for (
      int year = low < firstHistoryDay.year ? firstHistoryDay.year : low;
      year <= high && year <= today.year;
      year++
    ) {
      if (day <= DateUtils.getDaysInMonth(year, month) &&
          selectableHistoryDay(DateTime(year, month, day), today)) {
        return true;
      }
    }
    return false;
  }

  static String format(DateTime date) =>
      '${date.day.toString().padLeft(2, '0')}/'
      '${date.month.toString().padLeft(2, '0')}/'
      '${date.year.toString().padLeft(4, '0')}';

  static DateTime? parse(String text) {
    if (!RegExp(r'^[0-9]{2}/[0-9]{2}/[0-9]{4}$').hasMatch(text)) return null;
    final day = int.parse(text.substring(0, 2));
    final month = int.parse(text.substring(3, 5));
    final year = int.parse(text.substring(6));
    if (year == 0 ||
        month < 1 ||
        month > 12 ||
        day < 1 ||
        day > DateUtils.getDaysInMonth(year, month)) {
      return null;
    }
    return DateTime(year, month, day);
  }

  static final _nonDigits = RegExp('[^0-9]');

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    TextEditingValue reject() {
      onInvalid?.call();
      return oldValue;
    }

    final raw = newValue.text;
    var digits = raw.replaceAll(_nonDigits, '');
    final deleting =
        digits.length < oldValue.text.replaceAll(_nonDigits, '').length;
    if (digits.length > 8) return reject();
    if (digits.isEmpty) return TextEditingValue.empty;

    // Backspace after an automatic slash must also delete the preceding digit.
    if (oldValue.text.endsWith('/') &&
        raw == oldValue.text.substring(0, oldValue.text.length - 1)) {
      digits = digits.substring(0, digits.length - 1);
    }
    if (!deleting || digits.length == 8) {
      if (digits.startsWith(RegExp('[4-9]'))) return oldValue;
      if (digits.length >= 2) {
        final day = int.parse(digits.substring(0, 2));
        if (day < 1 || day > 31) return oldValue;
        if (digits.length >= 3 && int.parse(digits[2]) > 1) return oldValue;
        if (digits.length >= 4) {
          final month = int.parse(digits.substring(2, 4));
          if (month < 1 ||
              month > 12 ||
              day > DateUtils.getDaysInMonth(2000, month) ||
              (digits.length > 4 && !_hasValidYear(digits))) {
            return reject();
          }
        }
      }
    }
    final buffer = StringBuffer();
    for (int i = 0; i < digits.length; i++) {
      buffer.write(digits[i]);
      if (i == 1 || i == 3) buffer.write('/');
    }
    final text = buffer.toString();
    int offset(int value) {
      if (value < 0 || value >= raw.length) return text.length;
      final n = raw.substring(0, value).replaceAll(_nonDigits, '').length;
      return (n + (n >= 2 ? 1 : 0) + (n >= 4 ? 1 : 0)).clamp(0, text.length);
    }

    return TextEditingValue(
      text: text,
      selection: TextSelection(
        baseOffset: offset(newValue.selection.baseOffset),
        extentOffset: offset(newValue.selection.extentOffset),
      ),
    );
  }
}

/// The history provider has already grouped timestamps by local calendar day.
/// Compare those dates directly to avoid assuming every day lasts 24 hours.
bool historyDayInRange(DateTime day, DateTimeRange? range) =>
    range != null && !day.isBefore(range.start) && !day.isAfter(range.end);

/// In range mode a second tap completes the selection, in either
/// direction, even if the user paged to a different month in between.
DateTimeRange historySelection(DateTime? anchor, DateTime day) =>
    anchor != null && anchor.isBefore(day)
    ? DateTimeRange(start: anchor, end: day)
    : DateTimeRange(start: day, end: anchor ?? day);

class HistoryCalendar extends StatefulWidget {
  const HistoryCalendar({
    super.key,
    required this.counts,
    required this.range,
    required this.reduceMotion,
    required this.onChanged,
  });

  final Map<DateTime, int> counts;
  final DateTimeRange? range;
  final bool reduceMotion;
  final ValueChanged<DateTimeRange?> onChanged;

  @override
  State<HistoryCalendar> createState() => _HistoryCalendarState();
}

class _HistoryCalendarState extends State<HistoryCalendar>
    with WidgetsBindingObserver {
  Timer? _midnight;
  late DateTime _today;

  void _refreshBounds() {
    final now = DateTime.now();
    _today = DateUtils.dateOnly(now);
    _midnight?.cancel();
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    _midnight = Timer(tomorrow.difference(now), () {
      if (mounted) setState(_refreshBounds);
    });
    if (_month.isAfter(_today)) _month = _today;
    if (_month.isBefore(firstHistoryDay)) _month = firstHistoryDay;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) setState(_refreshBounds);
  }

  final _start = TextEditingController();
  final _end = TextEditingController();
  final _endFocus = FocusNode();
  late DateTime _month;
  DateTime? _anchor;
  bool _expanded = false;
  bool _rangeMode = false;
  bool _editing = false;
  String? _error;
  MaterialLocalizations? _locale;

  @override
  void initState() {
    super.initState();
    _rangeMode = widget.range?.start != widget.range?.end;
    _month =
        widget.range?.start ?? widget.counts.keys.firstOrNull ?? DateTime.now();
    WidgetsBinding.instance.addObserver(this);
    _refreshBounds();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final locale = MaterialLocalizations.of(context);
    if (_locale != locale) {
      _locale = locale;
      _syncFields(widget.range);
    }
  }

  @override
  void didUpdateWidget(HistoryCalendar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.range != oldWidget.range && !_editing) {
      _syncFields(widget.range);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _midnight?.cancel();
    _start.dispose();
    _end.dispose();
    _endFocus.dispose();
    super.dispose();
  }

  void _syncFields(DateTimeRange? range) {
    _start.text = range == null ? '' : HistoryDateFormatter.format(range.start);
    _end.text = !_rangeMode || range == null || _anchor != null
        ? ''
        : HistoryDateFormatter.format(range.end);
    _error = null;
    _editing = false;
  }

  void _select(DateTimeRange? range, {DateTime? anchor}) {
    FocusScope.of(context).unfocus();
    setState(() {
      _anchor = anchor;
      _syncFields(range);
    });
    widget.onChanged(range);
  }

  void _submit() {
    final locale = _locale!;
    final from = _start.text.trim();
    final to = _end.text.trim();
    if (from.isEmpty && to.isEmpty) {
      _select(null);
      return;
    }
    final start = HistoryDateFormatter.parse(from);
    final end = _rangeMode ? HistoryDateFormatter.parse(to) : start;
    if (start == null || end == null) {
      setState(() => _error = locale.invalidDateFormatLabel);
    } else if (!selectableHistoryDay(start, _today) ||
        !selectableHistoryDay(end, _today)) {
      _showBounds();
    } else if (end.isBefore(start)) {
      setState(() => _error = locale.invalidDateRangeLabel);
    } else {
      _month = start;
      _select(DateTimeRange(start: start, end: end));
    }
  }

  void _showBounds() {
    final bounds =
        '${HistoryDateFormatter.format(firstHistoryDay)} – ${HistoryDateFormatter.format(_today)}';
    if (_error != bounds) setState(() => _error = bounds);
  }

  Widget _field(TextEditingController controller, String label) {
    final from = _rangeMode && controller == _start;
    return TextField(
      controller: controller,
      focusNode: controller == _end ? _endFocus : null,
      keyboardType: TextInputType.number,
      inputFormatters: [
        HistoryDateFormatter(today: _today, onInvalid: _showBounds),
      ],
      textDirection: TextDirection.ltr,
      onTapOutside: (_) => FocusScope.of(context).unfocus(),
      textInputAction: from ? TextInputAction.next : TextInputAction.done,
      style: Theme.of(context).textTheme.bodyMedium,
      decoration: appPageOutlinedInputDecoration(
        context,
        labelText: label,
        hintText: 'DD/MM/YYYY',
        isDense: true,
      ).copyWith(floatingLabelBehavior: FloatingLabelBehavior.always),
      onChanged: (value) {
        if (from && value.length == 10 && _end.text.isEmpty) {
          final date = HistoryDateFormatter.parse(value);
          if (date == null || !selectableHistoryDay(date, _today)) {
            _showBounds();
            return;
          }
          _month = date;
          _endFocus.requestFocus();
          setState(() {
            _editing = true;
            _error = null;
          });
          return;
        }
        if (value.length == 10 &&
            (!_rangeMode ||
                (_start.text.length == 10 && _end.text.length == 10))) {
          _submit();
          return;
        }
        if (!_editing || _error != null) {
          setState(() {
            _editing = true;
            _error = null;
          });
        }
      },
      onSubmitted: (_) {
        if (!from || _end.text.isNotEmpty) _submit();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final locale = _locale!;
    final theme = Theme.of(context);
    final reduce =
        widget.reduceMotion || MediaQuery.disableAnimationsOf(context);
    final duration = reduce
        ? Duration.zero
        : _expanded
        ? kM3eGroupExpandDuration
        : kM3eGroupCollapseDuration;
    final range = widget.range;
    final dayLabel = tr('historySingleDate');
    final rangeLabel = tr('historyDateRange');
    final summary = range == null
        ? tr('historyCalendarView')
        : range.start == range.end
        ? HistoryDateFormatter.format(range.start)
        : '${HistoryDateFormatter.format(range.start)} – ${HistoryDateFormatter.format(range.end)}';
    final expandButton = IconButton(
      tooltip: _expanded
          ? locale.expandedIconTapHint
          : locale.collapsedIconTapHint,
      icon: AnimatedRotation(
        turns: _expanded ? 0.5 : 0,
        duration: duration,
        curve: kM3eGroupTransitionCurve,
        child: const Icon(Icons.expand_more_rounded),
      ),
      onPressed: _toggle,
    );
    return Padding(
      padding: const EdgeInsets.all(kM3eSettingsCardTrailingInset),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: !_expanded
                    ? InkWell(
                        onTap: _toggle,
                        child: Padding(
                          padding: const EdgeInsetsDirectional.only(start: 8),
                          child: Row(
                            children: [
                              Icon(
                                _rangeMode
                                    ? Icons.date_range_rounded
                                    : Icons.calendar_month_rounded,
                                color: theme.colorScheme.primary,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  summary,
                                  style: theme.textTheme.titleSmall,
                                ),
                              ),
                            ],
                          ),
                        ),
                      )
                    : AppSegmentedButton<bool>(
                        selected: {_rangeMode},
                        style: const ButtonStyle(
                          padding: WidgetStatePropertyAll(
                            EdgeInsets.symmetric(vertical: 14, horizontal: 4),
                          ),
                        ),
                        segments: [
                          ButtonSegment(
                            value: false,
                            label: Text(dayLabel, textAlign: TextAlign.center),
                          ),
                          ButtonSegment(
                            value: true,
                            label: Text(
                              rangeLabel,
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ],
                        onSelectionChanged: (modes) {
                          if (_rangeMode == modes.single) return;
                          _rangeMode = modes.single;
                          _select(null);
                        },
                      ),
              ),
              if (!_expanded && range != null)
                IconButton(
                  tooltip: locale.clearButtonTooltip,
                  icon: const Icon(Icons.clear_rounded),
                  onPressed: () => _select(null),
                ),
              expandButton,
            ],
          ),
          if (_expanded) ...[
            const SizedBox(height: 16),
            LayoutBuilder(
              builder: (context, constraints) {
                final start = _field(
                  _start,
                  _rangeMode
                      ? locale.dateRangeStartLabel
                      : locale.dateInputLabel,
                );
                final end = _field(_end, locale.dateRangeEndLabel);
                final stack =
                    constraints.maxWidth <
                    kMinInteractiveDimension +
                        MediaQuery.textScalerOf(context).scale(232);
                return Row(
                  children: [
                    Expanded(
                      child: !_rangeMode
                          ? start
                          : stack
                          ? Column(spacing: 8, children: [start, end])
                          : Row(
                              spacing: 8,
                              children: [
                                Expanded(child: start),
                                Expanded(child: end),
                              ],
                            ),
                    ),
                    if (_editing)
                      IconButton(
                        tooltip: locale.okButtonLabel,
                        icon: const Icon(Icons.check_rounded),
                        onPressed: _submit,
                      )
                    else if (range != null)
                      IconButton(
                        tooltip: locale.clearButtonTooltip,
                        icon: const Icon(Icons.clear_rounded),
                        onPressed: () => _select(null),
                      ),
                  ],
                );
              },
            ),
          ],
          if (_expanded && _error != null)
            Semantics(
              liveRegion: true,
              child: Text(
                _error!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ),
          if (reduce) ...[
            if (_expanded) _calendar(locale),
          ] else
            AnimatedSize(
              duration: duration,
              curve: kM3eGroupTransitionCurve,
              alignment: Alignment.topCenter,
              child: _expanded
                  ? _calendar(locale)
                  : const SizedBox(width: double.infinity),
            ),
        ],
      ),
    );
  }

  void _toggle() {
    FocusScope.of(context).unfocus();
    setState(() {
      if (_expanded) _syncFields(widget.range);
      _expanded = !_expanded;
    });
  }

  void _moveMonth(int delta) {
    final target = DateUtils.addMonthsToMonthDate(_month, delta);
    if (target.isAfter(_today) ||
        target.isBefore(
          DateTime(firstHistoryDay.year, firstHistoryDay.month),
        )) {
      return;
    }
    setState(() => _month = target);
  }

  Widget _calendar(MaterialLocalizations locale) {
    final first = DateUtils.firstDayOffset(_month.year, _month.month, locale);
    final days = DateUtils.getDaysInMonth(_month.year, _month.month);
    final theme = Theme.of(context);
    final today = _today;
    final start = locale.firstDayOfWeekIndex;
    final hasCounts = widget.counts.keys.any(
      (date) => date.month == _month.month && date.year == _month.year,
    );
    return Column(
      children: [
        Row(
          children: [
            IconButton(
              tooltip: locale.previousMonthTooltip,
              onPressed: DateUtils.isSameMonth(_month, firstHistoryDay)
                  ? null
                  : () => _moveMonth(-1),
              icon: const Icon(Icons.chevron_left_rounded),
            ),
            Expanded(
              child: Semantics(
                liveRegion: true,
                header: true,
                child: Text(
                  locale.formatMonthYear(_month),
                  style: theme.textTheme.titleMedium,
                  textAlign: TextAlign.center,
                ),
              ),
            ),
            IconButton(
              tooltip: locale.nextMonthTooltip,
              onPressed: DateUtils.isSameMonth(_month, today)
                  ? null
                  : () => _moveMonth(1),
              icon: const Icon(Icons.chevron_right_rounded),
            ),
          ],
        ),
        Table(
          children: [
            TableRow(
              children: [
                for (int i = 0; i < 7; i++)
                  Center(
                    child: Text(
                      locale.narrowWeekdays[(start + i) % 7],
                      style: theme.textTheme.labelMedium,
                    ),
                  ),
              ],
            ),
            for (int week = 1 - first; week <= days; week += 7)
              TableRow(
                children: [
                  for (int day = week; day < week + 7; day++)
                    if (day < 1 || day > days)
                      const SizedBox.shrink()
                    else
                      _day(
                        DateTime(_month.year, _month.month, day),
                        today,
                        hasCounts,
                      ),
                ],
              ),
          ],
        ),
      ],
    );
  }

  Widget _day(DateTime day, DateTime today, bool hasCounts) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final locale = _locale!;
    final range = widget.range;
    final enabled = selectableHistoryDay(day, today);
    final selected = enabled && historyDayInRange(day, range);
    final edge = enabled && (day == range?.start || day == range?.end);
    final count = enabled ? widget.counts[day] : null;
    final label = locale.formatFullDate(day);
    final number = count == null ? null : locale.formatDecimal(count);
    final color = !enabled
        ? theme.disabledColor
        : edge
        ? scheme.onPrimary
        : selected
        ? scheme.onSecondaryContainer
        : day == today
        ? scheme.primary
        : scheme.onSurface;
    return Semantics(
      button: true,
      enabled: enabled,
      selected: selected,
      label: number == null ? label : '$label, $number',
      excludeSemantics: true,
      onTap: enabled ? () => _pick(day) : null,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: enabled ? () => _pick(day) : null,
          customBorder: const StadiumBorder(),
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: kMinInteractiveDimension,
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Stack(
                  alignment: Alignment.center,
                  children: [
                    // Fill the table cell so the selection band joins adjacent dates.
                    const SizedBox(width: double.infinity),
                    if (selected && range != null && range.start != range.end)
                      Positioned.fill(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              child: ColoredBox(
                                color: day == range.start
                                    ? Colors.transparent
                                    : scheme.secondaryContainer,
                              ),
                            ),
                            Expanded(
                              child: ColoredBox(
                                color: day == range.end
                                    ? Colors.transparent
                                    : scheme.secondaryContainer,
                              ),
                            ),
                          ],
                        ),
                      ),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Container(
                        alignment: Alignment.center,
                        width: 34,
                        height: 34,
                        decoration: ShapeDecoration(
                          color: edge ? scheme.primary : Colors.transparent,
                          shape: CircleBorder(
                            side: day == today && !edge
                                ? BorderSide(color: scheme.primary)
                                : BorderSide.none,
                          ),
                        ),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            locale.formatDecimal(day.day),
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: color,
                              fontWeight: edge || day == today
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                if (hasCounts)
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Visibility(
                      visible: number != null,
                      maintainSize: true,
                      maintainState: true,
                      maintainAnimation: true,
                      child: Badge(
                        backgroundColor: edge
                            ? scheme.primary
                            : scheme.tertiaryContainer,
                        textColor: edge
                            ? scheme.onPrimary
                            : scheme.onTertiaryContainer,
                        label: Text(number ?? ''),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _pick(DateTime day) {
    if (!selectableHistoryDay(day, _today)) return;
    _select(
      historySelection(_rangeMode ? _anchor : null, day),
      anchor: _rangeMode && _anchor == null ? day : null,
    );
  }
}
