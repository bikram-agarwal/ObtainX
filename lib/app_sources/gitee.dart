import 'dart:async';
import 'dart:convert';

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
    // Gitee only allows repository search with a token; without one the API
    // answers an empty list, so an unconfigured source simply finds nothing.
    final String? token = await tokenIfAny({});
    if (token == null) return {};
    final Response res = await sourceRequest(
      '$apiBase/search/repositories'
      '?q=${Uri.encodeQueryComponent(query)}&per_page=20'
      '&access_token=$token',
      {},
    );
    if (res.statusCode != 200) return {};
    final dynamic decoded = jsonDecode(res.body);
    if (decoded is! List) return {};
    final int minStarCount =
        int.tryParse(querySettings['minStarCount']?.toString() ?? '0') ?? 0;
    final Map<String, SearchResultDetails> results = {};
    for (final dynamic item in decoded) {
      if (item is! Map<String, dynamic>) continue;
      final String? fullName = item['full_name']?.toString();
      if (fullName == null || fullName.isEmpty) continue;
      final int starCount =
          AppSource.parseSearchStarCount(item['stargazers_count']) ?? 0;
      if (starCount < minStarCount) continue;
      results['https://${hosts[0]}/$fullName'] = SearchResultDetails(
        subtitleLines: [
          item['human_name'] ?? fullName,
          item['description'] ?? tr('noDescription'),
        ],
        starCount: AppSource.parseSearchStarCount(item['stargazers_count']),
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

  static List<MapEntry<String, String>> _apkUrlsOf(dynamic entry) {
    final List<MapEntry<String, String>> apkUrls = [];
    for (final dynamic asset in entry['assets'] as List<dynamic>? ?? []) {
      if (asset is! Map<String, dynamic>) continue;
      final String name = asset['name']?.toString() ?? '';
      final String url = asset['browser_download_url']?.toString() ?? '';
      if (url.isEmpty) continue;
      if (!AppSource.isApkOrContainerFile(name) &&
          !AppSource.isApkOrContainerFile(url)) {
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
      if (!AppSource.isApkOrContainerFile(link)) continue;
      if (apkUrls.any((MapEntry<String, String> e) => e.value == link)) {
        continue;
      }
      apkUrls.add(MapEntry(_fileNameFromUrl(link), link));
    }
    return apkUrls;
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

      final List<String> rawReleaseTitleCandidates = <String>[];
      APKDetails? firstSeenTooYoung;
      int filteredOut = 0;
      for (final dynamic entry in releases) {
        if (entry is! Map<String, dynamic>) continue;
        final String rawVersion = _versionOf(entry);
        if (rawVersion.isEmpty) continue;
        final String title = _titleOf(entry);
        if (!rawReleaseTitleCandidates.contains(title)) {
          rawReleaseTitleCandidates.add(title);
        }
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

        final List<MapEntry<String, String>> apkUrls = _apkUrlsOf(entry);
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

        final APKDetails details = APKDetails(
          version,
          apkUrls,
          names,
          releaseDate: _releaseDateOf(entry),
          changeLog: trimmedBody.isEmpty ? null : trimmedBody,
          rawReleaseTitleCandidates: rawReleaseTitleCandidates,
          newerReleasesFilteredOut: filteredOut,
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
