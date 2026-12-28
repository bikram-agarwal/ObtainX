import 'dart:async' show unawaited;
import 'dart:io' show File;
import 'dart:ui' show PlatformDispatcher, PointerDeviceKind;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:obtainium/app_distribution.dart';
import 'package:obtainium/app_ui_scaling.dart';
import 'package:obtainium/components/legacy_material_bridge.dart';
import 'package:obtainium/components/liquid_glass_surface.dart'
    show AppAlertDialog, liquidGlassFallbackColor, showAppDialog;
import 'package:obtainium/components/tv_focus.dart'
    show TvFocusHighlight, TvPopupFocusObserver;
import 'package:obtainium/pages/home.dart';
import 'package:obtainium/custom_errors.dart' show setAppLocale;
import 'package:obtainium/date_time_format.dart'
    show DeviceDateOrderScope, setSystemDateOrder, setSystemFirstDayOfWeek;
import 'package:obtainium/services/app_language.dart';
import 'package:obtainium/services/bulk_import_service.dart'
    show BulkImportService;
import 'package:obtainium/theme/app_dialog_theme.dart';
import 'package:obtainium/theme/app_segmented_button_theme.dart';
import 'package:obtainium/theme/app_text_button_theme.dart';
import 'package:obtainium/theme/app_theme_accent.dart';
import 'package:obtainium/theme/app_switch_theme.dart';
import 'package:obtainium/theme.dart';
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/providers/logs_provider.dart';
import 'package:obtainium/providers/update_history_provider.dart';
import 'package:obtainium/providers/notifications_provider.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:obtainium/utils/dynamic_color_utils.dart';
import 'package:obtainium/widgets/app_toast.dart';
import 'package:provider/provider.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:workmanager/workmanager.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

/// Esperanto, carried as en-EO (an easy_localization workaround:
/// https://github.com/aissat/easy_localization/issues/220#issuecomment-846035493).
/// Android's per-app language setting can't offer it (AppLanguage).
const Locale esperantoLocale = Locale('en', 'EO');

List<MapEntry<Locale, String>> supportedLocales = const [
  MapEntry(Locale('en'), 'English'),
  MapEntry(Locale('bn'), 'বাংলা'),
  MapEntry(
    Locale.fromSubtags(
      languageCode: 'zh',
      scriptCode: 'Hant',
      countryCode: 'TW',
    ),
    '臺灣話',
  ),
  MapEntry(Locale('zh'), '简体中文'),
  MapEntry(Locale('it'), 'Italiano'),
  MapEntry(Locale('ja'), '日本語'),
  MapEntry(Locale('hu'), 'Magyar'),
  MapEntry(Locale('de'), 'Deutsch'),
  MapEntry(Locale('el'), 'Ελληνικά'),
  MapEntry(Locale('fa'), 'فارسی'),
  MapEntry(Locale('fr'), 'Français'),
  MapEntry(Locale('es'), 'Español'),
  MapEntry(Locale('pl'), 'Polski'),
  MapEntry(Locale('ru'), 'Русский'),
  MapEntry(Locale('bs'), 'Bosanski'),
  MapEntry(Locale('pt', 'BR'), 'Brasileiro'),
  MapEntry(Locale('pt'), 'Português'),
  MapEntry(Locale('cs'), 'Česky'),
  MapEntry(Locale('sv'), 'Svenska'),
  MapEntry(Locale('nl'), 'Nederlands'),
  MapEntry(Locale('vi'), 'Tiếng Việt'),
  MapEntry(Locale('tr'), 'Türkçe'),
  MapEntry(Locale('uk'), 'Українська'),
  MapEntry(Locale('da'), 'Dansk'),
  MapEntry(esperantoLocale, 'Esperanto'),
  MapEntry(Locale('in'), 'Bahasa Indonesia'),
  MapEntry(Locale('ko'), '한국어'),
  MapEntry(Locale('ca'), 'Català'),
  MapEntry(Locale('ar'), 'العربية'),
  MapEntry(Locale('ml'), 'മലയാളം'),
  MapEntry(Locale('gl'), 'Galego'),
];
const fallbackLocale = Locale('en');
const localeDir = 'assets/translations';

final globalNavigatorKey = GlobalKey<NavigatorState>();
final scaffoldMessengerKey = GlobalKey<ScaffoldMessengerState>();
// Lets code outside the shell's subtree (e.g. a pushed folder/app route) reach
// the shell to switch tabs — findAncestorStateOfType can't, since those routes
// are siblings of HomePage under the root navigator, not descendants.
final homePageKey = GlobalKey<HomePageState>();

void installDiagnosticErrorLogging() {
  final logs = LogsProvider(runDefaultClear: false);
  final previousFlutterError = FlutterError.onError;
  final previousPlatformError = PlatformDispatcher.instance.onError;
  unawaited(_recordNativeCrashLogIfPresent(logs));

  FlutterError.onError = (FlutterErrorDetails details) {
    unawaited(
      logs.add(
        _diagnosticErrorMessage(
          'Flutter framework error',
          details.exception,
          details.stack,
          context: details.context?.toDescription(),
          library: details.library,
        ),
        level: LogLevel.error,
      ),
    );
    if (previousFlutterError != null) {
      previousFlutterError(details);
    } else {
      FlutterError.presentError(details);
    }
  };

  PlatformDispatcher.instance.onError = (Object error, StackTrace stackTrace) {
    unawaited(
      logs.add(
        _diagnosticErrorMessage('Uncaught Dart error', error, stackTrace),
        level: LogLevel.error,
      ),
    );
    return previousPlatformError?.call(error, stackTrace) ?? false;
  };
}

Future<void> _recordNativeCrashLogIfPresent(LogsProvider logs) async {
  final nativeCrashLog = await NativeFeatures.consumeNativeCrashLog();
  if (nativeCrashLog == null) return;
  await logs.add(
    'Native crash from previous run:\n$nativeCrashLog',
    level: LogLevel.error,
  );
}

String _diagnosticErrorMessage(
  String label,
  Object error,
  StackTrace? stackTrace, {
  String? context,
  String? library,
}) {
  final buffer = StringBuffer(label)..writeln(': $error');
  if (library != null && library.isNotEmpty) {
    buffer.writeln('Library: $library');
  }
  if (context != null && context.isNotEmpty) {
    buffer.writeln('Context: $context');
  }
  if (stackTrace != null) {
    buffer.writeln(stackTrace);
  }
  return buffer.toString().trimRight();
}

/// Unique task name used by WorkManager for periodic background update checks.
const _workManagerTaskName = 'obtainiumBgUpdateCheck';

/// How often the background task wakes to see whether anything needs doing,
/// whether WorkManager or the foreground service runs it. It is not the update
/// interval: each app is still checked only once per interval, and a wake-up
/// with nothing to do returns before any real work. Waking this often is what
/// lets a check or install that missed its moment (unplugged, off Wi-Fi, a
/// failed or cut-off download) catch up within minutes rather than a whole
/// interval later (#317). It is also the shortest period WorkManager allows.
const Duration _backgroundWakePeriod = Duration(minutes: 15);

/// Executes a single WorkManager background task invocation.
///
/// Always returns `true` even on unhandled exceptions so `workmanager_android`
/// finishes the job (`Result.success()`) instead of triggering WorkManager's
/// unbounded `Result.retry()` loop with unchanged `inputData` (#445). The
/// 15-minute periodic wake-up provides bounded recovery.
@visibleForTesting
Future<bool> runWorkManagerTask(
  Map<String, dynamic>? inputData, {
  Future<void> Function(String taskId, Map<String, dynamic>? params)? runCheck,
  LogsProvider? logs,
}) async {
  final LogsProvider bgLogs = logs ?? LogsProvider();
  final Future<void> Function(String taskId, Map<String, dynamic>? params)
  execute = runCheck ?? bgUpdateCheck;
  try {
    final String taskId = 'wm_${DateTime.now().millisecondsSinceEpoch}';
    await execute(taskId, inputData);
    return true;
  } catch (e, stack) {
    try {
      await bgLogs.add(
        'WorkManager callback crashed: $e\n$stack',
        level: LogLevel.error,
      );
    } catch (_) {}
    return true;
  }
}

@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((taskName, inputData) async {
    return runWorkManagerTask(inputData);
  });
}

const MethodChannel _bgUpdateServiceChannel = MethodChannel(
  'dev.imranr.obtainium/bg_update_service',
);

@pragma('vm:entry-point')
void startCallback() {
  FlutterForegroundTask.setTaskHandler(MyTaskHandler());
}

class MyTaskHandler extends TaskHandler {
  static const String bgCheckCommand = 'bg_check';

  final Future<void> Function({Future<void> Function()? onWorkStarted})
  _runCheck;

  MyTaskHandler({
    Future<void> Function({Future<void> Function()? onWorkStarted})? runCheck,
  }) : _runCheck =
           runCheck ??
           (({onWorkStarted}) =>
               bgUpdateCheck('bg_check', null, onWorkStarted: onWorkStarted));

  Future<void> _runBgCheck({int? nativeRunId}) async {
    int? runId = nativeRunId;
    bool ownsNativeRun = nativeRunId != null;
    if (!ownsNativeRun) {
      try {
        runId = await _bgUpdateServiceChannel.invokeMethod<int>('beginRun');
        if (runId == null) {
          // A background check is already active under this service.
          return;
        }
        ownsNativeRun = true;
      } on MissingPluginException {
        // Channel not attached (e.g. unit test).
      } catch (_) {
        // Proceed even if lock acquisition failed rather than dropping a check.
      }
    }
    try {
      await _runCheck(
        onWorkStarted: ownsNativeRun
            ? () async {
                try {
                  await _bgUpdateServiceChannel.invokeMethod<void>(
                    'acquireWifiLock',
                    runId,
                  );
                } catch (_) {}
              }
            : null,
      );
    } catch (error, stackTrace) {
      debugPrint('Foreground bgUpdateCheck failed: $error\n$stackTrace');
    } finally {
      if (ownsNativeRun) {
        try {
          await _bgUpdateServiceChannel.invokeMethod<void>('endRun', runId);
        } catch (_) {}
      }
    }
  }

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    debugPrint('onStart(starter: ${starter.name})');
    unawaited(_runBgCheck());
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    // Periodic wake-ups are scheduled natively via AlarmManager and delivered
    // through [onReceiveData] so the service does not hold a permanent wake
    // lock between checks (#425).
  }

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {
    debugPrint('Foreground service onDestroy(isTimeout: $isTimeout)');
  }

  @override
  void onReceiveData(Object data) {
    if (data is Map && data['command'] == bgCheckCommand) {
      final Object? rawRunId = data['runId'];
      final int? runId = rawRunId is int ? rawRunId : null;
      unawaited(_runBgCheck(nativeRunId: runId));
    }
  }
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  installDiagnosticErrorLogging();
  final SettingsProvider settingsProvider = SettingsProvider();
  final np = NotificationsProvider();
  // These startup round-trips are independent of one another, so run them
  // concurrently instead of serially to shorten time-to-first-frame. Settings
  // must complete before runApp (the theme reads it); EasyLocalization,
  // notifications and WorkManager are awaited here too but overlap. The
  // device-info lookup (only used to choose the system-UI mode below) runs
  // alongside rather than blocking ahead of them.
  final androidInfoFuture = DeviceInfoPlugin().androidInfo;
  await Future.wait([
    EasyLocalization.ensureInitialized(),
    settingsProvider.initializeSettings(),
    np.initialize(),
    Workmanager().initialize(callbackDispatcher),
    // Before the first frame, so no date is drawn in the wrong order (#355).
    BulkImportService.dateFormatOrder().then(setSystemDateOrder),
    BulkImportService.firstDayOfWeek().then(setSystemFirstDayOfWeek),
    AppLanguage.init(),
  ]);
  // Before the first frame, so a language picked in the in-app list shows
  // the same after Android's setting takes it over.
  await AppLanguage.moveInAppChoiceToSystem(
    settingsProvider,
    WidgetsBinding.instance.platformDispatcher.locale,
  );
  if ((await androidInfoFuture).version.sdkInt >= 29) {
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(systemNavigationBarColor: Colors.transparent),
    );
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
  }
  // The system font (when enabled) is loaded lazily after the first frame in
  // [_ObtainiumState.build] rather than blocking here: reading the font file
  // from disk on the startup path delayed first paint, and FontLoader.load()
  // triggers a repaint of the affected text automatically once it completes.
  FlutterForegroundTask.initCommunicationPort();
  // Construct AppsProvider eagerly (before runApp) so its async init — which
  // ends in the initial loadApps() — starts overlapping the first-frame render
  // instead of running lazily on the first build (which happens after the first
  // frame and left the home list stuck behind a spinner). Settings are already
  // initialized above, so the ctor's initializeSettings() call hits its fast
  // path (no duplicate migrations / native lookups).
  final updateHistoryProvider = UpdateHistoryProvider();
  final appsProvider = AppsProvider(
    settingsProvider: settingsProvider,
    updateHistoryProvider: updateHistoryProvider,
  );
  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: appsProvider),
        ChangeNotifierProvider.value(value: settingsProvider),
        ChangeNotifierProvider.value(value: updateHistoryProvider),
        Provider(create: (context) => np),
        Provider(create: (context) => LogsProvider()),
      ],
      child: EasyLocalization(
        supportedLocales: supportedLocales.map((e) => e.key).toList(),
        path: localeDir,
        fallbackLocale: fallbackLocale,
        useOnlyLangCode: false,
        useFallbackTranslations: true,
        child: const Obtainium(),
      ),
    ),
  );
}

class Obtainium extends StatefulWidget {
  const Obtainium({super.key});

  @override
  State<Obtainium> createState() => _ObtainiumState();
}

class _ObtainiumState extends State<Obtainium> with WidgetsBindingObserver {
  var existingUpdateInterval = -1;

  /// TV: focuses the first control of each dialog or sheet that opens
  /// without one (D23). One instance: [MaterialApp.navigatorObservers] is
  /// rebuilt with the app, and an observer belongs to one Navigator.
  late final TvPopupFocusObserver _tvPopupFocusObserver = TvPopupFocusObserver(
    () => mounted && context.read<SettingsProvider>().isTV,
  );

  /// Registration currently applied to the periodic task, so [build] does not
  /// re-register it on every rebuild. Charging and unmetered network are part
  /// of the WorkManager request: Android holds the task until they are met
  /// instead of waking ObtainX to skip the run.
  int? _scheduledIntervalMinutes;
  bool? _scheduledRequiresCharging;
  bool? _scheduledUnmeteredNetwork;

  /// Latest registration requested, including one that has not reached
  /// WorkManager yet. Kept apart from the applied values so a slow first
  /// register (prefs not loaded, charging requirement still off) cannot
  /// finish after the real settings and put the old constraints back.
  int? _desiredIntervalMinutes;
  bool? _desiredRequiresCharging;
  bool? _desiredUnmeteredNetwork;
  bool _workManagerScheduleInFlight = false;
  int _workManagerGeneration = 0;

  // Guards the lazy, one-shot attempt to adopt the device's explicit system
  // font family. Kicked off from [build] off the cold-start critical path; the
  // app renders with the OS default font (fontFamily: null) until/unless it
  // applies, at which point we rebuild once to switch to it.
  bool _systemFontLoadStarted = false;

  String? _loadedCustomFontPath;
  bool _customFontLoadFailed = false;

  Future<bool> _loadCustomFont(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) {
        final fontLoader = FontLoader('CustomFont');
        final bytes = await file.readAsBytes();
        fontLoader.addFont(Future.value(bytes.buffer.asByteData()));
        await fontLoader.load();
        return true;
      }
    } catch (_) {}
    return false;
  }

  // Cache for the expensive boosted light/dark [ColorScheme]s.
  // [ColorScheme.fromSeed] runs HCT colour-space math and the boost*
  // extensions add several lerp/luminance passes on top. Recomputing both
  // schemes on every MaterialApp rebuild — in particular on a light↔dark↔black
  // flip, which changes none of the seed inputs — blocked the frame the switch
  // landed on and was the dominant cause of the sluggish theme change. We now
  // rebuild the pair only when an input that actually feeds the schemes
  // changes; brightness (`theme`) is deliberately NOT a key, so a pure
  // brightness flip reuses the already-built pair and skips the seed math.
  int? _schemeCacheKey;
  ColorScheme? _cachedLightScheme;
  ColorScheme? _cachedDarkScheme;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    BulkImportService.setSystemDateSettingsListener(
      onDateOrder: setSystemDateOrder,
      onFirstDayOfWeek: setSystemFirstDayOfWeek,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      requestNonOptionalPermissions();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      unawaited(BulkImportService.dateFormatOrder().then(setSystemDateOrder));
      unawaited(
        BulkImportService.firstDayOfWeek().then(setSystemFirstDayOfWeek),
      );
    }
  }

  /// The phone's language or region, or ObtainX's language in Android's
  /// settings, changed while ObtainX was alive (the activity handles locale
  /// changes itself, so it isn't recreated): re-read the date order, which
  /// dates on screen redraw with through [DeviceDateOrderScope], and switch
  /// to the new language unless one is picked in ObtainX.
  @override
  void didChangeLocales(List<Locale>? locales) {
    super.didChangeLocales(locales);
    unawaited(BulkImportService.dateFormatOrder().then(setSystemDateOrder));
    unawaited(BulkImportService.firstDayOfWeek().then(setSystemFirstDayOfWeek));
    final SettingsProvider settings = context.read<SettingsProvider>();
    AppLanguage.onSystemLocaleChanged(settings);
    if (settings.forcedLocale == null) {
      unawaited(settings.resetLocaleSafe(context));
    }
  }

  @override
  void didChangePlatformBrightness() {
    super.didChangePlatformBrightness();
    context.read<SettingsProvider>().updatePlatformBrightness(
      WidgetsBinding.instance.platformDispatcher.platformBrightness,
    );
  }

  Future<void> _scheduleWorkManager({
    required bool requiresCharging,
    required bool unmeteredNetworkOnly,
  }) async {
    // Every [_backgroundWakePeriod], not the update interval: 2.20 woke only
    // once per interval, and then anything that missed its moment waited a
    // whole interval for the next try (#317). Android still decides when within
    // the period to run. Charging and Wi-Fi guards set to Nothing are
    // constraints on the wake, so while unplugged or off Wi-Fi it doesn't run
    // at all.
    final int intervalMinutes = _backgroundWakePeriod.inMinutes;
    if (_desiredIntervalMinutes == intervalMinutes &&
        _desiredRequiresCharging == requiresCharging &&
        _desiredUnmeteredNetwork == unmeteredNetworkOnly &&
        (_workManagerScheduleInFlight ||
            (_scheduledIntervalMinutes == intervalMinutes &&
                _scheduledRequiresCharging == requiresCharging &&
                _scheduledUnmeteredNetwork == unmeteredNetworkOnly))) {
      return;
    }
    _desiredIntervalMinutes = intervalMinutes;
    _desiredRequiresCharging = requiresCharging;
    _desiredUnmeteredNetwork = unmeteredNetworkOnly;
    _workManagerGeneration++;
    if (_workManagerScheduleInFlight) return;
    _workManagerScheduleInFlight = true;
    try {
      while (true) {
        final int generationAtStart = _workManagerGeneration;
        final int? intervalMinutesToRegister = _desiredIntervalMinutes;
        final bool? requiresChargingToRegister = _desiredRequiresCharging;
        final bool? unmeteredNetworkToRegister = _desiredUnmeteredNetwork;
        if (intervalMinutesToRegister == null ||
            requiresChargingToRegister == null ||
            unmeteredNetworkToRegister == null) {
          break;
        }
        final SettingsProvider? settingsProvider = mounted
            ? context.read<SettingsProvider>()
            : null;
        if (settingsProvider != null &&
            settingsProvider.prefs != null &&
            !settingsProvider.wmLegacyRetryTasksCleared) {
          // One-time cleanup on upgrade from builds that scheduled untagged
          // `retry_*` one-off WorkManager tasks (#445).
          await Workmanager().cancelAll();
          settingsProvider.wmLegacyRetryTasksCleared = true;
        }
        await Workmanager().registerPeriodicTask(
          _workManagerTaskName,
          _workManagerTaskName,
          frequency: Duration(minutes: intervalMinutesToRegister),
          constraints: Constraints(
            networkType: unmeteredNetworkToRegister
                ? NetworkType.unmetered
                : NetworkType.connected,
            requiresCharging: requiresChargingToRegister,
            requiresBatteryNotLow: false,
            requiresDeviceIdle: false,
            requiresStorageNotLow: false,
          ),
          // `keep` pins the task to whatever it was first registered with, so
          // neither changed constraints nor the move back from 2.20's
          // interval-long period would reach an existing install.
          existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
        );
        if (generationAtStart != _workManagerGeneration) {
          // A newer request, or a cancel, landed while this register was in
          // flight. A late register would otherwise restore the old constraints
          // after cancel, so undo it and apply whatever is desired now.
          if (_desiredIntervalMinutes == null) {
            await Workmanager().cancelAll();
          }
          continue;
        }
        _scheduledIntervalMinutes = intervalMinutesToRegister;
        _scheduledRequiresCharging = requiresChargingToRegister;
        _scheduledUnmeteredNetwork = unmeteredNetworkToRegister;
        break;
      }
    } finally {
      _workManagerScheduleInFlight = false;
    }
  }

  Future<void> _cancelWorkManager() async {
    _workManagerGeneration++;
    _desiredIntervalMinutes = null;
    _desiredRequiresCharging = null;
    _desiredUnmeteredNetwork = null;
    _scheduledIntervalMinutes = null;
    _scheduledRequiresCharging = null;
    _scheduledUnmeteredNetwork = null;
    await Workmanager().cancelAll();
    if (mounted) {
      final SettingsProvider settingsProvider = context
          .read<SettingsProvider>();
      if (settingsProvider.prefs != null &&
          !settingsProvider.wmLegacyRetryTasksCleared) {
        settingsProvider.wmLegacyRetryTasksCleared = true;
      }
    }
  }

  Future<void> requestNonOptionalPermissions() async {
    final NotificationPermission notificationPermission =
        await FlutterForegroundTask.checkNotificationPermission();
    if (notificationPermission != NotificationPermission.granted) {
      await FlutterForegroundTask.requestNotificationPermission();
    }
    if (!mounted) return;
    await showBatteryOptimizationWarningIfNeeded();
  }

  Future<void> showBatteryOptimizationWarningIfNeeded() async {
    final SettingsProvider settingsProvider = context.read<SettingsProvider>();
    if (settingsProvider.hideBatteryOptimizationWarning) {
      return;
    }
    final bool isIgnoringBatteryOptimizations =
        await FlutterForegroundTask.isIgnoringBatteryOptimizations;
    if (!mounted || isIgnoringBatteryOptimizations) {
      return;
    }
    final BuildContext? dialogContext = globalNavigatorKey.currentContext;
    if (dialogContext == null || !dialogContext.mounted) return;
    final bool? openSettings = await showAppDialog<bool>(
      context: dialogContext,
      builder: (BuildContext alertContext) {
        return AppAlertDialog(
          title: Text(tr('batteryOptimizationWarningTitle')),
          contentPadding: appDialogContentPadding,
          content: Text(tr('batteryOptimizationWarningBody')),
          actions: [
            TextButton(
              onPressed: () {
                settingsProvider.hideBatteryOptimizationWarning = true;
                Navigator.of(alertContext).pop(false);
              },
              child: Text(tr('dontAskAgain')),
            ),
            TextButton(
              onPressed: () => Navigator.of(alertContext).pop(true),
              child: Text(tr('openSettings')),
            ),
          ],
        );
      },
    );
    if (openSettings == true) {
      // Show the system "always run in background?" prompt, which grants the
      // exemption isIgnoringBatteryOptimizations actually checks. Fall back to
      // the settings page if the prompt can't be shown or isn't accepted.
      final bool granted =
          await FlutterForegroundTask.requestIgnoreBatteryOptimization();
      if (!granted) {
        await FlutterForegroundTask.openIgnoreBatteryOptimizationSettings();
      }
    }
  }

  void initForegroundService() {
    // ignore: invalid_use_of_visible_for_testing_member
    if (!FlutterForegroundTask.isInitialized) {
      FlutterForegroundTask.init(
        androidNotificationOptions: AndroidNotificationOptions(
          channelId: 'bg_update',
          channelName: tr('foregroundService'),
          channelDescription: tr('foregroundService'),
          onlyAlertOnce: true,
        ),
        iosNotificationOptions: const IOSNotificationOptions(
          showNotification: false,
          playSound: false,
        ),
        foregroundTaskOptions: ForegroundTaskOptions(
          // Wake-ups are driven natively by BgUpdateAlarmScheduler via
          // AlarmManager, which acquires CPU/Wi-Fi locks only for the duration
          // of each check instead of holding them continuously (#425).
          eventAction: ForegroundTaskEventAction.nothing(),
          autoRunOnBoot: true,
          autoRunOnMyPackageReplaced: true,
          allowWakeLock: false,
          allowWifiLock: false,
        ),
      );
    }
  }

  Future<ServiceRequestResult?> startForegroundService(bool restart) async {
    initForegroundService();
    if (await FlutterForegroundTask.isRunningService) {
      if (restart) {
        return FlutterForegroundTask.restartService();
      }
    } else {
      return FlutterForegroundTask.startService(
        serviceTypes: [ForegroundServiceTypes.specialUse],
        serviceId: 666,
        notificationTitle: tr('foregroundService'),
        notificationText: tr('fgServiceNotice'),
        notificationIcon: const NotificationIcon(
          metaDataName: 'dev.imranr.obtainium.service.NOTIFICATION_ICON',
        ),
        callback: startCallback,
      );
    }
    return null;
  }

  Future<dynamic> stopForegroundService() async {
    if (await FlutterForegroundTask.isRunningService) {
      return FlutterForegroundTask.stopService();
    }
  }

  // void onReceiveForegroundServiceData(Object data) {
  //   print('onReceiveTaskData: $data');
  // }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // Remove a callback to receive data sent from the TaskHandler.
    // FlutterForegroundTask.removeTaskDataCallback(onReceiveForegroundServiceData);
    super.dispose();
  }

  /// Builds (or reuses) the boosted light + dark [ColorScheme] pair for the
  /// current accent/palette/black/gradient/shading settings and the supplied
  /// dynamic colour schemes. See [_schemeCacheKey] for why this is cached.
  ({ColorScheme light, ColorScheme dark}) _resolveThemeSchemes(
    SettingsProvider settings,
    ColorScheme? lightDynamic,
    ColorScheme? darkDynamic,
  ) {
    final int key = Object.hash(
      settings.appAccentColorSource,
      settings.appThemePaletteStyle,
      settings.activeCustomSeedHex,
      settings.useGradientBackground,
      settings.shadingIntensity,
      settings.useBlackTheme,
      lightDynamic,
      darkDynamic,
    );
    if (key == _schemeCacheKey &&
        _cachedLightScheme != null &&
        _cachedDarkScheme != null) {
      return (light: _cachedLightScheme!, dark: _cachedDarkScheme!);
    }

    // Decide on a colour/brightness scheme based on OS and user settings
    ColorScheme lightColorScheme = colorSchemeForAccentSettings(
      brightness: Brightness.light,
      accentSource: settings.appAccentColorSource,
      paletteStyle: settings.appThemePaletteStyle,
      lightDynamic: lightDynamic,
      darkDynamic: darkDynamic,
      activeCustomSeedHex: settings.activeCustomSeedHex,
    );
    ColorScheme darkColorScheme = colorSchemeForAccentSettings(
      brightness: Brightness.dark,
      accentSource: settings.appAccentColorSource,
      paletteStyle: settings.appThemePaletteStyle,
      lightDynamic: lightDynamic,
      darkDynamic: darkDynamic,
      activeCustomSeedHex: settings.activeCustomSeedHex,
    );

    // Boost surface containers toward primary — ports FilePipe's
    // boostSurfaceContainersTowardPrimary* logic that makes surfaces vivid.
    final bool useGradient = settings.useGradientBackground;
    lightColorScheme = lightColorScheme.boostSurfaceContainersTowardPrimary(
      darkTheme: false,
      useGradient: useGradient,
      shadingIntensity: settings.shadingIntensity,
    );
    darkColorScheme = darkColorScheme.boostSurfaceContainersTowardPrimary(
      darkTheme: true,
      useGradient: useGradient,
      shadingIntensity: settings.shadingIntensity,
    );
    if (settings.appAccentColorSource != AppAccentColorSource.materialYou) {
      lightColorScheme = lightColorScheme.boostContainersForSeedThemes(
        darkTheme: false,
      );
      darkColorScheme = darkColorScheme.boostContainersForSeedThemes(
        darkTheme: true,
      );
    }
    if (settings.useBlackTheme) {
      darkColorScheme = darkColorScheme.withPureBlackBackgrounds();
    }

    _schemeCacheKey = key;
    _cachedLightScheme = lightColorScheme;
    _cachedDarkScheme = darkColorScheme;
    // The scheme pair changed, so any ThemeData memoized against the old schemes
    // is stale; drop it (only the new light/dark pair gets re-cached below).
    _appThemeCache.clear();
    return (light: lightColorScheme, dark: darkColorScheme);
  }

  // Fully-built app ThemeData (base theme + all app-wide sub-themes) memoized
  // per (ColorScheme, fontFamily). buildObtainiumTheme() and the sub-themes are
  // pure functions of those two inputs, so this lets rebuilds (settings/theme
  // toggles) reuse a prebuilt ThemeData — and lets a forced light/dark theme,
  // whose two MaterialApp slots share one scheme, build it only once. The
  // ColorScheme instances handed out by [_resolveThemeSchemes] are themselves
  // cached, so the map lookup hits by identity and stays bounded to the live
  // light/dark pair (see the clear() above).
  String? _appThemeCacheFont;
  bool? _appThemeCacheLiquidGlass;
  final Map<ColorScheme, ThemeData> _appThemeCache = {};

  ThemeData _resolveAppThemeData(
    ColorScheme scheme,
    String? fontFamily, {
    required bool liquidGlassEnabled,
  }) {
    if (_appThemeCacheFont != fontFamily ||
        _appThemeCacheLiquidGlass != liquidGlassEnabled) {
      _appThemeCache.clear();
      _appThemeCacheFont = fontFamily;
      _appThemeCacheLiquidGlass = liquidGlassEnabled;
    }
    return _appThemeCache[scheme] ??= _buildAppThemeData(
      scheme,
      fontFamily,
      liquidGlassEnabled: liquidGlassEnabled,
    );
  }

  ThemeData _buildAppThemeData(
    ColorScheme scheme,
    String? fontFamily, {
    required bool liquidGlassEnabled,
  }) {
    // Best-of-both M3E theme: upstream's shape/motion tokens (RoundedSuperellipse
    // cards/dialogs/fields, stadium buttons/chips, FadeForwards page transitions)
    // via [buildObtainiumTheme], layered with the fork's boosted colour science
    // (the passed scheme) plus the fork's vivid surface choices and custom
    // nav/switch/segmented/tooltip themes via copyWith.
    final ThemeData base = buildObtainiumTheme(scheme, fontFamily);
    // Focus overlay opacity tracks brightness (subtler in light, stronger in
    // dark) rather than the MaterialApp theme/darkTheme slot, so a forced
    // single-brightness theme produces one identical ThemeData for both slots.
    final double focusAlpha = scheme.brightness == Brightness.dark
        ? 0.24
        : 0.12;
    return base.copyWith(
      scaffoldBackgroundColor: scheme.surface,
      canvasColor: scheme.surface,
      cardColor: scheme.surfaceContainer,
      focusColor: scheme.primary.withValues(alpha: focusAlpha),
      navigationBarTheme: _navigationBarThemeFor(scheme, base.textTheme),
      segmentedButtonTheme: appSegmentedButtonTheme(scheme),
      switchTheme: appSwitchTheme(scheme),
      tooltipTheme: _tooltipThemeFor(
        scheme,
        liquidGlassEnabled: liquidGlassEnabled,
      ),
      // Fork: tighten dialog action padding + text-button tap target (the "dead
      // space under the dialog action row" fix), keeping the M3E shapes.
      // Dialogs use AppAlertDialog for full Liquid Glass BackdropFilter blur.
      dialogTheme: appDialogTheme().copyWith(shape: base.dialogTheme.shape),
      textButtonTheme: TextButtonThemeData(
        style: appTextButtonTheme().style!.merge(base.textButtonTheme.style),
      ),
    );
  }

  // Material 3 styled tooltips used app-wide. The default Flutter tooltip is a
  // small dark rounded-rectangle with white text - a Material 2 holdover.
  // Theming it lifts every Tooltip in the app (action button hover hints,
  // settings help icons, IconButton tooltips on toolbars) to a consistent,
  // M3-themed look without any per-call-site changes.
  //
  // Same tinted-surface palette as the app's toasts/snackbars (see
  // buildAppSnackBar / showAppToast in app_toast.dart) rather than the M3-spec
  // high-contrast `inverseSurface` block, so tooltips read as theme-colored
  // feedback consistent with the rest of the app's transient UI.
  //
  // Default [triggerMode] is manual so Flutter does not attach a global pointer
  // listener on every [Tooltip] (long-press mode). Rebuilding the tree during
  // pointer routing used to recreate [RawTooltipState] and spam "multiple
  // tickers" framework errors. Call sites that need visible tooltips (e.g.
  // [HelpHintIcon]) set triggerMode explicitly.
  TooltipThemeData _tooltipThemeFor(
    ColorScheme scheme, {
    required bool liquidGlassEnabled,
  }) {
    final Color baseBackground = Color.lerp(
      scheme.surfaceContainerHighest,
      scheme.inverseSurface,
      0.18,
    )!;
    final Color background = liquidGlassEnabled
        ? liquidGlassFallbackColor(scheme, baseColor: baseBackground)
        : baseBackground;
    return TooltipThemeData(
      triggerMode: TooltipTriggerMode.manual,
      decoration: ShapeDecoration(
        color: background,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: scheme.outlineVariant),
        ),
      ),
      textStyle: TextStyle(
        color: scheme.onSurface,
        fontSize: 13,
        fontWeight: FontWeight.w500,
        height: 1.4,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      preferBelow: true,
    );
  }

  NavigationBarThemeData _navigationBarThemeFor(
    ColorScheme scheme,
    TextTheme appTextTheme,
  ) {
    // Use the app theme's labelMedium so nav labels keep both the M3 sizing and
    // the app's active font family.
    final TextStyle navLabelBase = appTextTheme.labelMedium!;
    return NavigationBarThemeData(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shadowColor: Colors.transparent,
      indicatorColor: scheme.primary.withValues(alpha: 0.14),
      iconTheme: WidgetStateProperty.resolveWith((Set<WidgetState> states) {
        if (states.contains(WidgetState.selected)) {
          return IconThemeData(color: scheme.primary);
        }
        return IconThemeData(color: scheme.onSurfaceVariant);
      }),
      labelTextStyle: WidgetStateProperty.resolveWith((
        Set<WidgetState> states,
      ) {
        if (states.contains(WidgetState.disabled)) {
          return navLabelBase.copyWith(
            color: scheme.onSurfaceVariant.withValues(alpha: 0.38),
          );
        }
        if (states.contains(WidgetState.selected)) {
          return navLabelBase.copyWith(
            color: scheme.primary,
            fontWeight: FontWeight.w600,
          );
        }
        return navLabelBase.copyWith(color: scheme.onSurfaceVariant);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Same pattern as on the apps page: subscribe to a hash of the
    // SettingsProvider fields this build actually reads, then grab the
    // instance via [context.read] for non-reactive access. Without this,
    // every notify (categories, swipe actions, sort columns, folders,
    // …) rebuilds the entire MaterialApp tree even though those settings
    // don't affect anything inside this build method.
    context.select<SettingsProvider, int>(
      (s) => Object.hash(
        s.updateInterval,
        s.useFGService,
        s.bgGuardWhileCharging,
        s.bgGuardOnWiFi,
        s.prefs == null,
        s.forcedLocale,
        s.appAccentColorSource,
        s.appThemePaletteStyle,
        s.activeCustomSeedHex,
        s.useBlackTheme,
        s.useGradientBackground,
        s.shadingIntensity,
        s.liquidGlassEnabled,
        s.theme,
        s.appUiScale,
        s.customFontPath,
        s.customFontName,
      ),
    );
    final SettingsProvider settingsProvider = context.read<SettingsProvider>();

    if (settingsProvider.customFontPath != _loadedCustomFontPath) {
      final String? fontPath = settingsProvider.customFontPath;
      _loadedCustomFontPath = fontPath;
      _customFontLoadFailed = false;
      if (fontPath != null) {
        _loadCustomFont(fontPath).then((success) {
          if (mounted) {
            if (!success) {
              _customFontLoadFailed = true;
            }
            setState(() {});
          }
        });
      }
    }

    // The app renders with the OS system font by default (fontFamily: null),
    // which paints immediately with real weights. Off the startup critical
    // path we then try to adopt the device's exact font family explicitly (see
    // [NativeFeatures.loadSystemFont]); if it applies a multi-weight family we
    // rebuild once so the theme switches null -> 'SystemFont'. On a modern
    // single-variable-font device this is a no-op and we stay on the default.
    if (!_systemFontLoadStarted) {
      _systemFontLoadStarted = true;
      NativeFeatures.loadSystemFont().then((_) {
        if (mounted && NativeFeatures.systemFontApplied) {
          setState(() {});
        }
      });
    }
    final AppsProvider appsProvider = context.read<AppsProvider>();
    final LogsProvider logs = context.read<LogsProvider>();
    final NotificationsProvider notifs = context.read<NotificationsProvider>();
    if (settingsProvider.updateInterval == 0) {
      stopForegroundService();
      unawaited(_cancelWorkManager());
    } else {
      if (settingsProvider.useFGService) {
        unawaited(_cancelWorkManager());
        startForegroundService(false);
      } else {
        stopForegroundService();
        // Only a guard set to Nothing becomes a job constraint (the job
        // doesn't run at all). Check only must still let the job run off
        // Wi-Fi / unplugged; the task itself then holds back installs
        // (`evaluateBgGuards`). Upstream schedules with no constraint.
        unawaited(
          _scheduleWorkManager(
            requiresCharging:
                settingsProvider.bgGuardWhileCharging == BgGuardMode.nothing,
            unmeteredNetworkOnly:
                settingsProvider.bgGuardOnWiFi == BgGuardMode.nothing,
          ),
        );
      }
    }
    if (settingsProvider.prefs == null) {
      settingsProvider.initializeSettings();
    } else {
      final bool isFirstRun = settingsProvider.checkAndFlipFirstRun();
      if (isFirstRun) {
        logs.add('This is the first ever run of ObtainX.');
        if (!settingsProvider.isTV) {
          unawaited(Permission.notification.request());
        }
        // If this is the first run, add ObtainX to the Apps list
        if (!AppDistribution.fdroid) {
          getInstalledInfo(obtainiumId, includeOwnDebugBuild: true)
              .then((value) {
                if (value?.versionName != null) {
                  appsProvider.saveApps([
                    App(
                      id: obtainiumId,
                      url: obtainiumUrl,
                      author: 'Bikram-Agarwal',
                      name: 'ObtainX',
                      installedVersion: value!.versionName,
                      latestVersion: value.versionName!,
                      apkUrls: [],
                      preferredApkIndex: 0,
                      additionalSettings: {
                        'versionDetection': 'auto',
                        'apkFilterRegEx': 'fdroid',
                        'invertAPKFilter': true,
                      },
                      lastUpdateCheck: null,
                      pinned: false,
                    ),
                  ], onlyIfExists: false);
                }
              })
              .catchError((err) {
                debugPrint(err.toString());
              });
        }
      }
      final forcedLocale = settingsProvider.forcedLocale;
      if (forcedLocale != null) {
        if (context.locale != forcedLocale) {
          unawaited(context.setLocale(forcedLocale));
        }
      } else {
        unawaited(settingsProvider.resetLocaleSafe(context));
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      notifs.checkLaunchByNotif();
    });

    return WithForegroundTask(
      // Upstream #3322: builds every Material You role from the OS tonal
      // palettes; dynamic_color 1.x seeds the newer surface roles from the
      // primary colour instead. The fork's scheme resolution below is unchanged.
      child: ObtainiumDynamicColorBuilder(
        builder: (ColorScheme? lightDynamic, ColorScheme? darkDynamic) {
          final ({ColorScheme light, ColorScheme dark}) schemes =
              _resolveThemeSchemes(settingsProvider, lightDynamic, darkDynamic);
          final ColorScheme lightColorScheme = schemes.light;
          final ColorScheme darkColorScheme = schemes.dark;
          // Use the light scheme's primary (Material 3 tone 40) as the
          // notification accent color: it tracks the active theme / Material
          // You palette while staying mid-dark enough for high contrast on
          // Android 16 Live Update / Samsung Now Bar status bar chips.
          final Color notificationAccent = lightColorScheme.primary;
          NotificationsProvider.activeAccentColor = notificationAccent;
          unawaited(
            NativeFeatures.setNotificationAccentColor(
              notificationAccent.toARGB32(),
            ),
          );

          final ColorScheme themeColorScheme =
              settingsProvider.theme == ThemeSettings.dark
              ? darkColorScheme
              : lightColorScheme;
          final ColorScheme darkThemeColorScheme =
              settingsProvider.theme == ThemeSettings.light
              ? lightColorScheme
              : darkColorScheme;

          // easy_localization's setLocale() swaps its controller's locale
          // synchronously but loads the matching JSON afterwards, and its
          // Localizations delegate publishes whatever translations the
          // controller happens to hold at the instant the locale reaches the
          // widget tree - with no later correction, because the delegate
          // reports shouldReload == false and only reads from disk when its
          // cache is empty. Handing MaterialApp context.locale (the live,
          // already-swapped value) therefore freezes the *previous* language's
          // strings under the newly selected locale whenever anything rebuilds
          // during the load, which is exactly what writing
          // SettingsProvider.forcedLocale does. The provider's currentLocale is
          // captured when EasyLocalization itself rebuilds, which happens only
          // once the new translations are in place, so it is the locale that is
          // actually renderable right now.
          final Locale renderableLocale =
              EasyLocalization.of(context)?.currentLocale ?? context.locale;
          // Keep the locale-aware English detection in custom_errors.dart in
          // sync (drives lowerCaseIfEnglish / list2FriendlyString). Without
          // this, isEnglish() is stuck false and English strings never get
          // lowercased — parity with fork main.
          setAppLocale(renderableLocale);
          // Default to the OS system font (null lets Flutter resolve the
          // platform font with real weights). Once an explicit multi-weight
          // device family is loaded, switch to it so a user-picked OEM font is
          // honoured. Montserrat is no longer bundled.
          final String? appFontFamily =
              (settingsProvider.customFontPath != null &&
                  !_customFontLoadFailed)
              ? 'CustomFont'
              : (NativeFeatures.systemFontApplied ? 'SystemFont' : null);
          // Resolve both MaterialApp theme slots through the memoized builder:
          // a forced light/dark theme (same scheme for both slots) builds its
          // ThemeData once, and rebuilds reuse the prebuilt objects instead of
          // reconstructing buildObtainiumTheme + every sub-theme each frame.
          final ThemeData lightTheme = _resolveAppThemeData(
            themeColorScheme,
            appFontFamily,
            liquidGlassEnabled: settingsProvider.liquidGlassEnabled,
          );
          final ThemeData darkTheme = _resolveAppThemeData(
            darkThemeColorScheme,
            appFontFamily,
            liquidGlassEnabled: settingsProvider.liquidGlassEnabled,
          );
          return MaterialApp(
            title: 'ObtainX',
            scrollBehavior: const AppScrollBehavior(),
            // easy_localization's delegates carry the framework Material
            // localizations (for the packages still on flutter/material);
            // material_ui's widgets read material_ui's own (upstream #3258).
            localizationsDelegates: [
              ...context.localizationDelegates,
              ...GlobalMaterialLocalizations.delegates,
            ],
            supportedLocales: context.supportedLocales,
            locale: renderableLocale,
            navigatorKey: globalNavigatorKey,
            navigatorObservers: [_tvPopupFocusObserver],
            scaffoldMessengerKey: scaffoldMessengerKey,
            debugShowCheckedModeBanner: false,
            themeAnimationDuration: Duration.zero,
            // Scale the complete app viewport while independently capping the
            // system text scaler. This keeps text, controls, icons, spacing,
            // overlays, and touch targets at the same user-selected scale.
            //
            // No Overlay belongs in this builder. It used to also install
            // FToastBuilder's app-wide Overlay around this MediaQuery, and an
            // Overlay consumes [Overlay.initialEntries] exactly once in
            // initState — so the entry kept serving the child instance it was
            // first handed and every later rebuild of this builder was dropped.
            // That froze MediaQuery at the launch size and pinned the
            // phone/tablet layout to whichever one the app started in. The
            // toast host now lives under [home] instead; see [AppToastHost].
            //
            // The one other wrapper, [LegacyMaterialBridge], is a plain Theme
            // (no Overlay, no Localizations): the app-wide fallback that gives
            // any package still on flutter/material the app theme.
            builder: (BuildContext context, Widget? child) {
              // Above the navigator, so every route's dates can follow a
              // language or region change.
              return DeviceDateOrderScope(
                child: LegacyMaterialBridge(
                  child: AppUiScaler(
                    scale: settingsProvider.appUiScale,
                    child: TvFocusHighlight(
                      child: child ?? const SizedBox.shrink(),
                    ),
                  ),
                ),
              );
            },
            // Best-of-both M3E theme, built and memoized by
            // [_resolveAppThemeData]: upstream's shape/motion tokens layered
            // with the fork's boosted colour science and custom
            // nav/switch/segmented/tooltip themes.
            theme: lightTheme,
            darkTheme: darkTheme,
            // The toast host sits here, inside the route, rather than in
            // [builder]: it only needs a context whose ancestor is an Overlay
            // (FToast looks one up), and the root navigator already provides
            // one. Wrapping the app in a second, app-wide Overlay from the
            // builder is what used to freeze MediaQuery — see the note there.
            home: AppToastHost(
              child: Shortcuts(
                shortcuts: <LogicalKeySet, Intent>{
                  LogicalKeySet(LogicalKeyboardKey.select):
                      const ActivateIntent(),
                },
                child: HomePage(key: homePageKey),
              ),
            ),
          );
        },
      ),
    );
  }
}

class AppScrollBehavior extends MaterialScrollBehavior {
  const AppScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => {
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.trackpad,
    PointerDeviceKind.stylus,
  };
}
