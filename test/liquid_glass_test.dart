import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/components/app_bottom_sheet.dart';
import 'package:obtainium/components/app_dropdown_field.dart';
import 'package:obtainium/components/liquid_glass_nav_pill.dart';
import 'package:obtainium/components/liquid_glass_surface.dart';
import 'package:obtainium/providers/apps_provider_import_export.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/widgets/app_toast.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SettingsProvider.liquidGlassEnabled', () {
    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
    });

    test('defaults to false and persists changes', () async {
      final SettingsProvider settings = SettingsProvider()
        ..prefs = await SharedPreferences.getInstance();
      addTearDown(settings.dispose);

      expect(settings.liquidGlassEnabled, isFalse);

      settings.liquidGlassEnabled = true;
      expect(settings.liquidGlassEnabled, isTrue);
      expect(settings.prefs?.getBool('liquidGlassEnabled'), isTrue);

      settings.liquidGlassEnabled = false;
      expect(settings.liquidGlassEnabled, isFalse);
      expect(settings.prefs?.getBool('liquidGlassEnabled'), isFalse);
    });

    test(
      'is forced off by reduceVisualEffects without erasing preference',
      () async {
        final SettingsProvider settings = SettingsProvider()
          ..prefs = await SharedPreferences.getInstance();
        addTearDown(settings.dispose);

        settings.liquidGlassEnabled = true;
        expect(settings.liquidGlassEnabled, isTrue);

        settings.reduceVisualEffects = true;
        expect(settings.liquidGlassEnabled, isFalse);
        expect(settings.prefs?.getBool('liquidGlassEnabled'), isTrue);

        settings.reduceVisualEffects = false;
        expect(settings.liquidGlassEnabled, isTrue);
      },
    );

    test('exports under settingsObtainX only', () {
      final SplitExportSettings split = splitSettingsForExport(
        <String, dynamic>{
          'liquidGlassEnabled': true,
          'theme': ThemeSettings.dark.index,
        },
      );

      expect(split.settings.containsKey('liquidGlassEnabled'), isFalse);
      expect(split.settingsObtainX?['liquidGlassEnabled'], isTrue);
    });
  });

  group('LiquidGlassSurface & chrome widgets', () {
    testWidgets(
      'passes through when disabled and clips + renders glass layer when enabled',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: LiquidGlassSurface(enabled: false, child: Text('Plain')),
            ),
          ),
        );
        expect(find.text('Plain'), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              useMaterial3: true,
              colorScheme: ColorScheme.fromSeed(
                seedColor: Colors.blue,
                brightness: Brightness.dark,
              ),
            ),
            home: const Scaffold(
              body: Center(
                child: LiquidGlassSurface(
                  enabled: true,
                  child: Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('Glass'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('Glass'), findsOneWidget);
        expect(find.byType(BackdropFilter), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'LiquidGlassNavPill switches tabs via tap and horizontal drag',
      (WidgetTester tester) async {
        int selected = 0;
        const List<LiquidGlassNavItem> items = <LiquidGlassNavItem>[
          LiquidGlassNavItem(label: 'Apps', icon: Icons.apps, badgeCount: 2),
          LiquidGlassNavItem(label: 'Add', icon: Icons.add),
          LiquidGlassNavItem(label: 'Backup', icon: Icons.backup_outlined),
          LiquidGlassNavItem(label: 'Settings', icon: Icons.settings),
        ];

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: StatefulBuilder(
                builder: (BuildContext context, StateSetter setState) {
                  return Center(
                    child: LiquidGlassNavPill(
                      items: items,
                      selectedIndex: selected,
                      onItemSelected: (int next) {
                        setState(() => selected = next);
                      },
                    ),
                  );
                },
              ),
            ),
          ),
        );

        // Tap the Settings tab.
        await tester.tap(find.text('Settings'));
        await tester.pumpAndSettle();
        expect(selected, 3);

        // Drag left back toward Apps.
        final Offset settingsCenter = tester.getCenter(find.text('Settings'));
        final Offset appsCenter = tester.getCenter(find.text('Apps'));
        await tester.dragFrom(settingsCenter, appsCenter - settingsCenter);
        await tester.pumpAndSettle();
        expect(selected, 0);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'LiquidGlassNavPill vertical rail switches tabs via tap and vertical drag',
      (WidgetTester tester) async {
        int selected = 0;
        const List<LiquidGlassNavItem> items = <LiquidGlassNavItem>[
          LiquidGlassNavItem(label: 'Apps', icon: Icons.apps, badgeCount: 2),
          LiquidGlassNavItem(label: 'Add', icon: Icons.add),
          LiquidGlassNavItem(label: 'Backup', icon: Icons.backup_outlined),
          LiquidGlassNavItem(label: 'Settings', icon: Icons.settings),
        ];

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: StatefulBuilder(
                builder: (BuildContext context, StateSetter setState) {
                  return Center(
                    child: LiquidGlassNavPill(
                      axis: Axis.vertical,
                      items: items,
                      selectedIndex: selected,
                      onItemSelected: (int next) {
                        setState(() => selected = next);
                      },
                    ),
                  );
                },
              ),
            ),
          ),
        );

        final Size pillSize = tester.getSize(find.byType(LiquidGlassNavPill));
        expect(pillSize.width, 68.0);
        // 4 thumbs (62 dp) + 3 gaps (14 dp) + track padding (8 dp) = 298 dp.
        expect(pillSize.height, 298.0);

        await tester.tap(find.text('Backup'));
        await tester.pumpAndSettle();
        expect(selected, 2);

        await tester.tap(find.text('Settings'));
        await tester.pumpAndSettle();
        expect(selected, 3);

        final Offset settingsCenter = tester.getCenter(find.text('Settings'));
        final Offset appsCenter = tester.getCenter(find.text('Apps'));
        expect(settingsCenter.dy - appsCenter.dy, closeTo(228.0, 2.0));
        await tester.dragFrom(settingsCenter, appsCenter - settingsCenter);
        await tester.pumpAndSettle();
        expect(selected, 0);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'LiquidGlassNavPill vertical rail adapts gap in compact height without overflow',
      (WidgetTester tester) async {
        const List<LiquidGlassNavItem> items = <LiquidGlassNavItem>[
          LiquidGlassNavItem(label: 'Apps', icon: Icons.apps),
          LiquidGlassNavItem(label: 'Add', icon: Icons.add),
          LiquidGlassNavItem(label: 'Backup', icon: Icons.backup_outlined),
          LiquidGlassNavItem(label: 'Settings', icon: Icons.settings),
        ];

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                height: 290,
                child: Center(
                  child: LiquidGlassNavPill(
                    axis: Axis.vertical,
                    items: items,
                    selectedIndex: 0,
                    onItemSelected: (_) {},
                  ),
                ),
              ),
            ),
          ),
        );

        final Size pillSize = tester.getSize(find.byType(LiquidGlassNavPill));
        expect(pillSize.width, 68.0);
        expect(pillSize.height, lessThanOrEqualTo(290.0));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'showAppModalSheet, AppAlertDialog, and SnackBar render with Liquid Glass on',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues(<String, Object>{
          'liquidGlassEnabled': true,
        });
        final SettingsProvider settings = SettingsProvider()
          ..prefs = await SharedPreferences.getInstance();
        addTearDown(settings.dispose);

        await tester.pumpWidget(
          ChangeNotifierProvider<SettingsProvider>.value(
            value: settings,
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (BuildContext context) {
                    return Column(
                      children: <Widget>[
                        TextButton(
                          onPressed: () {
                            showAppModalSheet<void>(
                              context: context,
                              builder: (_) => const AppSheetContent(
                                children: <Widget>[Text('Glass Sheet')],
                              ),
                            );
                          },
                          child: const Text('Open Sheet'),
                        ),
                        TextButton(
                          onPressed: () {
                            showAppDialog<void>(
                              context: context,
                              builder: (_) => AppAlertDialog(
                                title: const Text('Glass Dialog'),
                                content: const Text('Dialog Body'),
                                actions: <Widget>[
                                  TextButton(
                                    onPressed: () =>
                                        Navigator.of(context).pop(),
                                    child: const Text('OK'),
                                  ),
                                ],
                              ),
                            );
                          },
                          child: const Text('Open Dialog'),
                        ),
                        TextButton(
                          onPressed: () {
                            ScaffoldMessenger.of(context).showSnackBar(
                              buildAppSnackBar(
                                context,
                                'Glass Snack',
                                actionLabel: 'Undo',
                                onAction: () {},
                              ),
                            );
                          },
                          child: const Text('Open Snack'),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open Sheet'));
        await tester.pumpAndSettle();
        expect(find.text('Glass Sheet'), findsOneWidget);
        expect(find.byType(LiquidGlassSurface), findsWidgets);
        Navigator.of(tester.element(find.text('Glass Sheet'))).pop();
        await tester.pumpAndSettle();

        await tester.tap(find.text('Open Dialog'));
        await tester.pumpAndSettle();
        expect(find.text('Glass Dialog'), findsOneWidget);
        expect(find.byType(LiquidGlassSurface), findsWidgets);
        // Full-screen background blur + dialog card blur are both active.
        expect(find.byType(BackdropFilter), findsNWidgets(2));
        // Dialog must hug its content tightly rather than stretching to full height.
        final Size dialogSize = tester.getSize(find.byType(LiquidGlassSurface));
        expect(dialogSize.height, lessThan(300));
        // Tapping outside the dialog still passes through IgnorePointer to dismiss.
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();
        expect(find.text('Glass Dialog'), findsNothing);

        await tester.tap(find.text('Open Snack'));
        await tester.pumpAndSettle();
        expect(find.text('Glass Snack'), findsOneWidget);
        expect(find.text('Undo'), findsOneWidget);
        expect(find.byType(LiquidGlassSurface), findsWidgets);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'appDropdownField inside a modal sheet using an outer context does not assert',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues(<String, Object>{
          'liquidGlassEnabled': true,
        });
        final SettingsProvider settings = SettingsProvider()
          ..prefs = await SharedPreferences.getInstance();
        addTearDown(settings.dispose);

        String? selected;
        await tester.pumpWidget(
          ChangeNotifierProvider<SettingsProvider>.value(
            value: settings,
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (BuildContext outerContext) {
                    return TextButton(
                      onPressed: () {
                        showAppModalSheet<void>(
                          context: outerContext,
                          builder: (_) => AppSheetContent(
                            children: <Widget>[
                              appDropdownField<String>(
                                context: outerContext,
                                value: 'one',
                                items: const <DropdownMenuItem<String>>[
                                  DropdownMenuItem<String>(
                                    value: 'one',
                                    child: Text('One'),
                                  ),
                                  DropdownMenuItem<String>(
                                    value: 'two',
                                    child: Text('Two'),
                                  ),
                                ],
                                onChanged: (String? next) {
                                  selected = next;
                                },
                              ),
                            ],
                          ),
                        );
                      },
                      child: const Text('Open Filter Sheet'),
                    );
                  },
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open Filter Sheet'));
        await tester.pumpAndSettle();
        expect(find.text('One'), findsOneWidget);

        // Open the Remember-style Liquid Glass dropdown popup and select Two.
        await tester.tap(find.text('One'));
        await tester.pumpAndSettle();
        expect(find.byIcon(Icons.check_rounded), findsOneWidget);
        expect(find.text('Two'), findsOneWidget);
        expect(find.byType(LiquidGlassSurface), findsNWidgets(2));

        await tester.tap(find.text('Two'));
        await tester.pumpAndSettle();
        expect(selected, 'two');
        expect(find.text('Two'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Liquid Glass dropdown popup inherits local page Theme instead of global theme',
      (WidgetTester tester) async {
        SharedPreferences.setMockInitialValues(<String, Object>{
          'liquidGlassEnabled': true,
        });
        final SettingsProvider settings = SettingsProvider()
          ..prefs = await SharedPreferences.getInstance();
        addTearDown(settings.dispose);

        final ColorScheme globalScheme = ColorScheme.fromSeed(
          seedColor: Colors.blue,
          brightness: Brightness.dark,
        );
        final ColorScheme pageScheme = ColorScheme.fromSeed(
          seedColor: Colors.green,
          brightness: Brightness.dark,
        );

        await tester.pumpWidget(
          ChangeNotifierProvider<SettingsProvider>.value(
            value: settings,
            child: MaterialApp(
              theme: ThemeData(useMaterial3: true, colorScheme: globalScheme),
              home: Theme(
                data: ThemeData(useMaterial3: true, colorScheme: pageScheme),
                child: Scaffold(
                  body: Builder(
                    builder: (BuildContext pageContext) {
                      return Center(
                        child: appDropdownField<String>(
                          context: pageContext,
                          value: 'a',
                          items: const <DropdownMenuItem<String>>[
                            DropdownMenuItem<String>(
                              value: 'a',
                              child: Text('Alpha'),
                            ),
                            DropdownMenuItem<String>(
                              value: 'b',
                              child: Text('Beta'),
                            ),
                          ],
                          onChanged: (_) {},
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Alpha'));
        await tester.pumpAndSettle();
        final Icon checkIcon = tester.widget<Icon>(
          find.byIcon(Icons.check_rounded),
        );
        expect(checkIcon.color, pageScheme.primary);
        expect(checkIcon.color, isNot(globalScheme.primary));
        expect(tester.takeException(), isNull);
      },
    );
  });
}
