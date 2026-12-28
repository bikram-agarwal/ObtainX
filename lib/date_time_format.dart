import 'package:flutter/widgets.dart';

/// Year, month, day: the order used until the phone says otherwise (and in
/// tests, which have no platform side).
const String _isoDateOrder = 'yMd';

final ValueNotifier<String> _systemDateOrder = ValueNotifier<String>(
  _isoDateOrder,
);

final ValueNotifier<int?> _systemFirstDayOfWeek = ValueNotifier<int?>(null);

final Listenable _deviceDateSettingsListenable = Listenable.merge(<Listenable>[
  _systemDateOrder,
  _systemFirstDayOfWeek,
]);

/// Android's validated field order, shared by numeric input and display.
/// Call [watchDeviceDateOrder] in widgets that read it.
String get deviceDateOrder => _systemDateOrder.value;

/// Android's first day of the week (0 = Sunday .. 6 = Saturday), or null to
/// fall back to [MaterialLocalizations.firstDayOfWeekIndex].
int? get deviceFirstDayOfWeek => _systemFirstDayOfWeek.value;

/// Sets the order [formatDeviceOrderedNumericDate] uses, as Android's
/// `DateFormat.getDateFormatOrder` reports it (e.g. "dMy") for ObtainX's
/// language from Android's per-app setting, with the phone's region when that
/// language names none, or else for the phone's own language and region. The app's language used to decide this, which put the
/// month first for English outside the US and for languages whose date-field
/// hint doesn't use the letters d and m (#355). Anything other than one each
/// of d, M and y keeps year-month-day.
void setSystemDateOrder(String? order) {
  final bool valid =
      order != null &&
      order.length == 3 &&
      order.contains('d') &&
      order.contains('M') &&
      order.contains('y');
  _systemDateOrder.value = valid ? order : _isoDateOrder;
}

/// Sets the system first day of the week (0 = Sunday .. 6 = Saturday).
/// Values outside 0..6 clear the override so callers fall back to the locale.
void setSystemFirstDayOfWeek(int? dayIndex) {
  _systemFirstDayOfWeek.value =
      dayIndex != null && dayIndex >= 0 && dayIndex <= 6 ? dayIndex : null;
}

/// Rebuilds the widgets below that called [watchDeviceDateOrder] when the
/// phone's date order or first day of week changes, so dates and calendars
/// already on screen follow a language or regional preference change made
/// while ObtainX is open.
class DeviceDateOrderScope extends InheritedNotifier<Listenable> {
  DeviceDateOrderScope({super.key, required super.child})
    : super(notifier: _deviceDateSettingsListenable);
}

/// Makes the widget building with [context] rebuild when the phone's date
/// order changes. Call it from build, before [formatDeviceOrderedNumericDate].
void watchDeviceDateOrder(BuildContext context) {
  context.dependOnInheritedWidgetOfExactType<DeviceDateOrderScope>();
}

/// Formats a numeric date in the phone's day/month/year order, omitting the
/// year when [dateTime] falls within the current year.
String formatDeviceOrderedNumericDate(DateTime dateTime, {DateTime? now}) {
  final DateTime local = dateTime.toLocal();
  final DateTime localNow = (now ?? DateTime.now()).toLocal();
  final bool showYear = local.year != localNow.year;
  final String day = local.day.toString().padLeft(2, '0');
  final String month = local.month.toString().padLeft(2, '0');
  return [
    for (final String field in _systemDateOrder.value.split(''))
      if (field == 'd')
        day
      else if (field == 'M')
        month
      else if (showYear)
        '${local.year}',
  ].join('-');
}
