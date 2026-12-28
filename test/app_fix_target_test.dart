import 'dart:convert';
import 'dart:io';

// ignore: implementation_imports
import 'package:easy_localization/src/localization.dart';
// ignore: implementation_imports
import 'package:easy_localization/src/translations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/components/ui_widgets.dart';
import 'package:obtainium/custom_errors.dart';
import 'package:obtainium/main.dart'
    show globalNavigatorKey, scaffoldMessengerKey;
import 'package:obtainium/widgets/app_fix_target.dart';

void main() {
  setUpAll(() {
    final Map<String, dynamic> en = jsonDecode(
      File('assets/translations/en.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    Localization.load(
      const Locale('en'),
      translations: Translations(en),
      fallbackTranslations: Translations(en),
    );
  });

  tearDown(() {
    appFixTargetNavigator = null;
  });

  test('AppFixTarget uses context-specific labels', () {
    expect(AppFixTarget.backupExportFolder.actionLabel, 'Fix');
    expect(AppFixTarget.backupApkSaveFolder.actionLabel, 'Fix');
    expect(AppFixTarget.settingsInstallerFix.actionLabel, 'Fix');
    expect(AppFixTarget.settingsInstallerSetup.actionLabel, 'Set up');
    expect(AppFixTarget.settingsAccessTokens.actionLabel, 'Add token');
  });

  test(
    'resolveErrorFixTarget extracts targets from single and multi errors',
    () {
      expect(
        resolveErrorFixTarget(CredsNeededError('GitHub')),
        AppFixTarget.settingsAccessTokens,
      );
      expect(
        resolveErrorFixTarget(
          ObtainiumError(
            'broken',
            fixTarget: AppFixTarget.settingsInstallerFix,
          ),
        ),
        AppFixTarget.settingsInstallerFix,
      );
      expect(resolveErrorFixTarget(ObtainiumError('plain')), isNull);

      final MultiAppMultiError sharedMulti = MultiAppMultiError()
        ..add('app.a', CredsNeededError('GitHub'))
        ..add('app.b', CredsNeededError('GitLab'));
      expect(
        resolveErrorFixTarget(sharedMulti),
        AppFixTarget.settingsAccessTokens,
      );

      final MultiAppMultiError mixedMulti = MultiAppMultiError()
        ..add('app.a', CredsNeededError('GitHub'))
        ..add(
          'app.b',
          ObtainiumError(
            'broken',
            fixTarget: AppFixTarget.settingsInstallerFix,
          ),
        );
      expect(resolveErrorFixTarget(mixedMulti), isNull);
    },
  );

  testWidgets('showError renders actionable SnackBar and triggers navigator', (
    WidgetTester tester,
  ) async {
    AppFixTarget? navigatedTarget;
    appFixTargetNavigator = (AppFixTarget target) async {
      navigatedTarget = target;
    };

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: globalNavigatorKey,
        scaffoldMessengerKey: scaffoldMessengerKey,
        home: const Scaffold(body: SizedBox.shrink()),
      ),
    );

    showError(
      'Backup folder access was lost. Re-select it in Backup.',
      fixTarget: AppFixTarget.backupExportFolder,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('Fix'), findsOneWidget);
    await tester.tap(find.text('Fix'));
    await tester.pumpAndSettle();

    expect(navigatedTarget, AppFixTarget.backupExportFolder);
  });

  testWidgets(
    'unexpected CredsNeededError dialog offers Add token action and navigates',
    (WidgetTester tester) async {
      AppFixTarget? navigatedTarget;
      appFixTargetNavigator = (AppFixTarget target) async {
        navigatedTarget = target;
      };

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: globalNavigatorKey,
          scaffoldMessengerKey: scaffoldMessengerKey,
          home: const Scaffold(body: SizedBox.shrink()),
        ),
      );

      final CredsNeededError error = CredsNeededError('GitHub')
        ..unexpected = true;
      showError(error);
      await tester.pumpAndSettle();

      expect(find.text('Add token'), findsOneWidget);
      await tester.tap(find.text('Add token'));
      await tester.pumpAndSettle();

      expect(navigatedTarget, AppFixTarget.settingsAccessTokens);
    },
  );

  testWidgets('ExplainedWhenOff wires fixTarget into its SnackBar action', (
    WidgetTester tester,
  ) async {
    AppFixTarget? navigatedTarget;
    appFixTargetNavigator = (AppFixTarget target) async {
      navigatedTarget = target;
    };

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ExplainedWhenOff(
            reason: 'Needs capable installer',
            fixTarget: AppFixTarget.settingsInstallerSetup,
            child: ElevatedButton(onPressed: null, child: Text('Downgrade')),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Downgrade'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('Set up'), findsOneWidget);
    await tester.tap(find.text('Set up'));
    await tester.pumpAndSettle();

    expect(navigatedTarget, AppFixTarget.settingsInstallerSetup);
  });

  testWidgets('AppFixHighlight pulses on matching signal and clears cleanly', (
    WidgetTester tester,
  ) async {
    final ValueNotifier<AppFixHighlightSignal?> signal =
        ValueNotifier<AppFixHighlightSignal?>(null);
    addTearDown(signal.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AppFixHighlight(
            targets: const {AppFixTarget.backupExportFolder},
            signal: signal,
            child: const Text('Backup folder'),
          ),
        ),
      ),
    );

    BoxDecoration? currentDecoration() {
      final AnimatedContainer container = tester.widget<AnimatedContainer>(
        find.byType(AnimatedContainer),
      );
      return container.decoration as BoxDecoration?;
    }

    expect(currentDecoration()?.color, Colors.transparent);

    // Non-matching target stays transparent.
    signal.value = const AppFixHighlightSignal(
      target: AppFixTarget.backupApkSaveFolder,
      nonce: 1,
    );
    await tester.pump();
    expect(currentDecoration()?.color, Colors.transparent);

    // Matching target highlights and then fades out after hold duration.
    signal.value = const AppFixHighlightSignal(
      target: AppFixTarget.backupExportFolder,
      nonce: 2,
    );
    await tester.pump();
    expect(currentDecoration()?.color, isNot(Colors.transparent));

    await tester.pump(const Duration(milliseconds: 1300));
    await tester.pumpAndSettle();
    expect(currentDecoration()?.color, Colors.transparent);
  });
}
