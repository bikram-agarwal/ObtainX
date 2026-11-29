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
    AppSource.fallbackToOlderReleasesFormItem,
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
    final Map<String, SearchResultDetails> results = {};
    for (final dynamic item in decoded) {
      if (item is! Map<String, dynamic>) continue;
      final String? fullName = item['full_name']?.toString();
      if (fullName == null || fullName.isEmpty) continue;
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

  @override
  Future<APKDetails> getLatestAPKDetails(
    String standardUrl,
    Map<String, dynamic> additionalSettings,
  ) async {
    try {
      final AppNames names = getAppNames(standardUrl);
      final String? token = await tokenIfAny(additionalSettings);
      final String auth = token == null ? '' : 'access_token=$token&';
      final bool trackOnly = additionalSettings['trackOnly'] == true;
      final String endpoint = trackOnly ? 'tags' : 'releases';

      final Response res = await sourceRequest(
        '$apiBase/repos/${Uri.encodeComponent(names.author)}'
        '/${Uri.encodeComponent(names.name)}/$endpoint?${auth}per_page=100',
        additionalSettings,
      );
      ensureHttpSuccess(res);
      final dynamic decoded = jsonDecode(res.body);
      if (decoded is! List) throw NoReleasesError();

      final List<String> rawReleaseTitleCandidates = <String>[];
      List<APKDetails> apkDetailsList = [];
      for (final dynamic entry in decoded) {
        if (entry is! Map<String, dynamic>) continue;
        final String? rawVersion = (entry['tag_name'] ?? entry['name'])
            ?.toString()
            .trim();
        if (rawVersion == null || rawVersion.isEmpty) continue;
        if (!rawReleaseTitleCandidates.contains(rawVersion)) {
          rawReleaseTitleCandidates.add(rawVersion);
        }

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

        // Gitee release bodies carry markdown links to attached files, which
        // the API does not list as assets.
        final String body = entry['body']?.toString() ?? '';
        for (final RegExpMatch match in RegExp(
          r'\]\((https?://[^)\s]+)\)',
        ).allMatches(body)) {
          final String link = match.group(1)!;
          if (!AppSource.isApkOrContainerFile(link)) continue;
          final String fileName = _fileNameFromUrl(link);
          if (apkUrls.any((MapEntry<String, String> e) => e.value == link)) {
            continue;
          }
          apkUrls.add(MapEntry(fileName, link));
        }

        final String? releaseDateString =
            entry['created_at']?.toString() ??
            entry['commit']?['date']?.toString();
        final DateTime? releaseDate = releaseDateString == null
            ? null
            : DateTime.tryParse(releaseDateString);
        final String trimmedBody = body.trim();
        apkDetailsList.add(
          APKDetails(
            rawVersion,
            apkUrls,
            names,
            releaseDate: releaseDate,
            changeLog: trimmedBody.isEmpty ? null : trimmedBody,
            rawReleaseTitleCandidates: rawReleaseTitleCandidates,
          ),
        );
      }
      if (apkDetailsList.isEmpty) throw NoReleasesError();

      // Prefer the newest release old enough for the minimum update age; if
      // none is, keep the newest so the provider can suppress it until it ages.
      final int minAgeDays = await effectiveMinUpdateAgeDays(
        additionalSettings,
      );
      if (minAgeDays > 0) {
        final eligible = apkDetailsList
            .where((e) => !isReleaseTooYoung(e.releaseDate, minAgeDays))
            .toList();
        if (eligible.isNotEmpty) apkDetailsList = eligible;
      }

      var finalResult = apkDetailsList.first;
      final bool fallbackToOlderReleases =
          additionalSettings['fallbackToOlderReleases'] == true;
      if (finalResult.apkUrls.isEmpty &&
          fallbackToOlderReleases &&
          !trackOnly) {
        final withApks = apkDetailsList
            .where((e) => e.apkUrls.isNotEmpty)
            .toList();
        if (withApks.isEmpty) throw NoReleasesError();
        finalResult = withApks.first;
      }
      if (finalResult.apkUrls.isEmpty && !trackOnly) throw NoAPKError();
      return finalResult;
    } catch (e) {
      rethrowOrWrapError(e);
    }
  }
}
