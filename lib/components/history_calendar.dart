import 'dart:async';

import 'package:easy_localization/easy_localization.dart' show tr;
import 'package:intl/intl.dart' show DateFormat;
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/date_time_format.dart';
import 'package:obtainium/providers/settings_provider.dart'
    show hapticSelection;
import 'package:obtainium/theme/m3e_expressive_list.dart';

/// The full positive four-digit Gregorian year range, including imports
/// that predate this installation. Use local calendar days through today.
final DateTime firstHistoryDay = DateTime(1);

bool selectableHistoryDay(DateTime day, DateTime today) =>
    !day.isBefore(firstHistoryDay) && !day.isAfter(today);

/// Formats numeric dates and ranges for history summaries and confirmation
/// dialogs using the device's configured date order.
class HistoryDateFormatter {
  const HistoryDateFormatter._();

  static const Map<String, int> _fieldWidths = {'d': 2, 'M': 2, 'y': 4};

  static String summary(DateTimeRange range) => range.start == range.end
      ? format(range.start)
      : '${format(range.start)} – ${format(range.end)}';

  static String format(DateTime date) {
    final Map<String, int> fields = {
      'd': date.day,
      'M': date.month,
      'y': date.year,
    };
    return deviceDateOrder
        .split('')
        .map(
          (String field) =>
              fields[field].toString().padLeft(_fieldWidths[field]!, '0'),
        )
        .join('/');
  }

  /// Compact label for the top Date filter chip (e.g. "Dec 23" or "Dec 16–24").
  static String chipLabel(DateTimeRange range, Locale locale, {DateTime? now}) {
    final DateTime localNow = (now ?? DateTime.now()).toLocal();
    String? localeName;
    try {
      final String languageTag = locale.toLanguageTag();
      if (DateFormat.localeExists(languageTag)) {
        localeName = languageTag;
      } else if (DateFormat.localeExists(locale.languageCode)) {
        localeName = locale.languageCode;
      }
    } catch (_) {
      // intl date symbols may not be initialized in standalone tests; fall back
      // to DateFormat's built-in default locale.
    }
    final DateTime start = range.start;
    final DateTime end = range.end;
    final DateFormat monthDay = DateFormat.MMMd(localeName);
    final DateFormat yearMonthDay = DateFormat.yMMMd(localeName);

    if (start == end) {
      return start.year == localNow.year
          ? monthDay.format(start)
          : yearMonthDay.format(start);
    }
    if (start.year == end.year && start.month == end.month) {
      return start.year == localNow.year
          ? '${monthDay.format(start)}–${end.day}'
          : '${monthDay.format(start)}–${end.day}, ${start.year}';
    }
    if (start.year == end.year) {
      return start.year == localNow.year
          ? '${monthDay.format(start)}–${monthDay.format(end)}'
          : '${monthDay.format(start)}–${yearMonthDay.format(end)}';
    }
    return '${yearMonthDay.format(start)}–${yearMonthDay.format(end)}';
  }
}

/// The history provider has already grouped timestamps by local calendar day.
/// Compare those dates directly to avoid assuming every day lasts 24 hours.
bool historyDayInRange(DateTime day, DateTimeRange? range) =>
    range != null && !day.isBefore(range.start) && !day.isAfter(range.end);

/// Builds an inclusive, order-independent date range between [anchor] and [day].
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
    this.initiallyExpanded = true,
  });

  final Map<DateTime, int> counts;
  final DateTimeRange? range;
  final bool reduceMotion;
  final ValueChanged<DateTimeRange?> onChanged;
  final bool initiallyExpanded;

  @override
  State<HistoryCalendar> createState() => HistoryCalendarState();
}

class HistoryCalendarState extends State<HistoryCalendar>
    with WidgetsBindingObserver {
  static const double _cellHeight = 38;
  static const double _pillHeight = 36;

  final GlobalKey _gridKey = GlobalKey();

  Timer? _midnightTimer;
  late DateTime _today;
  late DateTime _cursor;
  late bool _expanded;
  DateTime? _dragAnchor;
  DateTime? _dragLastDay;
  MaterialLocalizations? _locale;

  bool get _reduce =>
      widget.reduceMotion || MediaQuery.disableAnimationsOf(context);

  void _refreshBounds() {
    final DateTime now = DateTime.now();
    _today = DateUtils.dateOnly(now);
    _midnightTimer?.cancel();
    final DateTime tomorrow = DateTime(now.year, now.month, now.day + 1);
    _midnightTimer = Timer(tomorrow.difference(now), () {
      if (mounted) setState(_refreshBounds);
    });
    if (_cursor.isAfter(_today)) _cursor = _today;
    if (_cursor.isBefore(firstHistoryDay)) _cursor = firstHistoryDay;
  }

  @override
  void initState() {
    super.initState();
    _expanded = widget.initiallyExpanded;
    final DateTime initial =
        widget.range?.end ?? widget.counts.keys.firstOrNull ?? DateTime.now();
    _cursor = DateUtils.dateOnly(initial);
    WidgetsBinding.instance.addObserver(this);
    _refreshBounds();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    watchDeviceDateOrder(context);
    _locale = MaterialLocalizations.of(context);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) setState(_refreshBounds);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _midnightTimer?.cancel();
    super.dispose();
  }

  /// Collapses the month grid to the compact 7-day week strip.
  void collapse() {
    if (!_expanded || !mounted) return;
    setState(() => _expanded = false);
  }

  void _toggleExpanded() {
    setState(() {
      if (_expanded && widget.range != null) {
        final DateTime rangeEnd = widget.range!.end;
        if (DateUtils.isSameMonth(rangeEnd, _cursor)) {
          _cursor = rangeEnd;
        }
      }
      _expanded = !_expanded;
    });
  }

  DateTime _weekStartFor(DateTime date, int firstDayOfWeekIndex) {
    final int offset = (date.weekday % 7 - firstDayOfWeekIndex + 7) % 7;
    return DateTime(date.year, date.month, date.day - offset);
  }

  List<List<DateTime?>> _buildRows(
    MaterialLocalizations locale,
    int firstDayOfWeekIndex,
  ) {
    if (!_expanded) {
      final DateTime weekStart = _weekStartFor(_cursor, firstDayOfWeekIndex);
      return <List<DateTime?>>[
        <DateTime?>[
          for (int dayOffset = 0; dayOffset < 7; dayOffset++)
            DateTime(
              weekStart.year,
              weekStart.month,
              weekStart.day + dayOffset,
            ),
        ],
      ];
    }

    final int firstOfMonthWeekday =
        DateTime(_cursor.year, _cursor.month).weekday % 7;
    final int firstOffset = (firstOfMonthWeekday - firstDayOfWeekIndex + 7) % 7;
    final int daysInMonth = DateUtils.getDaysInMonth(
      _cursor.year,
      _cursor.month,
    );
    return <List<DateTime?>>[
      for (
        int weekStartDay = 1 - firstOffset;
        weekStartDay <= daysInMonth;
        weekStartDay += 7
      )
        <DateTime?>[
          for (
            int dayNumber = weekStartDay;
            dayNumber < weekStartDay + 7;
            dayNumber++
          )
            dayNumber < 1 || dayNumber > daysInMonth
                ? null
                : DateTime(_cursor.year, _cursor.month, dayNumber),
        ],
    ];
  }

  bool _canStepBackward(int firstDayOfWeekIndex) {
    if (_expanded) {
      return !DateUtils.isSameMonth(_cursor, firstHistoryDay);
    }
    final DateTime weekStart = _weekStartFor(_cursor, firstDayOfWeekIndex);
    return weekStart.isAfter(firstHistoryDay);
  }

  bool _canStepForward(int firstDayOfWeekIndex) {
    if (_expanded) {
      return !DateUtils.isSameMonth(_cursor, _today);
    }
    final DateTime weekStart = _weekStartFor(_cursor, firstDayOfWeekIndex);
    final DateTime weekEnd = DateTime(
      weekStart.year,
      weekStart.month,
      weekStart.day + 6,
    );
    return weekEnd.isBefore(_today);
  }

  void _stepPeriod(int delta) {
    if (_expanded) {
      final DateTime targetMonth = DateUtils.addMonthsToMonthDate(
        _cursor,
        delta,
      );
      final DateTime earliestMonth = DateTime(
        firstHistoryDay.year,
        firstHistoryDay.month,
      );
      if (targetMonth.isAfter(_today) || targetMonth.isBefore(earliestMonth)) {
        return;
      }
      setState(() {
        _cursor = DateUtils.isSameMonth(targetMonth, _today)
            ? _today
            : targetMonth;
      });
      return;
    }

    DateTime targetWeekDay = DateTime(
      _cursor.year,
      _cursor.month,
      _cursor.day + (delta * 7),
    );
    if (targetWeekDay.isAfter(_today)) targetWeekDay = _today;
    if (targetWeekDay.isBefore(firstHistoryDay)) {
      targetWeekDay = firstHistoryDay;
    }
    if (targetWeekDay == _cursor) return;
    setState(() => _cursor = targetWeekDay);
  }

  DateTime? _dayAt(
    Offset localPosition,
    List<List<DateTime?>> rows,
    TextDirection textDirection,
  ) {
    final RenderBox? gridBox =
        _gridKey.currentContext?.findRenderObject() as RenderBox?;
    if (gridBox == null || rows.isEmpty) return null;
    final Size gridSize = gridBox.size;
    if (gridSize.width <= 0 ||
        gridSize.height <= 0 ||
        localPosition.dx < 0 ||
        localPosition.dx >= gridSize.width ||
        localPosition.dy < 0 ||
        localPosition.dy >= gridSize.height) {
      return null;
    }
    final int rawColumn = (localPosition.dx / (gridSize.width / 7))
        .floor()
        .clamp(0, 6);
    final int column = textDirection == TextDirection.rtl
        ? 6 - rawColumn
        : rawColumn;
    final int row = (localPosition.dy / (gridSize.height / rows.length))
        .floor()
        .clamp(0, rows.length - 1);
    final DateTime? candidate = rows[row][column];
    if (candidate == null || !selectableHistoryDay(candidate, _today)) {
      return null;
    }
    return candidate;
  }

  void _selectSingleDay(DateTime day) {
    if (!selectableHistoryDay(day, _today)) return;
    _cursor = day;
    widget.onChanged(DateTimeRange(start: day, end: day));
  }

  void _onDragDown(
    DragDownDetails details,
    List<List<DateTime?>> rows,
    TextDirection textDirection,
  ) {
    _dragAnchor = _dayAt(details.localPosition, rows, textDirection);
    _dragLastDay = _dragAnchor;
  }

  void _onDragStart(
    DragStartDetails details,
    List<List<DateTime?>> rows,
    TextDirection textDirection,
  ) {
    final DateTime? hovered = _dayAt(
      details.localPosition,
      rows,
      textDirection,
    );
    _dragAnchor ??= hovered;
    final DateTime? anchor = _dragAnchor;
    if (anchor == null) return;
    final DateTime target = hovered ?? anchor;
    if (target != _dragLastDay) {
      _dragLastDay = target;
      hapticSelection();
    }
    _cursor = target;
    widget.onChanged(historySelection(anchor, target));
  }

  void _onDragUpdate(
    DragUpdateDetails details,
    List<List<DateTime?>> rows,
    TextDirection textDirection,
  ) {
    final DateTime? anchor = _dragAnchor;
    if (anchor == null) return;
    final DateTime? hovered = _dayAt(
      details.localPosition,
      rows,
      textDirection,
    );
    if (hovered == null || hovered == _dragLastDay) return;
    _dragLastDay = hovered;
    _cursor = hovered;
    hapticSelection();
    widget.onChanged(historySelection(anchor, hovered));
  }

  void _onDragEnd(DragEndDetails _) {
    _dragAnchor = null;
    _dragLastDay = null;
  }

  @override
  Widget build(BuildContext context) {
    final MaterialLocalizations locale = _locale!;
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final TextDirection textDirection = Directionality.of(context);
    final bool reduce = _reduce;
    final Duration duration = reduce
        ? Duration.zero
        : _expanded
        ? kM3eGroupExpandDuration
        : kM3eGroupCollapseDuration;
    final int firstWeekdayIndex =
        deviceFirstDayOfWeek ?? locale.firstDayOfWeekIndex;
    final List<List<DateTime?>> rows = _buildRows(locale, firstWeekdayIndex);

    final Widget dateGrid = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragDown: (DragDownDetails details) =>
          _onDragDown(details, rows, textDirection),
      onHorizontalDragStart: (DragStartDetails details) =>
          _onDragStart(details, rows, textDirection),
      onHorizontalDragUpdate: (DragUpdateDetails details) =>
          _onDragUpdate(details, rows, textDirection),
      onHorizontalDragEnd: _onDragEnd,
      onVerticalDragDown: _expanded
          ? (DragDownDetails details) =>
                _onDragDown(details, rows, textDirection)
          : null,
      onVerticalDragStart: _expanded
          ? (DragStartDetails details) =>
                _onDragStart(details, rows, textDirection)
          : null,
      onVerticalDragUpdate: _expanded
          ? (DragUpdateDetails details) =>
                _onDragUpdate(details, rows, textDirection)
          : null,
      onVerticalDragEnd: _expanded ? _onDragEnd : null,
      child: Table(
        key: _gridKey,
        children: <TableRow>[
          for (final List<DateTime?> weekRow in rows)
            TableRow(
              children: <Widget>[
                for (int columnIndex = 0; columnIndex < 7; columnIndex++)
                  if (weekRow[columnIndex] == null)
                    const SizedBox(height: _cellHeight)
                  else
                    _buildDayCell(
                      weekRow[columnIndex]!,
                      columnIndex,
                      theme,
                      scheme,
                      locale,
                    ),
              ],
            ),
        ],
      ),
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 20,
                tooltip: locale.previousMonthTooltip,
                onPressed: _canStepBackward(firstWeekdayIndex)
                    ? () => _stepPeriod(-1)
                    : null,
                icon: const Icon(Icons.chevron_left_rounded),
              ),
              Flexible(
                child: Semantics(
                  liveRegion: true,
                  header: true,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      locale.formatMonthYear(_cursor),
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 20,
                tooltip: locale.nextMonthTooltip,
                onPressed: _canStepForward(firstWeekdayIndex)
                    ? () => _stepPeriod(1)
                    : null,
                icon: const Icon(Icons.chevron_right_rounded),
              ),
              const Spacer(),
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 20,
                tooltip: _expanded
                    ? locale.expandedIconTapHint
                    : locale.collapsedIconTapHint,
                icon: AnimatedRotation(
                  turns: _expanded ? 0.5 : 0,
                  duration: duration,
                  curve: kM3eGroupTransitionCurve,
                  child: const Icon(Icons.expand_more_rounded),
                ),
                onPressed: _toggleExpanded,
              ),
            ],
          ),
          if (_expanded)
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Table(
                children: <TableRow>[
                  TableRow(
                    children: <Widget>[
                      for (
                        int weekdayOffset = 0;
                        weekdayOffset < 7;
                        weekdayOffset++
                      )
                        Center(
                          child: Text(
                            locale.narrowWeekdays[(firstWeekdayIndex +
                                    weekdayOffset) %
                                7],
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          if (reduce)
            dateGrid
          else
            AnimatedSize(
              duration: duration,
              curve: kM3eGroupTransitionCurve,
              alignment: Alignment.topCenter,
              child: dateGrid,
            ),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              tr('historyCalendarHint'),
              style: theme.textTheme.bodySmall?.copyWith(
                fontSize: 11,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.78),
              ),
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDayCell(
    DateTime day,
    int columnIndex,
    ThemeData theme,
    ColorScheme scheme,
    MaterialLocalizations locale,
  ) {
    final DateTimeRange? range = widget.range;
    final bool enabled = selectableHistoryDay(day, _today);
    final bool selected = enabled && historyDayInRange(day, range);
    final bool isMultiDayRange =
        selected && range != null && range.start != range.end;
    final bool isEdge = enabled && (day == range?.start || day == range?.end);
    final bool isToday = day == _today;
    final int? count = enabled ? widget.counts[day] : null;
    final String? countText = count == null
        ? null
        : locale.formatDecimal(count);
    final String semanticLabel = locale.formatFullDate(day);
    final Color dayTextColor = !enabled
        ? theme.disabledColor
        : isEdge
        ? scheme.onPrimary
        : selected
        ? scheme.onSecondaryContainer
        : isToday
        ? scheme.primary
        : scheme.onSurface;
    final Color badgeTextColor = isEdge
        ? scheme.onPrimary.withValues(alpha: 0.9)
        : selected
        ? scheme.onSecondaryContainer.withValues(alpha: 0.85)
        : scheme.onSurfaceVariant;
    final Color badgeBackgroundColor = isEdge
        ? scheme.onPrimary.withValues(alpha: 0.18)
        : selected
        ? scheme.onSecondaryContainer.withValues(alpha: 0.12)
        : scheme.surfaceContainerHighest.withValues(alpha: 0.85);

    final BorderRadius pillBorderRadius = BorderRadius.circular(12);

    return Semantics(
      button: true,
      enabled: enabled,
      selected: selected,
      label: countText == null ? semanticLabel : '$semanticLabel, $countText',
      excludeSemantics: true,
      onTap: enabled ? () => _selectSingleDay(day) : null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? () => _selectSingleDay(day) : null,
        child: SizedBox(
          height: _cellHeight,
          child: Stack(
            alignment: Alignment.center,
            children: <Widget>[
              const SizedBox(width: double.infinity, height: _cellHeight),
              if (isMultiDayRange)
                Positioned.fill(
                  top: (_cellHeight - _pillHeight) / 2,
                  bottom: (_cellHeight - _pillHeight) / 2,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Expanded(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: day == range.start
                                ? Colors.transparent
                                : scheme.secondaryContainer,
                            borderRadius: columnIndex == 0
                                ? const BorderRadiusDirectional.horizontal(
                                    start: Radius.circular(10),
                                  )
                                : BorderRadius.zero,
                          ),
                        ),
                      ),
                      Expanded(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: day == range.end
                                ? Colors.transparent
                                : scheme.secondaryContainer,
                            borderRadius: columnIndex == 6
                                ? const BorderRadiusDirectional.horizontal(
                                    end: Radius.circular(10),
                                  )
                                : BorderRadius.zero,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              Material(
                type: MaterialType.transparency,
                child: Ink(
                  width: 36,
                  height: _pillHeight,
                  decoration: ShapeDecoration(
                    color: isEdge ? scheme.primary : Colors.transparent,
                    shape: _SmoothDateHighlightBorder(
                      borderRadius: pillBorderRadius,
                      side: isToday && !isEdge
                          ? BorderSide(color: scheme.primary)
                          : BorderSide.none,
                    ),
                  ),
                  child: InkWell(
                    onTap: enabled ? () => _selectSingleDay(day) : null,
                    customBorder: RoundedSuperellipseBorder(
                      borderRadius: pillBorderRadius,
                    ),
                    child: Stack(
                      alignment: Alignment.center,
                      children: <Widget>[
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              locale.formatDecimal(day.day),
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontSize: 13,
                                height: 1.0,
                                color: dayTextColor,
                                fontWeight: isEdge || isToday
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                        if (countText != null)
                          Positioned(
                            bottom: 1,
                            left: 2,
                            right: 2,
                            child: Center(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 3.5,
                                    vertical: 0.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: badgeBackgroundColor,
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    countText,
                                    style: TextStyle(
                                      fontSize: 8.5,
                                      height: 1.0,
                                      fontWeight: FontWeight.w600,
                                      color: badgeTextColor,
                                      fontFeatures: const <FontFeature>[
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SmoothDateHighlightBorder extends RoundedSuperellipseBorder {
  const _SmoothDateHighlightBorder({required super.borderRadius, super.side});

  @override
  void paintInterior(
    Canvas canvas,
    Rect rect,
    Paint paint, {
    TextDirection? textDirection,
  }) {
    // Blend the superellipse edge on Impeller to avoid jagged corners (matches
    // the FAB fix in ui_widgets.dart).
    super.paintInterior(
      canvas,
      rect,
      Paint()
        ..color = paint.color
        ..isAntiAlias = true
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 0.35),
      textDirection: textDirection,
    );
  }

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    if (side.style == BorderStyle.none) return;
    final Paint strokePaint = side.toPaint()
      ..isAntiAlias = true
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 0.35);
    canvas.drawPath(
      getOuterPath(rect.deflate(side.width / 2), textDirection: textDirection),
      strokePaint,
    );
  }
}
