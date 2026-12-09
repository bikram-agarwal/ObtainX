import 'dart:async';
import 'dart:convert';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:html/dom.dart' show Document, Element, Node, Text;
import 'package:html/parser.dart';
import 'package:http/http.dart';
import 'package:obtainium/app_sources/github.dart';
import 'package:obtainium/app_sources/gitlab.dart';
import 'package:obtainium/components/generated_form_model.dart';
import 'package:obtainium/custom_errors.dart';
import 'package:obtainium/providers/logs_provider.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:obtainium/services/html_parse_isolate.dart';
import 'package:obtainium/services/store_icon_resolver.dart';

/// Returns a trimmed, non-empty display String from an F-Droid metadata value.
///
/// F-Droid's packages API may report a name either as a plain String or as a
/// map of locale -> String (localized names). This drills into the map,
/// preferring English locales, and recurses into nested maps.
String? _fdroidDisplayString(Object? rawValue) {
  if (rawValue is String) {
    final String trimmed = rawValue.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
  if (rawValue is Map) {
    for (final String localeKey in const <String>['en-US', 'en']) {
      final String? localized = _fdroidDisplayString(rawValue[localeKey]);
      if (localized != null) {
        return localized;
      }
    }
    for (final Object? value in rawValue.values) {
      final String? localized = _fdroidDisplayString(value);
      if (localized != null) {
        return localized;
      }
    }
  }
  return null;
}

/// The versionCode of an F-Droid package page's `li.package-version` block:
/// each `.package-version-header` renders two `<a name>` anchors in a fixed
/// order, versionName then versionCode.
int? _fdroidVersionCodeOfBlock(Element element) {
  final nameAnchors = element.querySelectorAll(
    '.package-version-header a[name]',
  );
  if (nameAnchors.length < 2) return null;
  return int.tryParse(nameAnchors[1].attributes['name'] ?? '');
}

/// Extracts each release's supported CPU architectures from an F-Droid
/// package page, keyed by versionCode. F-Droid only renders a
/// `.package-version-nativecode` block for versions that ship one APK per
/// ABI — a versionCode mapped to an empty list is architecture-universal.
/// It renders one `<code class="package-nativecode">` per ABI, so every one
/// is read (upstream reads only the first, which drops a multi-ABI APK's
/// other architectures; checked on the live site, OpenVPN lists 4).
Map<int, List<String>> fdroidNativecodeByVersionCode(Document doc) {
  final Map<int, List<String>> result = {};
  for (final element in doc.querySelectorAll('li.package-version')) {
    final int? versionCode = _fdroidVersionCodeOfBlock(element);
    if (versionCode == null) continue;
    result[versionCode] = element
        .querySelectorAll('.package-nativecode')
        .map((e) => e.text.trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }
  return result;
}

/// Each release's "Added on" date from an F-Droid package page, keyed by
/// versionCode (upstream 1cce81fa): the packages API has no dates.
Map<int, DateTime> fdroidAddedOnByVersionCode(Document doc) {
  final Map<int, DateTime> result = {};
  final RegExp addedOnRegEx = RegExp(r'Added on\s+(.+)');
  for (final element in doc.querySelectorAll('li.package-version')) {
    final int? versionCode = _fdroidVersionCodeOfBlock(element);
    if (versionCode == null) continue;
    final String? header = element
        .querySelector('.package-version-header')
        ?.text;
    final DateTime? date = FDroid.parseAddedOnDate(
      addedOnRegEx.firstMatch(header ?? '')?.group(1),
    );
    if (date != null) result[versionCode] = date;
  }
  return result;
}

/// Extracts plain text from an F-Droid HTML node, turning `<br>` into
/// newlines and trimming per-line indentation while preserving blank lines.
String _fdroidNodeToPlainText(Node node) {
  final buffer = StringBuffer();
  void visit(Node current) {
    if (current is Text) {
      buffer.write(current.data);
    } else if (current is Element) {
      final tag = current.localName?.toLowerCase();
      if (tag == 'br') {
        buffer.write('\n');
        return;
      }
      final isBlock = tag == 'p' || tag == 'li' || tag == 'div';
      if (isBlock && buffer.isNotEmpty && !buffer.toString().endsWith('\n')) {
        buffer.write('\n');
      }
      for (final child in current.nodes) {
        visit(child);
      }
      if (isBlock && buffer.isNotEmpty && !buffer.toString().endsWith('\n')) {
        buffer.write('\n');
      }
    }
  }

  visit(node);
  return buffer
      .toString()
      .replaceAll('\r\n', '\n')
      .split('\n')
      .map((line) => line.trim())
      .join('\n')
      .trim();
}

/// Extracts per-version "What's New" release notes from an F-Droid package
/// page, keyed by versionName.
///
/// F-Droid renders the latest/suggested version's notes in
/// `<div class="package-whats-new" id="whats_new">` and older versions' notes
/// in `<div class="package-whats-new">` blocks immediately preceding each
/// `<li class="package-version">`.
Map<String, String> fdroidWhatsNewByVersionName(Document doc) {
  final Map<String, String> result = {};
  final RegExp newInVersionRegEx = RegExp(
    r'New in version\s+(.+)',
    caseSensitive: false,
  );
  for (final element in doc.querySelectorAll('div.package-whats-new')) {
    final Element? bodyElement =
        element.querySelector('div[dir="auto"]') ??
        element.children
            .where((child) => !child.classes.contains('new-in-version'))
            .firstOrNull;
    if (bodyElement == null) continue;
    final String notes = _fdroidNodeToPlainText(bodyElement);
    if (notes.isEmpty) continue;

    String? versionName;
    final Element? nextSibling = element.nextElementSibling;
    if (nextSibling != null &&
        nextSibling.localName == 'li' &&
        nextSibling.classes.contains('package-version')) {
      final String? anchorName = nextSibling
          .querySelector('.package-version-header a[name]')
          ?.attributes['name']
          ?.trim();
      if (anchorName != null && anchorName.isNotEmpty) {
        versionName = anchorName;
      }
    }
    if (versionName == null) {
      final String? heading = element
          .querySelector('.new-in-version')
          ?.text
          .trim();
      final String? matched = newInVersionRegEx
          .firstMatch(heading ?? '')
          ?.group(1)
          ?.trim();
      if (matched != null && matched.isNotEmpty) {
        versionName = matched;
      }
    }
    if (versionName != null) {
      result.putIfAbsent(versionName, () => notes);
    }
  }
  return result;
}

/// Returns true when [text] is a single bare HTTP(S) URL (e.g. a fallback
/// `Changelog:` link from fdroiddata rather than actual release notes).
bool _isBareHttpUrl(String? text) {
  final trimmed = text?.trim() ?? '';
  if (trimmed.isEmpty || trimmed.contains(RegExp(r'\s'))) return false;
  final uri = Uri.tryParse(trimmed);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty;
}

/// Extracts a human-friendly app display name from an F-Droid package page's
/// HTML, preferring the `og:title` meta tag then the document `<title>`, and
/// dropping any trailing " | F-Droid" suffix.
String? _fdroidDisplayNameFromHtml(String html) {
  for (final RegExp pattern in <RegExp>[
    RegExp(
      r'''<meta\s+property=["']og:title["']\s+content=["']([^"']+)["']''',
      caseSensitive: false,
    ),
    RegExp(
      r'<title[^>]*>([^<]+)</title>',
      caseSensitive: false,
      multiLine: true,
    ),
  ]) {
    final RegExpMatch? match = pattern.firstMatch(html);
    final String? title = match?.group(1)?.trim();
    if (title?.isNotEmpty == true) {
      final String displayName = title!.split('|').first.trim();
      if (displayName.isNotEmpty) {
        return displayName;
      }
    }
  }
  return null;
}

class FDroid extends AppSource {
  static const _maxChangeLogCodeUnits = 2048;

  /// `url|version` of every unchanged version whose package page this process
  /// has read for a missing release date. A page that gives no date (not
  /// built yet, non-200, unparseable) is then not fetched again on every
  /// check of that version.
  static final Set<String> _missingDatePageReads = <String>{};

  /// `url|version` of every unchanged version whose package page this process
  /// has read to backfill a URL-only changelog with F-Droid's "What's New".
  static final Set<String> _urlChangeLogPageReads = <String>{};

  @visibleForTesting
  static void resetMissingDatePageReads() {
    _missingDatePageReads.clear();
    _urlChangeLogPageReads.clear();
  }

  static const String _verificationReportBaseUrl =
      'https://verification.f-droid.org/unsigned';
  @override
  String get name => tr('fdroid');

  FDroid() {
    hosts = ['f-droid.org'];
    naiveStandardVersionDetection = true;
    canSearch = true;
    inferAppIdFromUrlPath = true;
  }

  /// Parses a package page's "Added on" text, e.g. `Oct 29, 2026`.
  static DateTime? parseAddedOnDate(String? raw) {
    if (raw == null) return null;
    final cleaned = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (cleaned.isEmpty) return null;
    for (final pattern in [
      'MMM d, yyyy',
      'MMM dd, yyyy',
      'd MMM yyyy',
      'yyyy-MM-dd',
    ]) {
      final parsed = DateFormat(pattern, 'en_US').tryParse(cleaned);
      if (parsed != null) return parsed;
    }
    return DateTime.tryParse(cleaned);
  }

  /// This device's supported ABIs, in preference order. Overridable so tests
  /// run without a device (upstream edd3e51a).
  Future<List<String>> getSupportedAbis() async =>
      (await DeviceInfoPlugin().androidInfo).supportedAbis;

  @override
  List<List<GeneratedFormItem>>
  get additionalSourceAppSpecificSettingFormItems => [
    [
      GeneratedFormTextField(
        'filterVersionsByRegEx',
        label: tr('filterVersionsByRegEx'),
        required: false,
        additionalValidators: [
          (value) {
            return regExValidator(value);
          },
        ],
      ),
    ],
    [
      GeneratedFormSwitch(
        'trySelectingSuggestedVersionCode',
        label: tr('trySelectingSuggestedVersionCode'),
        value: true,
      ),
    ],
    [
      GeneratedFormSwitch(
        'autoSelectHighestVersionCode',
        label: tr('autoSelectHighestVersionCode'),
      ),
    ],
    // Fork addition: reproducible-build verification. When enabled, updates are
    // blocked unless F-Droid confirms the published APK reproducibly matches the
    // binary built from source.
    [
      GeneratedFormSwitch(
        'enforceReproducibleBuilds',
        label: tr('enforceReproducibleBuilds'),
        labelTooltip: tr('reproducibleBuildsTooltip'),
        value: false,
      ),
    ],
  ];

  @override
  String sourceSpecificStandardizeURL(String url, {bool forSelection = false}) {
    final RegExp standardUrlRegExB = RegExp(
      '^https?://(www\\.)?${getSourceRegex(hosts)}/+[^/]+/+packages/+[^/]+',
      caseSensitive: false,
    );
    RegExpMatch? match = standardUrlRegExB.firstMatch(url);
    if (match != null) {
      url =
          'https://${Uri.parse(match.group(0)!).host}/packages/${Uri.parse(url).pathSegments.where((s) => s.trim().isNotEmpty).last}';
    }
    final RegExp standardUrlRegExA = RegExp(
      '^https?://(www\\.)?${getSourceRegex(hosts)}/+packages/+[^/]+',
      caseSensitive: false,
    );
    match = standardUrlRegExA.firstMatch(url);
    if (match == null) {
      throw InvalidURLError(name);
    }
    return match.group(0)!;
  }

  @override
  Future<APKDetails> getLatestAPKDetails(
    String standardUrl,
    Map<String, dynamic> additionalSettings,
  ) async {
    try {
      final String? appId = await tryInferringAppId(standardUrl);
      if (appId == null) {
        throw NoReleasesError();
      }
      final String host = Uri.parse(standardUrl).host.toLowerCase();
      final bool usesOfficialFDroidHost =
          host == 'f-droid.org' || host == 'www.f-droid.org';
      // Fetch the packages API response and hand it to
      // getAPKUrlsFromFDroidPackagesAPIResponse, which owns all parsing
      // (version selection, name/icon/APK-size resolution).
      final Response packagesResponse = await sourceRequest(
        'https://$host/api/v1/packages/$appId',
        additionalSettings,
      );
      final details = await getAPKUrlsFromFDroidPackagesAPIResponse(
        packagesResponse,
        'https://$host/repo/$appId',
        standardUrl,
        name,
        additionalSettings: additionalSettings,
      );
      // Reuse only a terminal verified result for the same source version.
      // Missing and mismatched reports are deliberately checked again because
      // F-Droid can publish a successful verification report after the APK.
      final App? prevApp = previouslyCheckedApp;
      final bool canReuseCachedVerification =
          prevApp != null &&
          prevApp.rawLatestVersionFromSource != null &&
          prevApp.rawLatestVersionFromSource == details.version &&
          details.apkUrls.length == 1 &&
          _apkUrlsMatch(prevApp.apkUrls, details.apkUrls) &&
          prevApp.latestReproducibleVersionCode == details.versionCode &&
          prevApp.latestReproducibleStatus == reproducibleBuildStatusVerified;
      // Fork addition (icon / APK size / display name): reuse the previous
      // check's icon, APK size and name whenever the upstream version is
      // unchanged. This is deliberately separate from verification caching
      // above — it keys off the version alone and does NOT also require the
      // reproducible status to be 'verified', because icon/size/name never
      // change without a version change, whereas the reproducible verdict can.
      final bool versionUnchanged =
          prevApp != null &&
          prevApp.rawLatestVersionFromSource != null &&
          prevApp.rawLatestVersionFromSource == details.version;
      if (usesOfficialFDroidHost && canReuseCachedVerification) {
        details.reproducibleStatus = prevApp.latestReproducibleStatus;
        details.isReproducible = reproducibleBuildBoolFromStatus(
          prevApp.latestReproducibleStatus,
        );
      } else if (usesOfficialFDroidHost && details.versionCode != null) {
        details.reproducibleStatus = await getReproducibleBuildStatus(
          appId,
          details.versionCode!,
          additionalSettings,
        );
        details.isReproducible = reproducibleBuildBoolFromStatus(
          details.reproducibleStatus,
        );
      } else if (usesOfficialFDroidHost) {
        details.reproducibleStatus = reproducibleBuildStatusError;
        details.isReproducible = null;
      }

      // Carry over a previously resolved non-URL changelog when the version is
      // unchanged and the package page wasn't re-fetched, so a skipped page
      // read does not downgrade F-Droid's "What's New" back to a URL fallback.
      if (details.changeLog?.isNotEmpty != true &&
          versionUnchanged &&
          prevApp.changeLog?.isNotEmpty == true &&
          !_isBareHttpUrl(prevApp.changeLog)) {
        details.changeLog = prevApp.changeLog;
      }

      if (usesOfficialFDroidHost && canReuseCachedVerification) {
        if (details.changeLog?.isNotEmpty != true &&
            prevApp.changeLog?.isNotEmpty == true) {
          details.changeLog = prevApp.changeLog;
        }
        if (prevApp.author.trim().isNotEmpty) {
          details.names = details.names.copyWith(author: prevApp.author);
        }
      }
      if (usesOfficialFDroidHost && !canReuseCachedVerification) {
        try {
          final res = await sourceRequest(
            'https://gitlab.com/fdroid/fdroiddata/-/raw/master/metadata/$appId.yml',
            additionalSettings,
          );
          if (res.statusCode == 200) {
            final lines = res.body.split('\n');
            final authorLines = lines.where(
              (l) => l.startsWith('AuthorName: '),
            );
            if (authorLines.isNotEmpty) {
              details.names = details.names.copyWith(
                author: authorLines.first.split(': ').sublist(1).join(': '),
              );
            }
            if (details.changeLog?.isNotEmpty != true) {
              final changelogUrls = lines
                  .where((l) => l.startsWith('Changelog: '))
                  .map((e) => e.split(' ').sublist(1).join(' '));
              if (changelogUrls.isNotEmpty) {
                details.changeLog = changelogUrls.first;
                bool isGitHub = false;
                bool isGitLab = false;
                try {
                  GitHub(hostChanged: true)
                      .sourceSpecificStandardizeURL(details.changeLog!);
                  isGitHub = true;
                } on InvalidURLError {
                  // URL does not match GitHub format, silently skipped
                }
                try {
                  GitLab(hostChanged: true)
                      .sourceSpecificStandardizeURL(details.changeLog!);
                  isGitLab = true;
                } on InvalidURLError {
                  // URL does not match GitLab format, silently skipped
                }
                if ((isGitHub || isGitLab) &&
                    (details.changeLog?.indexOf('/blob/') ?? -1) >= 0) {
                  details.changeLog = (await sourceRequest(
                    details.changeLog!.replaceFirst('/blob/', '/raw/'),
                    additionalSettings,
                  )).body;
                }
              }
            }
          }
        } catch (e) {
          unawaited(
            LogsProvider().add(
              'Failed to process changelog for F-Droid app: ${e.toString()}',
            ),
          );
        }
      }
      if ((details.changeLog?.length ?? 0) > _maxChangeLogCodeUnits) {
        final cl = details.changeLog!;
        var end = _maxChangeLogCodeUnits;
        if (end > 0 &&
            cl.codeUnitAt(end - 1) >= 0xD800 &&
            cl.codeUnitAt(end - 1) <= 0xDBFF) {
          end--;
        }
        details.changeLog = '${cl.substring(0, end)}...';
      }
      // Fork addition (icon / APK size / display name): on a fresh version
      // these are resolved inside getAPKUrlsFromFDroidPackagesAPIResponse above;
      // on a no-op refresh (version unchanged) that method skips the network, so
      // reuse the previous check's values here instead of clobbering them with
      // nulls. Gated on versionUnchanged alone (see above).
      if (versionUnchanged) {
        // Reuse — never clobber a good previous value with null.
        if (prevApp.iconUrl != null) {
          details.iconUrl = prevApp.iconUrl;
        }
        if (prevApp.apkSizeBytes != null) {
          details.apkSizeBytes = prevApp.apkSizeBytes;
        }
        if (prevApp.name.trim().isNotEmpty) {
          details.names = details.names.copyWith(name: prevApp.name);
        }
      }
      return details;
    } catch (e) {
      rethrowOrWrapError(e);
    }
  }

  Future<String> getReproducibleBuildStatus(
    String appId,
    int versionCode,
    Map<String, dynamic> additionalSettings,
  ) async {
    try {
      final String reportFileName = '${appId}_$versionCode.apk.json';
      final Response response = await sourceRequest(
        '$_verificationReportBaseUrl/$reportFileName',
        additionalSettings,
      );
      if (response.statusCode == 404) {
        return reproducibleBuildStatusNoData;
      }
      if (response.statusCode != 200) {
        throw getObtainiumHttpError(response);
      }

      final Object? decoded = jsonDecode(response.body);
      if (decoded is! Map) {
        throw const FormatException('Invalid F-Droid verification report');
      }

      Map<String, dynamic>? latestMatchingReport;
      double? latestTimestamp;
      for (final reportEntry in decoded.entries) {
        if (reportEntry.value is! Map) {
          continue;
        }
        final Map<String, dynamic> report = Map<String, dynamic>.from(
          reportEntry.value as Map,
        );
        if (!_verificationDescriptorMatches(
              report['local'],
              appId,
              versionCode,
            ) ||
            !_verificationDescriptorMatches(
              report['remote'],
              appId,
              versionCode,
            )) {
          continue;
        }
        final String? reportUrl = report['url'] is String
            ? report['url'] as String
            : null;
        final Uri? parsedReportUrl = reportUrl == null
            ? null
            : Uri.tryParse(reportUrl);
        final String? reportApkName =
            parsedReportUrl == null || parsedReportUrl.pathSegments.isEmpty
            ? null
            : parsedReportUrl.pathSegments.last;
        if (reportApkName != '${appId}_$versionCode.apk') {
          continue;
        }
        final double? reportTimestamp = double.tryParse(
          reportEntry.key.toString(),
        );
        if (reportTimestamp == null) {
          continue;
        }
        if (latestTimestamp == null || reportTimestamp > latestTimestamp) {
          latestTimestamp = reportTimestamp;
          latestMatchingReport = report;
        }
      }
      final Object? verified = latestMatchingReport?['verified'];
      if (verified is! bool) {
        throw const FormatException(
          'F-Droid verification report has no matching verdict',
        );
      }
      return verified
          ? reproducibleBuildStatusVerified
          : reproducibleBuildStatusNotReproducible;
    } catch (e) {
      unawaited(
        LogsProvider().add(
          'Failed to check F-Droid reproducible build status for '
          '$appId ($versionCode): $e',
        ),
      );
      return reproducibleBuildStatusError;
    }
  }

  static bool _verificationDescriptorMatches(
    Object? rawDescriptor,
    String appId,
    int versionCode,
  ) {
    if (rawDescriptor is! Map) {
      return false;
    }
    return rawDescriptor['packageName'] == appId &&
        rawDescriptor['versionCode']?.toString() == versionCode.toString();
  }

  static bool _apkUrlsMatch(
    List<MapEntry<String, String>> previousUrls,
    List<MapEntry<String, String>> currentUrls,
  ) {
    if (previousUrls.length != currentUrls.length) {
      return false;
    }
    for (var index = 0; index < previousUrls.length; index++) {
      if (previousUrls[index].key != currentUrls[index].key ||
          previousUrls[index].value != currentUrls[index].value) {
        return false;
      }
    }
    return true;
  }

  @override
  Future<Map<String, List<String>>> search(
    String query, {
    Map<String, dynamic> querySettings = const {},
  }) async {
    final Response res = await sourceRequest(
      'https://search.${hosts[0]}/?q=${Uri.encodeQueryComponent(query)}',
      {},
    );
    if (res.statusCode == 200) {
      final Map<String, List<String>> urlsWithDescriptions = {};
      parse(res.body).querySelectorAll('.package-header').forEach((e) {
        String? url = e.attributes['href'];
        if (url != null) {
          try {
            // Keep the canonical form so search results match stored app URLs
            // and duplicate detection works (upstream 006a2262).
            url = standardizeUrl(url);
          } catch (e) {
            url = null;
          }
        }
        if (url != null) {
          urlsWithDescriptions[url] = [
            e.querySelector('.package-name')?.text.trim() ?? '',
            e.querySelector('.package-summary')?.text.trim() ??
                tr('noDescription'),
          ];
        }
      });
      return urlsWithDescriptions;
    } else {
      throw getObtainiumHttpError(res);
    }
  }

  Future<APKDetails> getAPKUrlsFromFDroidPackagesAPIResponse(
    Response res,
    String apkUrlPrefix,
    String standardUrl,
    String sourceName, {
    Map<String, dynamic> additionalSettings = const {},
  }) async {
    final autoSelectHighestVersionCode =
        additionalSettings['autoSelectHighestVersionCode'] == true;
    final trySelectingSuggestedVersionCode =
        additionalSettings['trySelectingSuggestedVersionCode'] == true;
    final filterVersionsByRegEx =
        (additionalSettings['filterVersionsByRegEx'] as String?)?.isNotEmpty ==
            true
        ? additionalSettings['filterVersionsByRegEx']
        : null;
    final apkFilterRegEx =
        (additionalSettings['apkFilterRegEx'] as String?)?.isNotEmpty == true
        ? additionalSettings['apkFilterRegEx']
        : null;
    if (res.statusCode == 200) {
      final response = jsonDecode(res.body);
      List<dynamic> releases = response is Map
          ? (response['packages'] ?? [])
          : [];
      if (apkFilterRegEx != null) {
        releases = releases.where((rel) {
          final String apk = '${apkUrlPrefix}_${rel['versionCode']}.apk';
          return filterApks(
            [MapEntry(apk, apk)],
            apkFilterRegEx,
            false,
          ).isNotEmpty;
        }).toList();
      }
      if (releases.isEmpty) {
        throw NoReleasesError();
      }
      // Deduped release version-name candidates for the RegEx-assist feature
      // (rawReleaseTitlesFromSource). Coerced to String — the F-Droid API
      // normally returns versionName as a string, but guard against numbers.
      final List<String> rawVersionNameCandidates = <String>[];
      for (final release in releases) {
        final String? versionName = release['versionName']?.toString().trim();
        if (versionName == null ||
            versionName.isEmpty ||
            rawVersionNameCandidates.contains(versionName)) {
          continue;
        }
        rawVersionNameCandidates.add(versionName);
      }
      String? version;
      // Grab the versionName the user's suggested-versionCode setting points
      // at (if any) — this only decides *which version*, never a specific
      // release. F-Droid ships one versionCode per CPU architecture under an
      // identical versionName, and this API has no arch data, so collapsing
      // straight to a single suggested release here risks silently picking
      // an incompatible arch's build (obtainium#247 / ObtainX#247). Which
      // release(s) survive within the resolved version is decided below,
      // once per-versionCode arch data is available.
      // Only do so at this stage if the user has no release filter
      if (trySelectingSuggestedVersionCode &&
          response['suggestedVersionCode'] != null &&
          filterVersionsByRegEx == null) {
        final String suggestedVersionCodeText = response['suggestedVersionCode']
            .toString();
        final suggestedReleases = releases.where(
          (element) =>
              element['versionCode'].toString() == suggestedVersionCodeText,
        );
        if (suggestedReleases.isNotEmpty) {
          version = suggestedReleases.first['versionName']?.toString();
        }
      }
      // Apply the release filter if any
      if (filterVersionsByRegEx?.isNotEmpty == true) {
        version = null;
        final versionFilter = RegExp(filterVersionsByRegEx!);
        for (var i = 0; i < releases.length; i++) {
          if (versionFilter.hasMatch(
            releases[i]['versionName']?.toString() ?? '',
          )) {
            version = releases[i]['versionName']?.toString();
            break;
          }
        }
        if (version == null || version.isEmpty) {
          throw NoVersionError();
        }
      }
      // Default to the highest version
      version ??= releases[0]['versionName']?.toString();
      if (version == null || version.isEmpty) {
        throw NoVersionError();
      }
      // Every release sharing the resolved version name — if there's more
      // than one, it's an arch split; narrowed further below.
      Iterable<dynamic> releaseChoices = releases.where(
        (element) => element['versionName']?.toString() == version,
      );
      if (releaseChoices.isEmpty) {
        throw NoReleasesError();
      }
      final List<dynamic> sameVersionReleases = releaseChoices.toList();
      final App? prevApp = previouslyCheckedApp;
      // Skip the icon/name page work and the APK-size HEAD when the upstream
      // version is unchanged. Several version codes can still share that
      // version name (one per ABI), so the package page is fetched anyway in
      // that case: its nativecode list is what stops F-Droid's suggested
      // versionCode, often an x86_64 build, from replacing a compatible APK.
      final bool versionUnchanged =
          prevApp != null &&
          prevApp.rawLatestVersionFromSource != null &&
          prevApp.rawLatestVersionFromSource == version;
      // The page's "Added on" date is the release date. An unchanged version
      // carries the previous date, so skipping the page doesn't clear it; a
      // version first checked before ObtainX read dates has none to carry,
      // so its page is read once for it (once per process, even when that
      // read finds no date: [_missingDatePageReads]).
      final DateTime? carriedReleaseDate = versionUnchanged
          ? prevApp.releaseDate
          : null;
      // Display name resolution (readable-app-name): prefer the localized name
      // from the packages API, then the official package page's parsed/title
      // name; fall back to the package id last. Icon and per-versionCode
      // nativecode (used just below to filter out arch-incompatible releases)
      // come from the same package page fetch.
      String? iconUrl;
      final String packageLabel;
      final Object? rawPackageName = response['packageName'];
      if (rawPackageName is String && rawPackageName.trim().isNotEmpty) {
        packageLabel = rawPackageName.trim();
      } else {
        final String? queryAppId = Uri.parse(standardUrl)
            .queryParameters['appId']
            ?.trim();
        if (queryAppId != null && queryAppId.isNotEmpty) {
          packageLabel = queryAppId;
        } else {
          packageLabel = Uri.parse(standardUrl).pathSegments.last;
        }
      }
      String appName = _fdroidDisplayString(response['name']) ?? packageLabel;
      final String pageHost = Uri.parse(standardUrl).host;
      final bool canUseOfficialPackagePage =
          !hostChanged ||
          hostIdenticalDespiteAnyChange ||
          pageHost == 'f-droid.org' ||
          pageHost == 'www.f-droid.org';
      Map<int, List<String>>? nativecodeByVersionCode;
      Map<int, DateTime>? addedOnByVersionCode;
      Map<String, String>? whatsNewByVersionName;
      if (canUseOfficialPackagePage &&
          (!versionUnchanged ||
              releaseChoices.length > 1 ||
              (carriedReleaseDate == null &&
                  _missingDatePageReads.add('$standardUrl|$version')) ||
              (_isBareHttpUrl(prevApp.changeLog) &&
                  _urlChangeLogPageReads.add('$standardUrl|$version')))) {
        try {
          final pkgName = packageLabel;
          if (pageHost == 'f-droid.org' || pageHost == 'www.f-droid.org') {
            final pageRes = await sourceRequest(
              'https://$pageHost/packages/$pkgName/',
              additionalSettings,
            );
            if (pageRes.statusCode == 200) {
              final String? htmlTitleName = _fdroidDisplayNameFromHtml(
                pageRes.body,
              );
              if (htmlTitleName?.isNotEmpty == true) {
                appName = htmlTitleName!;
              }
              final doc = await parseHtmlOffIsolate(pageRes.body);
              iconUrl = iconUrlFromStoreListingDocument(
                doc,
                'https://$pageHost/packages/$pkgName/',
              );
              final String? parsedName =
                  doc.querySelector('h1.package-name')?.text.trim() ??
                  doc.querySelector('h3.package-name')?.text.trim() ??
                  doc.querySelector('.package-title h1')?.text.trim() ??
                  doc.querySelector('.package-title h3')?.text.trim();
              if (parsedName != null && parsedName.isNotEmpty) {
                appName = parsedName;
              } else if (htmlTitleName?.isNotEmpty != true) {
                final String? titleText =
                    doc
                        .querySelector('meta[property="og:title"]')
                        ?.attributes['content']
                        ?.trim() ??
                    doc.querySelector('title')?.text.trim();
                if (titleText != null && titleText.isNotEmpty) {
                  final parts = titleText.split('|');
                  if (parts.isNotEmpty) {
                    final String nameFromTitle = parts.first.trim();
                    if (nameFromTitle.isNotEmpty) {
                      appName = nameFromTitle;
                    }
                  }
                }
              }
              nativecodeByVersionCode = fdroidNativecodeByVersionCode(doc);
              addedOnByVersionCode = fdroidAddedOnByVersionCode(doc);
              whatsNewByVersionName = fdroidWhatsNewByVersionName(doc);
            }
          }
        } catch (error) {
          unawaited(
            LogsProvider().add(
              'Failed to read F-Droid package page for ABI selection: $error',
              level: LogLevel.warning,
            ),
          );
        }
      }
      // Prefer the device's first ABI that has its own build. A versionCode
      // missing from the page is unknown, not universal: only an explicit
      // empty nativecode list means the APK runs on every ABI. F-Droid's
      // suggested versionCode is not ABI-aware (for Rethink it is the x86_64
      // build), so it is applied only after a real ABI match.
      // Intentionally not gated on the per-app autoApkFilterByArch (upstream
      // gates its own narrowing on it): picking an APK this device can't run
      // is never what the user wants (v2.21.0). Don't "fix" this to match.
      List<dynamic>? abiMatchedReleases;
      if (releaseChoices.length > 1 &&
          nativecodeByVersionCode != null &&
          nativecodeByVersionCode.isNotEmpty) {
        List<String> supportedAbis = [];
        try {
          supportedAbis = await getSupportedAbis();
        } catch (error) {
          unawaited(
            LogsProvider().add(
              'Failed to get supported ABIs: $error',
              level: LogLevel.error,
            ),
          );
        }
        if (supportedAbis.isNotEmpty) {
          for (final String abi in supportedAbis) {
            final List<dynamic> explicitMatches = releaseChoices.where((
              release,
            ) {
              final int? versionCode = int.tryParse(
                release['versionCode']?.toString() ?? '',
              );
              final List<String>? architectures = versionCode == null
                  ? null
                  : nativecodeByVersionCode![versionCode];
              return architectures != null && architectures.contains(abi);
            }).toList();
            if (explicitMatches.isNotEmpty) {
              abiMatchedReleases = explicitMatches;
              break;
            }
          }
          if (abiMatchedReleases == null) {
            final List<dynamic> universalReleases = releaseChoices.where((
              release,
            ) {
              final int? versionCode = int.tryParse(
                release['versionCode']?.toString() ?? '',
              );
              final List<String>? architectures = versionCode == null
                  ? null
                  : nativecodeByVersionCode![versionCode];
              return architectures != null && architectures.isEmpty;
            }).toList();
            if (universalReleases.isNotEmpty) {
              abiMatchedReleases = universalReleases;
            }
          }
        }
      }
      if (abiMatchedReleases != null) {
        releaseChoices = abiMatchedReleases;
      }
      if (releaseChoices.length > 1 && abiMatchedReleases == null) {
        int? previouslySelectedVersionCode;
        if (prevApp != null && prevApp.apkUrls.isNotEmpty) {
          final int previousIndex = prevApp.preferredApkIndex.clamp(
            0,
            prevApp.apkUrls.length - 1,
          );
          final RegExpMatch? versionCodeMatch = RegExp(r'_(\d+)\.apk$')
              .firstMatch(prevApp.apkUrls[previousIndex].key);
          previouslySelectedVersionCode = int.tryParse(
            versionCodeMatch?.group(1) ?? '',
          );
        }
        if (previouslySelectedVersionCode != null) {
          final List<dynamic> previousRelease = releaseChoices.where((release) {
            return release['versionCode']?.toString() ==
                previouslySelectedVersionCode.toString();
          }).toList();
          if (previousRelease.isNotEmpty) {
            releaseChoices = previousRelease;
          }
        }
        if (releaseChoices.length > 1) {
          unawaited(
            LogsProvider().add(
              'F-Droid ABI data unavailable for $packageLabel version $version; leaving architecture choices instead of suggested versionCode ${response['suggestedVersionCode']}',
              level: LogLevel.warning,
            ),
          );
        }
      } else if (releaseChoices.length > 1) {
        if (autoSelectHighestVersionCode) {
          releaseChoices = [releaseChoices.first];
        } else if (trySelectingSuggestedVersionCode &&
            response['suggestedVersionCode'] != null) {
          final String suggestedVersionCodeText =
              response['suggestedVersionCode'].toString();
          final suggestedReleases = releaseChoices.where(
            (release) =>
                release['versionCode'].toString() == suggestedVersionCodeText,
          );
          if (suggestedReleases.isNotEmpty) {
            releaseChoices = suggestedReleases;
          }
        }
      }
      if (releaseChoices.isEmpty) {
        throw NoReleasesError();
      }
      final List<dynamic> selectedReleases = releaseChoices.toList();
      final List<String> apkUrls = selectedReleases
          .map((e) => '${apkUrlPrefix}_${e['versionCode']}.apk')
          .toList();
      final List<String> uniqueApkUrls = apkUrls.toSet().toList();
      final int preferredReleaseIndex =
          prevApp != null &&
              prevApp.preferredApkIndex >= 0 &&
              prevApp.preferredApkIndex < selectedReleases.length
          ? prevApp.preferredApkIndex
          : selectedReleases.length - 1;
      final int? selectedVersionCode = int.tryParse(
        selectedReleases[preferredReleaseIndex]['versionCode']?.toString() ??
            '',
      );
      // Builds of one version are normally added together; another build's
      // date stands in when the selected one has none.
      DateTime? releaseDate = addedOnByVersionCode?[selectedVersionCode];
      if (releaseDate == null && addedOnByVersionCode != null) {
        for (final release in sameVersionReleases) {
          releaseDate =
              addedOnByVersionCode[int.tryParse(
                release['versionCode']?.toString() ?? '',
              )];
          if (releaseDate != null) break;
        }
      }
      releaseDate ??= carriedReleaseDate;
      int? apkSizeBytes;
      if (uniqueApkUrls.isNotEmpty && !versionUnchanged) {
        try {
          final headers = await getRequestHeaders(
            additionalSettings,
            uniqueApkUrls.last,
            forAPKDownload: true,
          );
          final responseWithClient = await sourceRequestStreamResponse(
            'HEAD',
            uniqueApkUrls.last,
            headers,
            additionalSettings,
          );
          final headResponse = responseWithClient.value.value;
          final contentLength = headResponse.contentLength;
          if (headResponse.statusCode >= 200 &&
              headResponse.statusCode < 300 &&
              contentLength >= 0) {
            apkSizeBytes = contentLength;
          }
          responseWithClient.value.key.close();
        } catch (_) {
          // File size is optional; update detection should still succeed.
        }
      }
      return APKDetails(
        version,
        getApkUrlsFromUrls(uniqueApkUrls),
        AppNames(sourceName, appName),
        versionCode: selectedVersionCode,
        versionCodesByAsset: {
          for (final release in selectedReleases)
            if (int.tryParse(release['versionCode']?.toString() ?? '') != null)
              getApkUrlsFromUrls([
                '${apkUrlPrefix}_${release['versionCode']}.apk',
              ]).single.key: int.parse(
                release['versionCode'].toString(),
              ),
        },
        releaseDate: releaseDate,
        changeLog: whatsNewByVersionName?[version],
        iconUrl: iconUrl,
        rawReleaseTitleCandidates: rawVersionNameCandidates,
        apkSizeBytes: apkSizeBytes,
        reproducibleStatus: reproducibleBuildStatusNoData,
      );
    } else {
      throw getObtainiumHttpError(res);
    }
  }
}
