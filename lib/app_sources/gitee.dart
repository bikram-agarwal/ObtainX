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

/// Gitee (gitee.com), the Chinese code host.
///
/// API v5 is GitHub-shaped: releases carry `tag_name`, `name`, `body`,
/// `prerelease` and `created_at`, and each asset carries `name` +
/// `browser_download_url`. That is close enough that release fetching,
/// sorting, filtering, the prerelease / `verifyLatestTag` / minimum-age
/// handling and version-string selection are delegated to [GitHub] (the same
/// pattern [Codeberg] uses), instead of keeping a second copy of that pipeline
/// here where it drifted from GitHub's: APK filters were not applied inside the
/// release loop, `extractVersionFromAssetName` read an unfiltered asset name
/// and `allAssetUrls` was dropped.
///
/// Only the genuinely Gitee-specific parts live here: `access_token`
/// query-parameter auth (the API takes no bearer header), the `so.gitee.com`
/// public search index, `raw/HEAD` Gradle app-id inference and URL
/// standardisation. Release entries are normalised into GitHub's shape by
/// [_normalizeRelease] before the delegate sees them, including the markdown
/// `attach_files/...` links that Gitee does not expose as assets.
///
/// Verified against api.gitee.com on 2026-11-30:
///
/// - `/releases` answers 200 and an empty list for a repository without
///   releases; `/releases/latest` answers **404** in that case (and may point
///   at a prerelease, e.g. legado's `beta`). Both `/releases` and `/tags`
///   default to oldest first and honour `direction=desc` (verified 2026-12-01),
///   which is what this source requests.
/// - Every release's `assets` also list the two generated source archives
///   (`/archive/refs/tags/<tag>.zip` and `.tar.gz`). Those are repo snapshots,
///   never installable files, so they are dropped in [_normalizeRelease]; with
///   the zip/tarball options on they would otherwise win the download.
/// - Assets carry only `name` + `browser_download_url` (no size, no digest);
///   `/releases/{id}/attach_files` adds `id` + `size`.
/// - Downloads answer 302 to `gitee.com/.../attach_files/{id}/download/...`
///   and then to `foruda.gitee.com` with a signed `token`, so they need no
///   credentials of ours.
///
/// gitee.com is not one of the built-in pinned hosts: certificate pinning does not
/// cover it, so the "Enable certificate pinning" switch has no effect on
/// requests made by this source.
///
/// Tag-list-only apps ([trackOnly]) use the `tags` endpoint, which has no
/// releases or files.
class Gitee extends AppSource {
  static const String apiBase = 'https://gitee.com/api/v5';

  /// Gitee's personal access token, saved in Settings -> Source-specific.
  /// API v5 takes it as an `access_token` query parameter, not a header.
  static const String tokenKey = 'gitee-creds';

  static const String tokenHelpUrl = 'https://gitee.com/api/v5/oauth_doc';
  static const String tokenCreateUrl =
      'https://gitee.com/profile/personal_access_tokens';

  /// Fingerprint of the token that was last checked against gitee.com, so the
  /// settings row can show a verified mark without storing the token itself.
  static const String validatedTokenFingerprintKey =
      'gitee-validated-token-fingerprint';

  /// Public search index used by gitee.com's own search box. The REST search
  /// endpoint is unusable (it always answers an empty list), so this is what
  /// backs the app's search results.
  static const String searchIndexBase = 'https://so.gitee.com/v1';
  static const String _searchIndexWidget = 'wong1slagnlmzwvsu5ya';
  static const int _searchIndexQueryId = 1048;

  /// Options inherited from the delegated [GitHub] implementation that mean
  /// nothing on Gitee: GitHub-only request plumbing (the token travels in a
  /// query parameter here), draft releases (API v5 has none), asset timestamps
  /// (Gitee assets carry no `updated_at`) and the commit-SHA and
  /// build-attestation features.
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

  /// Message for the answer gitee.com gives to `GET /api/v5/user`, or null
  /// when the token is valid.
  static String? tokenValidationError(int statusCode, String body) {
    if (statusCode == 200) return null;
    if (statusCode == 401) return tr('giteeTokenInvalid');
    if (statusCode == 403 || statusCode == 429) {
      return tr('giteeTokenValidationRateLimited');
    }
    return tr('giteeTokenValidationFailed');
  }

  /// Checks [token] against gitee.com. Returns null when it is valid,
  /// otherwise a message for the user. Runs through HttpService like every
  /// other source, but gitee.com is not one of the built-in pinned hosts, so
  /// the certificate-pinning switch does not cover this request.
  static Future<String?> validateToken(String token) async {
    final String trimmed = token.trim();
    if (trimmed.isEmpty) return tr('giteeTokenInvalid');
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
      return tr('giteeTokenValidationFailed');
    }
  }

  late final GitHub _gh;

  /// [apiHelper] stands in for the GitHub adapter that parses Gitee's
  /// GitHub-shaped releases, for tests.
  Gitee({GitHub? apiHelper}) {
    _gh = apiHelper ?? _GiteeDelegate(this);
    name = 'Gitee';
    hosts = ['gitee.com'];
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

  /// Gitee serves raw file contents at `/{owner}/{repo}/raw/{ref}/{path}`.
  @override
  Future<String?> tryInferringAppId(
    String standardUrl, {
    Map<String, dynamic> additionalSettings = const {},
  }) async {
    final String repoUrl = standardUrl.endsWith('/releases')
        ? standardUrl.substring(0, standardUrl.length - '/releases'.length)
        : standardUrl;
    return inferAppIdFromGradleFiles(
      (String path) async {
        // The token is added by [sourceRequest] for this host.
        final Response res = await sourceRequest(
          '$repoUrl/raw/HEAD/$path',
          additionalSettings,
        );
        if (res.statusCode != 200) return null;
        return res.body;
      },
      onError: (String message) => unawaited(LogsProvider().add(message)),
      // A per-channel flavour named after this host decides the id its build
      // installs as.
      preferredFlavorNames: const <String>{'gitee'},
    );
  }

  @override
  List<GeneratedFormItem> get sourceConfigSettingFormItems => [
    GeneratedFormTextField(
      tokenKey,
      label: tr('giteeTokenLabel'),
      password: true,
      required: false,
      helpUrl: tokenHelpUrl,
    ),
  ];

  /// GitHub's options, minus the ones that mean nothing here (see
  /// [_githubOnlySettingKeys]) — so a Gitee app gets the same prerelease,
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
  String sourceSpecificStandardizeURL(
    String url, {
    bool forSelection = false,
  }) => standardizeUrlWithRegex(
    url,
    subdomainPrefix: r'(www\.)?',
    pathPattern: r'/[^/]+/[^/]+',
  );

  @override
  String? changeLogPageFromStandardUrl(String standardUrl) =>
      '$standardUrl/releases';

  /// Owner and repository of [standardUrl], as GitHub's parser reads them.
  /// Only the first two path segments count, so a stored `.../releases` URL
  /// still names the repository.
  AppNames getAppNames(String standardUrl) {
    try {
      final AppNames parsed = _gh.getAppNames(standardUrl);
      final String repo = parsed.name.split('/').first;
      if (parsed.author.isEmpty || repo.isEmpty) {
        throw InvalidURLError(name)..url = standardUrl;
      }
      return AppNames(parsed.author, repo);
    } catch (_) {
      throw InvalidURLError(name)..url = standardUrl;
    }
  }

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

  /// Whether [url] is on gitee.com itself. The token is only for that host: a
  /// release note can link an APK on an external mirror or CDN, which must
  /// never receive it.
  bool _isOwnHost(String url) {
    final String? host = Uri.tryParse(url)?.host.toLowerCase();
    if (host == null || host.isEmpty) return false;
    final String own = hosts[0].toLowerCase();
    return host == own || host == 'www.$own';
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
  /// place (and only for gitee.com URLs).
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
  /// percent escapes (".../100%防丢.apk"), which makes [Uri.decodeComponent]
  /// throw; the raw segment is a perfectly good display name in that case.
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

  /// A Gitee API v5 release (or tag) entry rewritten into the shape [GitHub]
  /// parses: `created_at` becomes `published_at`, the tag's `commit.date`
  /// becomes `commit.created`, every asset points at its direct download URL,
  /// and the markdown `attach_files/...` links in the body are folded into
  /// `assets[]` (Gitee does not list them as assets, but they are the APK
  /// people actually download).
  static Map<String, dynamic>? _normalizeRelease(
    dynamic entry, {
    required bool includeZips,
    required bool includeTarballs,
  }) {
    if (entry is! Map) return null;
    final Map<String, dynamic> release = Map<String, dynamic>.from(entry);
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
    for (final dynamic asset
        in release['assets'] as List<dynamic>? ?? const []) {
      if (asset is! Map) continue;
      final Map<String, dynamic> copy = Map<String, dynamic>.from(asset);
      // The generated archives Gitee adds to every release: a repo snapshot,
      // not a file anyone can install, and named after the tag, so it would
      // otherwise win the zip/tarball options.
      final String assetUrl = copy['browser_download_url']?.toString() ?? '';
      if (assetUrl.contains('/archive/refs/')) continue;
      // GitHub's asset pick favours `url` for APK-named files; Gitee's `url`
      // (when present) is an API endpoint, so point both fields at the direct
      // download.
      final String? download = copy['browser_download_url']?.toString();
      if (download != null && download.isNotEmpty) {
        copy['url'] = download;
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
    ensureHttpSuccess(res);
    final dynamic decoded = jsonDecode(res.body);
    if (decoded is! List) throw NoReleasesError();
    return decoded;
  }

  /// [settings] without the GitHub-only keys, for the delegate.
  /// `verifyLatestTag` also goes for a tag-list-only app: `/releases/latest`
  /// answers 404 there (verified), and the delegate would append `/latest` to
  /// the `tags` URL anyway.
  Map<String, dynamic> _requestSettings(Map<String, dynamic> settings) =>
      Map<String, dynamic>.from(settings)
        ..removeWhere((key, _) => _githubOnlySettingKeys.contains(key))
        ..removeWhere(
          (key, _) => settings['trackOnly'] == true && key == 'verifyLatestTag',
        );

  /// Points the delegate at this check's normaliser, so a `/releases/latest`
  /// answer GitHub asks for itself gets the same treatment as a list entry
  /// (dates mapped, generated archives dropped, body links folded in). A no-op
  /// when the GitHub adapter was replaced, as tests do.
  void _configureDelegate({
    required bool includeZips,
    required bool includeTarballs,
  }) {
    final GitHub gh = _gh;
    if (gh is! _GiteeDelegate) return;
    gh.latestReleases.clear();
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
      final AppNames names = getAppNames(standardUrl);
      final String repoPath =
          '${Uri.encodeComponent(names.author)}'
          '/${Uri.encodeComponent(names.name)}';
      final String repoUrl = '$apiBase/repos/$repoPath';
      final bool includeZips = additionalSettings['includeZips'] == true;
      final bool includeTarballs =
          additionalSettings['includeTarballs'] == true;
      // The normalised list from the last loader call, kept so the selected
      // release can be found again for its attach-file metadata.
      final List<dynamic> normalized = <dynamic>[];
      _configureDelegate(
        includeZips: includeZips,
        includeTarballs: includeTarballs,
      );

      final APKDetails details = await _gh.fetchReleaseDetailsWithTagFallback(
        standardUrl,
        _requestSettings(additionalSettings),
        // `direction=desc` makes both endpoints answer newest first, which is
        // what GitHub's pipeline assumes (its `sortMethod == 'none'` keeps the
        // order as given). Without it API v5 answers oldest first.
        (bool useTagUrl) async =>
            '$repoUrl/${useTagUrl ? 'tags' : 'releases'}?direction=desc&per_page=100',
        // `/releases/latest` answers 404 for a repository without releases,
        // and that is "no releases", not a failed check.
        (Response res) {
          if (res.statusCode == 404) throw NoReleasesError();
          throw getObtainiumHttpError(res);
        },
        // No archived / renamed-repository probe: neither applies to gitee.com.
        repoApiUrl: null,
        releaseListLoader: (String requestUrl) async {
          final List<dynamic> raw = await _fetchReleaseList(
            requestUrl,
            additionalSettings,
          );
          // The request asks for `direction=desc`, so the list arrives newest
          // first — the order GitHub's pipeline assumes (`sortMethod ==
          // 'none'` keeps it as handed over). The delegate's own
          // `/releases/latest` answers are already normalised and are
          // appended, so the selected release can still be found for its
          // attach-file metadata.
          normalized
            ..clear()
            ..addAll(
              raw
                  .map(
                    (entry) => _normalizeRelease(
                      entry,
                      includeZips: includeZips,
                      includeTarballs: includeTarballs,
                    ),
                  )
                  .whereType<Map<String, dynamic>>(),
            )
            ..addAll(
              _gh is _GiteeDelegate
                  ? _gh.latestReleases.whereType<Map<String, dynamic>>()
                  : const <Map<String, dynamic>>[],
            );
          return normalized;
        },
      );
      return await _withAttachMetadata(
        details,
        repoUrl,
        additionalSettings,
        normalized,
      );
    } catch (e) {
      rethrowOrWrapError(e);
    }
  }

  /// Adds the identity of the selected release's attach files to [details].
  ///
  /// Gitee assets carry neither a digest nor an upload timestamp, but the
  /// release's attach-file list numbers each upload (`id`), which is a stable
  /// stand-in for a content digest — so the app's digest-based "same version,
  /// rebuilt package" detection keeps working. The prefix keeps it distinct
  /// from a real `sha256:` digest.
  ///
  /// Only the release that was actually selected is queried, so releases the
  /// caller skipped (prerelease, regex, APK filter, minimum age) cost no extra
  /// request.
  Future<APKDetails> _withAttachMetadata(
    APKDetails details,
    String repoUrl,
    Map<String, dynamic> additionalSettings,
    List<dynamic> normalized,
  ) async {
    if (details.apkUrls.isEmpty) return details;
    final String preferredUrl = details.apkUrls.last.value;
    dynamic releaseId;
    for (final dynamic release in normalized) {
      if (release is! Map) continue;
      final List<dynamic> assets =
          release['assets'] as List<dynamic>? ?? const <dynamic>[];
      final bool isSelected = assets.any(
        (asset) =>
            asset is Map &&
            (asset['browser_download_url']?.toString() ?? '') == preferredUrl,
      );
      if (isSelected) {
        releaseId = release['id'];
        break;
      }
    }
    if (releaseId == null) return details;
    final Map<String, String> digests = <String, String>{};
    int? size;
    try {
      final List<dynamic> files = await _fetchReleaseList(
        '$repoUrl/releases/$releaseId/attach_files',
        additionalSettings,
      );
      for (final dynamic file in files) {
        if (file is! Map) continue;
        final String name = file['name']?.toString() ?? '';
        final String url = file['browser_download_url']?.toString() ?? '';
        String? assetKey;
        for (final MapEntry<String, String> apk in details.apkUrls) {
          if (apk.key == name || (url.isNotEmpty && apk.value == url)) {
            assetKey = apk.key;
            break;
          }
        }
        if (assetKey == null) continue;
        final dynamic attachId = file['id'];
        if (attachId != null) {
          digests[assetKey] = 'gitee-attach-id:$attachId';
        }
        final dynamic fileSize = file['size'];
        if (assetKey == details.apkUrls.last.key && fileSize is num) {
          size = fileSize.toInt();
        }
      }
    } catch (_) {
      // Identity and size are metadata; a failed lookup must not fail the check.
    }
    if (digests.isEmpty && size == null) return details;
    return details.copyWith(
      assetDigestsByName: <String, String>{
        ...details.assetDigestsByName,
        ...digests,
      },
      apkSizeBytes: details.apkSizeBytes ?? size,
    );
  }

  @override
  Future<Map<String, SearchResultDetails>> searchWithDetails(
    String query, {
    Map<String, dynamic> querySettings = const {},
  }) async {
    if (query.trim().isEmpty) return {};
    // The REST endpoint `/api/v5/search/repositories` answers `total_count: 0`
    // for every query, with or without a valid token, so it cannot be used.
    // gitee.com's own search box talks to the public index behind so.gitee.com,
    // which needs no credentials and returns real repositories.
    final Uri uri =
        Uri.parse('$searchIndexBase/search/widget/$_searchIndexWidget').replace(
          queryParameters: <String, String>{
            'query': '$_searchIndexQueryId',
            'q': query.trim(),
            'from': '0',
            'size': '50',
          },
        );
    final Response res = await sourceRequest(uri.toString(), {});
    if (res.statusCode != 200) return {};
    final dynamic decoded = jsonDecode(res.body);
    final dynamic bodyHits = decoded is Map ? decoded['hits'] : null;
    final dynamic list = bodyHits is Map ? bodyHits['hits'] : null;
    if (list is! List) return {};
    final int minStarCount =
        int.tryParse(querySettings['minStarCount']?.toString() ?? '0') ?? 0;
    final Map<String, SearchResultDetails> results = {};
    for (final dynamic item in list) {
      if (item is! Map) continue;
      final dynamic fields = item['fields'];
      if (fields is! Map) continue;
      final String? fullName = _searchFullName(fields);
      if (fullName == null) continue;
      final int? starCount = AppSource.parseSearchStarCount(
        _searchField(fields, 'count.star'),
      );
      if ((starCount ?? 0) < minStarCount) continue;
      results['https://${hosts[0]}/$fullName'] = SearchResultDetails(
        subtitleLines: [
          _searchField(fields, 'title') ?? fullName,
          _searchField(fields, 'description') ?? tr('noDescription'),
        ],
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

  /// First value of one of the index's field arrays, which are always lists of
  /// one element in practice.
  static String? _searchField(dynamic fields, String name) {
    final dynamic value = fields is Map ? fields[name] : null;
    if (value is List && value.isNotEmpty) return value.first?.toString();
    if (value is String && value.isNotEmpty) return value;
    return null;
  }

  /// `owner/repo` for a hit. The hit's `title` is the display name (often a
  /// Chinese owner name), so the real path has to come from `url`.
  static String? _searchFullName(dynamic fields) {
    final String? url = _searchField(fields, 'url');
    if (url != null && url.contains('gitee.com/')) {
      final String path = url.substring(url.indexOf('gitee.com/') + 10);
      final String trimmed = path.endsWith('/')
          ? path.substring(0, path.length - 1)
          : path;
      if (trimmed.isNotEmpty) return trimmed;
    }
    final String? owner = _searchField(fields, 'owner.path.keyword');
    final String? repo = _searchField(fields, 'path');
    if (owner != null && repo != null) return '$owner/$repo';
    return null;
  }
}

/// The [GitHub] adapter [Gitee] delegates parsing to, with its HTTP routed back
/// through the Gitee source: API v5 wants `access_token` as a query parameter,
/// which GitHub's own request layer (a bearer header) cannot express. Release
/// fetching, sorting, filtering and version selection stay GitHub's.
class _GiteeDelegate extends GitHub {
  _GiteeDelegate(this._owner) : super(hostChanged: true);

  final Gitee _owner;

  /// Normalises one API v5 entry into GitHub's shape. Set by [Gitee] for the
  /// duration of an update check; null when nobody asked for normalisation.
  Map<String, dynamic>? Function(dynamic entry)? normalizeRelease;

  /// `/releases/latest` answers that [sourceRequest] normalised itself.
  ///
  /// GitHub requests that endpoint directly for `verifyLatestTag` and for the
  /// prerelease-only fallback, bypassing the release list loader — so without
  /// this, those answers would keep `created_at`, keep the generated
  /// `/archive/refs/` archives and lose the markdown `attach_files` links.
  final List<dynamic> latestReleases = <dynamic>[];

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
    dynamic decoded;
    try {
      decoded = jsonDecode(res.body);
    } catch (_) {
      return res;
    }
    final Map<String, dynamic>? release = normalize(decoded);
    if (release == null) return res;
    final Object? id = release['id'];
    if (latestReleases.every((entry) => entry is! Map || entry['id'] != id)) {
      latestReleases.add(release);
    }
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
