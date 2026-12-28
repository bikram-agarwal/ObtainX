import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:http/http.dart' show Response;
import 'package:obtainium/app_sources/forgejo_pagination.dart';
import 'package:obtainium/app_sources/github.dart';
import 'package:obtainium/app_sources/gradle_app_id.dart';
import 'package:obtainium/components/generated_form_model.dart';
import 'package:obtainium/custom_errors.dart';
import 'package:obtainium/providers/logs_provider.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Settings inherited from the delegated GitHub implementation that mean
/// nothing for Forgejo and are never forwarded (upstream 886f8e58, plus the
/// fork's GHReqPrefixUseToken).
const List<String> _githubOnlySettingKeys = [
  'GHReqPrefix',
  'checkRepoRename',
  'GHReqPrefixUseToken',
];

/// Codeberg.org, the Forgejo instance nearly everyone means.
///
/// Split from [Forgejo] rather than carrying both under one adapter so that a
/// name, an icon, a filter and a list group are all just "which source is
/// this" — no per-URL special cases. The API behaviour lives here and
/// [Forgejo] inherits all of it.
class Codeberg extends AppSource {
  static const String defaultHost = 'codeberg.org';
  static const List<String> suggestedTokenHosts = <String>[
    defaultHost,
    'codefloe.com',
  ];

  /// The Forgejo access token (upstream #2788, v1.6.17 sync D15). Saved per app
  /// under this key, and mirrored for codeberg.org alongside [hostTokensKey]
  /// for backwards compatibility with older backups.
  static const String tokenKey = 'forgejo-creds';

  /// Global Forgejo/Codeberg access tokens keyed by normalized host
  /// (`{"codeberg.org": "...", "codefloe.com": "..."}`). Ends in `-creds` so
  /// backup redaction treats it as a secret automatically.
  static const String hostTokensKey = 'forgejo-host-creds';
  static const String tokenHelpUrl =
      'https://forgejo.org/docs/latest/user/api-usage/#authentication';
  static const String codebergTokenHelpUrl =
      'https://docs.codeberg.org/advanced/access-token/';

  // Token validation for the Settings field, like GitHub's and GitLab's PAT
  // checks: saving validates the token against the host, and a fingerprint of
  // the last validated token is stored so the UI can show it as validated.
  static const String validatedTokenFingerprintKey =
      'codeberg-validated-token-fingerprint';
  static const String validatedHostTokenFingerprintsKey =
      'forgejo-validated-host-token-fingerprints';

  /// Normalizes a user-entered host or URL (e.g. `https://www.codefloe.com/a/b`
  /// or `git.example.org:3000`) to the canonical lowercase host key used for
  /// global Forgejo tokens. Returns null if [raw] is not a valid host.
  static String? normalizeTokenHost(String raw) {
    final String trimmed = raw.trim();
    if (trimmed.isEmpty || RegExp(r'\s').hasMatch(trimmed)) return null;
    final Uri? parsed = Uri.tryParse(
      trimmed.contains('://') ? trimmed : 'https://$trimmed',
    );
    if (parsed == null) return null;
    String host = parsed.host.toLowerCase();
    if (host.startsWith('www.')) {
      host = host.substring(4);
    }
    if (host.isEmpty || host.startsWith('.') || host.endsWith('.')) {
      return null;
    }
    if (parsed.hasPort && parsed.port != 443 && parsed.port != 80) {
      return '$host:${parsed.port}';
    }
    return host;
  }

  static String _bareHost(String normalizedHost) {
    final int colon = normalizedHost.lastIndexOf(':');
    if (colon <= 0 || normalizedHost.contains(']')) return normalizedHost;
    return normalizedHost.substring(0, colon);
  }

  static Map<String, String> _decodeNormalizedHostMap(String? raw) {
    if (raw == null || raw.trim().isEmpty) return <String, String>{};
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map) return <String, String>{};
      final Map<String, String> result = <String, String>{};
      decoded.forEach((Object? key, Object? value) {
        if (key is! String || value is! String) return;
        final String? host = normalizeTokenHost(key);
        final String trimmedValue = value.trim();
        if (host != null && trimmedValue.isNotEmpty) {
          result[host] = trimmedValue;
        }
      });
      return result;
    } catch (_) {
      return <String, String>{};
    }
  }

  /// Returns all globally configured Forgejo/Codeberg tokens keyed by
  /// normalized host. Falls back to the legacy [tokenKey] for `codeberg.org`
  /// so existing installations and older backups migrate transparently.
  static Map<String, String> getGlobalHostTokens(
    SettingsProvider settingsProvider,
  ) {
    final Map<String, String> tokens = _decodeNormalizedHostMap(
      settingsProvider.getSettingString(hostTokensKey),
    );
    if (!tokens.containsKey(defaultHost)) {
      final String legacy =
          settingsProvider.getSettingString(tokenKey)?.trim() ?? '';
      if (legacy.isNotEmpty) {
        tokens[defaultHost] = legacy;
      }
    }
    return tokens;
  }

  /// Looks up a globally configured Forgejo/Codeberg token for [host].
  static String? getGlobalTokenForHost(
    String host,
    SettingsProvider settingsProvider,
  ) {
    final String? normalized = normalizeTokenHost(host);
    if (normalized == null) return null;
    final Map<String, String> tokens = getGlobalHostTokens(settingsProvider);
    return tokens[normalized] ?? tokens[_bareHost(normalized)];
  }

  /// Saves or removes (when [token] is blank) the global token for [host].
  static void setGlobalHostToken(
    String host,
    String token,
    SettingsProvider settingsProvider,
  ) {
    final String? normalized = normalizeTokenHost(host);
    if (normalized == null) return;
    final String trimmed = token.trim();
    final Map<String, String> tokens = getGlobalHostTokens(settingsProvider);
    if (trimmed.isEmpty) {
      tokens.remove(normalized);
    } else {
      tokens[normalized] = trimmed;
    }
    settingsProvider.setSettingString(
      hostTokensKey,
      tokens.isEmpty ? '' : jsonEncode(tokens),
    );
    if (normalized == defaultHost) {
      settingsProvider.setSettingString(tokenKey, trimmed);
    }
  }

  static String? tokenFingerprint(String? token) {
    if (token == null || token.isEmpty) return null;
    return sha256.convert(utf8.encode(token)).toString();
  }

  static bool hasValidatedHostToken(
    String host,
    String? token,
    SettingsProvider settingsProvider,
  ) {
    final String? normalized = normalizeTokenHost(host);
    final String? fingerprint = tokenFingerprint(token);
    if (normalized == null || fingerprint == null) return false;
    final Map<String, String> fingerprints = _decodeNormalizedHostMap(
      settingsProvider.getSettingString(validatedHostTokenFingerprintsKey),
    );
    if (fingerprints[normalized] == fingerprint) return true;
    if (normalized == defaultHost) {
      return settingsProvider.getSettingString(validatedTokenFingerprintKey) ==
          fingerprint;
    }
    return false;
  }

  static void storeHostTokenValidation(
    String host,
    String token,
    SettingsProvider settingsProvider,
  ) {
    final String? normalized = normalizeTokenHost(host);
    final String? fingerprint = tokenFingerprint(token);
    if (normalized == null || fingerprint == null) return;
    final Map<String, String> fingerprints = _decodeNormalizedHostMap(
      settingsProvider.getSettingString(validatedHostTokenFingerprintsKey),
    );
    fingerprints[normalized] = fingerprint;
    settingsProvider.setSettingString(
      validatedHostTokenFingerprintsKey,
      jsonEncode(fingerprints),
    );
    if (normalized == defaultHost) {
      settingsProvider.setSettingString(
        validatedTokenFingerprintKey,
        fingerprint,
      );
    }
  }

  static void clearHostTokenValidation(
    String host,
    SettingsProvider settingsProvider,
  ) {
    final String? normalized = normalizeTokenHost(host);
    if (normalized == null) return;
    final Map<String, String> fingerprints = _decodeNormalizedHostMap(
      settingsProvider.getSettingString(validatedHostTokenFingerprintsKey),
    );
    fingerprints.remove(normalized);
    settingsProvider.setSettingString(
      validatedHostTokenFingerprintsKey,
      fingerprints.isEmpty ? '' : jsonEncode(fingerprints),
    );
    if (normalized == defaultHost) {
      settingsProvider.setSettingString(validatedTokenFingerprintKey, '');
    }
  }

  static bool hasValidatedToken(
    String? token,
    SettingsProvider settingsProvider,
  ) => hasValidatedHostToken(defaultHost, token, settingsProvider);

  static void clearTokenValidation(SettingsProvider settingsProvider) =>
      clearHostTokenValidation(defaultHost, settingsProvider);

  static void storeTokenValidation(
    String token,
    SettingsProvider settingsProvider,
  ) => storeHostTokenValidation(defaultHost, token, settingsProvider);

  /// The error to show for a Forgejo host's answer to `GET /api/v1/user` with
  /// the token, or null when the token is valid.
  ///
  /// A valid token that lacks the `read:user` scope gets a 403 naming the
  /// scope. ObtainX only reads repositories with it, so that still counts as
  /// valid; an invalid token gets 401.
  static String? tokenValidationError(
    int statusCode,
    String body, {
    String host = defaultHost,
  }) {
    final bool isCodeberg =
        (normalizeTokenHost(host) ?? defaultHost) == defaultHost;
    if (statusCode == 200) return null;
    if (statusCode == 401) {
      return tr(isCodeberg ? 'codebergTokenInvalid' : 'forgejoTokenInvalid');
    }
    if (statusCode == 403 && body.toLowerCase().contains('scope')) return null;
    if (statusCode == 403 || statusCode == 429) {
      return tr(
        isCodeberg
            ? 'codebergTokenValidationRateLimited'
            : 'forgejoTokenValidationRateLimited',
      );
    }
    return tr(
      isCodeberg
          ? 'codebergTokenValidationFailed'
          : 'forgejoTokenValidationFailed',
    );
  }

  /// Checks [token] against [host] (defaulting to codeberg.org). Returns null
  /// when it is valid, otherwise a message for the user. Goes through
  /// HttpService, so certificate pinning applies when it is on.
  static Future<String?> validateToken(
    String token, {
    String host = defaultHost,
  }) async {
    final String? normalizedHost = normalizeTokenHost(host);
    final bool isCodeberg = normalizedHost == defaultHost;
    final String trimmed = token.trim();
    if (normalizedHost == null || trimmed.isEmpty) {
      return tr(
        isCodeberg
            ? 'codebergTokenValidationFailed'
            : 'forgejoTokenValidationFailed',
      );
    }
    try {
      final HttpService service = HttpService();
      final streamed = await service.sourceRequestStreamResponse(
        'GET',
        'https://$normalizedHost/api/v1/user',
        <String, String>{
          'Authorization': 'token $trimmed',
          'Accept': 'application/json',
        },
        const <String, dynamic>{},
      );
      final Response response = await service
          .httpClientResponseStreamToFinalResponse(
            streamed.value.key,
            'GET',
            streamed.key.toString(),
            streamed.value.value,
          );
      return tokenValidationError(
        response.statusCode,
        response.body,
        host: normalizedHost,
      );
    } catch (_) {
      return tr(
        isCodeberg
            ? 'codebergTokenValidationFailed'
            : 'forgejoTokenValidationFailed',
      );
    }
  }

  /// Whether this source's default branding is Codeberg.org (used for field
  /// labels). Global token lookup itself is host-scoped for both [Codeberg]
  /// and [Forgejo] via [getGlobalTokenForHost], so a token only ever reaches
  /// its matching host.
  bool readsGlobalToken = true;

  final GitHub _gh;

  /// [apiHelper] stands in for the GitHub adapter that makes Codeberg's API
  /// calls, for tests.
  Codeberg({GitHub? apiHelper}) : _gh = apiHelper ?? GitHub(hostChanged: true) {
    name = 'Codeberg';
    hosts = [defaultHost];
    canSearch = true;
    // Same deal as GitHub: the repo is right there, so try to read the app id
    // out of it instead of making the user download an APK first. Optional
    // because a Gradle scrape is a guess — see [tryInferringAppId].
    appIdInferIsOptional = true;
    // Release dates come through [_gh] (published_at, commit or asset dates),
    // so "Release date" can be the version string here too (upstream #3339).
    // Unlike upstream, no includeAdditionalOptsInMainSearch: see [Forgejo].
    showReleaseDateAsVersionToggle = true;
  }

  /// Forgejo's contents endpoint is GitHub's, path for path and payload for
  /// payload (base64 `content`), so the shared decoder applies unchanged.
  @override
  Future<String?> tryInferringAppId(
    String standardUrl, {
    Map<String, dynamic> additionalSettings = const {},
  }) async {
    final Uri standardUri = Uri.parse(standardUrl);
    final String repoApiUrl = standardUri
        .replace(path: '/api/v1/repos${standardUri.path}')
        .toString();
    return inferAppIdFromGradleFiles(
      (String path) async {
        final res = await sourceRequest(
          '$repoApiUrl/contents/$path',
          additionalSettings,
        );
        if (res.statusCode != 200) return null;
        return decodeRepoContentsApiBody(res.body);
      },
      listRepoFilePaths: () async {
        final res = await sourceRequest(
          '$repoApiUrl/git/trees/HEAD?recursive=true&per_page=1000',
          additionalSettings,
        );
        if (res.statusCode != 200) return null;
        return repoFilePathsFromTreeApiBody(res.body);
      },
      onError: (String message) => unawaited(LogsProvider().add(message)),
      // See the note on GitHub's call: a per-channel flavour named after this
      // host decides the id its build installs as.
      preferredFlavorNames: const <String>{'codeberg', 'forgejo'},
    );
  }

  /// Forgejo's release API is GitHub-shaped, so nearly all of GitHub's options
  /// apply verbatim — verified against `codeberg.org/api/v1` on 2026-08-18, whose
  /// release payloads carry `tag_name`, `name`, `body`, `prerelease` and
  /// `published_at`, and which serves `/releases/latest` (so "Verify the 'latest'
  /// tag" genuinely works here).
  ///
  /// Build verification is the exception and is filtered out: attestations are a
  /// GitHub-only feature, and [AppsProvider.verifyGitHubAttestation] returns
  /// early on `source is! GitHub`, so the dropdown could never affect anything.
  /// Leaving it visible was worse than useless — the Add-app form's sanitiser is
  /// itself gated on `pickedSource is GitHub`, so on Codeberg every mode looked
  /// selectable and the "needs a validated GitHub PAT" check never ran.
  @override
  List<List<GeneratedFormItem>>
  get additionalSourceAppSpecificSettingFormItems => _gh
      .additionalSourceAppSpecificSettingFormItems
      .map(
        (row) => row
            .where((item) => item.key != GitHub.buildVerificationModeKey)
            .toList(),
      )
      .where((row) => row.isNotEmpty)
      .toList();

  @override
  List<GeneratedFormItem> get searchQuerySettingFormItems =>
      _gh.searchQuerySettingFormItems;

  bool get _usesGlobalToken => readsGlobalToken && !hostChanged;

  @override
  List<GeneratedFormItem> get sourceConfigSettingFormItems => [
    GeneratedFormTextField(
      tokenKey,
      label: tr(_usesGlobalToken ? 'codebergTokenLabel' : 'forgejoTokenLabel'),
      password: true,
      required: false,
      helpUrl: _usesGlobalToken ? codebergTokenHelpUrl : tokenHelpUrl,
    ),
  ];

  @override
  Future<Map<String, String>> getSourceConfigValues(
    Map<String, dynamic> additionalSettings,
    SettingsProvider settingsProvider, {
    String? requestUrl,
  }) async {
    if (requestUrl != null && !_isOwnHost(requestUrl)) {
      return const <String, String>{};
    }
    final Object? perApp = additionalSettings[tokenKey];
    if (perApp is String && perApp.trim().isNotEmpty) {
      return <String, String>{tokenKey: perApp.trim()};
    }
    final String? targetHost = requestUrl != null
        ? normalizeTokenHost(requestUrl)
        : (hosts.isNotEmpty ? normalizeTokenHost(hosts[0]) : null);
    if (targetHost == null) return const <String, String>{};
    final String? globalToken = getGlobalTokenForHost(
      targetHost,
      settingsProvider,
    );
    return <String, String>{
      if (globalToken != null && globalToken.trim().isNotEmpty)
        tokenKey: globalToken.trim(),
    };
  }

  /// [settings] without the GitHub-only keys, with the effective token in
  /// GitHub's key so the delegated header logic sends it. A token saved by an
  /// older version under GitHub's key (per app) still counts.
  Future<Map<String, dynamic>> _requestSettings(
    Map<String, dynamic> settings, {
    String? requestUrl,
  }) async {
    final Map<String, dynamic> cleaned = Map<String, dynamic>.from(settings)
      ..removeWhere((key, _) => _githubOnlySettingKeys.contains(key));
    if (requestUrl != null && !_isOwnHost(requestUrl)) {
      cleaned.remove(GitHub.githubCredsKey);
      return cleaned;
    }
    // Only a stored value is read, so skip SettingsProvider's one-time init.
    final SettingsProvider settingsProvider = SettingsProvider()
      ..prefs = await SharedPreferences.getInstance();
    final Map<String, String> sourceConfig = await getSourceConfigValues(
      cleaned,
      settingsProvider,
      requestUrl: requestUrl,
    );
    String? token = sourceConfig[tokenKey];
    if (token == null || token.trim().isEmpty) {
      final Object? legacy = cleaned[GitHub.githubCredsKey];
      token = legacy is String ? legacy : null;
    }
    if (token != null && token.trim().isNotEmpty) {
      cleaned[GitHub.githubCredsKey] = token;
    }
    return cleaned;
  }

  /// Whether [url] is on one of this source's own hosts. The token is only for
  /// that host: a release asset can link to another one, which must not receive
  /// it.
  bool _isOwnHost(String url) {
    final String? host = Uri.tryParse(url)?.host.toLowerCase();
    if (host == null || host.isEmpty) return false;
    return hosts.any((String configured) {
      final String own = configured.toLowerCase();
      return host == own || host == 'www.$own';
    });
  }

  @override
  Future<Map<String, String>?> getRequestHeaders(
    Map<String, dynamic> additionalSettings,
    String url, {
    bool forAPKDownload = false,
  }) async {
    final Map<String, dynamic> settings = await _requestSettings(
      additionalSettings,
      requestUrl: url,
    );
    if (!_isOwnHost(url)) settings.remove(GitHub.githubCredsKey);
    return _gh.getRequestHeaders(settings, url, forAPKDownload: forAPKDownload);
  }

  /// Through [_gh], like the API calls, so a rejected token gets the one
  /// unauthenticated retry there (upstream #3211) instead of failing the call.
  @override
  Future<Response> sourceRequest(
    String url,
    Map<String, dynamic> additionalSettings, {
    bool followRedirects = true,
    Object? postBody,
  }) async => _gh.sourceRequest(
    url,
    await _requestSettings(additionalSettings, requestUrl: url),
    followRedirects: followRedirects,
    postBody: postBody,
  );

  /// Clears GitHub-only keys an app may carry from an Obtainium backup or a
  /// source swap.
  @override
  App postProcessApp(App app) {
    // [_gh] records when this check read the repository's archived flag.
    app = _gh.postProcessApp(app);
    if (!app.additionalSettings.keys.any(_githubOnlySettingKeys.contains)) {
      return app;
    }
    return app.copyWith(
      additionalSettings: Map<String, dynamic>.from(app.additionalSettings)
        ..removeWhere((key, _) => _githubOnlySettingKeys.contains(key)),
    );
  }

  /// The port is part of a self-hosted instance's address (upstream #3472).
  @override
  String sourceSpecificStandardizeURL(String url, {bool forSelection = false}) {
    return standardizeUrlWithRegex(
      url,
      subdomainPrefix: r'(www\.)?',
      pathPattern: r'(?::[0-9]+)?/[^/]+/[^/]+',
    );
  }

  /// Always reduces the URL to the repository root, also on an overridden
  /// host (upstream #3290): the base skips that step when the host changed,
  /// which left `…/owner/repo/releases` as the stored URL of a self-hosted
  /// instance.
  @override
  String standardizeUrl(String url) =>
      sourceSpecificStandardizeURL(preStandardizeUrl(url));

  /// The repository's API URL, also used for its archived flag (D8).
  static String _repoApiUrl(String standardUrl) {
    final Uri standardUri = Uri.parse(standardUrl);
    return standardUri
        .replace(path: '/api/v1/repos${standardUri.path}')
        .toString();
  }

  @override
  String? changeLogPageFromStandardUrl(String standardUrl) =>
      '$standardUrl/releases';

  @override
  Future<APKDetails> getLatestAPKDetails(
    String standardUrl,
    Map<String, dynamic> additionalSettings,
  ) async {
    try {
      // The delegate decides from the previous check what it can skip, e.g.
      // re-reading the repository's archived flag.
      _gh.previouslyCheckedApp = previouslyCheckedApp;
      final Map<String, dynamic> settings = await _requestSettings(
        additionalSettings,
        requestUrl: standardUrl,
      );
      return await _gh.fetchReleaseDetailsWithTagFallback(
        standardUrl,
        settings,
        (bool useTagUrl) async {
          final standardUri = Uri.parse(standardUrl);
          final apiPath =
              '/api/v1/repos${standardUri.path}/${useTagUrl ? 'tags' : 'releases'}';
          return standardUri
              .replace(path: apiPath, queryParameters: {'limit': '50'})
              .toString();
        },
        null,
        repoApiUrl: _repoApiUrl(standardUrl),
        // Forgejo ignores GitHub's per_page and serves 30 releases a page, so
        // read every page (up to 10 of 50) before filtering (upstream #3533).
        releaseListLoader: (String requestUrl) => fetchAllForgejoPages(
          Uri.parse(requestUrl),
          (Uri uri) => _gh.sourceRequest(uri.toString(), settings),
        ),
      );
    } catch (e) {
      rethrowOrWrapError(e);
    }
  }

  @override
  Future<Map<String, SearchResultDetails>> searchWithDetails(
    String query, {
    Map<String, dynamic> querySettings = const {},
  }) async {
    final String origin = 'https://${hosts[0]}';
    return _gh.searchCommonWithDetails(
      query,
      '$origin/api/v1/repos/search?q=${Uri.encodeQueryComponent(query)}&limit=100',
      'data',
      querySettings: querySettings,
      // The saved codeberg.org token, sent without prompting (upstream's
      // search prompt is dropped: it disables result caching for every source).
      additionalSettings: await _requestSettings(const {}, requestUrl: origin),
    );
  }

  @override
  Future<Map<String, List<String>>> search(
    String query, {
    Map<String, dynamic> querySettings = const {},
  }) async {
    final Map<String, SearchResultDetails> detailedResults =
        await searchWithDetails(query, querySettings: querySettings);
    return AppSource.subtitleLinesByUrl(detailedResults);
  }
}

/// Forgejo instances other than Codeberg.org.
///
/// Same API, same behaviour — only the branding and the host list differ, so
/// this is [Codeberg] with a different name. Seeded with the public instances
/// we know about; anything else reaches this adapter through the app's
/// "Override source" setting.
///
/// Not searchable: Forgejo instances share no index, so a search would have to
/// prompt for one, and prompting means includeAdditionalOptsInMainSearch, which
/// disables result caching for every source in the same search. People tracking
/// a repo on a small instance already know its URL and add it directly.
class Forgejo extends Codeberg {
  Forgejo() {
    name = 'Forgejo';
    hosts = ['codefloe.com'];
    canSearch = false;
    readsGlobalToken = false;
  }
}
