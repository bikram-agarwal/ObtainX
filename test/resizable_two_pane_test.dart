import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/components/resizable_two_pane.dart';
import 'package:obtainium/providers/apps_provider_import_export.dart'
    show isObtainXOnlySettingKey;
import 'package:obtainium/providers/settings_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<SettingsProvider> createSettings({
    Map<String, Object> initial = const <String, Object>{},
    bool isTV = false,
  }) async {
    SharedPreferences.setMockInitialValues(initial);
    final SettingsProvider settings = SettingsProvider()
      ..prefs = await SharedPreferences.getInstance()
      ..isTV = isTV;
    return settings;
  }

  Future<void> mountTwoPane(
    WidgetTester tester, {
    required SettingsProvider settings,
    double width = 1001,
    double height = 600,
    TextDirection textDirection = TextDirection.ltr,
    List<DisplayFeature> displayFeatures = const <DisplayFeature>[],
  }) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = Size(width, height);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider<SettingsProvider>.value(
        value: settings,
        child: MaterialApp(
          home: Directionality(
            textDirection: textDirection,
            child: MediaQuery(
              data: MediaQueryData(
                size: Size(width, height),
                displayFeatures: displayFeatures,
              ),
              child: const Scaffold(
                body: ResizableTwoPane(
                  master: SizedBox.expand(key: ValueKey<String>('master')),
                  detail: SizedBox.expand(key: ValueKey<String>('detail')),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  test(
    'twoPaneSplitRatio clamps, persists, and is ObtainX-only for exports',
    () async {
      final SettingsProvider settings = await createSettings();
      expect(
        settings.twoPaneSplitRatio,
        closeTo(SettingsProvider.twoPaneSplitRatioDefault, 0.0001),
      );
      settings.twoPaneSplitRatio = 0.95;
      expect(settings.twoPaneSplitRatio, SettingsProvider.twoPaneSplitRatioMax);
      settings.twoPaneSplitRatio = 0.1;
      expect(settings.twoPaneSplitRatio, SettingsProvider.twoPaneSplitRatioMin);
      settings.twoPaneSplitRatio = double.nan;
      expect(
        settings.twoPaneSplitRatio,
        closeTo(SettingsProvider.twoPaneSplitRatioDefault, 0.0001),
      );
      expect(
        isObtainXOnlySettingKey(SettingsProvider.twoPaneSplitRatioKey),
        isTrue,
      );
    },
  );

  testWidgets('dragging resizes panes, persists ratio, and clamps bounds', (
    WidgetTester tester,
  ) async {
    final SettingsProvider settings = await createSettings();
    // 1001px total = 1000px usable + 1px divider.
    await mountTwoPane(tester, settings: settings, width: 1001);

    final Finder master = find.byKey(const ValueKey<String>('master'));
    final Finder handle = find.bySemanticsLabel('Resize panes');
    expect(handle, findsOneWidget);
    expect(
      tester.getSize(master).width,
      closeTo(1000 * SettingsProvider.twoPaneSplitRatioDefault, 0.5),
    );

    // Drag right by +120px (tester.drag uses 20px default touchSlopX, so
    // +140px total yields +120px of drag delta -> ~54.9%).
    await tester.drag(handle, const Offset(140, 0));
    await tester.pumpAndSettle();
    final double expandedWidth = tester.getSize(master).width;
    expect(expandedWidth, closeTo(548.6, 2.0));
    expect(settings.twoPaneSplitRatio, closeTo(expandedWidth / 1000, 0.005));

    // Drag far right -> clamped to max ratio (70% = 700px)
    await tester.drag(handle, const Offset(500, 0));
    await tester.pumpAndSettle();
    expect(tester.getSize(master).width, closeTo(700.0, 1.0));
    expect(settings.twoPaneSplitRatio, closeTo(0.70, 0.005));

    // Drag far left -> clamped to min ratio (30% = 300px)
    await tester.drag(handle, const Offset(-800, 0));
    await tester.pumpAndSettle();
    expect(tester.getSize(master).width, closeTo(300.0, 1.0));
    expect(settings.twoPaneSplitRatio, closeTo(0.30, 0.005));
  });

  testWidgets('double-tap on handle smoothly resets to default 3:4 split', (
    WidgetTester tester,
  ) async {
    final SettingsProvider settings = await createSettings(
      initial: <String, Object>{SettingsProvider.twoPaneSplitRatioKey: 0.62},
    );
    await mountTwoPane(tester, settings: settings, width: 1001);

    final Finder master = find.byKey(const ValueKey<String>('master'));
    final Finder handle = find.bySemanticsLabel('Resize panes');
    expect(tester.getSize(master).width, closeTo(620.0, 1.0));

    await tester.tap(handle);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(handle);
    await tester.pumpAndSettle();

    expect(
      tester.getSize(master).width,
      closeTo(1000 * SettingsProvider.twoPaneSplitRatioDefault, 0.5),
    );
    expect(
      settings.twoPaneSplitRatio,
      closeTo(SettingsProvider.twoPaneSplitRatioDefault, 0.001),
    );
  });

  testWidgets('RTL reverses horizontal drag direction for master pane', (
    WidgetTester tester,
  ) async {
    final SettingsProvider settings = await createSettings(
      initial: <String, Object>{SettingsProvider.twoPaneSplitRatioKey: 0.50},
    );
    await mountTwoPane(
      tester,
      settings: settings,
      width: 1001,
      textDirection: TextDirection.rtl,
    );

    final Finder master = find.byKey(const ValueKey<String>('master'));
    final Finder handle = find.bySemanticsLabel('Resize panes');
    expect(tester.getSize(master).width, closeTo(500.0, 1.0));

    // In RTL, master sits on the right, so dragging left widens master
    // (-120px total = -20px slop + -100px drag delta -> 600px).
    await tester.drag(handle, const Offset(-120, 0));
    await tester.pumpAndSettle();
    expect(tester.getSize(master).width, closeTo(600.0, 2.0));
  });

  testWidgets('hides drag handle on TV, vertical hinge, and narrow screens', (
    WidgetTester tester,
  ) async {
    final SettingsProvider tvSettings = await createSettings(isTV: true);
    await mountTwoPane(tester, settings: tvSettings, width: 1001);
    expect(find.bySemanticsLabel('Resize panes'), findsNothing);

    final SettingsProvider normalSettings = await createSettings();
    await mountTwoPane(
      tester,
      settings: normalSettings,
      width: 1001,
      displayFeatures: const <DisplayFeature>[
        DisplayFeature(
          bounds: Rect.fromLTWH(490, 0, 20, 600),
          type: DisplayFeatureType.hinge,
          state: DisplayFeatureState.postureFlat,
        ),
      ],
    );
    expect(find.bySemanticsLabel('Resize panes'), findsNothing);

    // 550px total < minMaster(260) + minDetail(280) + 16px drag room -> hidden
    await mountTwoPane(tester, settings: normalSettings, width: 550);
    expect(find.bySemanticsLabel('Resize panes'), findsNothing);
  });
}
