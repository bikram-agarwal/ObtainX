import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/pages/update_history.dart';
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/update_history_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeHistory extends UpdateHistoryProvider {
  @override
  Future<List<UpdateHistoryEntry>> getEntries({
    String? query,
    String? packageId,
    String? listingKey,
    UpdateHistoryTrigger? trigger,
    UpdateHistoryEventType? eventType,
    int? limit,
  }) async => <UpdateHistoryEntry>[
    for (int i = 20; i > 0; i--)
      UpdateHistoryEntry(
        id: i,
        packageId: 'com.example',
        listingKey: 'com.example',
        appName: 'Example',
        previousVersion: '1.$i',
        newVersion: '1.${i + 1}',
        eventType: UpdateHistoryEventType.update,
        trigger: UpdateHistoryTrigger.manual,
        installedAt: DateTime(2026, 1, i),
      ),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final bool isTV in <bool>[true, false]) {
    testWidgets('down scrolls the history of one app only on TV: $isTV', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final SettingsProvider settings = SettingsProvider()
        ..prefs = await SharedPreferences.getInstance()
        ..isTV = isTV;
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<SettingsProvider>.value(value: settings),
            ChangeNotifierProvider<AppsProvider>(
              create: (_) => AppsProvider(isBg: true),
            ),
            ChangeNotifierProvider<UpdateHistoryProvider>(
              create: (_) => _FakeHistory(),
            ),
          ],
          child: const MaterialApp(
            home: UpdateHistoryPage(
              filterListingKey: 'com.example',
              filterPackageId: 'com.example',
              filterAppName: 'Example',
            ),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      final ScrollableState list = tester.state<ScrollableState>(
        find
            .byWidgetPredicate(
              (Widget widget) =>
                  widget is Scrollable &&
                  widget.axisDirection == AxisDirection.down,
            )
            .first,
      );
      for (int i = 0; i < 12; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump(const Duration(milliseconds: 300));
      }
      expect(list.position.pixels, isTV ? greaterThan(300) : 0);
    });
  }
}
