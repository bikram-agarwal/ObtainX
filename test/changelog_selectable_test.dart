import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
// flutter_markdown_plus still builds its text with the legacy material
// SelectableText, so the type has to come from there, not from material_ui
// (both packages define a class with that name).
// ignore: deprecated_member_use
import 'package:flutter/material.dart' as legacy show SelectableText;
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/app_sources/github.dart';
import 'package:obtainium/models/app.dart';
import 'package:obtainium/pages/apps.dart';

/// The changelog sheet is the one screen whose text users routinely need to
/// quote: issue reports, chat messages, translations. It rendered with
/// flutter_markdown_plus' default `selectable: false`, so a long-press produced
/// no selection handles and nothing could be copied.
void main() {
  const App app = App(
    id: 'com.example.app',
    url: 'https://github.com/example/app',
    author: 'Example',
    name: 'Example App',
    latestVersion: '1.2.3',
    preferredApkIndex: 0,
    additionalSettings: <String, dynamic>{},
  );

  Future<void> openChangeLogSheet(
    WidgetTester tester,
    String? changeLog,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (BuildContext context) {
            return Center(
              child: ElevatedButton(
                onPressed: () {
                  showChangeLogDialog(context, app, null, GitHub(), changeLog);
                },
                child: const Text('open changelog'),
              ),
            );
          },
        ),
      ),
    );
    await tester.tap(find.text('open changelog'));
    await tester.pumpAndSettle();
  }

  testWidgets('markdown release notes render as selectable text', (
    WidgetTester tester,
  ) async {
    await openChangeLogSheet(
      tester,
      '### Highlights\n\n- First change\n- Second change\n\nSee [the docs](docs).',
    );

    final MarkdownBody body = tester.widget<MarkdownBody>(
      find.byType(MarkdownBody),
    );
    expect(body.selectable, isTrue);
    // Selectable Markdown is built as SelectableText.rich, which is what gives
    // the long-press handles and the Copy entry in the context menu.
    expect(find.byType(legacy.SelectableText), findsWidgets);
  });
}
