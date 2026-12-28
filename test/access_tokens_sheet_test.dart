import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:obtainium/app_sources/codeberg.dart';
import 'package:obtainium/app_sources/gitcode.dart';
import 'package:obtainium/app_sources/gitee.dart';
import 'package:obtainium/app_sources/github.dart';
import 'package:obtainium/app_sources/gitlab.dart';
import 'package:obtainium/components/access_tokens_sheet.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('loadSavedAccessTokens reads all configured sources in order', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      GitHub.githubCredsKey: 'gh-tok',
      'gitlab-creds': 'gl-tok',
      GitCode.tokenKey: 'gc-tok',
      Gitee.tokenKey: 'gt-tok',
    });
    final SettingsProvider sp = SettingsProvider()
      ..prefs = await SharedPreferences.getInstance();
    GitHub.storePATValidation('gh-tok', sp);
    Codeberg.setGlobalHostToken('codeberg.org', 'cb-tok', sp);
    Codeberg.setGlobalHostToken('codefloe.com', 'cf-tok', sp);
    Codeberg.storeHostTokenValidation('codefloe.com', 'cf-tok', sp);
    Codeberg.setGlobalHostToken('git.example.org', 'self-tok', sp);
    GitCode.storeTokenValidation('gc-tok', sp);

    final List<SavedAccessTokenEntry> entries = loadSavedAccessTokens(sp);
    expect(entries.map((SavedAccessTokenEntry e) => e.label).toList(), <String>[
      'GitHub',
      'GitLab',
      'Codeberg',
      'Codefloe',
      'git.example.org',
      'GitCode',
      'Gitee',
    ]);
    expect(entries[0].validated, isTrue);
    expect(entries[1].validated, isFalse);
    expect(entries[3].validated, isTrue);
    expect(entries[4].provider, AccessTokenProvider.forgejoCustom);
    expect(entries[5].provider, AccessTokenProvider.gitcode);
    expect(entries[5].validated, isTrue);
  });

  testWidgets('AccessTokensSheet validates, saves, edits, and deletes tokens', (
    WidgetTester tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final SettingsProvider sp = SettingsProvider()
      ..prefs = await SharedPreferences.getInstance();
    final List<String> validatedCalls = <String>[];

    await tester.pumpWidget(
      ChangeNotifierProvider<SettingsProvider>.value(
        value: sp,
        child: MaterialApp(
          home: Scaffold(
            body: AccessTokensSheet(
              validateToken:
                  (
                    AccessTokenProvider provider,
                    String token, {
                    String? host,
                  }) async {
                    validatedCalls.add('${provider.name}:${host ?? ''}:$token');
                    if (token == 'bad') return 'Invalid token';
                    return null;
                  },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Save a GitHub token.
    await tester.enterText(find.byType(TextField).first, 'ghp_valid_123');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.save_rounded));
    await tester.pumpAndSettle();

    expect(validatedCalls, <String>['github::ghp_valid_123']);
    expect(sp.getSettingString(GitHub.githubCredsKey), 'ghp_valid_123');
    expect(GitHub.hasValidatedPAT('ghp_valid_123', sp), isTrue);
    expect(find.byIcon(Icons.verified_user_rounded), findsOneWidget);

    // Reject an invalid token without overwriting saved value.
    await tester.tap(find.byIcon(Icons.edit_rounded));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'bad');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.save_rounded));
    await tester.pumpAndSettle();

    expect(find.text('Invalid token'), findsOneWidget);
    expect(sp.getSettingString(GitHub.githubCredsKey), 'ghp_valid_123');

    // Delete the saved GitHub token.
    await tester.tap(find.byIcon(Icons.delete_outline_rounded));
    await tester.pumpAndSettle();

    expect(sp.getSettingString(GitHub.githubCredsKey), anyOf(isNull, isEmpty));
    expect(GitHub.hasValidatedPAT('ghp_valid_123', sp), isFalse);
    expect(GitLab.hasValidatedPAT('ghp_valid_123', sp), isFalse);
    expect(find.byIcon(Icons.help_outline_rounded), findsOneWidget);
    expect(find.byIcon(Icons.open_in_new_rounded), findsOneWidget);
  });

  testWidgets('GitCode can be selected, validated, and saved', (
    WidgetTester tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final SettingsProvider sp = SettingsProvider()
      ..prefs = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      ChangeNotifierProvider<SettingsProvider>.value(
        value: sp,
        child: MaterialApp(
          home: Scaffold(
            body: AccessTokensSheet(
              validateToken: (
                AccessTokenProvider provider,
                String token, {
                String? host,
              }) async => null,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(DropdownButton<AccessTokenProvider>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('GitCode').last);
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, 'gc-tok');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.save_rounded));
    await tester.pumpAndSettle();

    expect(sp.getSettingString(GitCode.tokenKey), 'gc-tok');
    expect(GitCode.hasValidatedToken('gc-tok', sp), isTrue);
    expect(find.text('GitCode token validated'), findsOneWidget);
  });

  test('help and token-creation URLs resolve properly per source', () {
    expect(
      accessTokenHelpUrl(AccessTokenProvider.codeberg),
      'https://docs.codeberg.org/advanced/access-token/',
    );
    expect(
      accessTokenCreateUrl(AccessTokenProvider.codeberg),
      'https://codeberg.org/user/settings/applications',
    );
    expect(
      accessTokenCreateUrl(AccessTokenProvider.codefloe),
      'https://codefloe.com/user/settings/applications',
    );
    expect(
      accessTokenHelpUrl(AccessTokenProvider.gitcode),
      'https://docs.gitcode.com/docs/apis/',
    );
    expect(
      accessTokenCreateUrl(AccessTokenProvider.gitcode),
      'https://gitcode.com/setting/token-standard',
    );
    expect(
      accessTokenHelpUrl(AccessTokenProvider.gitee),
      'https://gitee.com/api/v5/oauth_doc',
    );
    expect(
      accessTokenCreateUrl(AccessTokenProvider.gitee),
      'https://gitee.com/profile/personal_access_tokens',
    );
    expect(accessTokenCreateUrl(AccessTokenProvider.forgejoCustom), isNull);
    expect(
      accessTokenCreateUrl(
        AccessTokenProvider.forgejoCustom,
        customHost: 'https://git.example.org/owner/repo',
      ),
      'https://git.example.org/user/settings/applications',
    );
  });
}
