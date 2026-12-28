import 'dart:async';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:http/http.dart';
import 'package:obtainium/components/generated_form_model.dart';
import 'package:obtainium/custom_errors.dart';
import 'package:obtainium/providers/logs_provider.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:obtainium/services/repository_index.dart';

/// Loads a third-party F-Droid repo [index.xml] by trying common URL shapes.
/// [doSourceRequest] should be the owning [AppSource.sourceRequest] so TLS,
/// headers, and any host-specific behavior match that source (for example
/// [IzzyOnDroid] must not use a bare [FDroidRepo] instance for network calls).
Future<Response> fdroidRepoRequestIndexWithVariants(
  Future<Response> Function(String url, Map<String, dynamic> settings)
  doSourceRequest,
  String normalizedRepoBaseUrl,
  Map<String, dynamic> additionalSettings,
) async {
  final String url = normalizedRepoBaseUrl.replaceFirst(RegExp(r'/+$'), '');
  Response res = await doSourceRequest(
    '$url${url.endsWith('/index.xml') ? '' : '/index.xml'}',
    additionalSettings,
  );
  if (res.statusCode != 200) {
    final String base = url.endsWith('/index.xml')
        ? url.split('/').reversed.toList().sublist(1).reversed.join('/')
        : url;
    res = await doSourceRequest('$base/repo/index.xml', additionalSettings);
    if (res.statusCode != 200) {
      res = await doSourceRequest(
        '$base/fdroid/repo/index.xml',
        additionalSettings,
      );
    }
  }
  return res;
}

/// Loads a third-party F-Droid repo's `index-v2.json` from the same URL shapes
/// as [fdroidRepoRequestIndexWithVariants], for repos that no longer publish
/// index.xml (upstream #3249). Returns the first that parses as a v2 index.
Future<RepositoryIndexV2?> fdroidRepoRequestIndexV2WithVariants(
  Future<Response> Function(String url, Map<String, dynamic> settings)
  doSourceRequest,
  String normalizedRepoBaseUrl,
  Map<String, dynamic> additionalSettings,
) async {
  final String url = normalizedRepoBaseUrl.replaceFirst(RegExp(r'/+$'), '');
  final String base = url.endsWith('/index-v2.json')
      ? AppSource.stripLastPathSegment(url)
      : url;
  for (final String candidate in [
    '$base/index-v2.json',
    '$base/repo/index-v2.json',
    '$base/fdroid/repo/index-v2.json',
  ]) {
    try {
      final Response res = await doSourceRequest(candidate, additionalSettings);
      if (res.statusCode != 200) continue;
      final RepositoryIndexV2? index = await parseRepositoryIndexV2(res);
      if (index != null) return index;
    } catch (e) {
      unawaited(
        LogsProvider().add(
          'index-v2.json probe failed: $e',
          level: LogLevel.debug,
        ),
      );
    }
  }
  return null;
}

class FDroidRepo extends AppSource {
  bool _appIdFoundInUrl = false;

  @override
  String get name => tr('fdroidThirdPartyRepo');

  FDroidRepo() {
    canSearch = true;
    includeAdditionalOptsInMainSearch = true;
    neverAutoSelect = true;
    showReleaseDateAsVersionToggle = true;
  }

  @override
  List<List<GeneratedFormItem>>
  get additionalSourceAppSpecificSettingFormItems => [
    [
      GeneratedFormTextField(
        'appIdOrName',
        label: tr('appIdOrName'),
        hint: tr('reposHaveMultipleApps'),
        required: !_appIdFoundInUrl,
      ),
    ],
    [
      GeneratedFormSwitch(
        'pickHighestVersionCode',
        label: tr('pickHighestVersionCode'),
        value: false,
      ),
    ],
    [
      GeneratedFormSwitch(
        'trySelectingSuggestedVersionCode',
        label: tr('trySelectingSuggestedVersionCode'),
        value: true,
      ),
    ],
    // Fork addition: reproducible-build verification. When enabled, updates are
    // blocked unless the repo's index flags the release as a reproducible build.
    [
      GeneratedFormSwitch(
        'enforceReproducibleBuilds',
        label: tr('enforceReproducibleBuilds'),
        labelTooltip: tr('reproducibleBuildsTooltip'),
        value: false,
      ),
    ],
  ];

  String removeQueryParamsFromUrl(String url, {List<String> keep = const []}) {
    final uri = Uri.parse(url);
    final Map<String, dynamic> resultParams = {};
    uri.queryParameters.forEach((key, value) {
      if (keep.contains(key)) {
        resultParams[key] = value;
      }
    });
    url = uri.replace(queryParameters: resultParams).toString();
    if (url.endsWith('?')) {
      url = url.substring(0, url.length - 1);
    }
    return url;
  }

  @override
  String sourceSpecificStandardizeURL(String url, {bool forSelection = false}) {
    var standardUri = Uri.parse(url);
    // A copy: Uri.pathSegments is unmodifiable.
    final List<String> pathSegments = [...standardUri.pathSegments];
    bool pathChanged = false;
    while (pathSegments.isNotEmpty && pathSegments.last.isEmpty) {
      pathSegments.removeLast();
      pathChanged = true;
    }
    if (pathSegments.isNotEmpty &&
        (pathSegments.last == 'index.xml' ||
            pathSegments.last == 'index-v2.json')) {
      pathSegments.removeLast();
      pathChanged = true;
    }
    if (pathChanged || standardUri.path.endsWith('/')) {
      standardUri = standardUri.replace(
        path: pathSegments.isEmpty ? '' : '/${pathSegments.join('/')}',
      );
    }
    return removeQueryParamsFromUrl(standardUri.toString(), keep: ['appId']);
  }

  /// Parses a successful F-Droid repo [index.xml] [Response] into search result
  /// entries. Fork addition: extracted so it can be reused and run off the UI
  /// isolate via [parseRepositoryIndex].
  static Future<Map<String, List<String>>> parseIndexXmlSearchResults(
    Response res,
    String query,
  ) async {
    final index = await parseRepositoryIndex(res);
    final String normalizedQuery = query.toLowerCase();
    final Map<String, List<String>> results = <String, List<String>>{};
    for (final app in index.applications) {
      final String? appId = app.attributes['id'];
      if (appId == null) continue;
      final String appName = app.querySelector('name')?.innerHtml ?? appId;
      final String appDesc = app.querySelector('desc')?.innerHtml ?? '';
      if (normalizedQuery.isEmpty ||
          appId.toLowerCase().contains(normalizedQuery) ||
          appName.toLowerCase().contains(normalizedQuery) ||
          appDesc.toLowerCase().contains(normalizedQuery)) {
        results['${AppSource.stripLastPathSegment((res.request?.url ?? Uri.parse('')).toString())}?appId=$appId'] =
            [appName, appDesc];
      }
    }
    return results;
  }

  /// Parses a successful [index.xml] [Response] into [APKDetails] for the app
  /// matching [appIdOrName]. [authorFallback] is used when the index has no
  /// repo or per-app author. Used by [IzzyOnDroid] (which supplies its own
  /// reproducible-status resolver).
  ///
  /// [supportedAbis] defaults to the device's ABIs (a seam for tests).
  static Future<APKDetails> apkDetailsFromIndexXmlResponse(
    Response indexXmlResponse,
    String appIdOrName,
    Map<String, dynamic> additionalSettings,
    String authorFallback, {
    Future<bool?> Function(String appId, int versionCode, String? apkSha256)?
    isReproducibleRelease,
    Future<String?> Function(String appId, int versionCode, String? apkSha256)?
    reproducibleReleaseStatus,
    Future<List<String>> Function()? supportedAbis,
  }) async {
    final index = await parseRepositoryIndex(indexXmlResponse);
    final application = index.findApplication(appIdOrName);
    if (application == null) {
      throw ObtainiumError(tr('appWithIdOrNameNotFound'));
    }
    var authorName =
        index.document.querySelector('repo')?.attributes['name'] ??
        authorFallback;
    final String appId = application.attributes['id']!;
    final appName = application.querySelector('name')?.innerHtml ?? appId;
    List<dynamic> releases = application.querySelectorAll('package').toList();
    releases = releases.where((release) {
      return release.querySelector('apkname') != null;
    }).toList();
    if (releases.isEmpty) {
      throw NoReleasesError();
    }
    Future<String> releaseReproducibleStatus(dynamic release) async {
      final String? binaries = release.querySelector('binaries')?.text.trim();
      if (binaries?.isNotEmpty == true) {
        return reproducibleBuildStatusVerified;
      }
      final int? versionCode = int.tryParse(
        release.querySelector('versioncode')?.innerHtml ?? '',
      );
      if (versionCode == null) {
        return reproducibleBuildStatusNoData;
      }
      final String? apkSha256 = release.querySelector('hash')?.innerHtml.trim();
      try {
        if (reproducibleReleaseStatus != null) {
          return await reproducibleReleaseStatus(
                appId,
                versionCode,
                apkSha256,
              ) ??
              reproducibleBuildStatusNoData;
        }
        if (isReproducibleRelease != null) {
          return reproducibleBuildStatusFromBool(
            await isReproducibleRelease(appId, versionCode, apkSha256),
          );
        }
        return reproducibleBuildStatusNoData;
      } catch (_) {
        return reproducibleBuildStatusError;
      }
    }

    final String? changeLog = application.querySelector('changelog')?.innerHtml;
    final String? latestVersion = releases[0]
        .querySelector('version')
        ?.innerHtml;
    if (latestVersion == null) {
      throw NoVersionError();
    }
    final String? marketvercodeStr = application
        .querySelector('marketvercode')
        ?.innerHtml;
    final int? marketvercode = int.tryParse(marketvercodeStr ?? '');
    final bool trySelectingSuggestedVersionCode =
        additionalSettings['trySelectingSuggestedVersionCode'] != false;
    final bool pickHighestVersionCode =
        additionalSettings['pickHighestVersionCode'] == true ||
        additionalSettings['autoSelectHighestVersionCode'] == true;
    // Which <version> (not which specific release) to use: prefer the repo's
    // own suggested marketvercode, falling back to the newest available.
    // Collapsing straight to the suggested release here would skip arch
    // matching below — F-Droid repos ship one versionCode per CPU
    // architecture under an identical <version>, and marketvercode can
    // point at any one of them (obtainium#247 / ObtainX#247).
    String? targetVersion;
    if (trySelectingSuggestedVersionCode && marketvercode != null) {
      final suggested = releases.where(
        (e) =>
            int.tryParse(e.querySelector('versioncode')?.innerHtml ?? '') ==
                marketvercode &&
            e.querySelector('apkname') != null,
      );
      if (suggested.isNotEmpty) {
        targetVersion = suggested.first.querySelector('version')?.innerHtml;
      }
    }
    targetVersion ??= latestVersion;
    final String? appAuthorName = application
        .querySelector('author')
        ?.innerHtml;
    if (appAuthorName != null) {
      authorName = appAuthorName;
    }
    // Every release sharing the resolved version — if there's more than one,
    // it's an arch split, narrowed below by device compatibility before the
    // pickHighestVersionCode toggle picks among what's left.
    List selectedReleases = releases
        .where(
          (e) =>
              e.querySelector('version')?.innerHtml == targetVersion &&
              e.querySelector('apkname') != null,
        )
        .toList();
    if (selectedReleases.length > 1) {
      final List<String> deviceAbis = await _supportedAbisOrNone(supportedAbis);
      List<String> nativecodeOf(dynamic release) =>
          (release.querySelector('nativecode')?.innerHtml as String? ?? '')
              .split(',')
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty)
              .toList();
      selectedReleases = filterReleasesByPreferredAbi(
        selectedReleases,
        deviceAbis,
        nativecodeOf: nativecodeOf,
      );
      selectedReleases = newestBuildPerNativecode(
        selectedReleases,
        nativecodeOf: nativecodeOf,
        versionCodeOf: (release) =>
            int.tryParse(release.querySelector('versioncode')?.innerHtml ?? ''),
      );
      if (selectedReleases.length > 1 && pickHighestVersionCode) {
        selectedReleases.sort((e1, e2) {
          return int.parse(e2.querySelector('versioncode')!.innerHtml)
              .compareTo(int.parse(e1.querySelector('versioncode')!.innerHtml));
        });
        selectedReleases = [selectedReleases[0]];
      }
    }
    final String? selectedVersion = selectedReleases[0]
        .querySelector('version')
        ?.innerHtml;
    if (selectedVersion == null) {
      throw NoVersionError();
    }
    final String? added = selectedReleases[0].querySelector('added')?.innerHtml;
    final DateTime? releaseDate = added != null ? DateTime.parse(added) : null;
    final repoBase = indexXmlResponse.request!.url
        .toString()
        .split('/')
        .reversed
        .toList()
        .sublist(1)
        .reversed
        .join('/');
    final List<String> apkUrls = selectedReleases
        .map((e) => '$repoBase/${e.querySelector('apkname')!.innerHtml}')
        .toList();
    final String? apkSizeText = selectedReleases.isNotEmpty
        ? selectedReleases.last.querySelector('size')?.innerHtml
        : null;
    final int? apkSizeBytes = int.tryParse(apkSizeText ?? '');
    final String? iconFile = application
        .querySelector('icon')
        ?.innerHtml
        .trim();
    String? iconUrl;
    if (iconFile != null && iconFile.isNotEmpty) {
      iconUrl = '$repoBase/icons/$iconFile';
    }
    final String reproducibleStatus = selectedReleases.isNotEmpty
        ? await releaseReproducibleStatus(selectedReleases[0])
        : reproducibleBuildStatusNoData;
    return APKDetails(
      selectedVersion,
      getApkUrlsFromUrls(apkUrls),
      AppNames(authorName, appName),
      versionCode: int.tryParse(
        selectedReleases[0].querySelector('versioncode')?.innerHtml ?? '',
      ),
      versionCodesByAsset: {
        for (final release in selectedReleases)
          if (int.tryParse(
                release.querySelector('versioncode')?.innerHtml ?? '',
              ) !=
              null)
            getApkUrlsFromUrls([
              '$repoBase/${release.querySelector('apkname')!.innerHtml}',
            ]).single.key: int.parse(
              release.querySelector('versioncode')!.innerHtml,
            ),
      },
      releaseDate: releaseDate,
      changeLog: changeLog,
      iconUrl: iconUrl,
      apkSizeBytes: apkSizeBytes,
      isReproducible: reproducibleBuildBoolFromStatus(reproducibleStatus),
      reproducibleStatus: reproducibleStatus,
    );
  }

  /// This device's supported ABIs, in preference order. Overridable so tests
  /// run without a device (upstream be7fa0c9).
  Future<List<String>> getSupportedAbis() async =>
      (await DeviceInfoPlugin().androidInfo).supportedAbis;

  /// [supportedAbis] (the device's by default), or none (which skips ABI
  /// matching) if unreadable.
  static Future<List<String>> _supportedAbisOrNone(
    Future<List<String>> Function()? supportedAbis,
  ) async {
    try {
      return await (supportedAbis?.call() ??
          DeviceInfoPlugin().androidInfo.then((info) => info.supportedAbis));
    } catch (e) {
      unawaited(
        LogsProvider().add(
          'Failed to get supported ABIs: $e',
          level: LogLevel.error,
        ),
      );
      return [];
    }
  }

  /// Narrows [releases] to the device's highest-priority supported ABI from
  /// [deviceAbis], falling back to architecture-universal releases (empty
  /// nativecode) when no explicit ABI matches, or leaving [releases] unchanged
  /// when neither matches.
  static List<T> filterReleasesByPreferredAbi<T>(
    List<T> releases,
    List<String> deviceAbis, {
    required List<String> Function(T release) nativecodeOf,
  }) {
    if (deviceAbis.isEmpty || releases.length <= 1) {
      return releases;
    }
    for (final String abi in deviceAbis) {
      final List<T> explicitMatches = releases
          .where((release) => nativecodeOf(release).contains(abi))
          .toList();
      if (explicitMatches.isNotEmpty) {
        return explicitMatches;
      }
    }
    final List<T> universalReleases = releases
        .where((release) => nativecodeOf(release).isEmpty)
        .toList();
    return universalReleases.isNotEmpty ? universalReleases : releases;
  }

  /// Keeps only the newest build (highest versionCode) of each nativecode
  /// set, in the original order (upstream #3455). A repo can publish several
  /// builds under one version name (KDE does), and the default APK of a new
  /// app is the last one, which would otherwise be the oldest build.
  static List<T> newestBuildPerNativecode<T>(
    List<T> releases, {
    required List<String> Function(T release) nativecodeOf,
    required int? Function(T release) versionCodeOf,
  }) {
    String keyOf(T release) =>
        (nativecodeOf(release).toList()..sort()).join(' ');
    final Map<String, T> newest = {};
    for (final T release in releases) {
      final String key = keyOf(release);
      final T? kept = newest[key];
      if (kept == null ||
          (versionCodeOf(release) ?? -1) > (versionCodeOf(kept) ?? -1)) {
        newest[key] = release;
      }
    }
    return releases
        .where((release) => identical(newest[keyOf(release)], release))
        .toList();
  }

  /// [parseIndexXmlSearchResults] for an `index-v2.json`: the same keys, and
  /// the description (else the summary) in place of `<desc>`.
  static Map<String, List<String>> indexV2SearchResults(
    RepositoryIndexV2 index,
    String query,
  ) {
    final String repoBase = AppSource.stripLastPathSegment(index.url);
    final String normalizedQuery = query.toLowerCase();
    final Map<String, List<String>> results = <String, List<String>>{};
    for (final app in index.applications) {
      final String appDesc = app.description.isNotEmpty
          ? app.description
          : app.summary;
      if (normalizedQuery.isEmpty ||
          app.id.toLowerCase().contains(normalizedQuery) ||
          app.name.toLowerCase().contains(normalizedQuery) ||
          appDesc.toLowerCase().contains(normalizedQuery)) {
        results['$repoBase?appId=${app.id}'] = [app.name, appDesc];
      }
    }
    return results;
  }

  /// [apkDetailsFromIndexXmlResponse] for an `index-v2.json`, with the same
  /// selection: the suggested version, then device ABIs, then
  /// pickHighestVersionCode among what's left.
  static Future<APKDetails> apkDetailsFromIndexV2(
    RepositoryIndexV2 index,
    String appIdOrName,
    Map<String, dynamic> additionalSettings,
    String authorFallback, {
    Future<List<String>> Function()? supportedAbis,
  }) async {
    final application = index.findApplication(appIdOrName);
    if (application == null) {
      throw ObtainiumError(tr('appWithIdOrNameNotFound'));
    }
    final releases = application.releases;
    if (releases.isEmpty) {
      throw NoReleasesError();
    }
    final bool trySelectingSuggestedVersionCode =
        additionalSettings['trySelectingSuggestedVersionCode'] != false;
    final bool pickHighestVersionCode =
        additionalSettings['pickHighestVersionCode'] == true ||
        additionalSettings['autoSelectHighestVersionCode'] == true;
    // index-v2 has no marketvercode. fdroidserver instead puts builds newer
    // than the suggested version code in the Beta channel, so the suggested
    // version is the newest one with a stable build (upstream 6910c58e).
    RepositoryIndexV2Release target = releases.first;
    if (trySelectingSuggestedVersionCode) {
      target = releases.firstWhere(
        (release) =>
            release.releaseChannels.isEmpty ||
            release.releaseChannels.any(
              (channel) => channel.toLowerCase() == 'stable',
            ),
        orElse: () => releases.first,
      );
    }
    // As with index.xml: every release of that version (an arch split shares
    // one versionName, and only some of its codes may count as suggested),
    // narrowed by device ABIs before pickHighestVersionCode.
    List<RepositoryIndexV2Release> selectedReleases = releases
        .where((release) => release.versionName == target.versionName)
        .toList();
    if (selectedReleases.length > 1) {
      final List<String> deviceAbis = await _supportedAbisOrNone(supportedAbis);
      selectedReleases = filterReleasesByPreferredAbi(
        selectedReleases,
        deviceAbis,
        nativecodeOf: (release) => release.nativecode,
      );
      selectedReleases = newestBuildPerNativecode(
        selectedReleases,
        nativecodeOf: (release) => release.nativecode,
        versionCodeOf: (release) => release.versionCode,
      );
      if (selectedReleases.length > 1 && pickHighestVersionCode) {
        // Releases are already newest (highest versionCode) first.
        selectedReleases = [selectedReleases.first];
      }
    }
    final RepositoryIndexV2Release selected = selectedReleases.first;
    final String repoBase = AppSource.stripLastPathSegment(index.url);
    final String? iconPath = application.iconPath;
    return APKDetails(
      selected.versionName,
      getApkUrlsFromUrls(
        selectedReleases
            .map((release) => '$repoBase/${release.apkName}')
            .toList(),
      ),
      AppNames(
        application.author ?? index.repoName ?? authorFallback,
        application.name,
      ),
      versionCode: selected.versionCode,
      versionCodesByAsset: {
        for (final release in selectedReleases)
          getApkUrlsFromUrls(['$repoBase/${release.apkName}']).single.key:
              release.versionCode,
      },
      releaseDate: selected.added,
      changeLog: application.changelog,
      iconUrl: iconPath != null ? '$repoBase/$iconPath' : null,
      apkSizeBytes: selectedReleases.last.size,
      // index-v2 has no `binaries` field (fdroidserver leaves it out), so
      // nothing marks a v2 release as a verified reproducible build.
      reproducibleStatus: reproducibleBuildStatusNoData,
    );
  }

  @override
  Future<Map<String, List<String>>> search(
    String query, {
    Map<String, dynamic> querySettings = const {},
  }) async {
    String? url = querySettings['url'];
    if (url == null) {
      throw NoReleasesError();
    }
    url = removeQueryParamsFromUrl(standardizeUrl(url));
    final res = await sourceRequestWithURLVariants(url, {});
    if (res.statusCode == 200) {
      return await parseIndexXmlSearchResults(res, query);
    }
    // Repos that publish only index-v2.json (upstream #3249).
    final RepositoryIndexV2? indexV2 =
        await fdroidRepoRequestIndexV2WithVariants(sourceRequest, url, {});
    if (indexV2 != null) {
      return indexV2SearchResults(indexV2, query);
    }
    throw getObtainiumHttpError(res);
  }

  @override
  void runOnAddAppInputChange(String inputUrl) {
    try {
      final appId = Uri.parse(inputUrl).queryParameters['appId'];
      _appIdFoundInUrl = appId != null;
    } catch (e) {
      unawaited(LogsProvider().add('Failed to parse appId from URL: $e'));
    }
  }

  @override
  App postProcessApp(App app) {
    final uri = Uri.parse(app.url);
    String? appId;
    if (!isTempId(app)) {
      appId = app.id;
    } else if (uri.queryParameters['appId'] != null) {
      appId = uri.queryParameters['appId'];
    }
    if (appId != null) {
      app = app.copyWith(
        url: uri
            .replace(
              queryParameters: Map.fromEntries([
                ...uri.queryParameters.entries,
                MapEntry('appId', appId),
              ]),
            )
            .toString(),
      );
      app = app.copyWith(
        additionalSettings: Map<String, dynamic>.from(app.additionalSettings)
          ..['appIdOrName'] = appId,
      );
      app = app.copyWith(id: appId);
    }
    return app;
  }

  /// Plain [sourceRequest] calls on purpose (v1.7.5 sync S4): the index
  /// cache lives in [AppSource.sourceRequest], below the session dedupe, for
  /// both index formats. Don't route these through upstream's `_requestIndex`.
  Future<Response> sourceRequestWithURLVariants(
    String url,
    Map<String, dynamic> additionalSettings,
  ) async {
    url = url.replaceFirst(RegExp(r'/+$'), '');
    var res = await sourceRequest(
      '$url${url.endsWith('/index.xml') ? '' : '/index.xml'}',
      additionalSettings,
    );
    if (res.statusCode != 200) {
      final base = url.endsWith('/index.xml')
          ? AppSource.stripLastPathSegment(url)
          : url;
      res = await sourceRequest('$base/repo/index.xml', additionalSettings);
      if (res.statusCode != 200) {
        res = await sourceRequest(
          '$base/fdroid/repo/index.xml',
          additionalSettings,
        );
      }
    }
    return res;
  }

  @override
  Future<APKDetails> getLatestAPKDetails(
    String standardUrl,
    Map<String, dynamic> additionalSettings,
  ) async {
    try {
      String? appIdOrName = (additionalSettings['appIdOrName'] as String?)
          ?.trim();
      final standardUri = Uri.parse(standardUrl);
      if (standardUri.queryParameters['appId'] != null) {
        appIdOrName = standardUri.queryParameters['appId']!.trim();
      }
      standardUrl = removeQueryParamsFromUrl(standardUrl);
      if (appIdOrName == null || appIdOrName.isEmpty) {
        throw NoReleasesError();
      }
      additionalSettings['appIdOrName'] = appIdOrName;
      final res = await sourceRequestWithURLVariants(
        standardUrl,
        additionalSettings,
      );
      final bool indexXmlHasApp =
          res.statusCode == 200 &&
          (await parseRepositoryIndex(res)).findApplication(appIdOrName) !=
              null;
      if (!indexXmlHasApp) {
        // Repos that publish only index-v2.json, or list this app only there
        // (upstream #3249). Whatever index.xml serves stays on index.xml.
        final RepositoryIndexV2? indexV2 =
            await fdroidRepoRequestIndexV2WithVariants(
              sourceRequest,
              standardUrl,
              additionalSettings,
            );
        if (indexV2 != null &&
            (res.statusCode != 200 ||
                indexV2.findApplication(appIdOrName) != null)) {
          return await apkDetailsFromIndexV2(
            indexV2,
            appIdOrName,
            additionalSettings,
            name,
            supportedAbis: getSupportedAbis,
          );
        }
      }
      if (res.statusCode == 200) {
        return await apkDetailsFromIndexXmlResponse(
          res,
          appIdOrName,
          additionalSettings,
          name,
          supportedAbis: getSupportedAbis,
        );
      } else {
        throw getObtainiumHttpError(res);
      }
    } catch (e) {
      rethrowOrWrapError(e);
    }
  }
}
