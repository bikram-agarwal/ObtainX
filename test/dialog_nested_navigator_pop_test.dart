import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

// Regression test for the tablet split layout crash: an embedded page lives in
// a nested Navigator while showDialog pushes its dialog on the root one. A
// dialog button that pops the *page* context pops the embedded page and leaves
// the dialog on screen (and the next tap throws on a defunct context). Popping
// the dialog's own context closes the dialog and keeps the page.

const Key _pageAMarker = Key('page-a');
const Key _openPageB = Key('open-page-b');
const Key _pageBMarker = Key('page-b');
const Key _openDialog = Key('open-dialog');
const Key _closeWithDialogContext = Key('close-dialog-context');
const Key _closeWithPageContext = Key('close-page-context');
const String _dialogTitle = 'Is the app already up to date?';

/// A root navigator whose "home" is a nested navigator, mirroring the nested
/// navigator `apps.dart` builds for the tablet split layout.
Widget _app() {
  return MaterialApp(
    home: Navigator(
      onGenerateRoute: (RouteSettings settings) {
        return MaterialPageRoute<void>(
          builder: (BuildContext pageAContext) {
            return Scaffold(
              body: Center(
                child: ElevatedButton(
                  key: _openPageB,
                  onPressed: () {
                    Navigator.of(pageAContext).push(
                      MaterialPageRoute<void>(
                        builder: (BuildContext pageContext) {
                          return Scaffold(
                            body: Center(
                              child: ElevatedButton(
                                key: _openDialog,
                                child: const Text('open', key: _pageBMarker),
                                onPressed: () {
                                  showDialog<void>(
                                    context: pageContext,
                                    builder: (BuildContext dialogContext) {
                                      return AlertDialog(
                                        title: const Text(_dialogTitle),
                                        actions: [
                                          TextButton(
                                            key: _closeWithDialogContext,
                                            onPressed: () {
                                              Navigator.of(
                                                dialogContext,
                                              ).pop();
                                            },
                                            child: const Text('dialog context'),
                                          ),
                                          TextButton(
                                            key: _closeWithPageContext,
                                            onPressed: () {
                                              Navigator.of(pageContext).pop();
                                            },
                                            child: const Text('page context'),
                                          ),
                                        ],
                                      );
                                    },
                                  );
                                },
                              ),
                            ),
                          );
                        },
                      ),
                    );
                  },
                  child: const Text('page a', key: _pageAMarker),
                ),
              ),
            );
          },
        );
      },
    ),
  );
}

Future<void> _openDialogOnPageB(WidgetTester tester) async {
  await tester.tap(find.byKey(_openPageB));
  await tester.pumpAndSettle();
  expect(find.byKey(_pageBMarker), findsOneWidget);
  await tester.tap(find.byKey(_openDialog));
  await tester.pumpAndSettle();
  expect(find.text(_dialogTitle), findsOneWidget);
}

void main() {
  testWidgets('popping the dialog context closes the dialog, page survives', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(_app());
    await _openDialogOnPageB(tester);

    await tester.tap(find.byKey(_closeWithDialogContext));
    await tester.pumpAndSettle();

    expect(find.text(_dialogTitle), findsNothing);
    expect(find.byKey(_pageBMarker), findsOneWidget);
  });

  testWidgets('popping the page context pops the embedded page, not the dialog', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(_app());
    await _openDialogOnPageB(tester);

    await tester.tap(find.byKey(_closeWithPageContext));
    await tester.pumpAndSettle();

    // The nested navigator popped the embedded page ...
    expect(find.byKey(_pageBMarker), findsNothing);
    expect(find.byKey(_pageAMarker), findsOneWidget);
    // ... while the dialog pushed on the root navigator is still on screen.
    expect(find.text(_dialogTitle), findsOneWidget);
  });
}
