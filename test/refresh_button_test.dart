// v1.7.5 sync U1: ObtainX's take on upstream #698's refresh button. A tap on
// the apps page title checks the visible apps exactly as pull-to-refresh does
// (which stays); there is no setting, and TV keeps its app-bar Refresh.
// (Upstream's own refresh_button_test covered an opt-in app-bar button that
// replaced the pull; ObtainX doesn't port that.)

import 'dart:async';

import 'package:easy_localization/easy_localization.dart';
// ignore: implementation_imports
import 'package:easy_localization/src/localization.dart';
// ignore: implementation_imports
import 'package:easy_localization/src/translations.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:obtainium/components/rippling_wavy_progress/linear.dart';
import 'package:obtainium/models/app.dart';
import 'package:obtainium/models/progress_bar_state.dart';
import 'package:obtainium/pages/apps.dart';
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/providers/notifications_provider.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:progress_indicator_m3e/progress_indicator_m3e.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Records the keys read in the synchronous turn in which a check starts.
/// `_checkUpdatesInSession` sets its completer and resolves the requested IDs
/// before its first await, so the record excludes reads from list rebuilds.
class _RecordingListings extends AppListings {
  Set<String>? _recording;
  final List<Set<String>> checkedIds = [];

  void recordThisTurn() {
    final Set<String> ids = _recording = <String>{};
    checkedIds.add(ids);
    scheduleMicrotask(() => _recording = null);
  }

  @override
  AppInMemory? operator [](Object? key) {
    if (key is String) _recording?.add(key);
    return super[key];
  }
}

class _Apps extends ChangeNotifier implements AppsProvider {
  _Apps(this.settingsProvider);

  @override
  final SettingsProvider settingsProvider;
  @override
  final _RecordingListings apps = _RecordingListings();
  @override
  bool get loadingApps => false;
  @override
  bool get isForeground => false;
  @override
  int appsListRevision = 0;
  @override
  int get pendingUpdateCount => 0;
  Completer<List<App>>? _updateCheckCompleter;
  @override
  Completer<List<App>>? get updateCheckCompleter => _updateCheckCompleter;
  @override
  set updateCheckCompleter(Completer<List<App>>? value) {
    _updateCheckCompleter = value;
    if (value != null) apps.recordThisTurn();
  }

  @override
  int updateCheckBatch = 0;
  @override
  CancellationToken? updateCheckCancellation;
  @override
  final ValueNotifier<ProgressBarState> refreshProgressNotifier = ValueNotifier(
    const ProgressIdle(),
  );
  @override
  ProgressBarState get refreshProgress => refreshProgressNotifier.value;
  @override
  set refreshProgress(ProgressBarState value) =>
      refreshProgressNotifier.value = value;

  @override
  void finishPendingAutoExport() {}

  @override
  dynamic noSuchMethod(Invocation invocation) {
    return super.noSuchMethod(invocation);
  }
}

const MethodChannel _deviceInfoChannel = MethodChannel(
  'dev.fluttercommunity.plus/device_info',
);

class _Notifications extends Fake implements NotificationsProvider {
  @override
  Future<void> cancel(int id) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SettingsProvider settings;
  late _Apps provider;
  late List<String> nativeCalls;
  late List<String> haptics;

  setUpAll(() async {
    final translations = (await const RootBundleAssetLoader().load(
      'assets/translations',
      const Locale('en'),
    ))!;
    Localization.load(
      const Locale('en'),
      translations: Translations(translations),
    );
  });

  App app(String id, {bool onDemandOnly = false}) {
    return App(
      id: id,
      url: 'https://github.com/example/$id',
      name: id,
      author: 'Example',
      installedVersion: '1.0',
      latestVersion: '1.0',
      preferredApkIndex: 0,
      additionalSettings: {'onDemandOnly': onDemandOnly},
      // A paused listing: the check skips it before any request, so nothing
      // here reaches the network.
      pendingRepoRenameUrl: 'https://github.com/example/$id-renamed',
    );
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'checkOnStart': false,
      'progressiveBlurEnabled': false,
      'useGradientBackground': false,
      'reduceVisualEffects': true,
    });
    settings = SettingsProvider()
      ..prefs = await SharedPreferences.getInstance();
    provider = _Apps(settings);
    final icon = (await rootBundle.load('assets/graphics/logo_remember.png'))
        .buffer
        .asUint8List();
    for (final App listed in [
      app('org.example.one'),
      app('org.example.two'),
      app('org.example.later', onDemandOnly: true),
    ]) {
      provider.apps[listed.listingKey] = AppInMemory(listed, null, null, icon);
    }
    nativeCalls = [];
    haptics = [];
    final TestDefaultBinaryMessenger messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.imranr.obtainium/notifications'),
      (MethodCall call) async {
        nativeCalls.add(call.method);
        // Android refused the keep-alive service: the check runs bare.
        return call.method == 'startUpdateCheckForegroundService'
            ? false
            : null;
      },
    );
    messenger.setMockMethodCallHandler(SystemChannels.platform, (
      MethodCall call,
    ) async {
      if (call.method == 'HapticFeedback.vibrate') {
        haptics.add(call.arguments as String);
      }
      return null;
    });
    // No device info: the check falls back to its default worker count.
    // Unanswered, the lookup would never complete under fake time.
    messenger.setMockMethodCallHandler(_deviceInfoChannel, (_) async {
      throw PlatformException(code: 'unavailable');
    });
  });

  tearDown(() {
    final TestDefaultBinaryMessenger messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.imranr.obtainium/notifications'),
      null,
    );
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    messenger.setMockMethodCallHandler(_deviceInfoChannel, null);
    provider.dispose();
    settings.dispose();
  });

  Future<void> openApps(
    WidgetTester tester, {
    bool onDemandOnlyList = false,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(480, 1000);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppsProvider>.value(value: provider),
          ChangeNotifierProvider<SettingsProvider>.value(value: settings),
          Provider<NotificationsProvider>.value(value: _Notifications()),
        ],
        child: MaterialApp(
          theme: ThemeData(useMaterial3: true),
          home: AppsPage(onDemandOnlyList: onDemandOnlyList),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  /// Lets a started refresh run to its end: the check, the progress bar's
  /// last frame and the deferred store scan (which then does nothing).
  Future<void> finishRefresh(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
  }

  testWidgets('tapping the title checks exactly the listed apps', (
    tester,
  ) async {
    await openApps(tester);
    await tester.tap(find.text(tr('appsString')));
    await finishRefresh(tester);

    expect(provider.apps.checkedIds, [
      {'org.example.one', 'org.example.two'},
    ], reason: 'the on-demand app is not on the main list');
    expect(nativeCalls, ['startUpdateCheckForegroundService']);
    expect(provider.refreshProgress, isA<ProgressFinished>());
    expect(provider.updateCheckCancellation, isNull);
    expect(haptics, isEmpty, reason: 'a tap gets no haptic');
    expect(tester.takeException(), isNull);
  });

  testWidgets('refresh waits at zero before startup and holds completion', (
    tester,
  ) async {
    await openApps(tester);
    var serviceStart = Completer<bool>();
    var workerCount = Completer<void>();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.imranr.obtainium/notifications'),
      (call) async => call.method == 'startUpdateCheckForegroundService'
          ? await serviceStart.future
          : null,
    );
    messenger.setMockMethodCallHandler(_deviceInfoChannel, (_) async {
      await workerCount.future;
      throw PlatformException(code: 'unavailable');
    });

    final bar = find.byType(LinearRipplingWavyProgressIndicator);
    final painter = find.byType(LinearProgressIndicatorM3E);
    for (var run = 0; run < 2; run++) {
      await tester.tap(find.text(tr('appsString')));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(provider.refreshProgress, isA<ProgressStarting>());
      expect(tester.widget<LinearRipplingWavyProgressIndicator>(bar).value, 0);
      final height = tester.getSize(bar).height;

      serviceStart.complete(false);
      await tester.pump();
      expect(
        provider.refreshProgress,
        isA<ProgressRunning>()
            .having((p) => p.completed, 'completed', 0)
            .having((p) => p.total, 'total', 2),
      );
      expect(tester.widget<LinearProgressIndicatorM3E>(painter).value, 0);
      expect(tester.getSize(bar).height, height);

      provider.refreshProgress = const ProgressRunning(completed: 1, total: 2);
      await tester.pump();
      await tester.pump(
        LinearRipplingWavyProgressIndicator.defaultDragDuration,
      );
      expect(tester.widget<LinearProgressIndicatorM3E>(painter).value, 0.5);
      expect(tester.getSize(bar).height, height);

      provider.refreshProgress = const ProgressFinished();
      await tester.pump();
      await tester.pump(
        LinearRipplingWavyProgressIndicator.defaultDragDuration,
      );
      expect(tester.widget<LinearProgressIndicatorM3E>(painter).value, 1);
      expect(tester.getSize(bar).height, height);

      workerCount.complete();
      await finishRefresh(tester);
      expect(bar, findsNothing);
      serviceStart = Completer<bool>();
      workerCount = Completer<void>();
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('a queued pull ignores the previous check progress', (
    tester,
  ) async {
    await openApps(tester);
    final priorCheck = Completer<List<App>>();
    addTearDown(() {
      if (!priorCheck.isCompleted) priorCheck.complete([]);
    });
    provider.updateCheckCompleter = priorCheck;
    provider.refreshProgress = const ProgressRunning(completed: 1, total: 2);
    await tester.fling(
      find.byType(CustomScrollView),
      const Offset(0, 400),
      1000,
    );
    for (
      var step = 0;
      step < 20 && !nativeCalls.contains('startUpdateCheckForegroundService');
      step++
    ) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(nativeCalls, contains('startUpdateCheckForegroundService'));
    final bar = find.byType(LinearRipplingWavyProgressIndicator);
    expect(tester.widget<LinearRipplingWavyProgressIndicator>(bar).value, 0);
    provider.refreshProgress = const ProgressRunning(completed: 2, total: 2);
    await tester.pump();
    expect(tester.widget<LinearRipplingWavyProgressIndicator>(bar).value, 0);
    provider.refreshProgress = const ProgressFinished();
    await tester.pump();
    expect(tester.widget<LinearRipplingWavyProgressIndicator>(bar).value, 0);

    provider.updateCheckCompleter = null;
    priorCheck.complete([]);
    await finishRefresh(tester);
    expect(provider.refreshProgress, isA<ProgressFinished>());
    expect(bar, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a queued pull follows its check when the prior ends first', (
    tester,
  ) async {
    await openApps(tester);
    final priorCheck = Completer<List<App>>();
    addTearDown(() {
      if (!priorCheck.isCompleted) priorCheck.complete([]);
    });
    provider.updateCheckCompleter = priorCheck;
    provider.refreshProgress = const ProgressRunning(completed: 1, total: 2);
    // The prior check ends while the pull starts, before the bar is built.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dev.imranr.obtainium/notifications'),
          (call) async {
            nativeCalls.add(call.method);
            if (call.method != 'startUpdateCheckForegroundService') return null;
            provider.updateCheckCompleter = null;
            provider.refreshProgress = const ProgressFinished();
            priorCheck.complete([]);
            return false;
          },
        );
    await tester.fling(
      find.byType(CustomScrollView),
      const Offset(0, 400),
      1000,
    );
    for (
      var step = 0;
      step < 20 && !nativeCalls.contains('startUpdateCheckForegroundService');
      step++
    ) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump();
    final bar = find.byType(LinearRipplingWavyProgressIndicator);
    expect(
      tester.widget<LinearRipplingWavyProgressIndicator>(bar).value,
      provider.refreshProgress.fraction,
    );
    expect(provider.refreshProgress.fraction, greaterThan(0));

    await finishRefresh(tester);
    expect(bar, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a refresh failing before its check starts leaves no startup', (
    tester,
  ) async {
    await openApps(tester);
    // A reply that is not a bool fails the service start uncaught.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dev.imranr.obtainium/notifications'),
          (call) async => 'unexpected',
        );
    await tester.tap(find.text(tr('appsString')));
    await finishRefresh(tester);
    expect(provider.apps.checkedIds, isEmpty);
    expect(provider.refreshProgress, isA<ProgressFinished>());
    expect(find.byType(LinearRipplingWavyProgressIndicator), findsNothing);
  });

  testWidgets('the on-demand page title checks its own apps', (tester) async {
    await openApps(tester, onDemandOnlyList: true);
    await tester.tap(find.text(tr('onDemandOnlyAppsTitle')));
    await finishRefresh(tester);

    expect(provider.apps.checkedIds, [
      {'org.example.later'},
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('pulling down still refreshes, with its haptic', (tester) async {
    await openApps(tester);
    await tester.fling(
      find.byType(CustomScrollView),
      const Offset(0, 400),
      1000,
    );
    await finishRefresh(tester);

    expect(provider.apps.checkedIds, [
      {'org.example.one', 'org.example.two'},
    ]);
    expect(haptics, ['HapticFeedbackType.lightImpact']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a tap while a check runs starts no second one', (tester) async {
    await openApps(tester);
    // Another check is running (a pull on another page, check on start, a
    // link): the title can't stop it and mustn't queue one behind it.
    for (final progress in const <ProgressBarState>[
      ProgressStarting(),
      ProgressRunning(completed: 4, total: 10),
    ]) {
      provider.refreshProgress = progress;
      await tester.tap(find.text(tr('appsString')));
      await finishRefresh(tester);
      expect(provider.apps.checkedIds, isEmpty);
      expect(nativeCalls, isEmpty);
    }

    // Two quick taps start one check.
    provider.refreshProgressNotifier.value = const ProgressIdle();
    await tester.tap(find.text(tr('appsString')));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text(tr('appsString')));
    await finishRefresh(tester);
    expect(provider.apps.checkedIds, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('TalkBack reads the title as a refresh button', (tester) async {
    final SemanticsHandle semantics = tester.ensureSemantics();
    await openApps(tester);
    final SemanticsNode title = tester.getSemantics(
      find.text(tr('appsString')),
    );
    final SemanticsData data = title.getSemanticsData();
    expect(title.label, tr('appsString'));
    expect(title.flagsCollection.isButton, isTrue);
    expect(data.hasAction(SemanticsAction.tap), isTrue);
    expect(title.hintOverrides?.onTapHint, tr('refresh'));
    // Still the page's heading and route name, as a plain title is: TalkBack
    // announces the page by it and finds it by heading navigation (Phase C).
    expect(title.flagsCollection.isHeader, isTrue);
    expect(title.flagsCollection.namesRoute, isTrue);
    semantics.dispose();
  });

  testWidgets('on TV the title is plain text', (tester) async {
    settings.isTV = true;
    await openApps(tester);
    final Finder title = find.text(tr('appsString'));
    expect(
      find.ancestor(of: title, matching: find.byType(InkWell)),
      findsNothing,
    );
    await tester.tap(title);
    await finishRefresh(tester);
    expect(provider.apps.checkedIds, isEmpty);
    // TV's own Refresh stays in the app bar (D23).
    expect(find.byTooltip(tr('refresh')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
