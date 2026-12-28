import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/components/tv_focus.dart';
import 'package:obtainium/components/ui_widgets.dart' show unfocusTextInput;
import 'package:obtainium/providers/settings_provider.dart';
import 'package:provider/provider.dart';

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
    TextDirection textDirection = TextDirection.ltr,
  }) async {
    await tester.pumpWidget(
      ChangeNotifierProvider<SettingsProvider>.value(
        value: SettingsProvider()..isTV = isTV,
        child: MaterialApp(
          builder: (BuildContext context, Widget? child) => TvFocusHighlight(
            child: Directionality(textDirection: textDirection, child: child!),
          ),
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

  testWidgets('right skips floating buttons when something is on the row', (
    tester,
  ) async {
    final FocusNode save = FocusNode();
    final FocusNode start = FocusNode();
    final FocusNode end = FocusNode();
    addTearDown(save.dispose);
    addTearDown(start.dispose);
    addTearDown(end.dispose);
    await pumpPage(
      tester,
      isTV: true,
      body: Row(
        children: [
          TextButton(
            focusNode: start,
            onPressed: () {},
            child: const Text('start'),
          ),
          TextButton(
            focusNode: end,
            onPressed: () {},
            child: const Text('end'),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        focusNode: save,
        onPressed: () {},
        child: const Icon(Icons.save_rounded),
      ),
    );
    start.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(end.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(save.hasFocus, isTrue);
  });

  testWidgets('right ignores a floating button at the other side', (
    tester,
  ) async {
    final FocusNode updateAll = FocusNode();
    final FocusNode options = FocusNode();
    addTearDown(updateAll.dispose);
    addTearDown(options.dispose);
    await pumpPage(
      tester,
      isTV: true,
      body: Stack(
        children: [
          buttons(),
          Align(
            alignment: Alignment.bottomCenter,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                FloatingActionButton.small(
                  heroTag: 'all',
                  focusNode: updateAll,
                  onPressed: () {},
                ),
                FloatingActionButton.small(
                  heroTag: 'options',
                  focusNode: options,
                  onPressed: () {},
                ),
              ],
            ),
          ),
        ],
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(updateAll.hasFocus, isFalse);
    expect(options.hasFocus, isTrue);
  });

  testWidgets('left goes to the floating button in right-to-left', (
    tester,
  ) async {
    final FocusNode save = FocusNode();
    addTearDown(save.dispose);
    await pumpPage(
      tester,
      isTV: true,
      textDirection: TextDirection.rtl,
      body: buttons(),
      floatingActionButton: FloatingActionButton(
        focusNode: save,
        onPressed: () {},
        child: const Icon(Icons.save_rounded),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(save.hasFocus, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(save.hasFocus, isTrue);
  });

  testWidgets('right from beside the page enters it before the button', (
    tester,
  ) async {
    final FocusNode rail = FocusNode();
    final FocusNode content = FocusNode();
    final FocusNode save = FocusNode();
    addTearDown(rail.dispose);
    addTearDown(content.dispose);
    addTearDown(save.dispose);
    await pumpPage(
      tester,
      isTV: true,
      body: Row(
        children: [
          // On a row where the page has nothing.
          Align(
            alignment: Alignment.topLeft,
            child: TextButton(
              focusNode: rail,
              onPressed: () {},
              child: const Text('rail'),
            ),
          ),
          Expanded(
            child: Scaffold(
              body: Padding(
                padding: const EdgeInsets.only(top: 150),
                child: TextButton(
                  focusNode: content,
                  onPressed: () {},
                  child: const Text('content'),
                ),
              ),
              floatingActionButton: FloatingActionButton(
                focusNode: save,
                onPressed: () {},
                child: const Icon(Icons.save_rounded),
              ),
            ),
          ),
        ],
      ),
    );
    rail.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(content.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(save.hasFocus, isTrue);
  });

  testWidgets('Enter opens the keyboard again unless one is being typed on', (
    tester,
  ) async {
    final FocusNode field = FocusNode();
    final FocusNode button = FocusNode();
    addTearDown(field.dispose);
    addTearDown(button.dispose);
    await pumpPage(
      tester,
      isTV: true,
      body: Row(
        children: [
          Expanded(child: TextField(focusNode: field)),
          TextButton(
            focusNode: button,
            onPressed: () {},
            child: const Text('ok'),
          ),
        ],
      ),
    );
    button.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(field.hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isFalse);
    // On release: the keyboard would take that for its own Enter.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    expect(tester.testTextInput.isVisible, isTrue);

    // A physical keyboard keeps Enter to submit.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    tester.testTextInput.hide();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(tester.testTextInput.isVisible, isFalse);
  });

  for (final TextDirection text in TextDirection.values) {
    testWidgets('left and right leave a field from the ends, ${text.name}', (
      tester,
    ) async {
      final FocusNode field = FocusNode();
      final FocusNode left = FocusNode();
      final FocusNode right = FocusNode();
      final TextEditingController controller = TextEditingController(
        text: 'ab',
      );
      addTearDown(field.dispose);
      addTearDown(left.dispose);
      addTearDown(right.dispose);
      addTearDown(controller.dispose);
      await pumpPage(
        tester,
        isTV: true,
        body: Row(
          textDirection: TextDirection.ltr,
          children: [
            IconButton(
              focusNode: left,
              onPressed: () {},
              icon: const Icon(Icons.add),
            ),
            Expanded(
              child: TextField(
                focusNode: field,
                controller: controller,
                textDirection: text,
              ),
            ),
            IconButton(
              focusNode: right,
              onPressed: () {},
              icon: const Icon(Icons.add),
            ),
          ],
        ),
      );
      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pumpAndSettle();
      }

      // From the middle, one letter each way.
      field.requestFocus();
      await tester.pumpAndSettle();
      controller.selection = const TextSelection.collapsed(offset: 1);
      await press(LogicalKeyboardKey.arrowLeft);
      expect(field.hasFocus, isTrue);
      expect(controller.selection.extentOffset, 0);
      await press(LogicalKeyboardKey.arrowLeft);
      expect(left.hasFocus, isTrue);

      field.requestFocus();
      await tester.pumpAndSettle();
      controller.selection = const TextSelection.collapsed(offset: 1);
      await press(LogicalKeyboardKey.arrowRight);
      expect(field.hasFocus, isTrue);
      await press(LogicalKeyboardKey.arrowRight);
      expect(right.hasFocus, isTrue);
    });
  }

  testWidgets('a field that Enter opens waits for its release', (tester) async {
    final FocusNode button = FocusNode();
    addTearDown(button.dispose);
    await pumpPage(
      tester,
      isTV: true,
      body: Builder(
        builder: (BuildContext context) => TextButton(
          focusNode: button,
          onPressed: () => showDialog<void>(
            context: context,
            builder: (_) =>
                const AlertDialog(content: TextField(autofocus: true)),
          ),
          child: const Text('open'),
        ),
      ),
    );
    button.requestFocus();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    expect(tester.testTextInput.isVisible, isTrue);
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
    await tester.pump();
    // Before the new page has had focus.
    behind.requestFocus();
    // Well under two waits: it goes straight to the control, not to the page
    // first.
    for (int i = 0; i < 9; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(behind.hasFocus, isFalse);
    expect(
      Focus.of(tester.element(find.text('front'))).hasPrimaryFocus,
      isTrue,
    );
    await tester.pumpAndSettle();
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
