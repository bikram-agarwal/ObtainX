import 'dart:async';

import 'package:easy_localization/easy_localization.dart' show tr;
import 'package:intl/intl.dart' show DateFormat;
import 'package:flutter/services.dart' show TextInputFormatter;
import 'package:obtainium/date_time_format.dart';
import 'package:obtainium/theme/app_segmented_button_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/theme/app_form_field_styles.dart';
import 'package:obtainium/theme/m3e_expressive_list.dart';

/// The full positive four-digit Gregorian year range, including imports
/// that predate this installation. Use local calendar days through today.
final firstHistoryDay = DateTime(1);

bool selectableHistoryDay(DateTime day, DateTime today) =>
    !day.isBefore(firstHistoryDay) && !day.isAfter(today);

/// Slashes keep each segment independent when editing an existing date.
class HistoryDateFormatter extends TextInputFormatter {
  const HistoryDateFormatter({required this.today, this.onInvalid});

  final DateTime today;
  final ValueChanged<HistoryDateError>? onInvalid;

  static const _labels = {'d': 'DD', 'M': 'MM', 'y': 'YYYY'};
  static String get hint =>
      deviceDateOrder.split('').map((f) => _labels[f]!).join('/');

  static String summary(DateTimeRange range) => range.start == range.end
      ? format(range.start)
      : '${format(range.start)} – ${format(range.end)}';

  static String format(DateTime date) {
    final fields = {'d': date.day, 'M': date.month, 'y': date.year};
    return deviceDateOrder
        .split('')
        .map(
          (field) =>
              fields[field].toString().padLeft(_labels[field]!.length, '0'),
        )
        .join('/');
  }

  static Map<String, String> _parts(String text, String order) {
    final segments = text.split('/');
    return {
      for (var i = 0; i < 3; i++)
        order[i]: i < segments.length ? segments[i] : '',
    };
  }

  static String reorder(String text, String previousOrder) {
    if (text.isEmpty) return text;
    final fields = _parts(text, previousOrder);
    return deviceDateOrder.split('').map((f) => fields[f]!).join('/');
  }

  static DateTime? parse(String text) {
    if (text.length != 10 || text.split('/').length != 3) return null;
    final fields = _parts(text, deviceDateOrder);
    for (final field in _labels.keys) {
      if (fields[field]!.length != _labels[field]!.length ||
          fields[field]!.contains(RegExp('[^0-9]'))) {
        return null;
      }
    }
    final day = int.parse(fields['d']!);
    final month = int.parse(fields['M']!);
    final year = int.parse(fields['y']!);
    if (year == 0 ||
        month < 1 ||
        month > 12 ||
        day < 1 ||
        day > DateUtils.getDaysInMonth(year, month)) {
      return null;
    }
    return DateTime(year, month, day);
  }

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    TextEditingValue reject(String key, [List<String> args = const []]) {
      onInvalid?.call(HistoryDateError(key, args));
      return oldValue;
    }

    final old = oldValue.text;
    final raw = newValue.text;
    if (raw.isEmpty) return TextEditingValue.empty;
    if (raw == old) return newValue;
    var text = raw.replaceAll(RegExp(r'[^0-9/]'), '');
    int cursor = newValue.selection.isValid
        ? newValue.selection.extentOffset.clamp(0, raw.length)
        : raw.length;
    cursor = raw.substring(0, cursor).replaceAll(RegExp(r'[^0-9/]'), '').length;
    if (text.isEmpty) return reject('historyComplete');

    // A backspace beside a separator erases the preceding digit. Forward
    // delete erases the next digit. Preserve the separator if a year follows.
    if (old.length == raw.length + 1 &&
        cursor < old.length &&
        old[cursor] == '/' &&
        old.replaceRange(cursor, cursor + 1, '') == raw) {
      final forward =
          oldValue.selection.isCollapsed && oldValue.selection.start == cursor;
      final index = forward ? cursor + 1 : cursor - 1;
      if (index < 0 || index >= old.length || old[index] == '/') {
        return oldValue.copyWith(
          selection: TextSelection.collapsed(offset: cursor),
        );
      }
      text = old.replaceRange(index, index + 1, '');
      if (!forward && cursor == old.length - 1) {
        text = text.substring(0, text.length - 1);
      }
      cursor = index;
    } else if (oldValue.selection.isValid &&
        !oldValue.selection.isCollapsed &&
        old.replaceRange(
              oldValue.selection.start,
              oldValue.selection.end,
              '',
            ) ==
            raw) {
      final selection = oldValue.selection;
      final slashes = selection.textInside(old).replaceAll(RegExp('[0-9]'), '');
      text = old.replaceRange(selection.start, selection.end, slashes);
      cursor = selection.start;
    }
    final order = deviceDateOrder;
    final firstWidth = _labels[order[0]]!.length;
    final secondWidth = _labels[order[1]]!.length;
    if (!text.contains('/')) {
      if (text.length > 8) return reject('historyComplete');
      final secondBreak = firstWidth + secondWidth;
      if (text.length >= secondBreak) {
        text = text.replaceRange(secondBreak, secondBreak, '/');
      }
      if (text.length >= firstWidth) {
        text = text.replaceRange(firstWidth, firstWidth, '/');
      }
      cursor +=
          (cursor >= firstWidth ? 1 : 0) + (cursor >= secondBreak ? 1 : 0);
    } else if (text.split('/').length == 2 &&
        text.split('/').last.length == secondWidth &&
        cursor == text.length &&
        text.length > old.length) {
      text += '/';
      cursor++;
    }
    if (text.replaceAll('/', '').isEmpty) return TextEditingValue.empty;
    if (text.split('/').length > 3) return reject('historyComplete');
    final before = _parts(old, order);
    final parts = _parts(text, order);
    final d = parts['d']!;
    final m = parts['M']!;
    final y = parts['y']!;
    if (d.length > 2 || m.length > 2 || y.length > 4) {
      return reject('historyComplete');
    }
    // Deletion can leave an incomplete fragment (04 -> 4). It must not
    // block editing a different field, even for a same-length replacement.
    bool entering(String field) =>
        before[field] != parts[field] &&
        parts[field]!.length >= before[field]!.length;
    final day = int.tryParse(d) ?? 0;
    final month = int.tryParse(m) ?? 0;
    if (d.length == 2 && (day == 0 || day > 31) ||
        d.length == 1 && day > 3 && entering('d')) {
      return reject('historyDayLimit');
    }
    if (m.length == 2 && (month == 0 || month > 12) ||
        m.length == 1 && month > 1 && entering('M')) {
      return reject('historyMonthLimit');
    }
    final year = y.length == 4 ? int.parse(y) : null;
    if (d.length == 2 && m.length == 2) {
      // Year 2000 permits 29 February until the actual year is known.
      final max = DateUtils.getDaysInMonth(year ?? 2000, month);
      if (day > max) {
        if (month == 2 && day == 29) return reject('historyLeap', [y]);
        return reject('historyMonthDays', [
          '$month',
          if (month == 2 && year != null) y,
          '$max',
        ]);
      }
    }
    if (y.isNotEmpty && y.length < 4 && entering('y')) {
      if (int.parse(y.padRight(4, '0')) > today.year) {
        return reject('historyFuture');
      }
    }
    final value = parse(text);
    if (year == 0) {
      return reject('historyEarliest');
    }
    if (value != null && value.isAfter(today) ||
        year != null && year > today.year) {
      return reject('historyFuture');
    }
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: cursor.clamp(0, text.length)),
    );
  }
}

class HistoryDateError {
  const HistoryDateError(this.key, [this.args = const []]);
  final String key;
  final List<String> args;

  String message(BuildContext context, MaterialLocalizations locale) {
    if (key == 'historyEarliest') {
      return tr(key, args: [HistoryDateFormatter.format(firstHistoryDay)]);
    }
    if (key == 'historyMonthDays') {
      final withYear = args.length == 3;
      final month = DateTime(
        withYear ? int.parse(args[1]) : 2000,
        int.parse(args.first),
      );
      final language = Localizations.localeOf(context).languageCode;
      final label = withYear
          ? locale.formatMonthYear(month)
          : DateFormat.MMMM(DateFormat.localeExists(language) ? language : 'en')
                .format(month);
      return tr(key, args: [label, args.last]);
    }
    if (key == 'historyComplete') {
      return '${tr(key)} (${HistoryDateFormatter.hint})';
    }
    return tr(key, args: args);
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
    this.onDraftChanged,
  });

  final Map<DateTime, int> counts;
  final DateTimeRange? range;
  final bool reduceMotion;
  final ValueChanged<DateTimeRange?> onChanged;
  final ValueChanged<bool>? onDraftChanged;

  @override
  State<HistoryCalendar> createState() => HistoryCalendarState();
}

class HistoryCalendarState extends State<HistoryCalendar>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  late final AnimationController _expansion;
  late final CurvedAnimation _height;
  bool get _reduce =>
      widget.reduceMotion || MediaQuery.disableAnimationsOf(context);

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
  HistoryDateError? _error;
  TextEditingController? _invalidField;
  final _startFocus = FocusNode();
  MaterialLocalizations? _locale;
  String? _order;

  @override
  void initState() {
    super.initState();
    _expansion = AnimationController(
      vsync: this,
      duration: kM3eGroupExpandDuration,
      reverseDuration: kM3eGroupCollapseDuration,
    );
    _height = CurvedAnimation(
      parent: _expansion,
      curve: kM3eGroupTransitionCurve,
    );
    _startFocus.addListener(_focusChanged);
    _endFocus.addListener(_focusChanged);
    _rangeMode = widget.range?.start != widget.range?.end;
    _month =
        widget.range?.start ?? widget.counts.keys.firstOrNull ?? DateTime.now();
    WidgetsBinding.instance.addObserver(this);
    _refreshBounds();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    watchDeviceDateOrder(context);
    _locale = MaterialLocalizations.of(context);
    final previous = _order;
    _order = deviceDateOrder;
    if (previous == null) {
      _syncFields(widget.range);
    } else if (previous != _order) {
      for (final controller in [_start, _end]) {
        controller.text = HistoryDateFormatter.reorder(
          controller.text,
          previous,
        );
      }
      _error = null;
    }
  }

  @override
  void didUpdateWidget(HistoryCalendar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.range != oldWidget.range && !_editing) {
      if (widget.range == null) _anchor = null;
      _syncFields(widget.range);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _midnight?.cancel();
    _height.dispose();
    _expansion.dispose();
    _startFocus.dispose();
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
    _invalidField = null;
    _editing = false;
  }

  void _select(DateTimeRange? range, {DateTime? anchor}) {
    FocusScope.of(context).unfocus();
    setState(() {
      _anchor = anchor;
      _syncFields(range);
    });
    widget.onDraftChanged?.call(anchor != null);
    widget.onChanged(range);
  }

  void _showError(TextEditingController controller, HistoryDateError error) {
    // A formatter rejection returns the previous value. Only onChanged
    // may start a draft, otherwise a valid applied filter would disappear.
    setState(() {
      _error = error;
      _invalidField = controller;
    });
  }

  void _validatePartial(TextEditingController controller) {
    final value = controller.text;
    if (value.isEmpty || HistoryDateFormatter.parse(value) != null) return;
    final parts = HistoryDateFormatter._parts(value, deviceDateOrder);
    final needsYear =
        parts['d']!.length == 2 &&
        parts['M']!.length == 2 &&
        parts['y']!.length < 4;
    _showError(
      controller,
      HistoryDateError(needsYear ? 'historyYear' : 'historyComplete'),
    );
  }

  void _focusChanged() {
    if (!mounted) return;
    if (!_editing &&
        _invalidField != null &&
        !(_invalidField == _start ? _startFocus : _endFocus).hasFocus) {
      _error = null;
      _invalidField = null;
    }
    if (_editing && _error == null) {
      if (!_startFocus.hasFocus) _validatePartial(_start);
      if (_rangeMode && !_endFocus.hasFocus) _validatePartial(_end);
    }
    setState(() {});
  }

  bool get _canApply {
    if (_error != null) return false;
    final start = HistoryDateFormatter.parse(_start.text);
    final end = _rangeMode ? HistoryDateFormatter.parse(_end.text) : start;
    return start != null &&
        end != null &&
        selectableHistoryDay(start, _today) &&
        selectableHistoryDay(end, _today) &&
        !end.isBefore(start);
  }

  void _submit() {
    final start = HistoryDateFormatter.parse(_start.text);
    final end = _rangeMode ? HistoryDateFormatter.parse(_end.text) : start;
    if (start == null || end == null) {
      final field = start == null ? _start : _end;
      if (field.text.isEmpty) {
        _showError(field, const HistoryDateError('historyComplete'));
      } else {
        _validatePartial(field);
      }
      return;
    }
    if (end.isBefore(start)) {
      _showError(_end, const HistoryDateError('historyEndOrder'));
      return;
    }
    if (!_canApply) return;
    _month = start;
    _select(DateTimeRange(start: start, end: end));
  }

  Widget _field(TextEditingController controller, String label) {
    final from = _rangeMode && controller == _start;
    final invalid = _error != null && _invalidField == controller;
    final theme = Theme.of(context);
    final decoration = appPageOutlinedInputDecoration(
      context,
      labelText: label,
      hintText: HistoryDateFormatter.hint,
      isDense: true,
      showOutline: invalid,
    );
    return TextField(
      controller: controller,
      focusNode: controller == _end ? _endFocus : _startFocus,
      keyboardType: TextInputType.number,
      inputFormatters: [
        HistoryDateFormatter(
          today: _today,
          onInvalid: (error) => _showError(controller, error),
        ),
      ],
      textDirection: TextDirection.ltr,
      onTapOutside: (_) => FocusScope.of(context).unfocus(),
      textInputAction: from ? TextInputAction.next : TextInputAction.done,
      style: theme.textTheme.bodyMedium,
      decoration: decoration.copyWith(
        floatingLabelBehavior: FloatingLabelBehavior.always,
        floatingLabelStyle: invalid
            ? TextStyle(color: theme.colorScheme.error)
            : null,
        enabledBorder: invalid ? decoration.errorBorder : null,
        focusedBorder: invalid ? decoration.focusedErrorBorder : null,
      ),
      onChanged: (value) {
        setState(() {
          _editing = true;
          _error = null;
          _anchor = null;
        });
        if (_start.text.isEmpty && _end.text.isEmpty) {
          _editing = false;
          widget.onDraftChanged?.call(false);
          widget.onChanged(null);
          return;
        }
        widget.onDraftChanged?.call(true);
        final date = HistoryDateFormatter.parse(value);
        if (date == null) return;
        if (from && _end.text.isEmpty) {
          _month = date;
          _anchor = date;
          _endFocus.requestFocus();
          return;
        }
        if (!_rangeMode ||
            (_start.text.length == 10 && _end.text.length == 10)) {
          _submit();
        }
      },
      onSubmitted: (_) {
        if (_error != null) return;
        if (from && _end.text.isEmpty) {
          _validatePartial(_start);
        } else {
          _submit();
        }
      },
    );
  }

  Widget _feedback(ThemeData theme, MaterialLocalizations locale, bool reduce) {
    final error = _error;
    final visible = error != null || _startFocus.hasFocus || _endFocus.hasFocus;
    final color = error == null
        ? theme.colorScheme.onSurfaceVariant
        : theme.colorScheme.error;
    return AnimatedSize(
      duration: reduce ? Duration.zero : kM3eGroupExpandDuration,
      curve: kM3eGroupTransitionCurve,
      alignment: AlignmentDirectional.topStart,
      child: !visible
          ? const SizedBox(width: double.infinity)
          : Semantics(
              liveRegion: error != null,
              child: Padding(
                padding: const EdgeInsetsDirectional.only(
                  top: 8,
                  start: 8,
                  end: 8,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      error == null
                          ? Icons.info_outline_rounded
                          : Icons.error_outline_rounded,
                      color: color,
                      size: 16,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        error?.message(context, locale) ??
                            '${HistoryDateFormatter.hint} · ${tr("updateHistoryToday")} ${HistoryDateFormatter.format(_today)}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: color,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final locale = _locale!;
    final theme = Theme.of(context);
    final reduce = _reduce;
    final duration = reduce
        ? Duration.zero
        : _expanded
        ? kM3eGroupExpandDuration
        : kM3eGroupCollapseDuration;
    final range = widget.range;
    final dayLabel = tr('historySingleDate');
    final rangeLabel = tr('historyDateRange');
    final summary = range == null
        ? tr('historyChooseDate')
        : HistoryDateFormatter.summary(range);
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
          SizeTransition(
            sizeFactor: _height,
            alignment: Alignment.topCenter,
            child: !_expanded && _expansion.isDismissed
                ? const SizedBox(width: double.infinity)
                : IgnorePointer(
                    ignoring: !_expanded,
                    child: Column(
                      children: [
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
                                      ? Column(
                                          spacing: 8,
                                          children: [start, end],
                                        )
                                      : Row(
                                          spacing: 8,
                                          children: [
                                            Expanded(child: start),
                                            Expanded(child: end),
                                          ],
                                        ),
                                ),
                                if (_editing ||
                                    (range == null &&
                                        (_startFocus.hasFocus ||
                                            _endFocus.hasFocus)))
                                  IconButton(
                                    tooltip: locale.okButtonLabel,
                                    icon: const Icon(Icons.check_rounded),
                                    onPressed: _canApply ? _submit : null,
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
                        _feedback(theme, locale, reduce),
                        _calendar(locale),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  void _toggle() {
    if (_expanded) {
      unawaited(collapse());
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => _expanded = true);
    if (_reduce) {
      _expansion.value = 1;
    } else {
      unawaited(_expansion.forward());
    }
  }

  /// Finish closing before the parent deletes the selected rows.
  Future<void> collapse() async {
    if (!_expanded) return;
    FocusScope.of(context).unfocus();
    if (_anchor != null || _editing) _select(null);
    _error = null;
    _invalidField = null;
    setState(() => _expanded = false);
    if (_reduce) {
      _expansion.value = 0;
    } else {
      try {
        await _expansion.reverse().orCancel;
      } on TickerCanceled {
        return;
      }
    }
    if (mounted) setState(() {});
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
                      _day(DateTime(_month.year, _month.month, day), today),
                ],
              ),
          ],
        ),
      ],
    );
  }

  Widget _day(DateTime day, DateTime today) {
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
                // Reserve the badge slot so clearing history never shifts the grid.
                const SizedBox(height: 4),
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
                const SizedBox(height: 4),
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
