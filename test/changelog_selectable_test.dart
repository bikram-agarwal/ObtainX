import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/app_sources/github.dart';
import 'package:obtainium/models/app.dart';
import 'package:obtainium/pages/apps.dart';

/// The changelog sheet is the one screen whose text users routinely need to
/// quote: issue reports, chat messages, translations. It used to render without
/// any selection because `MarkdownBody` defaults to `selectable: false`.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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

  testWidgets('one SelectionArea covers every Markdown block', (
    WidgetTester tester,
  ) async {
    await openChangeLogSheet(
      tester,
      '### Highlights\n\n- First change\n- Second change\n\nSee [the docs](docs).',
    );

    final MarkdownBody body = tester.widget<MarkdownBody>(
      find.byType(MarkdownBody),
    );
    // Selection belongs to the sheet's SelectionArea, not to per-block
    // SelectableText widgets: MarkdownBody's own `selectable` would create a
    // separate selection for every heading, bullet and paragraph.
    expect(body.selectable, isFalse);

    final Finder area = find.byType(SelectionArea);
    expect(area, findsOneWidget);
    expect(
      find.descendant(of: area, matching: find.byType(MarkdownBody)),
      findsOneWidget,
    );
    // All three blocks sit under that one registrar, so a drag can run from the
    // heading through the list to the closing paragraph.
    expect(
      find.descendant(
        of: area,
        matching: find.text('Highlights', findRichText: true),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: area,
        matching: find.text('First change', findRichText: true),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: area,
        matching: find.text('See the docs.', findRichText: true),
      ),
      findsOneWidget,
    );
  });

  testWidgets('tapping a Markdown link still opens it', (
    WidgetTester tester,
  ) async {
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
        return const StandardMethodCodec().encodeSuccessEnvelope(<Object?>[
          true,
        ]);
      });
    }
    addTearDown(() {
      messenger.setMockMethodCallHandler(legacyUrlLauncherChannel, null);
      for (final String channelName in pigeonLaunchChannels) {
        messenger.setMockMessageHandler(channelName, null);
      }
    });

    await openChangeLogSheet(tester, '[the docs](docs)');

    // The link is the only text in its block, so tapping the rendered text
    // exercises the link recogniser rather than calling onTapLink directly.
    await tester.tap(find.text('the docs', findRichText: true));
    await tester.pump();

    expect(launchedUrls, <String>[
      'https://github.com/example/app/blob/HEAD/docs',
    ]);
  });
}
