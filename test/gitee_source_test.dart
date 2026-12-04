// Gitee (gitee.com) source: URL handling and release-list parsing.
//
// The API answers with GitHub-shaped releases, but its `assets` also include
// the auto-generated source archives, so APK detection must filter by file
// name instead of taking the first asset.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:obtainium/app_sources/gitee.dart';
import 'package:obtainium/custom_errors.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:obtainium/store_source_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> _release(
  String tag, {
  String body = '',
  List<String> assetUrls = const [],
  String createdAt = '2026-11-20T10:00:00+08:00',
  int? id,
}) => {
  'id': ?id,
  'tag_name': tag,
  'name': tag,
  'body': body,
  'prerelease': false,
  'created_at': createdAt,
  'assets': [
    for (final String url in assetUrls)
      <String, dynamic>{
        'name': url.split('/').last,
        'browser_download_url': url,
      },
  ],
};

/// Answers the release/tag endpoints from a fixed list so the parsing logic
/// can be exercised without network access.
class _FakeGitee extends Gitee {
  _FakeGitee(
    this.releases, {
    this.tags = const [],
    this.latest,
    this.searchHits = const [],
    this.attachFiles = const [],
    this.latestStatus = 200,
  });

  final List<Map<String, dynamic>> releases;
  final List<Map<String, dynamic>> tags;
  final List<Map<String, dynamic>> searchHits;
  final List<Map<String, dynamic>> attachFiles;
  final int latestStatus;
  final Map<String, dynamic>? latest;
  final List<Uri> requested = <Uri>[];

  @override
  Future<Response> sourceRequest(
    String url,
    Map<String, dynamic> additionalSettings, {
    bool followRedirects = true,
    Object? postBody,
  }) async {
    final Uri uri = Uri.parse(url);
    requested.add(uri);
    // Real responses are UTF-8; a bare Response() would encode the body as
    // Latin-1 and reject any non-ASCII release note.
    Response json(Object body) => Response.bytes(
      utf8.encode(jsonEncode(body)),
      200,
      headers: const {'content-type': 'application/json; charset=utf-8'},
    );
    if (uri.path.contains('/search/widget/')) {
      return json({
        'hits': {
          'total': {'value': searchHits.length, 'relation': 'eq'},
          'hits': [
            for (final Map<String, dynamic> fields in searchHits)
              {'fields': fields},
          ],
        },
      });
    }
    if (uri.path.endsWith('/attach_files')) {
      return json(attachFiles);
    }
    if (uri.path.endsWith('/tags')) {
      return json(tags);
    }
    if (uri.path.endsWith('/releases/latest')) {
      final Map<String, dynamic>? latestRelease = latest;
      if (latestRelease != null) return json(latestRelease);
      if (latestStatus != 200) {
        // The live endpoint's own body when the repo has no releases.
        return Response.bytes(
          utf8.encode(jsonEncode({'message': '$latestStatus Not Found'})),
          latestStatus,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );
      }
      return json({});
    }
    return json(releases);
  }
}

void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel pathChannel = MethodChannel(
    'plugins.flutter.io/path_provider',
  );
  const MethodChannel deviceChannel = MethodChannel(
    'dev.fluttercommunity.plus/device_info',
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    // Settings and logs touch the app documents directory during init.
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      pathChannel,
      (_) async => Directory.systemTemp.path,
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      deviceChannel,
      (_) async => {
        'version': {
          'codename': 'REL',
          'incremental': '',
          'release': '17',
          'sdkInt': 37,
        },
        for (final key in [
          'board',
          'bootloader',
          'brand',
          'device',
          'display',
          'fingerprint',
          'hardware',
          'host',
          'id',
          'manufacturer',
          'model',
          'product',
          'tags',
          'type',
        ])
          key: '',
        for (final key in [
          'time',
          'freeDiskSize',
          'totalDiskSize',
          'physicalRamSize',
          'availableRamSize',
        ])
          key: 0,
        'isPhysicalDevice': false,
        'isLowRamDevice': false,
      },
    );
  });

  group('URL handling', () {
    test(
      'standardizes repo URLs and drops subdomains, path, and trailing parts',
      () {
        final Gitee source = Gitee();
        // The matched text is kept verbatim, exactly like GitHub: a `www.`
        // prefix survives here and only matters when hosts are compared.
        expect(
          source.sourceSpecificStandardizeURL(
            'https://www.gitee.com/owner/repo',
          ),
          'https://www.gitee.com/owner/repo',
        );
        expect(
          source.sourceSpecificStandardizeURL(
            'https://gitee.com/owner/repo/tree/main/README.md',
          ),
          'https://gitee.com/owner/repo',
        );
        expect(
          () => source.sourceSpecificStandardizeURL('gitee.com/owner/repo'),
          throwsA(isA<InvalidURLError>()),
        );
      },
    );

    test('change log page is the releases page', () {
      final Gitee source = Gitee();
      expect(
        source.changeLogPageFromStandardUrl('https://gitee.com/owner/repo'),
        'https://gitee.com/owner/repo/releases',
      );
    });

    test('app names come from the first two path segments', () {
      final Gitee source = Gitee();
      final AppNames names = source.getAppNames('https://gitee.com/owner/repo');
      expect(names.author, 'owner');
      expect(names.name, 'repo');
      final AppNames releaseNames = source.getAppNames(
        'https://gitee.com/owner/repo/releases',
      );
      expect(releaseNames.author, 'owner');
      expect(releaseNames.name, 'repo');
      expect(
        () => source.getAppNames('https://gitee.com/owner'),
        throwsA(isA<InvalidURLError>()),
      );
      expect(
        () => source.getAppNames('https://gitee.com/owner//'),
        throwsA(isA<InvalidURLError>()),
      );
    });
  });

  group('release parsing', () {
    test(
      'skips the auto-generated source archives and keeps the APK',
      () async {
        final _FakeGitee source = _FakeGitee([
          _release(
            'v2.1.8',
            assetUrls: [
              'https://gitee.com/baomidou/mybatis-plus/releases/download/v2.1.8/mybatis-plus-2.1.8.zip',
              'https://gitee.com/baomidou/mybatis-plus/releases/download/v2.1.8/app-release.apk',
            ],
            body: 'Fixes crashes.',
          ),
        ]);
        final APKDetails details = await source.getLatestAPKDetails(
          'https://gitee.com/baomidou/mybatis-plus',
          {},
        );
        expect(details.version, 'v2.1.8');
        expect(details.names.author, 'baomidou');
        expect(details.names.name, 'mybatis-plus');
        expect(
          details.apkUrls.map((e) => e.value),
          contains(
            'https://gitee.com/baomidou/mybatis-plus/releases/download/v2.1.8/app-release.apk',
          ),
        );
        expect(details.changeLog, 'Fixes crashes.');
        expect(
          details.releaseDate,
          DateTime.parse('2026-11-20T10:00:00+08:00'),
        );
        expect(source.requested.single.path, contains('/releases'));
      },
    );

    test('markdown links in the release body count as downloads', () async {
      final _FakeGitee source = _FakeGitee([
        _release(
          'v1.0.0',
          body: 'See [the APK](https://gitee.com/owner/repo/attach_files/123/download/app.apk).',
        ),
      ]);
      final APKDetails details = await source.getLatestAPKDetails(
        'https://gitee.com/owner/repo',
        {},
      );
      expect(details.apkUrls.single.value, contains('attach_files'));
    });

    test(
      'a stray percent sign in a body link does not break parsing',
      () async {
        final _FakeGitee source = _FakeGitee([
          _release(
            'v1.0.0',
            body: 'Download [here](https://gitee.com/owner/repo/attach_files/1/download/100%防丢.apk).',
          ),
        ]);
        final APKDetails details = await source.getLatestAPKDetails(
          'https://gitee.com/owner/repo',
          {},
        );
        expect(details.apkUrls.single.key, '100%防丢.apk');
        expect(
          details.apkUrls.single.value,
          'https://gitee.com/owner/repo/attach_files/1/download/100%防丢.apk',
        );
      },
    );

    test('a release without any APK finds no release to use', () async {
      final _FakeGitee source = _FakeGitee([
        _release(
          'v1.0.0',
          assetUrls: [
            'https://gitee.com/owner/repo/releases/download/v1.0.0/source.zip',
          ],
        ),
      ]);
      await expectLater(
        source.getLatestAPKDetails('https://gitee.com/owner/repo', {}),
        // The delegated GitHub pipeline reports a release it has to skip as
        // "no suitable release", like it does for GitHub itself.
        throwsA(isA<NoReleasesError>()),
      );
    });

    test(
      'falling back to older releases picks the newest one that has an APK',
      () async {
        final _FakeGitee source = _FakeGitee([
          _release('v2.0.0', assetUrls: []),
          _release(
            'v1.9.0',
            assetUrls: [
              'https://gitee.com/owner/repo/releases/download/v1.9.0/app.apk',
            ],
          ),
        ]);
        final APKDetails details = await source.getLatestAPKDetails(
          'https://gitee.com/owner/repo',
          {'fallbackToOlderReleases': true},
        );
        expect(details.version, 'v1.9.0');
      },
    );

    test('track-only apps use the tags endpoint and need no files', () async {
      final _FakeGitee source = _FakeGitee(
        const [],
        tags: [
          {
            'name': 'v3.0.0',
            'commit': {'sha': 'abc', 'date': '2026-11-25T09:00:00+08:00'},
          },
        ],
      );
      final APKDetails details = await source.getLatestAPKDetails(
        'https://gitee.com/owner/repo',
        {'trackOnly': true},
      );
      expect(details.version, 'v3.0.0');
      expect(details.apkUrls, isEmpty);
      expect(source.requested.last.path, endsWith('/tags'));
      expect(source.requested.last.queryParameters['direction'], 'desc');
      expect(details.releaseDate, DateTime.parse('2026-11-25T09:00:00+08:00'));
    });

    test('prereleases are skipped unless they are included', () async {
      final Map<String, dynamic> stable = _release(
        'v1.0.0',
        assetUrls: [
          'https://gitee.com/owner/repo/releases/download/v1.0.0/app.apk',
        ],
      );
      final Map<String, dynamic> beta = {
        ..._release(
          'v1.1.0-beta',
          assetUrls: [
            'https://gitee.com/owner/repo/releases/download/v1.1.0-beta/app.apk',
          ],
        ),
        'prerelease': true,
        'created_at': '2026-11-25T10:00:00+08:00',
      };
      expect(
        (await _FakeGitee([
          beta,
          stable,
        ]).getLatestAPKDetails('https://gitee.com/owner/repo', {})).version,
        'v1.0.0',
      );
      expect(
        (await _FakeGitee([beta, stable]).getLatestAPKDetails(
          'https://gitee.com/owner/repo',
          {'includePrereleases': true},
        )).version,
        'v1.1.0-beta',
      );
    });

    test('release title and notes filters can be inverted', () async {
      final List<Map<String, dynamic>> releases = [
        _release(
          'v2.0.0',
          body: 'Nightly build.',
          assetUrls: [
            'https://gitee.com/owner/repo/releases/download/v2.0.0/app.apk',
          ],
        ),
        _release(
          'v1.0.0',
          body: 'Stable.',
          assetUrls: [
            'https://gitee.com/owner/repo/releases/download/v1.0.0/app.apk',
          ],
        ),
      ];
      // The title filter keeps only the matching release by default...
      expect(
        (await _FakeGitee(releases).getLatestAPKDetails(
          'https://gitee.com/owner/repo',
          {'filterReleaseTitlesByRegEx': 'v2', 'fallbackToOlderReleases': true},
        )).version,
        'v2.0.0',
      );
      // ...and inverting it drops the match instead.
      expect(
        (await _FakeGitee(releases).getLatestAPKDetails(
          'https://gitee.com/owner/repo',
          {
            'filterReleaseTitlesByRegEx': 'v2',
            'invertReleaseTitlesFilter': true,
            'fallbackToOlderReleases': true,
          },
        )).version,
        'v1.0.0',
      );
      // Notes are filtered the same way.
      expect(
        (await _FakeGitee(releases).getLatestAPKDetails(
          'https://gitee.com/owner/repo',
          {
            'filterReleaseNotesByRegEx': 'Stable',
            'fallbackToOlderReleases': true,
          },
        )).version,
        'v1.0.0',
      );
    });

    test('sorting by date or name orders the selection', () async {
      final List<Map<String, dynamic>> releases = [
        _release(
          'v1.9.0',
          createdAt: '2026-11-10T10:00:00+08:00',
          assetUrls: [
            'https://gitee.com/owner/repo/releases/download/v1.9.0/app.apk',
          ],
        ),
        _release(
          'v1.10.0',
          createdAt: '2026-11-01T10:00:00+08:00',
          assetUrls: [
            'https://gitee.com/owner/repo/releases/download/v1.10.0/app.apk',
          ],
        ),
      ];
      // Date order puts the November 10 release first even though the API
      // listed it first anyway; name order understands v1.10 > v1.9.
      expect(
        (await _FakeGitee(releases).getLatestAPKDetails(
          'https://gitee.com/owner/repo',
          {'sortMethodChoice': 'date'},
        )).version,
        'v1.9.0',
      );
      expect(
        (await _FakeGitee(releases).getLatestAPKDetails(
          'https://gitee.com/owner/repo',
          {'sortMethodChoice': 'smartname'},
        )).version,
        'v1.10.0',
      );
    });

    test('verifyLatestTag adds the API latest release to the list', () async {
      final _FakeGitee source = _FakeGitee(
        [
          _release(
            'v1.0.0',
            assetUrls: [
              'https://gitee.com/owner/repo/releases/download/v1.0.0/app.apk',
            ],
          ),
        ],
        latest: _release(
          'v3.0.0',
          createdAt: '2026-11-27T10:00:00+08:00',
          assetUrls: [
            'https://gitee.com/owner/repo/releases/download/v3.0.0/app.apk',
          ],
        ),
      );
      final APKDetails details = await source.getLatestAPKDetails(
        'https://gitee.com/owner/repo',
        {'verifyLatestTag': true},
      );
      expect(details.version, 'v3.0.0');
      // GitHub asks /releases/latest before the list, so it is not last.
      expect(
        source.requested.map((uri) => uri.path),
        contains(endsWith('/releases/latest')),
      );
    });

    test('a /releases/latest answer is normalised like a list entry', () async {
      const String attachUrl =
          'https://gitee.com/owner/repo/attach_files/42/download/app.apk';
      final Map<String, dynamic> latest = _release(
        'v3.0.0',
        id: 4242,
        createdAt: '2026-11-27T10:00:00+08:00',
        body: 'Download [the APK]($attachUrl).',
        assetUrls: [
          // The generated repo snapshot Gitee adds to every release.
          'https://gitee.com/owner/repo/archive/refs/tags/v3.0.0.zip',
        ],
      );
      final _FakeGitee source = _FakeGitee(
        [
          _release(
            'v1.0.0',
            createdAt: '2026-11-10T10:00:00+08:00',
            assetUrls: [
              'https://gitee.com/owner/repo/releases/download/v1.0.0/app.apk',
            ],
          ),
        ],
        latest: latest,
        attachFiles: [
          {
            'id': 42,
            'name': 'app.apk',
            'size': 1234,
            'browser_download_url': attachUrl,
          },
        ],
      );
      final APKDetails details = await source.getLatestAPKDetails(
        'https://gitee.com/owner/repo',
        {'verifyLatestTag': true},
      );
      expect(details.version, 'v3.0.0');
      // Only the body link survives: the /archive/refs/ snapshot is dropped
      // even though this release never went through the list loader.
      expect(details.apkUrls.single.key, 'app.apk');
      expect(details.apkUrls.single.value, attachUrl);
      // Proves created_at was mapped to published_at before GitHub read it.
      expect(details.releaseDate, DateTime.parse('2026-11-27T10:00:00+08:00'));
      // The normalised release is known to the delegate, so its attach-file
      // identity and size are still looked up.
      expect(details.assetDigestsByName['app.apk'], 'gitee-attach-id:42');
      expect(details.apkSizeBytes, 1234);
      expect(
        source.requested.map((uri) => uri.path),
        contains(endsWith('/releases/4242/attach_files')),
      );
    });

    test('the release list is requested newest first', () async {
      // `direction=desc` is what makes API v5 answer newest first; the default
      // is oldest first, which would flip sortMethod 'none'.
      final _FakeGitee source = _FakeGitee([
        _release(
          'v2.0.0',
          createdAt: '2026-11-20T10:00:00+08:00',
          assetUrls: [
            'https://gitee.com/owner/repo/releases/download/v2.0.0/app.apk',
          ],
        ),
        _release(
          'v1.0.0',
          createdAt: '2026-11-01T10:00:00+08:00',
          assetUrls: [
            'https://gitee.com/owner/repo/releases/download/v1.0.0/app.apk',
          ],
        ),
      ]);
      final APKDetails details = await source.getLatestAPKDetails(
        'https://gitee.com/owner/repo',
        {'sortMethodChoice': 'none'},
      );
      expect(details.version, 'v2.0.0');
      expect(source.requested.single.path, endsWith('/releases'));
      expect(source.requested.single.queryParameters['direction'], 'desc');
      expect(source.requested.single.queryParameters['per_page'], '100');
    });

    test('version string sources pick the title or the asset name', () async {
      final Map<String, dynamic> release = _release(
        'v1.0.0',
        assetUrls: [
          'https://gitee.com/owner/repo/releases/download/v1.0.0/ObtainX-1.0.0.apk',
        ],
      );
      final Map<String, dynamic> named = {...release, 'name': 'Release 1.0'};
      final _FakeGitee source = _FakeGitee([named]);
      expect(
        (await source.getLatestAPKDetails('https://gitee.com/owner/repo', {
          'releaseTitleAsVersion': true,
        })).version,
        'Release 1.0',
      );
      expect(
        (await _FakeGitee([named]).getLatestAPKDetails(
          'https://gitee.com/owner/repo',
          {'extractVersionFromAssetName': true},
        )).version,
        'ObtainX-1.0.0.apk',
      );
    });

    test('an empty release list raises NoReleasesError', () async {
      final _FakeGitee source = _FakeGitee(const []);
      await expectLater(
        source.getLatestAPKDetails('https://gitee.com/owner/repo', {}),
        throwsA(isA<NoReleasesError>()),
      );
    });
    test(
      'title candidates cover every release, not only the chosen one',
      () async {
        final _FakeGitee source = _FakeGitee([
          _release(
            '1.0.0',
            assetUrls: [
              'https://gitee.com/a/b/releases/download/1.0.0/app.apk',
            ],
            createdAt: '2026-11-10T10:00:00+08:00',
          ),
          _release(
            '1.1.0',
            assetUrls: [
              'https://gitee.com/a/b/releases/download/1.1.0/app.apk',
            ],
            createdAt: '2026-11-15T10:00:00+08:00',
          ),
          _release(
            '1.2.0',
            assetUrls: [
              'https://gitee.com/a/b/releases/download/1.2.0/app.apk',
            ],
            createdAt: '2026-11-20T10:00:00+08:00',
          ),
        ]);
        final APKDetails details = await source.getLatestAPKDetails(
          'https://gitee.com/a/b',
          {'fallbackToOlderReleases': true},
        );
        // Only the newest release is selected, but the regex helper must offer
        // all of the titles, newest first.
        expect(details.version, '1.2.0');
        expect(details.rawReleaseTitleCandidates, ['1.2.0', '1.1.0', '1.0.0']);
      },
    );
    test(
      'zip and tarball assets are only used when the options are on',
      () async {
        final _FakeGitee source = _FakeGitee([
          _release(
            '1.0.0',
            assetUrls: [
              'https://gitee.com/a/b/releases/download/1.0.0/app.zip',
              'https://gitee.com/a/b/releases/download/1.0.0/app.tar.gz',
            ],
          ),
        ]);
        const String url = 'https://gitee.com/a/b';
        // Neither option on: the archives are not installable, so this is an
        // error rather than a silent pass-over.
        expect(
          source.getLatestAPKDetails(url, {'fallbackToOlderReleases': true}),
          throwsA(isA<NoReleasesError>()),
        );
        final APKDetails zipped = await source.getLatestAPKDetails(url, {
          'includeZips': true,
        });
        expect(zipped.apkUrls.map((e) => e.key), ['app.zip']);
        final APKDetails tarballed = await source.getLatestAPKDetails(url, {
          'includeTarballs': true,
        });
        expect(tarballed.apkUrls.map((e) => e.key), ['app.tar.gz']);
        final APKDetails both = await source.getLatestAPKDetails(url, {
          'includeZips': true,
          'includeTarballs': true,
        });
        expect(both.apkUrls.map((e) => e.key), ['app.zip', 'app.tar.gz']);
      },
    );
    test('the APK size comes from the release attach-file list', () async {
      final _FakeGitee source = _FakeGitee(
        [
          _release(
            '1.0.0',
            id: 42,
            assetUrls: [
              'https://gitee.com/a/b/releases/download/1.0.0/app.apk',
            ],
          ),
        ],
        attachFiles: [
          {'id': 3572516, 'name': 'app.apk', 'size': 21897503},
        ],
      );
      final APKDetails details = await source.getLatestAPKDetails(
        'https://gitee.com/a/b',
        {},
      );
      expect(details.apkSizeBytes, 21897503);
      // Gitee has no digest of its own, so the attach-file id stands in for
      // one: a rebuild changes the id and therefore the identity. The prefix
      // keeps it distinguishable from a real sha256.
      expect(details.assetDigestsByName, {
        'app.apk': 'gitee-attach-id:3572516',
      });
      expect(source.requested.last.path, contains('/releases/42/attach_files'));
    });
  });

  test('the recorded legado 3.25.120923 payload parses as needed', () async {
    // Verbatim from
    // https://api.gitee.com/api/v5/repos/lyc486/legado/releases?direction=desc&per_page=100
    // on 2026-11-30 (author trimmed), plus the matching /attach_files answer:
    // two APKs, two generated source archives, no size on the assets.
    final Map<String, dynamic> live = {
      'id': 556248,
      'tag_name': '3.25.120923',
      'target_commitish': '85ed52afbb458a9cda567d43d3f508f943345ab4',
      'prerelease': false,
      'name': 'legado_app_3.25.120923',
      'body': '**2025/12/09**\n- test',
      'created_at': '2025-12-09T23:20:49+08:00',
      'assets': [
        {
          'browser_download_url': 'https://gitee.com/lyc486/legado/releases/download/3.25.120923/legado_%E6%AD%A3%E5%BC%8F%E7%89%88_3.25.12092309_releaseS.apk',
          'name': 'legado_正式版_3.25.12092309_releaseS.apk',
        },
        {
          'browser_download_url': 'https://gitee.com/lyc486/legado/releases/download/3.25.120923/legado_%E6%B5%8B%E8%AF%95%E7%89%88_3.25.12092309_release.apk',
          'name': 'legado_测试版_3.25.12092309_release.apk',
        },
        {
          'browser_download_url': 'https://gitee.com/lyc486/legado/archive/refs/tags/3.25.120923.zip',
          'name': '3.25.120923.zip',
        },
        {
          'browser_download_url': 'https://gitee.com/lyc486/legado/archive/refs/tags/3.25.120923.tar.gz',
          'name': '3.25.120923.tar.gz',
        },
      ],
    };
    final List<Map<String, dynamic>> files = [
      {
        'id': 2471588,
        'name': 'legado_正式版_3.25.12092309_releaseS.apk',
        'size': 20311430,
        'browser_download_url': 'https://gitee.com/lyc486/legado/releases/download/3.25.120923/legado_%E6%AD%A3%E5%BC%8F%E7%89%88_3.25.12092309_releaseS.apk',
      },
      {
        'id': 2471597,
        'name': 'legado_测试版_3.25.12092309_release.apk',
        'size': 20311418,
        'browser_download_url': 'https://gitee.com/lyc486/legado/releases/download/3.25.120923/legado_%E6%B5%8B%E8%AF%95%E7%89%88_3.25.12092309_release.apk',
      },
    ];
    final _FakeGitee source = _FakeGitee([live], attachFiles: files);
    final APKDetails details = await source.getLatestAPKDetails(
      'https://gitee.com/lyc486/legado',
      {},
    );
    expect(details.version, '3.25.120923');
    expect(details.names.author, 'lyc486');
    expect(details.names.name, 'legado');
    // The archive/refs snapshots are dropped, so only the two APKs remain.
    expect(details.apkUrls.length, 2);
    expect(details.apkUrls.map((e) => e.key), [
      'legado_正式版_3.25.12092309_releaseS.apk',
      'legado_测试版_3.25.12092309_release.apk',
    ]);
    expect(details.releaseDate, DateTime.parse('2025-12-09T23:20:49+08:00'));
    // Size and identity come from /attach_files (the last APK is 测试版).
    expect(details.apkSizeBytes, 20311418);
    expect(
      details.assetDigestsByName['legado_测试版_3.25.12092309_release.apk'],
      'gitee-attach-id:2471597',
    );
    expect(source.requested.first.path, '/api/v5/repos/lyc486/legado/releases');
    expect(
      source.requested.last.path,
      '/api/v5/repos/lyc486/legado/releases/556248/attach_files',
    );
  });

  test('the generated archives are never installable', () async {
    const String repo = 'https://gitee.com/a/b';
    final _FakeGitee onlyArchives = _FakeGitee([
      _release(
        '1.0.0',
        assetUrls: [
          '$repo/archive/refs/tags/1.0.0.zip',
          '$repo/archive/refs/tags/1.0.0.tar.gz',
        ],
      ),
    ]);
    await expectLater(
      onlyArchives.getLatestAPKDetails(repo, {
        'includeZips': true,
        'includeTarballs': true,
        'fallbackToOlderReleases': true,
      }),
      throwsA(isA<NoReleasesError>()),
    );
    final _FakeGitee withApk = _FakeGitee([
      _release(
        '1.0.0',
        assetUrls: [
          '$repo/releases/download/1.0.0/app.apk',
          '$repo/archive/refs/tags/1.0.0.zip',
        ],
      ),
    ]);
    final APKDetails details = await withApk.getLatestAPKDetails(repo, {
      'includeZips': true,
    });
    expect(details.apkUrls.map((e) => e.key), ['app.apk']);
  });

  test('a 404 from /latest is "no releases", not a failed check', () async {
    // The live endpoint answers 404 for a repo without releases; a tag list
    // must still work, and without trackOnly the answer reads as empty.
    final _FakeGitee tagOnly = _FakeGitee(
      const [],
      latestStatus: 404,
      tags: [
        {
          'name': 'v1.0.0',
          'commit': {'sha': 'abc', 'date': '2026-11-25T10:40:34+08:00'},
        },
      ],
    );
    final APKDetails details = await tagOnly.getLatestAPKDetails(
      'https://gitee.com/a/b',
      {'trackOnly': true, 'verifyLatestTag': true},
    );
    expect(details.version, 'v1.0.0');
    expect(tagOnly.requested.last.path, endsWith('/tags'));
    await expectLater(
      _FakeGitee(
        const [],
        latestStatus: 404,
      ).getLatestAPKDetails('https://gitee.com/a/b', {'verifyLatestTag': true}),
      throwsA(isA<NoReleasesError>()),
    );
  });

  group('token scoping', () {
    test('the token is added to gitee.com URLs only', () async {
      SharedPreferences.setMockInitialValues({'gitee-creds': 'abc 123'});
      final _FakeGitee source = _FakeGitee(const []);
      // A release note can link an APK on a mirror or CDN; it must not receive
      // the user's token.
      expect(
        await source.assetUrlPrefetchModifier(
          'https://cdn.example.com/app.apk',
          'https://gitee.com/owner/repo',
          const {},
        ),
        'https://cdn.example.com/app.apk',
      );
      expect(
        await source.assetUrlPrefetchModifier(
          'https://gitee.com/owner/repo/releases/download/v1/app.apk',
          'https://gitee.com/owner/repo',
          const {},
        ),
        'https://gitee.com/owner/repo/releases/download/v1/app.apk'
        // Uri.encodeQueryComponent spells a space as '+' in a query value.
        '?access_token=abc+123',
      );
    });

    test('the token is encoded and inserted before the fragment', () async {
      SharedPreferences.setMockInitialValues({'gitee-creds': 'a/b+c'});
      final _FakeGitee source = _FakeGitee(const []);
      expect(
        await source.assetUrlPrefetchModifier(
          'https://gitee.com/owner/repo/releases/download/v1/app.apk#page=2',
          'https://gitee.com/owner/repo',
          const {},
        ),
        'https://gitee.com/owner/repo/releases/download/v1/app.apk'
        '?access_token=a%2Fb%2Bc#page=2',
      );
      expect(
        await source.assetUrlPrefetchModifier(
          'https://gitee.com/owner/repo/download?ref=v1#top',
          'https://gitee.com/owner/repo',
          const {},
        ),
        'https://gitee.com/owner/repo/download?ref=v1&access_token=a%2Fb%2Bc#top',
      );
    });

    test('no token means the URL is left untouched', () async {
      SharedPreferences.setMockInitialValues({});
      final _FakeGitee source = _FakeGitee(const []);
      expect(
        await source.assetUrlPrefetchModifier(
          'https://gitee.com/owner/repo/releases/download/v1/app.apk',
          'https://gitee.com/owner/repo',
          const {},
        ),
        'https://gitee.com/owner/repo/releases/download/v1/app.apk',
      );
    });
  });

  group('search', () {
    Map<String, dynamic> hit(
      String url, {
      String title = 'owner/repo',
      String description = 'desc',
      int stars = 0,
      String? owner,
      String? path,
    }) => {
      'title': [title],
      'url': [url],
      'description': [description],
      'count.star': [stars],
      if (owner != null) 'owner.path.keyword': [owner],
      if (path != null) 'path': [path],
    };

    test('maps index hits onto gitee.com repository URLs', () async {
      final _FakeGitee source = _FakeGitee(
        const [],
        searchHits: [
          hit(
            'https://gitee.com/x-extends/vxe-table',
            title: 'XE/vxe-table',
            stars: 5182,
          ),
          hit('https://gitee.com/naisez/legado', title: '张政/Legado'),
        ],
      );
      final Map<String, SearchResultDetails> results = await source
          .searchWithDetails('vue');
      expect(results.keys, [
        'https://gitee.com/x-extends/vxe-table',
        'https://gitee.com/naisez/legado',
      ]);
      expect(results['https://gitee.com/x-extends/vxe-table']?.starCount, 5182);
      // The display title is kept as the subtitle, not the raw path.
      expect(
        results['https://gitee.com/naisez/legado']?.subtitleLines.first,
        '张政/Legado',
      );
      final Uri requested = source.requested.single;
      expect(requested.host, 'so.gitee.com');
      expect(requested.queryParameters['q'], 'vue');
    });

    test('a hit without a url falls back to owner and path', () async {
      final _FakeGitee source = _FakeGitee(
        const [],
        searchHits: [hit('', owner: 'dromara', path: 'hutool')],
      );
      final Map<String, SearchResultDetails> results = await source
          .searchWithDetails('hutool');
      expect(results.keys, ['https://gitee.com/dromara/hutool']);
    });

    test('minStarCount drops the small repositories', () async {
      final _FakeGitee source = _FakeGitee(
        const [],
        searchHits: [
          hit('https://gitee.com/a/big', stars: 120),
          hit('https://gitee.com/a/small', stars: 3),
        ],
      );
      final Map<String, SearchResultDetails> results = await source
          .searchWithDetails('a', querySettings: {'minStarCount': '50'});
      expect(results.keys, ['https://gitee.com/a/big']);
    });

    test('an empty query does not hit the index', () async {
      final _FakeGitee source = _FakeGitee(const []);
      expect(await source.searchWithDetails('   '), isEmpty);
      expect(source.requested, isEmpty);
    });
  });

  group('registration', () {
    test('the source is offered next to the other Git hosts', () {
      final SourceProvider provider = SourceProvider();
      final List<String> names = provider.sourceTemplates
          .map((source) => source.name)
          .toList();
      expect(names, contains('Gitee'));
      final int giteeIndex = names.indexOf('Gitee');
      expect(names[giteeIndex - 1], 'GitCode');
      expect(names[giteeIndex + 1], 'GitHub');
    });

    test('the options mirror the GitHub source', () {
      final Gitee source = Gitee();
      final Set<String> keys = source
          .additionalSourceAppSpecificSettingFormItems
          .expand((row) => row)
          .map((item) => item.key)
          .toSet();
      expect(
        keys,
        containsAll(<String>[
          'includePrereleases',
          'verifyLatestTag',
          'fallbackToOlderReleases',
          'filterReleaseTitlesByRegEx',
          'filterReleaseNotesByRegEx',
          'sortMethodChoice',
        ]),
      );
      expect(source.allowIncludeZips, isTrue);
      expect(source.allowIncludeTarballs, isTrue);
      // Release title, asset name and release date are all offered as
      // alternate version strings.
      expect(
        source.versionStringSourceOptions.map((e) => e.key),
        containsAll(<String>['releaseTitle', 'assetName', 'releaseDate']),
      );
      expect(
        source.searchQuerySettingFormItems.map((item) => item.key),
        contains('minStarCount'),
      );
    });

    test('gitee.com and the class name map to the bundled logo', () {
      expect(
        storeSourceAssetPathForHost('gitee.com'),
        StoreSourceIconPaths.gitee,
      );
      expect(
        storeSourceAssetPathForHost('www.gitee.com'),
        StoreSourceIconPaths.gitee,
      );
      expect(
        storeSourceAssetPathForClassName('Gitee'),
        StoreSourceIconPaths.gitee,
      );
    });
  });

  group('token validation', () {
    test('an HTTP 401 means the token does not exist', () {
      expect(
        Gitee.tokenValidationError(401, '{"message":"401 Unauthorized"}'),
        'Gitee token is invalid',
      );
    });

    test('rate limiting is reported apart from other failures', () {
      expect(
        Gitee.tokenValidationError(403, ''),
        'Gitee token validation was rate limited',
      );
      expect(
        Gitee.tokenValidationError(429, ''),
        'Gitee token validation was rate limited',
      );
      expect(
        Gitee.tokenValidationError(500, ''),
        'Gitee token validation failed',
      );
    });

    test('a 200 answer validates the token', () {
      expect(Gitee.tokenValidationError(200, '{"login":"someone"}'), isNull);
    });

    test('the fingerprint ignores surrounding whitespace but not content', () {
      final String? plain = Gitee.tokenFingerprint('abc123');
      expect(plain, isNotNull);
      expect(Gitee.tokenFingerprint('  abc123 '), plain);
      expect(Gitee.tokenFingerprint('abc124'), isNot(plain));
      expect(Gitee.tokenFingerprint(''), isNull);
      expect(Gitee.tokenFingerprint(null), isNull);
    });

    test('an empty token is rejected without touching the network', () async {
      expect(await Gitee.validateToken('   '), 'Gitee token is invalid');
    });
  });
}
