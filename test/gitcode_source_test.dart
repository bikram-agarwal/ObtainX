// GitCode (gitcode.com) source: URL handling and release-list parsing.
//
// The API follows the AtomGit protocol, which is GitHub-shaped: releases carry
// `tag_name`, `name`, `body` and `assets`, and uploaded assets also carry an
// `id` and a `size`. Namespaces can be several segments deep, and the API wants
// the owner part with its slashes percent-encoded.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart';
import 'package:obtainium/app_sources/gitcode.dart';
import 'package:obtainium/custom_errors.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:obtainium/store_source_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> _asset(
  String url, {
  int? id,
  int? size,
  String type = 'attach',
}) => {
  'name': url.split('/').last,
  'browser_download_url': url,
  'type': type,
  'id': ?id,
  'size': ?size,
};

Map<String, dynamic> _release(
  String tag, {
  String body = '',
  List<String> assetUrls = const [],
  List<Map<String, dynamic>>? assets,
  String createdAt = '2026-11-20T10:00:00+08:00',
}) => {
  'tag_name': tag,
  'name': tag,
  'body': body,
  'prerelease': false,
  'created_at': createdAt,
  'assets':
      assets ?? [for (final String url in assetUrls) _asset(url, size: 1000)],
};

/// Answers the release/tag/search endpoints from a fixed list so the parsing
/// logic can be exercised without network access.
class _FakeGitCode extends GitCode {
  _FakeGitCode(
    this.releases, {
    this.tags = const [],
    this.latest,
    this.searchHits = const [],
    this.releasesStatus = 200,
    this.latestStatus = 200,
  });

  final List<Map<String, dynamic>> releases;
  final List<Map<String, dynamic>> tags;
  final List<Map<String, dynamic>> searchHits;
  final int releasesStatus;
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
    if (uri.path.endsWith('/search')) {
      return json({'page_num': 1, 'page_size': 50, 'content': searchHits});
    }
    if (uri.path.endsWith('/releases/latest')) {
      final Map<String, dynamic>? latestRelease = latest;
      if (latestRelease != null) return json(latestRelease);
      if (latestStatus != 200) {
        // The live endpoint's own body for a repository without releases.
        return Response.bytes(
          utf8.encode(
            jsonEncode({
              'error_code': latestStatus,
              'error_code_name': 'BAD_REQUEST',
              'error_message': 'Release not found',
            }),
          ),
          latestStatus,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );
      }
      return json({});
    }
    if (uri.path.endsWith('/tags')) {
      // The live endpoint answers 201, not 200.
      return Response.bytes(
        utf8.encode(jsonEncode(tags)),
        201,
        headers: const {'content-type': 'application/json; charset=utf-8'},
      );
    }
    if (releasesStatus != 200) {
      return Response('', releasesStatus);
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
        final GitCode source = GitCode();
        // The matched text is kept verbatim, exactly like GitHub: a `www.`
        // prefix survives here and only matters when hosts are compared.
        expect(
          source.sourceSpecificStandardizeURL(
            'https://www.gitcode.com/owner/repo',
          ),
          'https://www.gitcode.com/owner/repo',
        );
        expect(
          source.sourceSpecificStandardizeURL(
            'https://gitcode.com/owner/repo/tree/main/README.md',
          ),
          'https://gitcode.com/owner/repo',
        );
        expect(
          () => source.sourceSpecificStandardizeURL('gitcode.com/owner/repo'),
          throwsA(isA<InvalidURLError>()),
        );
      },
    );

    test('query strings and fragments never leak into the repo path', () {
      final GitCode source = GitCode();
      expect(
        source.sourceSpecificStandardizeURL(
          'https://gitcode.com/owner/repo?tab=readme#install',
        ),
        'https://gitcode.com/owner/repo',
      );
      expect(
        source.sourceSpecificStandardizeURL(
          'https://gitcode.com/owner/repo/releases?page=2',
        ),
        'https://gitcode.com/owner/repo',
      );
    });

    test('common repository tabs are stripped like page routes', () {
      final GitCode source = GitCode();
      for (final String tab in <String>[
        'overview',
        'settings',
        'activity',
        'members',
        'stargazers',
      ]) {
        expect(
          source.sourceSpecificStandardizeURL(
            'https://gitcode.com/owner/repo/$tab',
          ),
          'https://gitcode.com/owner/repo',
        );
        final AppNames names = source.getAppNames(
          'https://gitcode.com/owner/repo/$tab',
        );
        expect(names.author, 'owner');
        expect(names.name, 'repo');
      }
    });

    test('multi-segment namespaces keep their owner path', () {
      final GitCode source = GitCode();
      expect(
        source.sourceSpecificStandardizeURL(
          'https://gitcode.com/GitHub_Trending/ob/Obtainium/releases',
        ),
        'https://gitcode.com/GitHub_Trending/ob/Obtainium',
      );
      final AppNames names = source.getAppNames(
        'https://gitcode.com/GitHub_Trending/ob/Obtainium',
      );
      expect(names.author, 'GitHub_Trending');
      expect(names.name, 'ob/Obtainium');
    });

    test('change log page is the releases page', () {
      final GitCode source = GitCode();
      expect(
        source.changeLogPageFromStandardUrl('https://gitcode.com/owner/repo'),
        'https://gitcode.com/owner/repo/releases',
      );
    });

    test('app names come from the path, and a bare owner is rejected', () {
      final GitCode source = GitCode();
      final AppNames names = source.getAppNames(
        'https://gitcode.com/owner/repo',
      );
      expect(names.author, 'owner');
      expect(names.name, 'repo');
      final AppNames releaseNames = source.getAppNames(
        'https://gitcode.com/owner/repo/releases',
      );
      expect(releaseNames.author, 'owner');
      expect(releaseNames.name, 'repo');
      expect(
        () => source.getAppNames('https://gitcode.com/owner'),
        throwsA(isA<InvalidURLError>()),
      );
      expect(
        () => source.getAppNames('https://gitcode.com/owner//'),
        throwsA(isA<InvalidURLError>()),
      );
    });
  });

  group('release parsing', () {
    test(
      'skips the auto-generated source archives and keeps the APK',
      () async {
        final _FakeGitCode source = _FakeGitCode([
          _release(
            'v2.1.8',
            assets: [
              _asset(
                'https://raw.gitcode.com/owner/repo/archive/refs/heads/v2.1.8.zip',
                type: 'source',
              ),
              _asset(
                'https://gitcode.com/owner/repo/releases/download/v2.1.8/app-release.apk',
                id: 11,
                size: 500,
              ),
            ],
            body: 'Fixes crashes.',
          ),
        ]);
        final APKDetails details = await source.getLatestAPKDetails(
          'https://gitcode.com/owner/repo',
          {},
        );
        expect(details.version, 'v2.1.8');
        expect(details.names.author, 'owner');
        expect(details.names.name, 'repo');
        expect(
          details.apkUrls.map((e) => e.value),
          contains(
            'https://gitcode.com/owner/repo/releases/download/v2.1.8/app-release.apk',
          ),
        );
        expect(details.changeLog, 'Fixes crashes.');
        expect(
          details.releaseDate,
          DateTime.parse('2026-11-20T10:00:00+08:00'),
        );
        expect(details.apkSizeBytes, 500);
        expect(source.requested.single.path, contains('/releases'));
      },
    );

    test(
      'a multi-segment namespace encodes its owner in the API path',
      () async {
        final _FakeGitCode source = _FakeGitCode([
          _release(
            'v1.0.0',
            assetUrls: [
              'https://gitcode.com/GitHub_Trending/ob/Obtainium/releases/download/v1.0.0/app.apk',
            ],
          ),
        ]);
        await source.getLatestAPKDetails(
          'https://gitcode.com/GitHub_Trending/ob/Obtainium',
          {},
        );
        expect(
          source.requested.single.path,
          '/api/v5/repos/GitHub_Trending%2Fob/Obtainium/releases',
        );
      },
    );

    test('markdown links in the release body count as downloads', () async {
      final _FakeGitCode source = _FakeGitCode([
        _release(
          'v1.0.0',
          body: 'See [the APK](https://gitcode.com/owner/repo/releases/download/v1.0.0/app.apk).',
        ),
      ]);
      final APKDetails details = await source.getLatestAPKDetails(
        'https://gitcode.com/owner/repo',
        {},
      );
      expect(details.apkUrls.single.value, contains('/releases/download/'));
    });

    test(
      'a stray percent sign in a body link does not break parsing',
      () async {
        final _FakeGitCode source = _FakeGitCode([
          _release(
            'v1.0.0',
            body: 'Download [here](https://gitcode.com/owner/repo/releases/download/v1.0.0/100%防丢.apk).',
          ),
        ]);
        final APKDetails details = await source.getLatestAPKDetails(
          'https://gitcode.com/owner/repo',
          {},
        );
        expect(details.apkUrls.single.key, '100%防丢.apk');
        expect(
          details.apkUrls.single.value,
          'https://gitcode.com/owner/repo/releases/download/v1.0.0/100%防丢.apk',
        );
      },
    );

    test('a release without any APK raises NoReleasesError', () async {
      // GitHub's release selector, which this source delegates to, reports
      // "nothing selectable" as NoReleasesError once every release is passed
      // over - the same behaviour Codeberg's delegation has.
      final _FakeGitCode source = _FakeGitCode([
        _release(
          'v1.0.0',
          assetUrls: [
            'https://gitcode.com/owner/repo/releases/download/v1.0.0/source.zip',
          ],
        ),
      ]);
      await expectLater(
        source.getLatestAPKDetails('https://gitcode.com/owner/repo', {}),
        throwsA(isA<NoReleasesError>()),
      );
    });

    test(
      'falling back to older releases picks the newest one that has an APK',
      () async {
        final _FakeGitCode source = _FakeGitCode([
          _release('v2.0.0', assetUrls: []),
          _release(
            'v1.9.0',
            assetUrls: [
              'https://gitcode.com/owner/repo/releases/download/v1.9.0/app.apk',
            ],
          ),
        ]);
        final APKDetails details = await source.getLatestAPKDetails(
          'https://gitcode.com/owner/repo',
          {'fallbackToOlderReleases': true},
        );
        expect(details.version, 'v1.9.0');
      },
    );

    test('track-only apps use the tags endpoint and need no files', () async {
      final _FakeGitCode source = _FakeGitCode(
        const [],
        tags: [
          {
            'name': 'v3.0.0',
            'commit': {'sha': 'abc', 'date': '2026-11-25T09:00:00+08:00'},
          },
        ],
      );
      final APKDetails details = await source.getLatestAPKDetails(
        'https://gitcode.com/owner/repo',
        {'trackOnly': true},
      );
      expect(details.version, 'v3.0.0');
      expect(details.apkUrls, isEmpty);
      // The delegated pipeline lists releases first and only falls back to
      // the tags endpoint when there are none.
      expect(source.requested.last.path, endsWith('/tags'));
      expect(details.releaseDate, DateTime.parse('2026-11-25T09:00:00+08:00'));
    });

    test('a repository without releases still falls back to tags', () async {
      final _FakeGitCode source = _FakeGitCode(
        const [],
        releasesStatus: 404,
        tags: [
          {
            'name': 'v2.0.0',
            'commit': {'sha': 'abc', 'date': '2026-11-24T09:00:00+08:00'},
          },
        ],
      );
      final APKDetails details = await source.getLatestAPKDetails(
        'https://gitcode.com/owner/repo',
        {'trackOnly': true},
      );
      expect(details.version, 'v2.0.0');
      expect(source.requested.last.path, endsWith('/tags'));
    });

    test('the generated source archives are never installable', () async {
      // Every real release carries four `type: 'source'` archives named after
      // the tag; with the zip/tarball options on they would otherwise be
      // picked as the download.
      final _FakeGitCode source = _FakeGitCode([
        {
          ..._release('1.5.5'),
          'assets': [
            _asset(
              'https://raw.gitcode.com/owner/repo/archive/refs/heads/1.5.5.zip',
              type: 'source',
            ),
            _asset(
              'https://raw.gitcode.com/owner/repo/archive/refs/heads/1.5.5.tar.gz',
              type: 'source',
            ),
          ],
        },
      ]);
      await expectLater(
        source.getLatestAPKDetails('https://gitcode.com/owner/repo', {
          'includeZips': true,
          'includeTarballs': true,
          'fallbackToOlderReleases': true,
        }),
        throwsA(isA<NoReleasesError>()),
      );
    });

    test('a release with only source archives is passed over', () async {
      final _FakeGitCode source = _FakeGitCode([
        {
          ..._release('2.0.0'),
          'assets': [
            _asset(
              'https://raw.gitcode.com/owner/repo/archive/refs/heads/2.0.0.zip',
              type: 'source',
            ),
          ],
        },
        _release(
          '1.9.0',
          assetUrls: [
            'https://gitcode.com/owner/repo/releases/download/1.9.0/app.apk',
          ],
        ),
      ]);
      final APKDetails details = await source.getLatestAPKDetails(
        'https://gitcode.com/owner/repo',
        {'includeZips': true, 'fallbackToOlderReleases': true},
      );
      expect(details.version, '1.9.0');
      expect(details.apkUrls.map((e) => e.key), ['app.apk']);
    });

    test(
      'a real sha256 digest from the release wins over the asset id',
      () async {
        final _FakeGitCode source = _FakeGitCode([
          _release(
            '1.5.9',
            assets: [
              {
                ..._asset(
                  'https://gitcode.com/a/b/releases/download/1.5.9/app.apk',
                  id: 252184,
                  size: 71510522,
                ),
                // Newer releases publish the real digest.
                'digest': 'sha256:efe734a71f0219c4d5b14c9bd3cbd5fa20c60103dba03f23c7de8ba0e6545db9',
              },
            ],
          ),
        ]);
        final APKDetails details = await source.getLatestAPKDetails(
          'https://gitcode.com/a/b',
          {},
        );
        expect(details.assetDigestsByName, {
          'app.apk': 'sha256:efe734a71f0219c4d5b14c9bd3cbd5fa20c60103dba03f23c7de8ba0e6545db9',
        });
        expect(details.apkSizeBytes, 71510522);
      },
    );

    test('a 400 from /latest is "no releases", not a failed check', () async {
      // The live endpoint answers 400 `Release not found`, and a repo with no
      // releases must still fall back to its tags.
      final _FakeGitCode source = _FakeGitCode(
        const [],
        latestStatus: 400,
        tags: [
          {
            'name': 'v1.5.9',
            'commit': {'sha': 'abc', 'date': '2026-11-25T10:40:34.000Z'},
          },
        ],
      );
      final APKDetails details = await source.getLatestAPKDetails(
        'https://gitcode.com/owner/repo',
        {'trackOnly': true, 'verifyLatestTag': true},
      );
      expect(details.version, 'v1.5.9');
      expect(details.releaseDate, DateTime.parse('2026-11-25T10:40:34.000Z'));
      // Without trackOnly the same answer must read as "no releases" rather
      // than as a failed check with an HTTP 400 text.
      await expectLater(
        _FakeGitCode(const [], latestStatus: 400).getLatestAPKDetails(
          'https://gitcode.com/owner/repo',
          {'verifyLatestTag': true},
        ),
        throwsA(isA<NoReleasesError>()),
      );
    });

    test('prereleases are skipped unless they are included', () async {
      final Map<String, dynamic> stable = _release(
        'v1.0.0',
        assetUrls: [
          'https://gitcode.com/owner/repo/releases/download/v1.0.0/app.apk',
        ],
      );
      final Map<String, dynamic> beta = {
        ..._release(
          'v1.1.0-beta',
          assetUrls: [
            'https://gitcode.com/owner/repo/releases/download/v1.1.0-beta/app.apk',
          ],
        ),
        'prerelease': true,
        'created_at': '2026-11-25T10:00:00+08:00',
      };
      expect(
        (await _FakeGitCode([
          beta,
          stable,
        ]).getLatestAPKDetails('https://gitcode.com/owner/repo', {})).version,
        'v1.0.0',
      );
      expect(
        (await _FakeGitCode([beta, stable]).getLatestAPKDetails(
          'https://gitcode.com/owner/repo',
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
            'https://gitcode.com/owner/repo/releases/download/v2.0.0/app.apk',
          ],
        ),
        _release(
          'v1.0.0',
          body: 'Stable.',
          assetUrls: [
            'https://gitcode.com/owner/repo/releases/download/v1.0.0/app.apk',
          ],
        ),
      ];
      // Without fallbackToOlderReleases only the newest release is examined
      // (GitHub's rule), so the cases that look at the older one opt in.
      final Map<String, dynamic> fallback = {'fallbackToOlderReleases': true};
      // The title filter keeps only the matching release by default...
      expect(
        (await _FakeGitCode(releases).getLatestAPKDetails(
          'https://gitcode.com/owner/repo',
          {'filterReleaseTitlesByRegEx': 'v2'},
        )).version,
        'v2.0.0',
      );
      // ...and inverting it drops the match instead.
      expect(
        (await _FakeGitCode(releases).getLatestAPKDetails(
          'https://gitcode.com/owner/repo',
          {
            ...fallback,
            'filterReleaseTitlesByRegEx': 'v2',
            'invertReleaseTitlesFilter': true,
          },
        )).version,
        'v1.0.0',
      );
      // Notes are filtered the same way.
      expect(
        (await _FakeGitCode(releases).getLatestAPKDetails(
          'https://gitcode.com/owner/repo',
          {...fallback, 'filterReleaseNotesByRegEx': 'Stable'},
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
            'https://gitcode.com/owner/repo/releases/download/v1.9.0/app.apk',
          ],
        ),
        _release(
          'v1.10.0',
          createdAt: '2026-11-01T10:00:00+08:00',
          assetUrls: [
            'https://gitcode.com/owner/repo/releases/download/v1.10.0/app.apk',
          ],
        ),
      ];
      // Date order puts the November 10 release first even though the API
      // listed it first anyway; name order understands v1.10 > v1.9.
      expect(
        (await _FakeGitCode(releases).getLatestAPKDetails(
          'https://gitcode.com/owner/repo',
          {'sortMethodChoice': 'date'},
        )).version,
        'v1.9.0',
      );
      expect(
        (await _FakeGitCode(releases).getLatestAPKDetails(
          'https://gitcode.com/owner/repo',
          {'sortMethodChoice': 'smartname'},
        )).version,
        'v1.10.0',
      );
    });

    test('verifyLatestTag adds the API latest release to the list', () async {
      final _FakeGitCode source = _FakeGitCode(
        [
          _release(
            'v1.0.0',
            assetUrls: [
              'https://gitcode.com/owner/repo/releases/download/v1.0.0/app.apk',
            ],
          ),
        ],
        latest: _release(
          'v3.0.0',
          createdAt: '2026-11-27T10:00:00+08:00',
          assetUrls: [
            'https://gitcode.com/owner/repo/releases/download/v3.0.0/app.apk',
          ],
        ),
      );
      final APKDetails details = await source.getLatestAPKDetails(
        'https://gitcode.com/owner/repo',
        {'verifyLatestTag': true},
      );
      expect(details.version, 'v3.0.0');
      expect(
        source.requested.any((uri) => uri.path.endsWith('/releases/latest')),
        isTrue,
      );
    });

    test('version string sources pick the title or the asset name', () async {
      final Map<String, dynamic> release = _release(
        'v1.0.0',
        assetUrls: [
          'https://gitcode.com/owner/repo/releases/download/v1.0.0/ObtainX-1.0.0.apk',
        ],
      );
      final Map<String, dynamic> named = {...release, 'name': 'Release 1.0'};
      final _FakeGitCode source = _FakeGitCode([named]);
      expect(
        (await source.getLatestAPKDetails('https://gitcode.com/owner/repo', {
          'releaseTitleAsVersion': true,
        })).version,
        'Release 1.0',
      );
      expect(
        (await _FakeGitCode([named]).getLatestAPKDetails(
          'https://gitcode.com/owner/repo',
          {'extractVersionFromAssetName': true},
        )).version,
        'ObtainX-1.0.0.apk',
      );
    });

    test('an empty release list raises NoReleasesError', () async {
      final _FakeGitCode source = _FakeGitCode(const []);
      await expectLater(
        source.getLatestAPKDetails('https://gitcode.com/owner/repo', {}),
        throwsA(isA<NoReleasesError>()),
      );
    });
    test(
      'title candidates cover every release, not only the chosen one',
      () async {
        final _FakeGitCode source = _FakeGitCode([
          _release(
            '1.0.0',
            assetUrls: [
              'https://gitcode.com/a/b/releases/download/1.0.0/app.apk',
            ],
            createdAt: '2026-11-10T10:00:00+08:00',
          ),
          _release(
            '1.1.0',
            assetUrls: [
              'https://gitcode.com/a/b/releases/download/1.1.0/app.apk',
            ],
            createdAt: '2026-11-15T10:00:00+08:00',
          ),
          _release(
            '1.2.0',
            assetUrls: [
              'https://gitcode.com/a/b/releases/download/1.2.0/app.apk',
            ],
            createdAt: '2026-11-20T10:00:00+08:00',
          ),
        ]);
        final APKDetails details = await source.getLatestAPKDetails(
          'https://gitcode.com/a/b',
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
        final _FakeGitCode source = _FakeGitCode([
          _release(
            '1.0.0',
            assetUrls: [
              'https://gitcode.com/a/b/releases/download/1.0.0/app.zip',
              'https://gitcode.com/a/b/releases/download/1.0.0/app.tar.gz',
            ],
          ),
        ]);
        const String url = 'https://gitcode.com/a/b';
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
    test('the APK size and digest come from the release assets', () async {
      final _FakeGitCode source = _FakeGitCode([
        _release(
          '1.0.0',
          assets: [
            _asset(
              'https://gitcode.com/a/b/releases/download/1.0.0/app.apk',
              id: 3572516,
              size: 21897503,
            ),
          ],
        ),
      ]);
      final APKDetails details = await source.getLatestAPKDetails(
        'https://gitcode.com/a/b',
        {},
      );
      expect(details.apkSizeBytes, 21897503);
      // GitCode has no content digest of its own, so the upload id stands in
      // for one behind a distinct prefix: a re-upload changes the id, and the
      // value can never be mistaken for a file SHA-256.
      expect(details.assetDigestsByName, {
        'app.apk': 'gitcode-attach-id:3572516',
      });
      expect(source.requested.single.path, endsWith('/releases'));
      // The live endpoint answers oldest first, so the request asks for the
      // newest first instead of reversing a 100-entry page afterwards.
      expect(source.requested.single.queryParameters['direction'], 'desc');
      expect(source.requested.single.queryParameters['per_page'], '100');
    });
  });

  test('a /releases/latest answer is rewritten like a list entry', () async {
    // Verbatim shape of
    // https://api.gitcode.com/api/v5/repos/wangzhishou/OneBox/releases/latest
    // on 2026-12-01: no `published_at`, no `commit`, four generated source
    // archives and six attach APKs carrying size and a real sha256 digest.
    final Map<String, dynamic> latest = {
      'tag_name': '1.5.9',
      'target_commitish': 'b0f1c2',
      'prerelease': false,
      'name': '1.5.9',
      'body': 'OneBox 1.5.9',
      'created_at': '2026-11-27T16:15:24+08:00',
      'assets': [
        for (final String archive in ['zip', 'tar.gz', 'tar.bz2', 'tar'])
          {
            'browser_download_url':
                'https://raw.gitcode.com/wangzhishou/OneBox/archive/refs/heads/1.5.9.$archive',
            'name': '1.5.9.$archive',
            'type': 'source',
          },
        {
          'id': 3906681,
          'name': 'OneBox-1.5.9-xiaomi-arm64-release.apk',
          'browser_download_url': 'https://gitcode.com/wangzhishou/OneBox/releases/download/1.5.9/OneBox-1.5.9-xiaomi-arm64-release.apk',
          'size': 91338586,
          'digest': 'sha256:a324b3f716d1e0000000000000000000000000000000000000000000000000000',
        },
      ],
    };
    final _FakeGitCode source = _FakeGitCode([
      _release(
        'v1.0.0',
        assetUrls: [
          'https://gitcode.com/owner/repo/releases/download/v1.0.0/app.apk',
        ],
      ),
    ], latest: latest);
    final APKDetails details = await source.getLatestAPKDetails(
      'https://gitcode.com/wangzhishou/OneBox',
      {'verifyLatestTag': true, 'includeZips': true, 'includeTarballs': true},
    );
    expect(details.version, '1.5.9');
    // The four archives are the tag snapshot, not something to install: they
    // stay out even with both archive options on.
    expect(
      details.assetDigestsByName.keys,
      contains('OneBox-1.5.9-xiaomi-arm64-release.apk'),
    );
    expect(details.apkSizeBytes, 91338586);
    expect(
      details.assetDigestsByName.values.single,
      startsWith('sha256:a324b3f716d1e'),
    );
    // `created_at` reaches GitHub as `published_at`, so the release keeps its
    // date instead of sorting as unknown.
    expect(details.releaseDate, DateTime.parse('2026-11-27T16:15:24+08:00'));
  });

  test('the recorded OneBox 1.4.9 payload parses as the app needs it', () async {
    // Verbatim from
    // https://api.gitcode.com/api/v5/repos/wangzhishou/OneBox/releases?per_page=100
    // on 2026-11-30, reduced to the one release: four generated source
    // archives plus six attach APKs, all carrying id, size and a real
    // sha256 digest.
    final Map<String, dynamic> live = {
      'tag_name': '1.4.9',
      'target_commitish': '03322415dcbe1ae40f4228f714a34f9fc9a34a2d',
      'prerelease': false,
      'name': '1.4.9',
      'body': 'OneBox 1.4.9',
      'created_at': '2026-10-17T10:17:23+08:00',
      'assets': [
        {
          'browser_download_url': 'https://raw.gitcode.com/wangzhishou/OneBox/archive/refs/heads/1.4.9.zip',
          'name': '1.4.9.zip',
          'type': 'source',
        },
        {
          'browser_download_url': 'https://raw.gitcode.com/wangzhishou/OneBox/archive/refs/heads/1.4.9.tar.gz',
          'name': '1.4.9.tar.gz',
          'type': 'source',
        },
        {
          'browser_download_url': 'https://raw.gitcode.com/wangzhishou/OneBox/archive/refs/heads/1.4.9.tar.bz2',
          'name': '1.4.9.tar.bz2',
          'type': 'source',
        },
        {
          'browser_download_url': 'https://raw.gitcode.com/wangzhishou/OneBox/archive/refs/heads/1.4.9.tar',
          'name': '1.4.9.tar',
          'type': 'source',
        },
        {
          'browser_download_url': 'https://gitcode.com/wangzhishou/OneBox/releases/download/1.4.9/OneBox-1.4.9-huawei-arm64-release.apk',
          'name': 'OneBox-1.4.9-huawei-arm64-release.apk',
          'type': 'attach',
          'id': 252184,
          'size': 71510522,
          'digest': 'sha256:efe734a71f0219c4d5b14c9bd3cbd5fa20c60103dba03f23c7de8ba0e6545db9',
        },
        {
          'browser_download_url': 'https://gitcode.com/wangzhishou/OneBox/releases/download/1.4.9/OneBox-1.4.9-onebox-arm64-release.apk',
          'name': 'OneBox-1.4.9-onebox-arm64-release.apk',
          'type': 'attach',
          'id': 252185,
          'size': 71510364,
          'digest': 'sha256:4cc3c304eee4c7e0f3e0f77f94d2a530d8084133acd0cc10d18033ed04cd1b51',
        },
        {
          'browser_download_url': 'https://gitcode.com/wangzhishou/OneBox/releases/download/1.4.9/OneBox-1.4.9-oppo-arm64-release.apk',
          'name': 'OneBox-1.4.9-oppo-arm64-release.apk',
          'type': 'attach',
          'id': 252186,
          'size': 71510548,
          'digest': 'sha256:b0468cc624b366fddafb9b30876cebe6722e963785e96fe624e7da6840065dfb',
        },
        {
          'browser_download_url': 'https://gitcode.com/wangzhishou/OneBox/releases/download/1.4.9/OneBox-1.4.9-vivo-arm64-release.apk',
          'name': 'OneBox-1.4.9-vivo-arm64-release.apk',
          'type': 'attach',
          'id': 252187,
          'size': 71510578,
          'digest': 'sha256:190494d03426570f6e49b960d7b5093aba02e95d06aa99dfe70657c3a451b244',
        },
        {
          'browser_download_url': 'https://gitcode.com/wangzhishou/OneBox/releases/download/1.4.9/OneBox-1.4.9-xiaomi-arm64-release.apk',
          'name': 'OneBox-1.4.9-xiaomi-arm64-release.apk',
          'type': 'attach',
          'id': 252188,
          'size': 71510470,
          'digest': 'sha256:886579800d1b5701d7bc8ffc039f813b9e4f79247b85b5f8640efece9ee30993',
        },
        {
          'browser_download_url': 'https://gitcode.com/wangzhishou/OneBox/releases/download/1.4.9/OneBox-1.4.9-yyb-arm64-release.apk',
          'name': 'OneBox-1.4.9-yyb-arm64-release.apk',
          'type': 'attach',
          'id': 252189,
          'size': 71510480,
          'digest': 'sha256:63d05f93ebe5940c6a905758ce1f0df3ecf633d76a837e8f5e731d7e089ff666',
        },
      ],
      'release_status': 'none',
    };
    final _FakeGitCode source = _FakeGitCode([live]);
    final APKDetails details = await source.getLatestAPKDetails(
      'https://gitcode.com/wangzhishou/OneBox',
      {},
    );
    expect(details.version, '1.4.9');
    expect(details.names.author, 'wangzhishou');
    expect(details.names.name, 'OneBox');
    // The source archives are not installable files, so only the APKs remain.
    expect(details.apkUrls.length, 6);
    expect(
      details.apkUrls.map((e) => e.key),
      everyElement(endsWith('-release.apk')),
    );
    expect(details.apkUrls.last.key, 'OneBox-1.4.9-yyb-arm64-release.apk');
    expect(details.apkSizeBytes, 71510480);
    expect(
      details.assetDigestsByName['OneBox-1.4.9-yyb-arm64-release.apk'],
      'sha256:63d05f93ebe5940c6a905758ce1f0df3ecf633d76a837e8f5e731d7e089ff666',
    );
    expect(details.releaseDate, DateTime.parse('2026-10-17T10:17:23+08:00'));
    expect(
      source.requested.first.path,
      '/api/v5/repos/wangzhishou/OneBox/releases',
    );
  });

  group('search', () {
    Map<String, dynamic> hit(
      String path, {
      String? title,
      String description = 'desc',
      int stars = 0,
    }) => {
      'path_with_namespace': path,
      'name_with_namespace': title ?? path,
      'description': description,
      'star_count': stars,
    };

    test('maps search results onto gitcode.com repository URLs', () async {
      final _FakeGitCode source = _FakeGitCode(
        const [],
        searchHits: [
          {
            ...hit(
              'GitHub_Trending/ob/Obtainium',
              title: 'Obtainium',
              stars: 3,
            ),
            'web_url': 'https://gitcode.com/GitHub_Trending/ob/Obtainium',
          },
          hit('gh_mirrors/le/legado', title: 'legado', stars: 0),
        ],
      );
      final Map<String, SearchResultDetails> results = await source
          .searchWithDetails('obtainium');
      expect(results.keys, [
        'https://gitcode.com/GitHub_Trending/ob/Obtainium',
        'https://gitcode.com/gh_mirrors/le/legado',
      ]);
      expect(
        results['https://gitcode.com/GitHub_Trending/ob/Obtainium']?.starCount,
        3,
      );
      // The display name is kept as the subtitle, not the raw path.
      expect(
        results['https://gitcode.com/gh_mirrors/le/legado']
            ?.subtitleLines
            .first,
        'legado',
      );
      final Uri requested = source.requested.single;
      expect(requested.host, 'api.gitcode.com');
      expect(requested.queryParameters['type'], 'repo');
      expect(requested.queryParameters['q'], 'obtainium');
    });

    test('minStarCount drops the small repositories', () async {
      final _FakeGitCode source = _FakeGitCode(
        const [],
        searchHits: [hit('a/big', stars: 120), hit('a/small', stars: 3)],
      );
      final Map<String, SearchResultDetails> results = await source
          .searchWithDetails('a', querySettings: {'minStarCount': '50'});
      expect(results.keys, ['https://gitcode.com/a/big']);
    });

    test('an empty query does not hit the API', () async {
      final _FakeGitCode source = _FakeGitCode(const []);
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
      expect(names, contains('GitCode'));
      final int gitcodeIndex = names.indexOf('GitCode');
      // GitCode sorts before Gitee, which sorts before GitHub.
      expect(names[gitcodeIndex - 1], 'Forgejo');
      expect(names[gitcodeIndex + 1], 'Gitee');
    });

    test('the options mirror the GitHub source', () {
      final GitCode source = GitCode();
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

    test('the GitHub-only options are not offered', () {
      final GitCode source = GitCode();
      final Set<String> keys = source
          .additionalSourceAppSpecificSettingFormItems
          .expand((row) => row)
          .map((item) => item.key)
          .toSet();
      // Request plumbing, drafts, asset timestamps, the commit-SHA version
      // string and build attestation mean nothing on gitcode.com.
      expect(
        keys.intersection(<String>{
          'GHReqPrefix',
          'GHReqPrefixUseToken',
          'checkRepoRename',
          'includeDrafts',
          'useLatestAssetDateAsReleaseDate',
          'releaseCommitShaAsVersion',
          'githubBuildVerificationMode',
        }),
        isEmpty,
      );
    });

    test('gitcode.com and the class name map to the bundled logo', () {
      expect(
        storeSourceAssetPathForHost('gitcode.com'),
        StoreSourceIconPaths.gitcode,
      );
      expect(
        storeSourceAssetPathForHost('www.gitcode.com'),
        StoreSourceIconPaths.gitcode,
      );
      expect(
        storeSourceAssetPathForClassName('GitCode'),
        StoreSourceIconPaths.gitcode,
      );
    });
  });

  group('token scoping', () {
    test('the token is added to GitCode hosts only', () async {
      SharedPreferences.setMockInitialValues({'gitcode-creds': 'abc 123'});
      final _FakeGitCode source = _FakeGitCode(const []);
      // A release note can link an APK on a mirror or a CDN; it must not
      // receive the user's token.
      expect(
        await source.assetUrlPrefetchModifier(
          'https://cdn.example.com/app.apk',
          'https://gitcode.com/owner/repo',
          const {},
        ),
        'https://cdn.example.com/app.apk',
      );
      expect(
        await source.assetUrlPrefetchModifier(
          'https://gitcode.com/owner/repo/releases/download/v1/app.apk',
          'https://gitcode.com/owner/repo',
          const {},
        ),
        'https://gitcode.com/owner/repo/releases/download/v1/app.apk'
        // Uri.encodeQueryComponent spells a space as '+' in a query value.
        '?access_token=abc+123',
      );
    });

    test('the token is encoded and inserted before the fragment', () async {
      SharedPreferences.setMockInitialValues({'gitcode-creds': 'a/b+c'});
      final _FakeGitCode source = _FakeGitCode(const []);
      expect(
        await source.assetUrlPrefetchModifier(
          'https://gitcode.com/owner/repo/releases/download/v1/app.apk#page=2',
          'https://gitcode.com/owner/repo',
          const {},
        ),
        'https://gitcode.com/owner/repo/releases/download/v1/app.apk'
        '?access_token=a%2Fb%2Bc#page=2',
      );
      expect(
        await source.assetUrlPrefetchModifier(
          'https://gitcode.com/owner/repo/download?ref=v1#top',
          'https://gitcode.com/owner/repo',
          const {},
        ),
        'https://gitcode.com/owner/repo/download?ref=v1&access_token=a%2Fb%2Bc#top',
      );
    });

    test('the API host counts as GitCode own infrastructure', () async {
      SharedPreferences.setMockInitialValues({'gitcode-creds': 'tok'});
      final _FakeGitCode source = _FakeGitCode(const []);
      // Release and contents requests go to api.gitcode.com, which is GitCode's
      // own host even though the app URL is gitcode.com.
      expect(
        await source.assetUrlPrefetchModifier(
          'https://api.gitcode.com/api/v5/repos/owner/repo/contents/pubspec.yaml',
          'https://gitcode.com/owner/repo',
          const {},
        ),
        'https://api.gitcode.com/api/v5/repos/owner/repo/contents/pubspec.yaml'
        '?access_token=tok',
      );
    });

    test('no token means the URL is left untouched', () async {
      SharedPreferences.setMockInitialValues({});
      final _FakeGitCode source = _FakeGitCode(const []);
      expect(
        await source.assetUrlPrefetchModifier(
          'https://gitcode.com/owner/repo/releases/download/v1/app.apk',
          'https://gitcode.com/owner/repo',
          const {},
        ),
        'https://gitcode.com/owner/repo/releases/download/v1/app.apk',
      );
    });
  });

  group('token validation', () {
    test('an HTTP 401 means the token does not exist', () {
      expect(
        GitCode.tokenValidationError(401, '{"error":"unauthorized"}'),
        'GitCode token is invalid',
      );
    });

    test('rate limiting is reported apart from other failures', () {
      expect(
        GitCode.tokenValidationError(403, ''),
        'GitCode token validation was rate limited',
      );
      expect(
        GitCode.tokenValidationError(429, ''),
        'GitCode token validation was rate limited',
      );
      expect(
        GitCode.tokenValidationError(500, ''),
        'GitCode token validation failed',
      );
    });

    test('a 200 answer validates the token', () {
      expect(GitCode.tokenValidationError(200, '{"login":"someone"}'), isNull);
    });

    test('the fingerprint ignores surrounding whitespace but not content', () {
      final String? plain = GitCode.tokenFingerprint('abc123');
      expect(plain, isNotNull);
      expect(GitCode.tokenFingerprint('  abc123 '), plain);
      expect(GitCode.tokenFingerprint('abc124'), isNot(plain));
      expect(GitCode.tokenFingerprint(''), isNull);
      expect(GitCode.tokenFingerprint(null), isNull);
    });

    test('an empty token is rejected without touching the network', () async {
      expect(await GitCode.validateToken('   '), 'GitCode token is invalid');
    });
  });
}
