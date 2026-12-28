import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:http/http.dart' show Response;
import 'package:obtainium/app_sources/github.dart';
import 'package:obtainium/app_sources/gradle_app_id.dart';
import 'package:obtainium/components/generated_form_model.dart';
import 'package:obtainium/custom_errors.dart';
import 'package:obtainium/providers/logs_provider.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// GitCode (gitcode.com), the Chinese code host.
///
/// Its API v5 follows the AtomGit protocol, which is GitHub-shaped: a release
/// list with `tag_name`, `name`, `body`, `prerelease` and `assets` entries
/// carrying `name` + `browser_download_url`. That is close enough that release
/// fetching, sorting, filtering, the prerelease / `verifyLatestTag` /
/// minimum-age handling and version-string selection are delegated to [GitHub]
/// (the pattern [Codeberg] uses), instead of keeping a second copy of that
/// pipeline here where it drifted from GitHub's: APK filters were not applied
/// inside the release loop, `extractVersionFromAssetName` read an unfiltered
/// asset name and `allAssetUrls` was dropped.
///
/// Only the genuinely GitCode-specific parts live here: `access_token`
/// query-parameter auth (the API takes no bearer header), the platform search
/// endpoint, the base64 `contents` endpoint used for app-id inference, nested
/// namespaces and URL standardisation. Release entries are normalised into
/// GitHub's shape by [_normalizeRelease] before the delegate sees them, which
/// also maps each uploaded asset's `id` onto a digest and folds the release
/// body's markdown APK links into `assets[]`.
///
/// Verified against api.gitcode.com on 2026-11-30:
///
/// - `/releases` answers 200 with the list oldest first; `/releases/latest`
///   answers 200, or 400 `Release not found` when the repository has no
///   releases (not a 404).
/// - `/tags` answers **201**, not 200.
/// - Every release also carries four generated source archives
///   (`type: 'source'`, with no `id` or `size`). Those are repo snapshots,
///   never installable files, so they are dropped in [_normalizeRelease].
/// - Uploaded assets (`type: 'attach'`) carry `id` and `size`; those published
///   from about 2026-09 also carry a real `digest: sha256:...`.
/// - Release downloads answer 302 to `file-cdn.gitcode.com` with a signed
///   `auth_key`, so they need neither the token nor the API host.
///
/// gitcode.com is not one of the built-in pinned hosts: certificate pinning
/// does not cover it, so the "Enable certificate pinning" switch has no effect
/// on requests made by this source.
class GitCode extends AppSource {
  static const String apiBase = 'https://api.gitcode.com/api/v5';

  /// GitCode's personal access token, saved in Settings -> Source-specific.
  /// API v5 takes it as an `access_token` query parameter, not a header.
  static const String tokenKey = 'gitcode-creds';

  /// GitCode's API documentation, which explains how access tokens are used.
  static const String tokenHelpUrl = 'https://docs.gitcode.com/docs/apis/';

  /// The page where a personal access token is created.
  static const String tokenCreateUrl =
      'https://gitcode.com/setting/token-standard';

  /// Fingerprint of the token that was last checked against gitcode.com, so
  /// the settings row can show a verified mark without storing the token
  /// itself.
  static const String validatedTokenFingerprintKey =
      'gitcode-validated-token-fingerprint';

  /// Options inherited from the delegated [GitHub] implementation that mean
  /// nothing on GitCode: GitHub-only request plumbing (the token travels in a
  /// query parameter here), draft releases (API v5 has none), asset timestamps
  /// used as the release date, the commit-SHA version string and the
  /// build-attestation checks.
  static const List<String> _githubOnlySettingKeys = [
    'GHReqPrefix',
    'GHReqPrefixUseToken',
    'checkRepoRename',
    'includeDrafts',
    'useLatestAssetDateAsReleaseDate',
    'releaseCommitShaAsVersion',
    GitHub.buildVerificationModeKey,
  ];

  static String? tokenFingerprint(String? token) {
    final String trimmed = token?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    return sha256.convert(utf8.encode(trimmed)).toString();
  }

  static bool hasValidatedToken(
    String? token,
    SettingsProvider settingsProvider,
  ) {
    final String? fingerprint = tokenFingerprint(token);
    if (fingerprint == null) return false;
    return settingsProvider.getSettingString(validatedTokenFingerprintKey) ==
        fingerprint;
  }

  static void clearTokenValidation(SettingsProvider settingsProvider) {
    settingsProvider.setSettingString(validatedTokenFingerprintKey, '');
  }

  static void storeTokenValidation(
    String token,
    SettingsProvider settingsProvider,
  ) {
    final String? fingerprint = tokenFingerprint(token);
    if (fingerprint == null) return;
    settingsProvider.setSettingString(
      validatedTokenFingerprintKey,
      fingerprint,
    );
  }

  /// Message for the answer gitcode.com gives to `GET /api/v5/user`, or null
  /// when the token is valid.
  static String? tokenValidationError(int statusCode, String body) {
    if (statusCode == 200) return null;
    if (statusCode == 401) return tr('gitcodeTokenInvalid');
    if (statusCode == 403 || statusCode == 429) {
      return tr('gitcodeTokenValidationRateLimited');
    }
    return tr('gitcodeTokenValidationFailed');
  }

  /// Checks [token] against gitcode.com. Returns null when it is valid,
  /// otherwise a message for the user. Runs through HttpService like every
  /// other source, but gitcode.com is not one of the built-in pinned hosts,
  /// so the certificate-pinning switch does not cover this request.
  static Future<String?> validateToken(String token) async {
    final String trimmed = token.trim();
    if (trimmed.isEmpty) return tr('gitcodeTokenInvalid');
    try {
      final HttpService service = HttpService();
      final streamed = await service.sourceRequestStreamResponse(
        'GET',
        '$apiBase/user?access_token=${Uri.encodeQueryComponent(trimmed)}',
        <String, String>{'Accept': 'application/json'},
        const <String, dynamic>{},
      );
      final Response response = await service
          .httpClientResponseStreamToFinalResponse(
            streamed.value.key,
            'GET',
            streamed.key.toString(),
            streamed.value.value,
          );
      return tokenValidationError(response.statusCode, response.body);
    } catch (_) {
      return tr('gitcodeTokenValidationFailed');
    }
  }

  late final GitHub _gh;

  /// A plain GitHub parser used only to split a URL into owner and repository.
  /// It is kept separate from [_gh] because [_GitCodeDelegate] forwards URL
  /// parsing back to this source; sharing the delegate would recurse.
  late final GitHub _urlParser;

  /// [apiHelper] stands in for the GitHub adapter that parses GitCode's
  /// GitHub-shaped releases, for tests.
  GitCode({GitHub? apiHelper}) {
    _gh = apiHelper ?? _GitCodeDelegate(this);
    _urlParser = apiHelper ?? GitHub();
    name = 'GitCode';
    hosts = ['gitcode.com'];
    canSearch = true;
    showReleaseDateAsVersionToggle = true;
    // Same deal as GitHub: read the app id out of the repo rather than making
    // the user download an APK first. Optional because it is a guess.
    appIdInferIsOptional = true;
    // Tag, release title and asset file name are all available from the API,
    // so the unified version-string dropdown offers each of them.
    showReleaseTitleAsVersionToggle = true;
    showExtractVersionFromAssetNameToggle = true;
    // Same as GitHub: a release may ship the APK inside a zip or a tarball.
    allowIncludeZips = true;
    allowIncludeTarballs = true;
  }

  /// Repository pages that may hang off a repository URL ("/releases",
  /// "/tree/main").
  static const Set<String> _routeSegments = <String>{
    'releases',
    'tags',
    'tree',
    'blob',
    'raw',
    'src',
    'commits',
    'branches',
    'issues',
    'pulls',
    'merge_requests',
    'wiki',
    'overview',
    'settings',
    'activity',
    'members',
    'stargazers',
  };

  /// Drops trailing page routes, keeping at least an owner and a repository.
  ///
  /// Namespaces are nested on GitCode ("GitHub_Trending/ob/Obtainium" mirrors
  /// are common), so how deep the owner goes cannot be told from the URL
  /// alone; a known page name at the end is the only reliable hint that the
  /// path continues past the repository.
  static List<String> _stripRouteSegments(List<String> segments) {
    List<String> result = segments;
    while (result.length > 2 &&
        _routeSegments.contains(result.last.toLowerCase())) {
      result = result.sublist(0, result.length - 1);
    }
    return result;
  }

  /// Owner and repository of [standardUrl], split the way GitHub's parser
  /// splits them, with the page route dropped.
  ///
  /// GitHub hands back the first segment as the author and the rest as the
  /// name, which is also how GitCode's nested namespaces read
  /// ("GitHub_Trending" + "ob/Obtainium"), so only the route stripping has to
  /// be added here.
  AppNames getAppNames(String standardUrl) {
    try {
      final AppNames parsed = _urlParser.getAppNames(standardUrl);
      final List<String> segments = _stripRouteSegments(
        <String>[
          parsed.author,
          ...parsed.name.split('/'),
        ].where((String segment) => segment.isNotEmpty).toList(),
      );
      if (segments.length < 2) {
        throw InvalidURLError(name)..url = standardUrl;
      }
      return AppNames(segments.first, segments.sublist(1).join('/'));
    } catch (_) {
      throw InvalidURLError(name)..url = standardUrl;
    }
  }

  /// `{encoded owner}/{encoded repo}` as the API addresses a repository.
  ///
  /// The owner keeps every segment but the last, and its slashes are
  /// percent-encoded ("GitHub_Trending%2Fob"), as the API documentation
  /// requires for multi-segment namespaces.
  ({String owner, String repo}) _repoParts(String standardUrl) {
    final AppNames names = getAppNames(standardUrl);
    final List<String> segments = '${names.author}/${names.name}'.split('/');
    return (
      owner: segments.sublist(0, segments.length - 1).join('/'),
      repo: segments.last,
    );
  }

  /// GitCode serves file contents base64-encoded from the contents endpoint.
  @override
  Future<String?> tryInferringAppId(
    String standardUrl, {
    Map<String, dynamic> additionalSettings = const {},
  }) async {
    final ({String owner, String repo}) parts = _repoParts(standardUrl);
    final String repoPath =
        '${Uri.encodeComponent(parts.owner)}/'
        '${Uri.encodeComponent(parts.repo)}';
    return inferAppIdFromGradleFiles(
      (String path) async {
        // The token is added by [sourceRequest] for this host.
        final Response res = await sourceRequest(
          '$apiBase/repos/$repoPath/contents/$path',
          additionalSettings,
        );
        if (res.statusCode != 200) return null;
        final dynamic decoded = jsonDecode(res.body);
        final dynamic content = decoded is Map ? decoded['content'] : null;
        if (content is! String || content.isEmpty) return null;
        try {
          return utf8.decode(
            base64Decode(content.replaceAll(RegExp(r'\s'), '')),
          );
        } catch (_) {
          return null;
        }
      },
      onError: (String message) => unawaited(LogsProvider().add(message)),
      // A per-channel flavour named after this host decides the id its build
      // installs as.
      preferredFlavorNames: const <String>{'gitcode'},
    );
  }

  @override
  List<GeneratedFormItem> get sourceConfigSettingFormItems => [
    GeneratedFormTextField(
      tokenKey,
      label: tr('gitcodeTokenLabel'),
      password: true,
      required: false,
      helpUrl: tokenHelpUrl,
    ),
  ];

  /// GitHub's options, minus the ones that mean nothing here (see
  /// [_githubOnlySettingKeys]) — so a GitCode app gets the same prerelease,
  /// `verifyLatestTag`, fallback, regex and sort controls as a GitHub app,
  /// defined in one place.
  @override
  List<List<GeneratedFormItem>>
  get additionalSourceAppSpecificSettingFormItems => _gh
      .additionalSourceAppSpecificSettingFormItems
      .map(
        (row) => row
            .where((item) => !_githubOnlySettingKeys.contains(item.key))
            .toList(),
      )
      .where((row) => row.isNotEmpty)
      .toList();

  @override
  List<GeneratedFormItem> get searchQuerySettingFormItems =>
      _gh.searchQuerySettingFormItems;

  @override
  String sourceSpecificStandardizeURL(String url, {bool forSelection = false}) {
    final RegExp standardUrlRegEx = RegExp(
      '^https?://(www\\.)?${getSourceRegex(hosts)}/[^/?#]+(/[^/?#]+){1,2}',
      caseSensitive: false,
    );
    final RegExpMatch? match = standardUrlRegEx.firstMatch(url);
    if (match == null) {
      throw InvalidURLError(name);
    }
    final String matched = match.group(0)!;
    final String prefix = matched.substring(
      0,
      matched.indexOf('/', matched.indexOf('://') + 3),
    );
    final List<String> segments = _stripRouteSegments(
      matched
          .substring(prefix.length)
          .split('/')
          .where((String segment) => segment.isNotEmpty)
          .toList(),
    );
    return '$prefix/${segments.join('/')}';
  }

  @override
  String? changeLogPageFromStandardUrl(String standardUrl) =>
      '$standardUrl/releases';

  /// The saved token, read straight from prefs so every request does not pay
  /// for a full settings initialisation.
  Future<String?> tokenIfAny(Map<String, dynamic> additionalSettings) async {
    final SettingsProvider settingsProvider = SettingsProvider()
      ..prefs = await SharedPreferences.getInstance();
    final sourceConfig = await getSourceConfigValues(
      additionalSettings,
      settingsProvider,
    );
    final String? creds = sourceConfig[tokenKey];
    return creds != null && creds.trim().isNotEmpty ? creds.trim() : null;
  }

  /// The hosts that need the token: gitcode.com, `www.` and the API host it
  /// serves on (`api.gitcode.com`).
  ///
  /// Everything else is deliberately excluded. A release-body link on an
  /// external mirror or CDN must never receive the token, and neither must
  /// `file-cdn.gitcode.com`, where release downloads redirect to a URL signed
  /// with its own `auth_key`: an extra query parameter there would only burden
  /// the signature with a credential that buys nothing.
  bool _isOwnHost(String url) {
    final String? host = Uri.tryParse(url)?.host.toLowerCase();
    if (host == null || host.isEmpty) return false;
    final String own = hosts[0].toLowerCase();
    final String apiHost = Uri.parse(apiBase).host.toLowerCase();
    return host == own || host == 'www.$own' || host == apiHost;
  }

  /// [url] with `access_token` attached, before any `#fragment` and without a
  /// dangling separator when the query is empty.
  static String _insertAccessToken(String url, String token) {
    final String encoded = Uri.encodeQueryComponent(token.trim());
    final int hash = url.indexOf('#');
    final String base = hash < 0 ? url : url.substring(0, hash);
    final String fragment = hash < 0 ? '' : url.substring(hash);
    final String separator;
    if (!base.contains('?')) {
      separator = '?';
    } else if (base.endsWith('?') || base.endsWith('&')) {
      separator = '';
    } else {
      separator = '&';
    }
    return '$base${separator}access_token=$encoded$fragment';
  }

  /// Every request goes through here, so the token is attached in exactly one
  /// place (and only for GitCode's own hosts).
  @override
  Future<Response> sourceRequest(
    String url,
    Map<String, dynamic> additionalSettings, {
    bool followRedirects = true,
    Object? postBody,
  }) async {
    String target = url;
    if (_isOwnHost(url)) {
      final String? token = await tokenIfAny(additionalSettings);
      if (token != null) target = _insertAccessToken(url, token);
    }
    return super.sourceRequest(
      target,
      additionalSettings,
      followRedirects: followRedirects,
      postBody: postBody,
    );
  }

  @override
  Future<Map<String, String>?> getRequestHeaders(
    Map<String, dynamic> additionalSettings,
    String url, {
    bool forAPKDownload = false,
  }) async {
    final headers = <String, String>{};
    headers['Referer'] = 'https://${hosts[0]}/';
    return headers;
  }

  @override
  Future<String> assetUrlPrefetchModifier(
    String assetUrl,
    String standardUrl,
    Map<String, dynamic> additionalSettings,
  ) async {
    if (!_isOwnHost(assetUrl)) {
      // An external mirror or CDN link from a release body: no token for it.
      return assetUrl;
    }
    final String? token = await tokenIfAny(additionalSettings);
    if (token == null) return assetUrl;
    return _insertAccessToken(assetUrl, token);
  }

  /// The last path segment of [url], decoded when possible.
  ///
  /// Release notes carry links whose file names mix raw non-ASCII text with
  /// percent escapes, which makes [Uri.decodeComponent] throw; the raw segment
  /// is a perfectly good display name in that case.
  static String _fileNameFromUrl(String url) {
    final String path = url.split('#').first.split('?').first;
    final String raw = path.split('/').last;
    if (raw.isEmpty) return url;
    try {
      return Uri.decodeComponent(raw);
    } catch (_) {
      return raw;
    }
  }

  /// A GitCode API v5 release (or tag) entry rewritten into the shape [GitHub]
  /// parses: `created_at` becomes `published_at`, the tag's `commit.date`
  /// becomes `commit.created`, every asset points at its direct download URL
  /// and carries a digest, and the markdown APK links in the body are folded
  /// into `assets[]`.
  ///
  /// Uploaded assets carry an upload `id` instead of a hash on older releases;
  /// the id goes into GitHub's digest slot behind a `gitcode-attach-id:`
  /// prefix — an opaque, stable identity that a re-upload changes, without
  /// ever looking like a file SHA-256. Releases published from about 2026-09
  /// carry a real `digest: sha256:...`, which wins over the id. `size` is
  /// passed through untouched, which is where the update button's package
  /// size comes from, with no extra request.
  static Map<String, dynamic>? _normalizeRelease(
    dynamic entry, {
    required bool includeZips,
    required bool includeTarballs,
  }) {
    if (entry is! Map) return null;
    final Map<String, dynamic> release = Map<String, dynamic>.from(entry);
    for (final String key in <String>['tag_name', 'name', 'body']) {
      final Object? value = release[key];
      if (value != null && value is! String) {
        release[key] = value.toString();
      }
    }
    // GitHub reads `published_at`; API v5 calls that field `created_at`.
    final String? createdAt = entry['created_at']?.toString();
    if (createdAt != null && release['published_at'] == null) {
      release['published_at'] = createdAt;
    }
    final dynamic commit = entry['commit'];
    if (commit is Map) {
      final String? date = commit['date']?.toString();
      if (date != null) {
        release['commit'] = <String, dynamic>{'created': date};
      }
    }

    final List<dynamic> assets = <dynamic>[];
    for (final dynamic asset in release['assets'] as List<dynamic>? ?? []) {
      if (asset is! Map) continue;
      // The repo snapshot GitCode generates for every release: not a file
      // anyone can install, and all four archives are named after the tag, so
      // they would otherwise win the zip/tarball options.
      if (asset['type']?.toString() == 'source') continue;
      final Map<String, dynamic> copy = Map<String, dynamic>.from(asset);
      final String? download = copy['browser_download_url']?.toString();
      if (download != null && download.isNotEmpty) {
        // GitHub's asset pick prefers `url` for APK-named files; GitCode's
        // `url` (when present) is an API endpoint, so point both fields at the
        // direct download.
        copy['url'] = download;
        copy['browser_download_url'] = download;
      }
      copy['name'] = copy['name']?.toString() ?? '';
      // A real digest when GitCode published one; the upload id only stands in
      // for the older releases that have none.
      final String existingDigest = copy['digest']?.toString().trim() ?? '';
      final dynamic id = copy['id'];
      if (existingDigest.isEmpty && id != null) {
        copy['digest'] = 'gitcode-attach-id:$id';
      }
      assets.add(copy);
    }

    bool isPackage(String path) => AppSource.isApkOrContainerFile(
      path,
      includeArchives: includeZips,
      includeTarballs: includeTarballs,
    );

    final Set<String> knownUrls = assets
        .whereType<Map>()
        .map((asset) => asset['browser_download_url']?.toString() ?? '')
        .toSet();
    final String body = release['body']?.toString() ?? '';
    for (final RegExpMatch match in RegExp(
      r'\]\((https?://[^)\s]+)\)',
    ).allMatches(body)) {
      final String link = match.group(1)!;
      if (!isPackage(link) || knownUrls.contains(link)) continue;
      knownUrls.add(link);
      assets.add(<String, dynamic>{
        'name': _fileNameFromUrl(link),
        'browser_download_url': link,
        'url': link,
      });
    }
    release['assets'] = assets;
    return release;
  }

  Future<List<dynamic>> _fetchReleaseList(
    String url,
    Map<String, dynamic> additionalSettings,
  ) async {
    final Response res = await sourceRequest(url, additionalSettings);
    // A repository without releases answers 404; that is "no releases", not a
    // request failure, so a tag-list-only app can still fall back to `tags`.
    if (res.statusCode == 404) throw NoReleasesError();
    // The `tags` endpoint answers 201, not 200 (verified against
    // api.gitcode.com), so any 2xx counts as success here.
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw getObtainiumHttpError(res);
    }
    final dynamic decoded = jsonDecode(res.body);
    if (decoded is! List) throw NoReleasesError();
    return decoded;
  }

  /// [settings] without the GitHub-only keys, for the delegate.
  ///
  /// `verifyLatestTag` also goes for a tag-list-only app: there is no
  /// `/releases/latest` to ask for, and the delegate would append `/latest` to
  /// the `tags` URL.
  Map<String, dynamic> _requestSettings(Map<String, dynamic> settings) =>
      Map<String, dynamic>.from(settings)
        ..removeWhere((key, _) => _githubOnlySettingKeys.contains(key))
        ..removeWhere(
          (key, _) => settings['trackOnly'] == true && key == 'verifyLatestTag',
        );

  /// Points the delegate at this check's normaliser, so a `/releases/latest`
  /// answer GitHub asks for itself gets the same treatment as a list entry
  /// (dates mapped, generated archives dropped, digests filled in). A no-op
  /// when the GitHub adapter was replaced, as tests do.
  void _configureDelegate({
    required bool includeZips,
    required bool includeTarballs,
  }) {
    final GitHub gh = _gh;
    if (gh is! _GitCodeDelegate) return;
    gh.normalizeRelease = (dynamic entry) => _normalizeRelease(
      entry,
      includeZips: includeZips,
      includeTarballs: includeTarballs,
    );
  }

  @override
  Future<APKDetails> getLatestAPKDetails(
    String standardUrl,
    Map<String, dynamic> additionalSettings,
  ) async {
    try {
      // Throws for a URL without an owner and a repository.
      final ({String owner, String repo}) parts = _repoParts(standardUrl);
      final String repoPath =
          '${Uri.encodeComponent(parts.owner)}'
          '/${Uri.encodeComponent(parts.repo)}';
      final String repoUrl = '$apiBase/repos/$repoPath';
      final bool includeZips = additionalSettings['includeZips'] == true;
      final bool includeTarballs =
          additionalSettings['includeTarballs'] == true;
      _configureDelegate(
        includeZips: includeZips,
        includeTarballs: includeTarballs,
      );

      return await _gh.fetchReleaseDetailsWithTagFallback(
        standardUrl,
        _requestSettings(additionalSettings),
        // `/releases` answers oldest first and honours `direction=desc`
        // (verified); GitHub's pipeline assumes newest first, since
        // `sortMethod == 'none'` keeps whatever order it is handed. `/tags`
        // already answers newest first and ignores the parameter, so the same
        // query works for both.
        (bool useTagUrl) async =>
            '$repoUrl/${useTagUrl ? 'tags' : 'releases'}?direction=desc&per_page=100',
        // `/releases/latest` answers 400 `Release not found` for a repository
        // without releases rather than a 404, and that is "no releases", not a
        // failed check.
        (Response res) {
          // The URL is not always reachable from the final response, so the
          // error body counts too: API v5 spells this
          // `{"error_code":400,"error_message":"Release not found",...}`.
          final String path = res.request?.url.path ?? '';
          final bool releaseNotFound =
              path.endsWith('/latest') ||
              res.body.contains('Release not found');
          if (res.statusCode == 400 && releaseNotFound) {
            throw NoReleasesError();
          }
          throw getObtainiumHttpError(res);
        },
        // No archived / renamed-repository probe: neither applies to
        // gitcode.com.
        repoApiUrl: null,
        releaseListLoader: (String requestUrl) async {
          final List<dynamic> raw = await _fetchReleaseList(
            requestUrl,
            additionalSettings,
          );
          return raw
              .map(
                (entry) => _normalizeRelease(
                  entry,
                  includeZips: includeZips,
                  includeTarballs: includeTarballs,
                ),
              )
              .whereType<Map<String, dynamic>>()
              .toList();
        },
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
    if (query.trim().isEmpty) return {};
    // The platform-wide search endpoint is anonymous and returns one page of
    // repositories with their star counts, which is all the source needs.
    final Uri uri = Uri.parse('$apiBase/search').replace(
      queryParameters: <String, String>{
        'type': 'repo',
        'q': query.trim(),
        'p': '1',
        'pp': '50',
      },
    );
    final Response res = await sourceRequest(uri.toString(), {});
    if (res.statusCode != 200) return {};
    final dynamic decoded = jsonDecode(res.body);
    final dynamic list = decoded is Map ? decoded['content'] : null;
    if (list is! List) return {};
    final int minStarCount =
        int.tryParse(querySettings['minStarCount']?.toString() ?? '0') ?? 0;
    final Map<String, SearchResultDetails> results = {};
    for (final dynamic item in list) {
      if (item is! Map) continue;
      final String? fullName = item['path_with_namespace']?.toString();
      if (fullName == null || fullName.isEmpty) continue;
      final int? starCount = AppSource.parseSearchStarCount(item['star_count']);
      if ((starCount ?? 0) < minStarCount) continue;
      final String title = item['name_with_namespace']?.toString() ?? fullName;
      final String description =
          item['description']?.toString().trim().isNotEmpty == true
          ? item['description'].toString()
          : tr('noDescription');
      // The API also returns the canonical page as `web_url`; prefer it, and
      // keep the path-built URL as the fallback for answers without one.
      final String page = item['web_url']?.toString().trim() ?? '';
      final String repoUrl = page.isNotEmpty
          ? page
          : 'https://${hosts[0]}/$fullName';
      results[repoUrl] = SearchResultDetails(
        subtitleLines: [title, description],
        starCount: starCount,
      );
    }
    return results;
  }

  @override
  Future<Map<String, List<String>>> search(
    String query, {
    Map<String, dynamic> querySettings = const {},
  }) async => AppSource.subtitleLinesByUrl(
    await searchWithDetails(query, querySettings: querySettings),
  );
}

/// The [GitHub] adapter [GitCode] delegates parsing to, with its HTTP routed
/// back through the GitCode source: API v5 wants `access_token` as a query
/// parameter, which GitHub's own request layer (a bearer header) cannot
/// express. Release fetching, sorting, filtering and version selection stay
/// GitHub's.
class _GitCodeDelegate extends GitHub {
  _GitCodeDelegate(this._owner) : super(hostChanged: true);

  final GitCode _owner;

  /// GitHub's release pipeline fills `APKDetails.names` from the delegate, so
  /// the route stripping GitCode needs must happen here too.
  @override
  AppNames getAppNames(String standardUrl) => _owner.getAppNames(standardUrl);

  /// Normalises one API v5 entry into GitHub's shape. Set by [GitCode] for the
  /// duration of an update check; null when nobody asked for normalisation.
  Map<String, dynamic>? Function(dynamic entry)? normalizeRelease;

  @override
  Future<Response> sourceRequest(
    String url,
    Map<String, dynamic> additionalSettings, {
    bool followRedirects = true,
    Object? postBody,
  }) async {
    final Response res = await _owner.sourceRequest(
      url,
      additionalSettings,
      followRedirects: followRedirects,
      postBody: postBody,
    );
    final Map<String, dynamic>? Function(dynamic entry)? normalize =
        normalizeRelease;
    if (res.statusCode != 200 ||
        normalize == null ||
        !Uri.parse(url).path.endsWith('/releases/latest')) {
      return res;
    }
    // GitHub requests this endpoint directly for `verifyLatestTag` and for the
    // prerelease-only fallback, bypassing the release list loader. The live
    // answer carries four `type: source` archives, `created_at` instead of
    // `published_at` and assets whose digests are filled in by the normaliser,
    // so it needs the same rewrite a list entry gets.
    dynamic decoded;
    try {
      decoded = jsonDecode(res.body);
    } catch (_) {
      return res;
    }
    final Map<String, dynamic>? release = normalize(decoded);
    if (release == null) return res;
    return Response(
      jsonEncode(release),
      res.statusCode,
      request: res.request,
      headers: res.headers,
      isRedirect: res.isRedirect,
      persistentConnection: res.persistentConnection,
      reasonPhrase: res.reasonPhrase,
    );
  }
}
