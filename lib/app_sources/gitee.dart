import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:http/http.dart' show Response;
import 'package:obtainium/app_sources/gradle_app_id.dart';
import 'package:obtainium/components/generated_form_model.dart';
import 'package:obtainium/custom_errors.dart';
import 'package:obtainium/providers/logs_provider.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:obtainium/utils/min_update_age.dart';

/// Gitee (gitee.com), the Chinese code host.
///
/// Uses API v5, which mirrors GitHub's release shape closely: a release list
/// with a `tag_name`, a `body` and `assets` entries carrying `name` +
/// `browser_download_url`. The API's own assets often include the repo's
/// source archives, so APK detection goes through the usual
/// [AppSource.isApkOrContainerFile] check; release bodies additionally carry
/// `attach_files/...` links, which Gitee does not expose as assets.
///
/// Tag-list-only apps ([trackOnly]) use the `tags` endpoint, which has no
/// releases or files.
class Gitee extends AppSource {
  static const String apiBase = 'https://gitee.com/api/v5';

  /// Gitee's personal access token, saved in Settings -> Source-specific.
  /// API v5 takes it as an `access_token` query parameter, not a header.
  static const String tokenKey = 'gitee-creds';

  static const String tokenHelpUrl =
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
  /// otherwise a message for the user. Goes through HttpService, so
  /// certificate pinning applies when it is on.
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

  Gitee() {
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
    final String? token = await tokenIfAny(additionalSettings);
    final String auth = token == null ? '' : '?access_token=$token';
    return inferAppIdFromGradleFiles(
      (String path) async {
        final Response res = await sourceRequest(
          '$repoUrl/raw/HEAD/$path$auth',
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
      helpUrl: 'https://gitee.com/profile/personal_access_tokens',
    ),
  ];

  @override
  List<List<GeneratedFormItem>>
  get additionalSourceAppSpecificSettingFormItems => [
    [
      GeneratedFormSwitch(
        'includePrereleases',
        label: tr('includePrereleases'),
        value: false,
        turnsOffKeys: const ['verifyLatestTag'],
      ),
    ],
    // Gitee publishes a "latest release" endpoint of its own, so this check
    // works the same way it does on GitHub.
    [
      GeneratedFormSwitch(
        'verifyLatestTag',
        label: tr('verifyLatestTag'),
        turnsOffKeys: const ['includePrereleases'],
      ),
    ],
    AppSource.fallbackToOlderReleasesFormItem,
    [
      GeneratedFormTextField(
        'filterReleaseTitlesByRegEx',
        label: tr('filterReleaseTitlesByRegEx'),
        required: false,
        invertToggleKey: 'invertReleaseTitlesFilter',
        invertToggleTooltip:
            '${tr('invertRegEx')} (${tr('filterReleaseTitlesByRegEx')})',
        additionalValidators: [
          (value) {
            return regExValidator(value);
          },
        ],
      ),
    ],
    [
      GeneratedFormTextField(
        'filterReleaseNotesByRegEx',
        label: tr('filterReleaseNotesByRegEx'),
        required: false,
        invertToggleKey: 'invertReleaseNotesFilter',
        invertToggleTooltip:
            '${tr('invertRegEx')} (${tr('filterReleaseNotesByRegEx')})',
        additionalValidators: [
          (value) {
            return regExValidator(value);
          },
        ],
      ),
    ],
    [
      GeneratedFormDropdown(
        'sortMethodChoice',
        [
          MapEntry('date', tr('releaseDate')),
          MapEntry('smartname', tr('smartname')),
          MapEntry('none', tr('none')),
          MapEntry(
            'smartname-datefallback',
            '${tr('smartname')} x ${tr('releaseDate')}',
          ),
          MapEntry('name', tr('name')),
        ],
        label: tr('sortMethod'),
        value: 'date',
      ),
    ],
  ];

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
    final String? token = await tokenIfAny(additionalSettings);
    if (token == null || token.isEmpty) return assetUrl;
    // The asset URL comes straight from the release payload, so look for the
    // query separator in the string instead of parsing it: a file name may
    // carry characters Uri.parse workarounds cannot be trusted with.
    final String separator = assetUrl.contains('?') ? '&' : '?';
    return '$assetUrl${separator}access_token=$token';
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

  /// The owner and repository of [standardUrl], as the API addresses them.
  AppNames getAppNames(String standardUrl) {
    final String path = standardUrl
        .substring(standardUrl.indexOf('://') + 3)
        .split('/')
        .skip(1)
        .join('/');
    final List<String> segments = path.split('/');
    if (segments.length < 2 || segments[0].isEmpty || segments[1].isEmpty) {
      throw InvalidURLError(name)..url = standardUrl;
    }
    return AppNames(segments[0], segments[1]);
  }

  Future<String?> tokenIfAny(Map<String, dynamic> additionalSettings) async {
    final SettingsProvider settingsProvider = SettingsProvider();
    await settingsProvider.initializeSettings();
    final sourceConfig = await getSourceConfigValues(
      additionalSettings,
      settingsProvider,
    );
    final String? creds = sourceConfig[tokenKey];
    return creds != null && creds.isNotEmpty ? creds : null;
  }

  @override
  List<GeneratedFormItem> get searchQuerySettingFormItems => [
    GeneratedFormTextField(
      'minStarCount',
      label: tr('minStarCount'),
      value: '0',
      additionalValidators: [
        (value) {
          try {
            int.parse(value ?? '0');
          } catch (e) {
            return tr('invalidInput');
          }
          return null;
        },
      ],
    ),
  ];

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

  @override
  Future<Map<String, List<String>>> search(
    String query, {
    Map<String, dynamic> querySettings = const {},
  }) async => AppSource.subtitleLinesByUrl(
    await searchWithDetails(query, querySettings: querySettings),
  );

  /// A release that carries no APK, counted so update health can report how
  /// many newer releases a filter skipped.
  static String? _usableFilter(dynamic value) {
    final String filter = value?.toString().trim() ?? '';
    return filter.isEmpty ? null : filter;
  }

  static String _versionOf(dynamic entry) {
    if (entry is! Map) return '';
    return ((entry['tag_name'] ?? entry['name'])?.toString() ?? '').trim();
  }

  static String _titleOf(dynamic entry) {
    if (entry is! Map) return '';
    final String title = (entry['name']?.toString() ?? '').trim();
    return title.isEmpty ? _versionOf(entry) : title;
  }

  static DateTime? _releaseDateOf(dynamic entry) {
    if (entry is! Map) return null;
    final String? raw =
        entry['created_at']?.toString() ??
        (entry['commit'] is Map ? entry['commit']['date']?.toString() : null);
    return raw == null ? null : DateTime.tryParse(raw);
  }

  static int _compareVersionText(String first, String second) =>
      compareVersionsByNumericSegments(first, second) ??
      first.toLowerCase().compareTo(second.toLowerCase());

  /// Releases ordered oldest first, so reversing gives the usual newest-first
  /// order and the comparison stays in one place.
  static List<dynamic> _sortedOldestFirst(
    List<dynamic> releases,
    String sortMethod,
  ) {
    final List<dynamic> ordered = releases.toList();
    final DateTime epoch = DateTime.fromMillisecondsSinceEpoch(0);
    ordered.sort((a, b) {
      switch (sortMethod) {
        case 'name':
          return _titleOf(a).toLowerCase().compareTo(_titleOf(b).toLowerCase());
        case 'smartname':
          return _compareVersionText(_versionOf(a), _versionOf(b));
        case 'smartname-datefallback':
          final int byName = _compareVersionText(_versionOf(a), _versionOf(b));
          if (byName != 0) return byName;
          return (_releaseDateOf(a) ?? epoch).compareTo(
            _releaseDateOf(b) ?? epoch,
          );
        default:
          return (_releaseDateOf(a) ?? epoch).compareTo(
            _releaseDateOf(b) ?? epoch,
          );
      }
    });
    return ordered;
  }

  static List<MapEntry<String, String>> _apkUrlsOf(
    dynamic entry, {
    bool includeZips = false,
    bool includeTarballs = false,
  }) {
    bool isPackage(String path) => AppSource.isApkOrContainerFile(
      path,
      includeArchives: includeZips,
      includeTarballs: includeTarballs,
    );
    final List<MapEntry<String, String>> apkUrls = [];
    for (final dynamic asset in entry['assets'] as List<dynamic>? ?? []) {
      if (asset is! Map<String, dynamic>) continue;
      final String name = asset['name']?.toString() ?? '';
      final String url = asset['browser_download_url']?.toString() ?? '';
      if (url.isEmpty) continue;
      if (!isPackage(name) && !isPackage(url)) {
        continue;
      }
      apkUrls.add(MapEntry(name.isEmpty ? url.split('/').last : name, url));
    }

    // Gitee release bodies carry markdown links to attached files, which the
    // API does not list as assets.
    final String body = entry['body']?.toString() ?? '';
    for (final RegExpMatch match in RegExp(
      r'\]\((https?://[^)\s]+)\)',
    ).allMatches(body)) {
      final String link = match.group(1)!;
      if (!isPackage(link)) continue;
      if (apkUrls.any((MapEntry<String, String> e) => e.value == link)) {
        continue;
      }
      apkUrls.add(MapEntry(_fileNameFromUrl(link), link));
    }
    return apkUrls;
  }

  /// Content identity and size of the selected release's assets.
  ///
  /// Gitee assets carry neither a digest nor an upload timestamp, but the
  /// release's attach-file list numbers each upload (`id`). Hashing that id is
  /// a stable stand-in for a content digest, so the app's existing
  /// digest-based "same version, rebuilt package" detection works unchanged.
  Future<({Map<String, String> digests, int? apkSizeBytes})> _attachMetadataOf(
    String repoUrl,
    String auth,
    dynamic entry,
    List<MapEntry<String, String>> apkUrls,
    Map<String, dynamic> additionalSettings,
  ) async {
    final Map<String, String> digests = <String, String>{};
    int? apkSizeBytes;
    final dynamic releaseId = (entry as Map)['id'];
    if (releaseId == null || apkUrls.isEmpty) {
      return (digests: digests, apkSizeBytes: apkSizeBytes);
    }
    try {
      final List<dynamic> files = await _fetchReleaseList(
        '$repoUrl/releases/$releaseId/attach_files?$auth',
        additionalSettings,
      );
      for (final dynamic file in files) {
        if (file is! Map) continue;
        final String name = file['name']?.toString() ?? '';
        final String url = file['browser_download_url']?.toString() ?? '';
        String? assetKey;
        for (final MapEntry<String, String> apk in apkUrls) {
          if (apk.key == name || (url.isNotEmpty && apk.value == url)) {
            assetKey = apk.key;
            break;
          }
        }
        if (assetKey == null) continue;
        final dynamic attachId = file['id'];
        if (attachId != null) {
          digests[assetKey] =
              'sha256:${sha256.convert(utf8.encode(attachId.toString()))}';
        }
        final dynamic size = file['size'];
        if (assetKey == apkUrls.last.key && size is num) {
          apkSizeBytes = size.toInt();
        }
      }
    } catch (_) {
      // Identity and size are metadata; a failed lookup must not fail the check.
    }
    return (digests: digests, apkSizeBytes: apkSizeBytes);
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

  /// The repository's latest published release, or null when the request fails
  /// (a repository without one answers 404, which is not worth failing over).
  Future<dynamic> _fetchLatestRelease(
    String url,
    Map<String, dynamic> additionalSettings,
  ) async {
    try {
      final Response res = await sourceRequest(url, additionalSettings);
      if (res.statusCode != 200) return null;
      final dynamic decoded = jsonDecode(res.body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<APKDetails> getLatestAPKDetails(
    String standardUrl,
    Map<String, dynamic> additionalSettings,
  ) async {
    try {
      final AppNames names = getAppNames(standardUrl);
      final String? token = await tokenIfAny(additionalSettings);
      final String auth = token == null ? '' : 'access_token=$token&';
      final String repoPath =
          '${Uri.encodeComponent(names.author)}'
          '/${Uri.encodeComponent(names.name)}';
      final String repoUrl = '$apiBase/repos/$repoPath';
      final bool trackOnly = additionalSettings['trackOnly'] == true;
      final bool includePrereleases =
          additionalSettings['includePrereleases'] == true;
      final bool fallbackToOlderReleases =
          additionalSettings['fallbackToOlderReleases'] == true;
      final bool includeZips = additionalSettings['includeZips'] == true;
      final bool includeTarballs =
          additionalSettings['includeTarballs'] == true;
      final String? titleFilter = _usableFilter(
        additionalSettings['filterReleaseTitlesByRegEx'],
      );
      final String? notesFilter = _usableFilter(
        additionalSettings['filterReleaseNotesByRegEx'],
      );
      final bool invertTitleFilter =
          additionalSettings['invertReleaseTitlesFilter'] == true;
      final bool invertNotesFilter =
          additionalSettings['invertReleaseNotesFilter'] == true;
      final String sortMethod =
          additionalSettings['sortMethodChoice']?.toString() ?? 'date';
      final int minAgeDays = await effectiveMinUpdateAgeDays(
        additionalSettings,
      );

      List<dynamic> releases = await _fetchReleaseList(
        '$repoUrl/${trackOnly ? 'tags' : 'releases'}?${auth}per_page=100',
        additionalSettings,
      );
      if (!trackOnly && additionalSettings['verifyLatestTag'] == true) {
        final dynamic latest = await _fetchLatestRelease(
          '$repoUrl/releases/latest?$auth',
          additionalSettings,
        );
        final String latestTag = _versionOf(latest);
        if (latestTag.isNotEmpty &&
            !releases.any((e) => _versionOf(e) == latestTag)) {
          releases = [latest, ...releases];
        }
      }
      if (sortMethod != 'none') {
        releases = _sortedOldestFirst(releases, sortMethod).reversed.toList();
      }

      // Collect every title up front, like GitHub and GitLab do. Building them
      // inside the selection loop only ever saw the release that won, so the
      // title-regex helper offered a single candidate.
      final List<String> rawReleaseTitleCandidates = <String>[];
      for (final dynamic entry in releases) {
        final String title = _titleOf(entry).trim();
        if (title.isEmpty) continue;
        if (!rawReleaseTitleCandidates.contains(title)) {
          rawReleaseTitleCandidates.add(title);
        }
      }
      APKDetails? firstSeenTooYoung;
      int filteredOut = 0;
      for (final dynamic entry in releases) {
        if (entry is! Map<String, dynamic>) continue;
        final String rawVersion = _versionOf(entry);
        if (rawVersion.isEmpty) continue;
        final String title = _titleOf(entry);
        if (!includePrereleases && entry['prerelease'] == true) continue;
        if (titleFilter != null &&
            !passesRegExFilter(
              RegExp(titleFilter),
              title,
              invert: invertTitleFilter,
            )) {
          filteredOut++;
          continue;
        }
        final String body = entry['body']?.toString() ?? '';
        final String trimmedBody = body.trim();
        if (notesFilter != null &&
            !passesRegExFilter(
              RegExp(notesFilter),
              trimmedBody,
              invert: invertNotesFilter,
            )) {
          filteredOut++;
          continue;
        }

        final List<MapEntry<String, String>> apkUrls = _apkUrlsOf(
          entry,
          includeZips: includeZips,
          includeTarballs: includeTarballs,
        );
        if (apkUrls.isEmpty && !trackOnly) {
          // Without falling back to older releases, a release that carries no
          // APK is an error rather than something to pass over (GitHub's rule).
          if (!fallbackToOlderReleases) throw NoAPKError();
          filteredOut++;
          continue;
        }

        String version = rawVersion;
        if (!trackOnly &&
            additionalSettings['extractVersionFromAssetName'] == true) {
          if (apkUrls.isEmpty) throw NoVersionError();
          version = apkUrls.last.key;
        } else if (additionalSettings['releaseTitleAsVersion'] == true) {
          version = title;
        }

        final ({Map<String, String> digests, int? apkSizeBytes})
        attachMetadata = await _attachMetadataOf(
          repoUrl,
          auth,
          entry,
          apkUrls,
          additionalSettings,
        );

        final APKDetails details = APKDetails(
          version,
          apkUrls,
          names,
          releaseDate: _releaseDateOf(entry),
          changeLog: trimmedBody.isEmpty ? null : trimmedBody,
          rawReleaseTitleCandidates: rawReleaseTitleCandidates,
          newerReleasesFilteredOut: filteredOut,
          apkSizeBytes: attachMetadata.apkSizeBytes,
          assetDigestsByName: attachMetadata.digests,
        );
        if (minAgeDays > 0 &&
            isReleaseTooYoung(details.releaseDate, minAgeDays)) {
          // Keep the newest too-young release so the provider can hold it back
          // until it ages instead of failing the check.
          firstSeenTooYoung ??= details;
          continue;
        }
        return details;
      }
      if (firstSeenTooYoung != null) return firstSeenTooYoung;
      if (releases.isEmpty) throw NoReleasesError();
      throw NoAPKError();
    } catch (e) {
      rethrowOrWrapError(e);
    }
  }
}
