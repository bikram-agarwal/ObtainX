import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'the insecure-HTTP default ships off and follows the stored value',
    () async {
      SharedPreferences.setMockInitialValues({});
      final SettingsProvider settings = SettingsProvider()
        ..prefs = await SharedPreferences.getInstance();
      addTearDown(settings.dispose);

      expect(settings.allowInsecureByDefault, isFalse);
      int notifications = 0;
      settings.addListener(() => notifications++);
      settings.allowInsecureByDefault = true;
      expect(settings.allowInsecureByDefault, isTrue);
      expect(notifications, 1);
      settings.allowInsecureByDefault = false;
      expect(settings.allowInsecureByDefault, isFalse);
    },
  );

  test('every switch in the updates section is watched by its hash', () {
    // A switch missing from _updateSettingsHash stores its value but never
    // rebuilds the section, so the row looks stuck until some other listed
    // setting changes (the bug this test guards against).
    const String path = 'lib/pages/settings.dart';
    final List<String> lines = File(path).readAsLinesSync();
    final String source = lines.join('\n');
    final Set<String> rows = _settingsUsedIn(
      source,
      'List<Widget> _filteringRows(',
    );
    final Set<String> watched = _settingsUsedIn(
      source,
      'static int _updateSettingsHash(',
    );

    expect(rows, isNotEmpty, reason: 'nothing parsed from _filteringRows');
    expect(
      rows.difference(watched),
      isEmpty,
      reason: '${rows.difference(watched)} tapped but not watched',
    );
  });
}

/// The `sp.<name>` reads inside the block that starts at [marker].
Set<String> _settingsUsedIn(String source, String marker) {
  final int start = source.indexOf(marker);
  expect(start, isNonNegative, reason: '$marker not found');
  // A block ends at its closing `}` (a body) or `);` (an expression body).
  final List<int> ends = <int>[
    source.indexOf('\n  }', start),
    source.indexOf('\n  );', start),
  ].where((int i) => i >= 0).toList();
  final String block = source.substring(
    start,
    ends.isEmpty ? source.length : ends.reduce((int a, int b) => a < b ? a : b),
  );
  return RegExp(r'sp\.([A-Za-z_][A-Za-z0-9_]*)')
      .allMatches(block)
      .map((RegExpMatch m) => m.group(1)!)
      .toSet();
}
