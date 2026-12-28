import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/app_sources/github.dart';
import 'package:obtainium/components/changelog_markdown.dart';
import 'package:obtainium/models/app.dart';
import 'package:obtainium/pages/apps.dart';
import 'package:obtainium/theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const App sampleApp = App(
    id: 'com.example.app',
    url: 'https://github.com/example/app',
    author: 'Example',
    name: 'Example App',
    latestVersion: '2.0.0',
    preferredApkIndex: 0,
    additionalSettings: <String, dynamic>{},
  );

  Future<void> openChangeLogSheet(
    WidgetTester tester,
    String changeLog, {
    ThemeData? theme,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme:
            theme ??
            buildObtainiumTheme(
              ColorScheme.fromSeed(seedColor: Colors.blue),
              null,
            ),
        home: Builder(
          builder: (BuildContext context) {
            return Center(
              child: ElevatedButton(
                onPressed: () {
                  showChangeLogDialog(
                    context,
                    sampleApp,
                    null,
                    GitHub(),
                    changeLog,
                  );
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

  List<TextSpan> collectAllMarkdownSpans(WidgetTester tester) {
    final List<TextSpan> spans = <TextSpan>[];
    for (final RichText richText in tester.widgetList<RichText>(
      find.descendant(
        of: find.byType(ChangeLogMarkdown),
        matching: find.byType(RichText),
      ),
    )) {
      richText.text.visitChildren((InlineSpan child) {
        if (child is TextSpan) {
          spans.add(child);
        }
        return true;
      });
    }
    return spans;
  }

  List<String> mockUrlLauncher() {
    const MethodChannel legacyUrlLauncherChannel = MethodChannel(
      'plugins.flutter.io/url_launcher',
    );
    const List<String> pigeonLaunchChannels = <String>[
      'dev.flutter.pigeon.url_launcher_windows.UrlLauncherApi.launchUrl',
      'dev.flutter.pigeon.url_launcher_linux.UrlLauncherApi.launchUrl',
      'dev.flutter.pigeon.url_launcher_macos.UrlLauncherApi.launchUrl',
      'dev.flutter.pigeon.url_launcher_android.UrlLauncherApi.launchUrl',
    ];
    final TestDefaultBinaryMessenger messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final List<String> launchedUrls = <String>[];
    messenger.setMockMethodCallHandler(legacyUrlLauncherChannel, (
      MethodCall call,
    ) async {
      if (call.method == 'launch' || call.method == 'launchUrl') {
        final Object? arguments = call.arguments;
        if (arguments is Map && arguments['url'] is String) {
          launchedUrls.add(arguments['url'] as String);
        } else if (arguments is String) {
          launchedUrls.add(arguments);
        }
        return true;
      }
      if (call.method == 'canLaunch' || call.method == 'canLaunchUrl') {
        return true;
      }
      return null;
    });
    for (final String channelName in pigeonLaunchChannels) {
      messenger.setMockMessageHandler(channelName, (ByteData? message) async {
        final Object? decoded = const StandardMessageCodec().decodeMessage(
          message,
        );
        if (decoded is List && decoded.isNotEmpty) {
          final Object? urlValue = decoded.first;
          if (urlValue is String) launchedUrls.add(urlValue);
        }
        return const StandardMessageCodec().encodeMessage(<Object?>[true]);
      });
    }
    addTearDown(() {
      messenger.setMockMethodCallHandler(legacyUrlLauncherChannel, null);
      for (final String channelName in pigeonLaunchChannels) {
        messenger.setMockMessageHandler(channelName, null);
      }
    });
    return launchedUrls;
  }

  group('subscript rendering (<sub>)', () {
    testWidgets('renders inline <sub> smaller without printing literal tags', (
      WidgetTester tester,
    ) async {
      await openChangeLogSheet(tester, 'Formula: H<sub>2</sub>O');

      expect(find.textContaining('<sub>', findRichText: true), findsNothing);
      expect(find.textContaining('</sub>', findRichText: true), findsNothing);
      expect(find.text('Formula: H2O', findRichText: true), findsOneWidget);

      final List<TextSpan> spans = collectAllMarkdownSpans(tester);
      final TextSpan normalSpan = spans.firstWhere(
        (TextSpan span) => span.text?.contains('Formula: H') ?? false,
      );
      final TextSpan subSpan = spans.firstWhere(
        (TextSpan span) => span.text == '2',
      );
      expect(normalSpan.style?.fontSize, isNotNull);
      expect(subSpan.style?.fontSize, isNotNull);
      expect(subSpan.style!.fontSize!, lessThan(normalSpan.style!.fontSize!));
    });

    testWidgets(
      'supports nested Markdown (bold, code, clickable links) inside <sub>',
      (WidgetTester tester) async {
        final List<String> launchedUrls = mockUrlLauncher();

        await openChangeLogSheet(
          tester,
          '<sub>See **[docs](docs)** and `flag`</sub>',
        );

        expect(find.textContaining('<sub>', findRichText: true), findsNothing);
        expect(find.textContaining('</sub>', findRichText: true), findsNothing);

        final List<TextSpan> spans = collectAllMarkdownSpans(tester);
        final TextSpan linkSpan = spans.firstWhere(
          (TextSpan span) => span.text == 'docs',
        );
        final TextSpan codeSpan = spans.firstWhere(
          (TextSpan span) => span.text == 'flag',
        );
        expect(linkSpan.style?.fontWeight, FontWeight.w500);
        expect(linkSpan.recognizer, isNotNull);
        expect(codeSpan.style?.fontFamily, 'monospace');
        expect(codeSpan.style?.backgroundColor?.a ?? 0.0, equals(0.0));

        // Close the first sheet and verify tapping a link inside <sub> opens
        // its resolved URL.
        await tester.tap(find.byIcon(Icons.close_rounded));
        await tester.pumpAndSettle();
        await openChangeLogSheet(tester, '<sub>[docs](docs)</sub>');
        await tester.tap(find.text('docs', findRichText: true));
        await tester.pump();
        expect(launchedUrls, <String>[
          'https://github.com/example/app/blob/HEAD/docs',
        ]);
      },
    );

    testWidgets('renders multi-line <sub> blocks without literal tags', (
      WidgetTester tester,
    ) async {
      await openChangeLogSheet(
        tester,
        '<sub>\nFirst fine-print line\nSecond fine-print line\n</sub>\n\n'
        '<sub>\n\nParagraph A\n\nParagraph B\n\n</sub>',
      );

      expect(find.textContaining('<sub>', findRichText: true), findsNothing);
      expect(find.textContaining('</sub>', findRichText: true), findsNothing);
      expect(
        find.textContaining('First fine-print line', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('Second fine-print line', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('Paragraph A', findRichText: true), findsOneWidget);
      expect(find.text('Paragraph B', findRichText: true), findsOneWidget);
    });

    testWidgets('preserves literal <sub> inside inline and fenced code', (
      WidgetTester tester,
    ) async {
      await openChangeLogSheet(
        tester,
        'Inline `<sub>raw</sub>` example.\n\n```html\n<sub>block</sub>\n```',
      );

      expect(
        find.textContaining('<sub>raw</sub>', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('<sub>block</sub>', findRichText: true),
        findsOneWidget,
      );
    });
  });

  group('GitHub alert callouts', () {
    testWidgets(
      'renders all five GitHub alert types with titles, icons, and distinct colors',
      (WidgetTester tester) async {
        await openChangeLogSheet(
          tester,
          '> [!NOTE]\n> Helpful note.\n\n'
          '> [!TIP]\n> Useful tip.\n\n'
          '> [!IMPORTANT]\n> Key info.\n\n'
          '> [!WARNING]\n> Watch out.\n\n'
          '> [!CAUTION]\n> Dangerous step.',
        );

        expect(
          find.textContaining('[!NOTE]', findRichText: true),
          findsNothing,
        );
        expect(find.textContaining('[!TIP]', findRichText: true), findsNothing);
        expect(
          find.textContaining('[!IMPORTANT]', findRichText: true),
          findsNothing,
        );
        expect(
          find.textContaining('[!WARNING]', findRichText: true),
          findsNothing,
        );
        expect(
          find.textContaining('[!CAUTION]', findRichText: true),
          findsNothing,
        );

        expect(find.text('Note'), findsOneWidget);
        expect(find.text('Tip'), findsOneWidget);
        expect(find.text('Important'), findsOneWidget);
        expect(find.text('Warning'), findsOneWidget);
        expect(find.text('Caution'), findsOneWidget);

        expect(find.text('Helpful note.', findRichText: true), findsOneWidget);
        expect(find.text('Useful tip.', findRichText: true), findsOneWidget);
        expect(find.text('Key info.', findRichText: true), findsOneWidget);
        expect(find.text('Watch out.', findRichText: true), findsOneWidget);
        expect(
          find.text('Dangerous step.', findRichText: true),
          findsOneWidget,
        );

        final List<Icon> icons = <Icon>[
          tester.widget<Icon>(find.byIcon(Icons.info_outline_rounded)),
          tester.widget<Icon>(find.byIcon(Icons.lightbulb_outline_rounded)),
          tester.widget<Icon>(find.byIcon(Icons.feedback_outlined)),
          tester.widget<Icon>(find.byIcon(Icons.warning_amber_rounded)),
          tester.widget<Icon>(find.byIcon(Icons.report_outlined)),
        ];
        final Set<Color?> distinctColors = icons
            .map((Icon icon) => icon.color)
            .toSet();
        expect(distinctColors.length, 5);
      },
    );

    testWidgets(
      'supports case-insensitive markers, nested markdown, links, and <sub> inside alerts',
      (WidgetTester tester) async {
        final List<String> launchedUrls = mockUrlLauncher();

        await openChangeLogSheet(
          tester,
          '> [!warning]\n'
          '> **Backup first**\n'
          '> - [migration](MIGRATION.md)\n'
          '> - <sub>Requires Android 12+</sub>\n'
          '### After Alert\n\n'
          '> Plain blockquote stays normal.',
        );

        expect(find.text('Warning'), findsOneWidget);
        expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
        expect(find.text('Backup first', findRichText: true), findsOneWidget);
        expect(find.textContaining('<sub>', findRichText: true), findsNothing);
        expect(
          find.text('Requires Android 12+', findRichText: true),
          findsOneWidget,
        );
        // Heading immediately after the alert must not be swallowed into it.
        expect(find.text('After Alert', findRichText: true), findsOneWidget);
        final Finder warningCard = find.ancestor(
          of: find.text('Warning'),
          matching: find.byType(ClipRRect),
        );
        expect(
          find.descendant(
            of: warningCard,
            matching: find.text('After Alert', findRichText: true),
          ),
          findsNothing,
        );
        // Regular blockquote still renders normally.
        expect(
          find.text('Plain blockquote stays normal.', findRichText: true),
          findsOneWidget,
        );
        // Whole sheet remains under a single SelectionArea.
        expect(find.byType(SelectionArea), findsOneWidget);
        for (final MarkdownBody body in tester.widgetList<MarkdownBody>(
          find.byType(MarkdownBody),
        )) {
          expect(body.selectable, isFalse);
        }

        await tester.tap(find.text('migration', findRichText: true));
        await tester.pump();
        expect(launchedUrls, <String>[
          'https://github.com/example/app/blob/HEAD/MIGRATION.md',
        ]);
      },
    );

    testWidgets(
      'renders alerts preceded by blank quote lines and CRLF endings after a list',
      (WidgetTester tester) async {
        const String preview311ReleaseBody =
            '## In preview\r\n'
            '\r\n'
            '- Liquid Glass theme\r\n'
            '- Update history\r\n'
            '- Fixes\r\n'
            '> \r\n'
            '> [!WARNING]\r\n'
            '> This is a preview build intended for testing.\r\n'
            '> <sub>Built from `feat/update_history` at commit `fa31fc7`</sub>\r\n';

        await openChangeLogSheet(tester, preview311ReleaseBody);

        expect(
          find.textContaining('[!WARNING]', findRichText: true),
          findsNothing,
        );
        expect(find.textContaining('<sub>', findRichText: true), findsNothing);
        expect(find.textContaining('</sub>', findRichText: true), findsNothing);
        expect(find.text('Warning'), findsOneWidget);
        expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
        expect(
          find.textContaining(
            'This is a preview build intended for testing.',
            findRichText: true,
          ),
          findsOneWidget,
        );
        expect(
          find.textContaining(
            'Built from feat/update_history at commit fa31fc7',
            findRichText: true,
          ),
          findsOneWidget,
        );
      },
    );
  });

  group('normalizeChangeLogSubscriptBlocks', () {
    test('leaves inline code spans untouched when followed by real <sub>', () {
      const String input = 'Use `<sub>` tag.\n\n<sub>\nSmall note\n</sub>';
      expect(
        normalizeChangeLogSubscriptBlocks(input),
        'Use `<sub>` tag.\n\n<sub>Small note</sub>',
      );
    });
  });

  group('preprocessChangeLogMarkdown — indented HTML image tables', () {
    test(
      'dedents HTML layout tables and converts <img> and <strong> instead of turning them into code blocks',
      () {
        const String releaseBody =
            '## ✨ New Features\r\n'
            '\r\n'
            '<table>\r\n'
            '    <tr>\r\n'
            '        <td width="33%" align="center" valign="top">\r\n'
            '            <img src="https://github.com/user-attachments/assets/310c7c32" alt="Update History" width="400" /><br />\r\n'
            '            <strong>Update History</strong>\r\n'
            '        </td>\r\n'
            '        <td width="33%" align="center" valign="top">\r\n'
            '            <img src="fastlane/metadata/android/en-US/images/phoneScreenshots/02_view_opts.jpg" alt="Liquid Glass Theme" width=400" /><br />\r\n'
            '            <strong>Liquid Glass Theme</strong>\r\n'
            '        </td>\r\n'
            '    </tr>\r\n'
            '</table>\r\n';

        final String out = preprocessChangeLogMarkdown(
          rawChangeLog: releaseBody,
          appUrl: 'https://github.com/bikram-agarwal/ObtainX',
          appSource: GitHub(),
        );

        expect(
          out,
          contains(
            '\n![Update History](https://github.com/user-attachments/assets/310c7c32)',
          ),
        );
        expect(
          out,
          contains(
            '\n![Liquid Glass Theme](https://raw.githubusercontent.com/bikram-agarwal/ObtainX/HEAD/fastlane/metadata/android/en-US/images/phoneScreenshots/02_view_opts.jpg)',
          ),
        );
        expect(out, contains('\n**Update History**'));
        expect(out, contains('\n**Liquid Glass Theme**'));
        expect(out, isNot(contains('<strong>')));
        expect(out, isNot(contains('    ![')));
      },
    );

    test('preserves HTML examples inside fenced code blocks untouched', () {
      const String input =
          '```html\n<table>\n    <tr><td><img src="a.png" /></td></tr>\n</table>\n```';
      final String out = preprocessChangeLogMarkdown(
        rawChangeLog: input,
        appUrl: 'https://github.com/example/app',
        appSource: GitHub(),
      );
      expect(out, input);
    });

    testWidgets(
      'renders indented HTML <table> screenshots as images and bold captions, not code blocks',
      (WidgetTester tester) async {
        const String tinyPngBase64 =
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=';
        const String releaseBody =
            '## New Features\n\n'
            '<table>\n'
            '    <tr>\n'
            '        <td>\n'
            '            <img src="data:image/png;base64,$tinyPngBase64" alt="Update History" /><br />\n'
            '            <strong>Update History</strong>\n'
            '        </td>\n'
            '    </tr>\n'
            '</table>\n';

        await openChangeLogSheet(tester, releaseBody);

        expect(find.byType(Image), findsOneWidget);
        expect(find.text('Update History', findRichText: true), findsOneWidget);
        expect(
          find.textContaining('![Update History]', findRichText: true),
          findsNothing,
        );
        expect(
          find.textContaining('<strong>', findRichText: true),
          findsNothing,
        );
      },
    );
  });
}
