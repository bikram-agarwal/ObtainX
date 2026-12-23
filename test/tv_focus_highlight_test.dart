import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/components/generated_form_renderer.dart'
    show TvTextFieldFocus;
import 'package:obtainium/components/ui_widgets.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:provider/provider.dart';

class _FakeSettings extends SettingsProvider {
  _FakeSettings(this._isTV);

  final bool _isTV;

  @override
  bool get isTV => _isTV;
}

/// The ring painter's current target, or null when no ring is drawn.
Rect? _ring(WidgetTester tester) {
  final Finder paint = find.descendant(
    of: find.byType(TvFocusHighlight),
    matching: find.byWidgetPredicate(
      (Widget widget) =>
          widget is CustomPaint &&
          widget.foregroundPainter.runtimeType.toString() ==
              '_TvFocusHighlightPainter',
    ),
  );
  if (paint.evaluate().isEmpty) return null;
  final dynamic painter = tester
      .widget<CustomPaint>(paint.first)
      .foregroundPainter;
  return (painter.rect as ValueNotifier<Rect?>).value;
}

void main() {
  Future<void> pumpPage(
    WidgetTester tester, {
    required bool isTV,
    required Widget body,
    Widget? floatingActionButton,
  }) async {
    await tester.pumpWidget(
      ChangeNotifierProvider<SettingsProvider>.value(
        value: _FakeSettings(isTV),
        child: MaterialApp(
          builder: (BuildContext context, Widget? child) =>
              TvFocusHighlight(child: child!),
          home: Scaffold(
            body: body,
            floatingActionButton: floatingActionButton,
          ),
        ),
      ),
    );
  }

  Widget buttons() => ListView(
    children: [
      for (int i = 0; i < 30; i++)
        FilledButton(onPressed: () {}, child: Text('button $i')),
    ],
  );

  testWidgets('on TV the ring follows focus and scrolling', (tester) async {
    await pumpPage(tester, isTV: true, body: buttons());

    for (int i = 0; i < 20; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      final Rect focused = FocusManager.instance.primaryFocus!.rect;
      expect(_ring(tester), focused, reason: 'after $i presses');
    }
  });

  testWidgets('other devices get no ring', (tester) async {
    await pumpPage(tester, isTV: false, body: buttons());
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(_ring(tester), isNull);
  });

  testWidgets('a control with its own ring gets no second one', (tester) async {
    await pumpPage(
      tester,
      isTV: true,
      body: TvFocusRing(
        child: TextButton(
          autofocus: true,
          onPressed: () {},
          child: const Text('row'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, isNot(isA<FocusScopeNode>()));
    expect(_ring(tester), isNull);
  });

  testWidgets('unfocusTextInput only takes focus off a text field', (
    tester,
  ) async {
    final FocusNode field = FocusNode();
    final FocusNode button = FocusNode();
    addTearDown(field.dispose);
    addTearDown(button.dispose);
    await pumpPage(
      tester,
      isTV: true,
      body: Column(
        children: [
          TextField(focusNode: field),
          TextButton(
            focusNode: button,
            onPressed: () {},
            child: const Text('ok'),
          ),
        ],
      ),
    );
    field.requestFocus();
    await tester.pump();
    unfocusTextInput();
    await tester.pump();
    expect(field.hasFocus, isFalse);

    button.requestFocus();
    await tester.pump();
    unfocusTextInput();
    await tester.pump();
    expect(button.hasFocus, isTrue);
  });

  testWidgets('up and down leave a text field on TV', (tester) async {
    final FocusNode field = FocusNode();
    final FocusNode button = FocusNode();
    addTearDown(field.dispose);
    addTearDown(button.dispose);
    await pumpPage(
      tester,
      isTV: true,
      body: Column(
        children: [
          TextField(focusNode: field),
          TextButton(
            focusNode: button,
            onPressed: () {},
            child: const Text('ok'),
          ),
        ],
      ),
    );
    field.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(button.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(field.hasFocus, isTrue);
    // Passing through doesn't open the keyboard, and the field shows the ring.
    expect(tester.testTextInput.isVisible, isFalse);
    expect(_ring(tester), tester.getRect(find.byType(TextField)));
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);
  });

  testWidgets('focus that lands out of view is scrolled to', (tester) async {
    final FocusNode far = FocusNode();
    addTearDown(far.dispose);
    await pumpPage(
      tester,
      isTV: true,
      body: SingleChildScrollView(
        child: Column(
          children: [
            const SizedBox(height: 3000),
            TextButton(
              focusNode: far,
              onPressed: () {},
              child: const Text('far'),
            ),
          ],
        ),
      ),
    );
    far.requestFocus();
    await tester.pumpAndSettle();
    expect(_ring(tester), isNotNull);
    expect(_ring(tester), far.rect);
  });

  testWidgets('focus waits for a disabled control, not for a removed one', (
    tester,
  ) async {
    Widget page({required bool enabled, bool removed = false}) => Column(
      children: [
        TextButton(onPressed: () {}, child: const Text('first')),
        if (!removed)
          TextButton(
            autofocus: true,
            onPressed: enabled ? () {} : null,
            child: const Text('second'),
          ),
      ],
    );
    Future<void> settle() async {
      for (int i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await pumpPage(tester, isTV: true, body: page(enabled: true));
    await settle();
    final FocusNode second = FocusManager.instance.primaryFocus!;
    expect(_ring(tester)!.center, tester.getCenter(find.text('second')));

    await pumpPage(tester, isTV: true, body: page(enabled: false));
    await settle();
    expect(second.hasFocus, isFalse);
    expect(_ring(tester)!.center, tester.getCenter(find.text('second')));

    await pumpPage(tester, isTV: true, body: page(enabled: true));
    await settle();
    expect(second.hasFocus, isTrue);

    // Also when another control had focus before, which Flutter goes back to.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle();
    expect(second.hasFocus, isTrue);
    await pumpPage(tester, isTV: true, body: page(enabled: false));
    // Times out if waiting keeps asking for frames.
    await tester.pumpAndSettle();
    expect(_ring(tester)!.center, tester.getCenter(find.text('second')));
    await pumpPage(tester, isTV: true, body: page(enabled: true));
    await settle();

    // The arrows go on from the disabled control.
    await pumpPage(tester, isTV: true, body: page(enabled: false));
    await settle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle();
    expect(_ring(tester)!.center, tester.getCenter(find.text('first')));

    await pumpPage(tester, isTV: true, body: page(enabled: true));
    second.requestFocus();
    await settle();
    await pumpPage(
      tester,
      isTV: true,
      body: page(enabled: true, removed: true),
    );
    await settle();
    expect(_ring(tester)!.center, tester.getCenter(find.text('first')));
  });

  testWidgets('right goes to the floating button', (tester) async {
    final FocusNode save = FocusNode();
    addTearDown(save.dispose);
    await pumpPage(
      tester,
      isTV: true,
      body: buttons(),
      floatingActionButton: FloatingActionButton(
        focusNode: save,
        onPressed: () {},
        child: const Icon(Icons.save_rounded),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(save.hasFocus, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(save.hasFocus, isTrue);
  });

  testWidgets('focus left on a covered page moves to the one in front', (
    tester,
  ) async {
    final FocusNode behind = FocusNode();
    addTearDown(behind.dispose);
    await pumpPage(
      tester,
      isTV: true,
      body: Builder(
        builder: (BuildContext context) => TextButton(
          focusNode: behind,
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                body: TextButton(onPressed: () {}, child: const Text('front')),
              ),
            ),
          ),
          child: const Text('open'),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    behind.requestFocus();
    for (int i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (i == 5) behind.requestFocus();
    }
    expect(behind.hasFocus, isFalse);
    expect(_ring(tester)?.center, tester.getCenter(find.text('front')));
  });

  testWidgets('one arrow leaves a framed field once the keyboard is closed', (
    tester,
  ) async {
    final FocusNode field = FocusNode();
    final FocusNode below = FocusNode();
    addTearDown(field.dispose);
    addTearDown(below.dispose);
    await pumpPage(
      tester,
      isTV: true,
      body: Column(
        children: [
          TvTextFieldFocus(
            textFocusNode: field,
            child: TextField(focusNode: field),
          ),
          TextButton(
            focusNode: below,
            onPressed: () {},
            child: const Text('below'),
          ),
        ],
      ),
    );
    below.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    await tester.pump();
    expect(field.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.pump();
    expect(below.hasPrimaryFocus, isTrue);
  });

  testWidgets('focus leaves a control that is hidden but still there', (
    tester,
  ) async {
    Widget page({required bool hidden}) => Column(
      children: [
        TextButton(onPressed: () {}, child: const Text('shown')),
        ExcludeFocus(
          excluding: hidden,
          child: Opacity(
            opacity: hidden ? 0 : 1,
            child: TextButton(
              autofocus: true,
              onPressed: () {},
              child: const Text('save'),
            ),
          ),
        ),
      ],
    );
    await pumpPage(tester, isTV: true, body: page(hidden: false));
    await tester.pumpAndSettle();
    expect(_ring(tester)!.center, tester.getCenter(find.text('save')));
    await pumpPage(tester, isTV: true, body: page(hidden: true));
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(_ring(tester)!.center, tester.getCenter(find.text('shown')));
  });
}
