// Codeberg access token validation in Settings (v1.7.4 sync): the answer
// codeberg.org gives to GET /api/v1/user with the token.

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:obtainium/app_sources/codeberg.dart';
import 'package:obtainium/providers/apps_provider_import_export.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Codeberg.tokenValidationError', () {
    test('200 is valid', () {
      expect(Codeberg.tokenValidationError(200, '{}'), isNull);
    });

    test('401 is an invalid token', () {
      expect(
        Codeberg.tokenValidationError(401, '{"message":"token is invalid"}'),
        tr('codebergTokenInvalid'),
      );
    });

    test('403 for a missing read:user scope is still a valid token', () {
      expect(
        Codeberg.tokenValidationError(
          403,
          '{"message":"token does not have at least one of required scope(s): [read:user]"}',
        ),
        isNull,
      );
    });

    test('other 403s and 429 are reported as rate limits', () {
      expect(
        Codeberg.tokenValidationError(403, 'Forbidden'),
        tr('codebergTokenValidationRateLimited'),
      );
      expect(
        Codeberg.tokenValidationError(429, ''),
        tr('codebergTokenValidationRateLimited'),
      );
    });

    test('anything else is a failed validation', () {
      expect(
        Codeberg.tokenValidationError(500, ''),
        tr('codebergTokenValidationFailed'),
      );
    });
  });

  test('a validated token is remembered by fingerprint only', () async {
    SharedPreferences.setMockInitialValues({});
    final SettingsProvider sp = SettingsProvider()
      ..prefs = await SharedPreferences.getInstance();
    expect(Codeberg.hasValidatedToken('abc', sp), isFalse);
    Codeberg.storeTokenValidation('abc', sp);
    expect(Codeberg.hasValidatedToken('abc', sp), isTrue);
    expect(Codeberg.hasValidatedToken('abd', sp), isFalse);
    expect(
      sp.getSettingString(Codeberg.validatedTokenFingerprintKey),
      isNot(contains('abc')),
    );
    Codeberg.clearTokenValidation(sp);
    expect(Codeberg.hasValidatedToken('abc', sp), isFalse);
  });

  group('Codeberg.normalizeTokenHost', () {
    test('normalizes bare hosts, URLs, www prefixes, and custom ports', () {
      expect(Codeberg.normalizeTokenHost('codefloe.com'), 'codefloe.com');
      expect(Codeberg.normalizeTokenHost('  CODEFLOE.COM  '), 'codefloe.com');
      expect(Codeberg.normalizeTokenHost('www.codefloe.com'), 'codefloe.com');
      expect(
        Codeberg.normalizeTokenHost('https://codefloe.com/owner/repo'),
        'codefloe.com',
      );
      expect(
        Codeberg.normalizeTokenHost('https://git.example.org:3000/a/b'),
        'git.example.org:3000',
      );
      expect(
        Codeberg.normalizeTokenHost('https://codefloe.com:443/a/b'),
        'codefloe.com',
      );
    });

    test('rejects empty or invalid hosts', () {
      expect(Codeberg.normalizeTokenHost(''), isNull);
      expect(Codeberg.normalizeTokenHost('   '), isNull);
      expect(Codeberg.normalizeTokenHost('has space.com'), isNull);
      expect(Codeberg.normalizeTokenHost('.bad.com'), isNull);
    });
  });

  group('Host-keyed Forgejo & Codeberg tokens', () {
    test(
      'migrates legacy forgejo-creds as codeberg.org transparently',
      () async {
        SharedPreferences.setMockInitialValues({
          Codeberg.tokenKey: 'legacy-cb-token',
        });
        final SettingsProvider sp = SettingsProvider()
          ..prefs = await SharedPreferences.getInstance();

        expect(Codeberg.getGlobalHostTokens(sp), {
          'codeberg.org': 'legacy-cb-token',
        });
        expect(
          Codeberg.getGlobalTokenForHost('codeberg.org', sp),
          'legacy-cb-token',
        );
        expect(Codeberg.getGlobalTokenForHost('codefloe.com', sp), isNull);
      },
    );

    test('stores, updates, validates, and removes per-host tokens cleanly', () async {
      SharedPreferences.setMockInitialValues({});
      final SettingsProvider sp = SettingsProvider()
        ..prefs = await SharedPreferences.getInstance();

      Codeberg.setGlobalHostToken('codefloe.com', 'cf-tok', sp);
      Codeberg.storeHostTokenValidation('codefloe.com', 'cf-tok', sp);
      Codeberg.setGlobalHostToken('codeberg.org', 'cb-tok', sp);
      Codeberg.storeHostTokenValidation('codeberg.org', 'cb-tok', sp);

      expect(Codeberg.getGlobalTokenForHost('codefloe.com', sp), 'cf-tok');
      expect(Codeberg.getGlobalTokenForHost('codeberg.org', sp), 'cb-tok');
      expect(sp.getSettingString(Codeberg.tokenKey), 'cb-tok');
      expect(
        Codeberg.hasValidatedHostToken('codefloe.com', 'cf-tok', sp),
        isTrue,
      );
      expect(
        Codeberg.hasValidatedHostToken('codefloe.com', 'other', sp),
        isFalse,
      );

      // Removing all tokens clears storage to empty string so secret detection
      // does not see an empty JSON object "{}" as a stored secret.
      Codeberg.setGlobalHostToken('codefloe.com', '', sp);
      Codeberg.clearHostTokenValidation('codefloe.com', sp);
      Codeberg.setGlobalHostToken('codeberg.org', '', sp);
      Codeberg.clearHostTokenValidation('codeberg.org', sp);

      expect(
        sp.getSettingString(Codeberg.hostTokensKey),
        anyOf(isNull, isEmpty),
      );
      expect(sp.getSettingString(Codeberg.tokenKey), anyOf(isNull, isEmpty));
      expect(
        sp.getSettingString(Codeberg.validatedHostTokenFingerprintsKey),
        anyOf(isNull, isEmpty),
      );
      expect(Codeberg.getGlobalHostTokens(sp), isEmpty);
    });

    test('resolves host-matched tokens without cross-host leakage', () async {
      SharedPreferences.setMockInitialValues({});
      final SettingsProvider sp = SettingsProvider()
        ..prefs = await SharedPreferences.getInstance();

      Codeberg.setGlobalHostToken('codeberg.org', 'cb-tok', sp);
      Codeberg.setGlobalHostToken('codefloe.com', 'cf-tok', sp);
      Codeberg.setGlobalHostToken('git.example.org', 'self-tok', sp);

      final Forgejo forgejo = Forgejo();
      expect(
        await forgejo.getSourceConfigValues(
          const {},
          sp,
          requestUrl: 'https://codefloe.com/owner/repo',
        ),
        {Codeberg.tokenKey: 'cf-tok'},
      );
      // External asset host never receives the token.
      expect(
        await forgejo.getSourceConfigValues(
          const {},
          sp,
          requestUrl: 'https://cdn.other.org/app.apk',
        ),
        isEmpty,
      );
      // Per-app token overrides global host token.
      expect(
        await forgejo.getSourceConfigValues(
          {Codeberg.tokenKey: 'per-app-tok'},
          sp,
          requestUrl: 'https://codefloe.com/owner/repo',
        ),
        {Codeberg.tokenKey: 'per-app-tok'},
      );
      // Overridden self-hosted Forgejo instance resolves its own host token.
      final AppSource overridden = SourceProvider().getSource(
        'https://git.example.org/owner/repo',
        overrideSource: 'Forgejo',
      );
      expect(
        await (overridden as Codeberg).getSourceConfigValues(
          const {},
          sp,
          requestUrl: 'https://git.example.org/owner/repo',
        ),
        {Codeberg.tokenKey: 'self-tok'},
      );
    });

    test('non-Codeberg validation errors use Forgejo messages', () {
      expect(
        Codeberg.tokenValidationError(401, '', host: 'codefloe.com'),
        tr('forgejoTokenInvalid'),
      );
      expect(
        Codeberg.tokenValidationError(429, '', host: 'codefloe.com'),
        tr('forgejoTokenValidationRateLimited'),
      );
      expect(
        Codeberg.tokenValidationError(500, '', host: 'codefloe.com'),
        tr('forgejoTokenValidationFailed'),
      );
    });

    test(
      'host token keys are treated as secrets and ObtainX-only on export',
      () {
        expect(isSecretSettingKey(Codeberg.hostTokensKey), isTrue);
        expect(
          isSecretSettingKey(Codeberg.validatedHostTokenFingerprintsKey),
          isTrue,
        );
        expect(isObtainXOnlySettingKey(Codeberg.hostTokensKey), isTrue);
        expect(
          isObtainXOnlySettingKey(Codeberg.validatedHostTokenFingerprintsKey),
          isTrue,
        );
      },
    );
  });
}
