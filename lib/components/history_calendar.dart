import 'package:material_ui/material_ui.dart';
import 'package:obtainium/theme/app_form_field_styles.dart';
import 'package:obtainium/theme/m3e_expressive_list.dart';

/// The history provider has already grouped timestamps by local calendar day.
/// Compare those dates directly to avoid assuming every day lasts 24 hours.
bool historyDayInRange(DateTime day, DateTimeRange? range) =>
    range != null && !day.isBefore(range.start) && !day.isAfter(range.end);

/// First tap filters immediately. A second tap completes the range, in either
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

class _HistoryCalendarState extends State<HistoryCalendar> {
  final _start = TextEditingController();
  final _end = TextEditingController();
  late DateTime _month;
  DateTime? _anchor;
  bool _expanded = false;
  bool _editing = false;
  String? _error;
  MaterialLocalizations? _locale;

  @override
  void initState() {
    super.initState();
    _month =
        widget.range?.start ?? widget.counts.keys.firstOrNull ?? DateTime.now();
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
    _start.dispose();
    _end.dispose();
    super.dispose();
  }

  void _syncFields(DateTimeRange? range) {
    _start.text = range == null ? '' : _locale!.formatCompactDate(range.start);
    _end.text = range == null || range.start == range.end
        ? ''
        : _locale!.formatCompactDate(range.end);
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
    final start = locale.parseCompactDate(from.isEmpty ? to : from);
    final end = to.isEmpty ? start : locale.parseCompactDate(to);
    if (start == null || end == null) {
      setState(() => _error = locale.invalidDateFormatLabel);
    } else if (end.isBefore(start)) {
      setState(() => _error = locale.invalidDateRangeLabel);
    } else {
      _month = start;
      _select(DateTimeRange(start: start, end: end));
    }
  }

  Widget _field(TextEditingController controller, String label) {
    return TextField(
      controller: controller,
      keyboardType: TextInputType.datetime,
      textInputAction: TextInputAction.done,
      style: Theme.of(context).textTheme.bodyMedium,
      decoration: appPageOutlinedInputDecoration(
        context,
        labelText: label,
        hintText: _locale!.dateHelpText,
        isDense: true,
      ),
      onChanged: (_) {
        if (!_editing || _error != null) {
          setState(() {
            _editing = true;
            _error = null;
          });
        }
      },
      onSubmitted: (_) => _submit(),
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
    return Padding(
      padding: const EdgeInsets.all(kM3eSettingsCardTrailingInset),
      child: Column(
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final start = _field(_start, locale.dateRangeStartLabel);
              final end = _field(_end, locale.dateRangeEndLabel);
              final scale = MediaQuery.textScalerOf(context);
              final stack =
                  constraints.maxWidth <
                  2 * kMinInteractiveDimension + scale.scale(224);
              return Row(
                children: [
                  Expanded(
                    child: stack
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
                  else if (widget.range != null)
                    IconButton(
                      tooltip: locale.clearButtonTooltip,
                      icon: const Icon(Icons.clear_rounded),
                      onPressed: () => _select(null),
                    ),
                  IconButton(
                    tooltip: _expanded
                        ? locale.expandedIconTapHint
                        : locale.collapsedIconTapHint,
                    icon: AnimatedRotation(
                      turns: _expanded ? 0.5 : 0,
                      duration: duration,
                      curve: kM3eGroupTransitionCurve,
                      child: const Icon(Icons.expand_more_rounded),
                    ),
                    onPressed: () => setState(() => _expanded = !_expanded),
                  ),
                ],
              );
            },
          ),
          if (_error != null)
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

  void _moveMonth(int delta) {
    setState(() => _month = DateUtils.addMonthsToMonthDate(_month, delta));
  }

  Widget _calendar(MaterialLocalizations locale) {
    final first = DateUtils.firstDayOffset(_month.year, _month.month, locale);
    final days = DateUtils.getDaysInMonth(_month.year, _month.month);
    final theme = Theme.of(context);
    final today = DateUtils.dateOnly(DateTime.now());
    final start = locale.firstDayOfWeekIndex;
    return Column(
      children: [
        Row(
          children: [
            IconButton(
              tooltip: locale.previousMonthTooltip,
              onPressed: _month.year == 1 && _month.month == 1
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
              onPressed: _month.year == 9999 && _month.month == 12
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
    final selected = historyDayInRange(day, range);
    final edge = day == range?.start || day == range?.end;
    final count = widget.counts[day];
    final label = locale.formatFullDate(day);
    final number = count == null ? null : locale.formatDecimal(count);
    final color = edge
        ? scheme.onPrimary
        : selected
        ? scheme.onSecondaryContainer
        : day == today
        ? scheme.primary
        : scheme.onSurface;
    return Semantics(
      button: true,
      selected: selected,
      label: number == null ? label : '$label, $number',
      excludeSemantics: true,
      onTap: () => _pick(day),
      child: Material(
        color: edge
            ? scheme.primary
            : selected
            ? scheme.secondaryContainer
            : Colors.transparent,
        shape: StadiumBorder(
          side: day == today && !edge
              ? BorderSide(color: scheme.primary)
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _pick(day),
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: kMinInteractiveDimension,
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    locale.formatDecimal(day.day),
                    style: theme.textTheme.bodyMedium?.copyWith(color: color),
                  ),
                ),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Visibility(
                    visible: number != null,
                    maintainSize: true,
                    maintainState: true,
                    maintainAnimation: true,
                    child: Badge(
                      backgroundColor: edge
                          ? scheme.onPrimary
                          : scheme.tertiaryContainer,
                      textColor: edge
                          ? scheme.primary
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
    _select(
      historySelection(_anchor, day),
      anchor: _anchor == null ? day : null,
    );
  }
}
