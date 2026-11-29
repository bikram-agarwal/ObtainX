import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:device_info_plus_platform_interface/device_info_plus_platform_interface.dart';
import 'package:obtainium/app_sources/apkmirror.dart';
import 'package:obtainium/app_sources/codeberg.dart';
import 'package:obtainium/app_sources/fdroid.dart';
import 'package:obtainium/app_sources/fdroidrepo.dart';
import 'package:obtainium/app_sources/github.dart';
import 'package:obtainium/app_sources/gitlab.dart';
import 'package:obtainium/app_sources/izzyondroid.dart';
import 'package:obtainium/app_sources/html.dart';
import 'package:obtainium/components/generated_form_model.dart';
import 'package:obtainium/custom_errors.dart';
import 'package:obtainium/providers/apps_provider.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:http/http.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:obtainium/http/source_request_session.dart';
import 'package:obtainium/services/repository_index.dart';

class _RealHttpOverrides extends HttpOverrides {}

class _AuthenticatedRepo extends FDroidRepo {
  @override
  Future<Map<String, String>?> getRequestHeaders(
    Map<String, dynamic> additionalSettings,
    String url, {
    bool forAPKDownload = false,
  }) async {
    return {'Authorization': additionalSettings['auth'] as String};
  }
}

/// Stub source that returns a controllable [APKDetails] from
/// [getLatestAPKDetails] without doing any network or HTML work.
///
/// Inherits APKMirror so [APKMirror]'s `enforceTrackOnly = true` flag is
/// kept (the size-keying branch we're testing only ever fires for
/// track-only APKMirror apps in production), and so [SourceProvider.getApp]
/// recognizes it via `source is APKMirror` for its (now removed) special
/// case checks. If those special cases ever come back, this stub will
/// surface the regression.
class _StubAPKMirror extends APKMirror {
  _StubAPKMirror({required this.version, this.apkSizeFromSource});
  final String version;
  final int? apkSizeFromSource;

  @override
  Future<APKDetails> getLatestAPKDetails(
    String standardUrl,
    Map<String, dynamic> additionalSettings,
  ) async {
    return APKDetails(
      version,
      const <MapEntry<String, String>>[],
      const AppNames('Example', 'example'),
      apkSizeBytes: apkSizeFromSource,
    );
  }

  // tryInferringAppId hits the network in the real APKMirror; short-circuit
  // it so tests never reach out. Adding an app without an explicit appId
  // reaches it.
  @override
  Future<String?> tryInferringAppId(
    String standardUrl, {
    Map<String, dynamic> additionalSettings = const {},
  }) async => null;
}

class _StubSource extends AppSource {
  _StubSource({
    this.apkUrls = const <MapEntry<String, String>>[
      MapEntry('example.apk', 'https://example.com/example.apk'),
    ],
    this.version = '2.0',
    this.versionCode,
    this.versionCodesByAsset = const {},
  }) {
    hosts = <String>['example.com'];
    name = 'Example';
  }

  final List<MapEntry<String, String>> apkUrls;
  final String version;
  final int? versionCode;
  final Map<String, int> versionCodesByAsset;

  @override
  String sourceSpecificStandardizeURL(String url, {bool forSelection = false}) {
    return url;
  }

  @override
  Future<APKDetails> getLatestAPKDetails(
    String standardUrl,
    Map<String, dynamic> additionalSettings,
  ) async {
    return APKDetails(
      version,
      apkUrls,
      const AppNames('Example Author', 'Readable Name'),
      versionCode: versionCode,
      versionCodesByAsset: versionCodesByAsset,
    );
  }

  @override
  Future<String?> tryInferringAppId(
    String standardUrl, {
    Map<String, dynamic> additionalSettings = const {},
  }) async {
    return 'org.example.app';
  }
}

class _StubPrereleaseSource extends _StubSource {
  @override
  List<List<GeneratedFormItem>>
  get additionalSourceAppSpecificSettingFormItems => [
    [GeneratedFormSwitch('includePrereleases', label: 'Include prereleases')],
  ];
}

class _StubFDroid extends FDroid {
  _StubFDroid(
    this.pageHtml, {
    bool hostChanged = false,
    bool hostIdenticalDespiteAnyChange = false,
  }) {
    this.hostChanged = hostChanged;
    this.hostIdenticalDespiteAnyChange = hostIdenticalDespiteAnyChange;
  }

  final String pageHtml;

  @override
  Future<Response> sourceRequest(
    String url,
    Map<String, dynamic> additionalSettings, {
    bool followRedirects = true,
    Object? postBody,
  }) async {
    return Response(pageHtml, 200);
  }
}

class _CountingFDroid extends FDroid {
  _CountingFDroid(this.pageHtml, {this.pageStatusCode = 200});

  final String pageHtml;
  final int pageStatusCode;
  int pageRequestCount = 0;

  @override
  Future<Response> sourceRequest(
    String url,
    Map<String, dynamic> additionalSettings, {
    bool followRedirects = true,
    Object? postBody,
  }) async {
    pageRequestCount++;
    return Response(pageHtml, pageStatusCode);
  }
}

const String _rethinkAbiPageHtml = '''
<ul>
<li class="package-version">
  <div class="package-version-header">
    <a name="v0.5.7"></a>
    <a name="699"></a>
  </div>
  <code class="package-nativecode">x86_64</code>
</li>
<li class="package-version">
  <div class="package-version-header">
    <a name="v0.5.7"></a>
    <a name="693"></a>
  </div>
  <code class="package-nativecode">arm64-v8a</code>
</li>
<li class="package-version">
  <div class="package-version-header">
    <a name="v0.5.7"></a>
    <a name="692"></a>
  </div>
  <code class="package-nativecode">armeabi-v7a</code>
</li>
</ul>
''';

Response _rethinkPackagesResponse() {
  return Response(
    jsonEncode({
      'packageName': 'com.celzero.bravedns',
      'suggestedVersionCode': 699,
      'packages': [
        {'versionName': 'v0.5.7', 'versionCode': 699},
        {'versionName': 'v0.5.7', 'versionCode': 693},
        {'versionName': 'v0.5.7', 'versionCode': 692},
      ],
    }),
    200,
  );
}

class _StubFDroidVerification extends FDroid {
  _StubFDroidVerification(this.verificationResponses);

  final List<Response> verificationResponses;
  int verificationRequestCount = 0;

  @override
  Future<Response> sourceRequest(
    String url,
    Map<String, dynamic> additionalSettings, {
    bool followRedirects = true,
    Object? postBody,
  }) async {
    if (url ==
        'https://f-droid.org/api/v1/packages/app.pwhs.universalinstaller') {
      return Response(
        jsonEncode({
          'packageName': 'app.pwhs.universalinstaller',
          'suggestedVersionCode': 31,
          'packages': [
            {'versionName': '1.9.11', 'versionCode': 31},
          ],
        }),
        200,
      );
    }
    if (url ==
        'https://verification.f-droid.org/unsigned/app.pwhs.universalinstaller_31.apk.json') {
      final int responseIndex =
          verificationRequestCount < verificationResponses.length
          ? verificationRequestCount
          : verificationResponses.length - 1;
      verificationRequestCount++;
      return verificationResponses[responseIndex];
    }
    return Response('', 404);
  }
}

class _StubIzzyOnDroid extends IzzyOnDroid {
  @override
  Future<Response> sourceRequest(
    String url,
    Map<String, dynamic> additionalSettings, {
    bool followRedirects = true,
    Object? postBody,
  }) async {
    if (url == 'https://apt.izzysoft.de/fdroid/repo/index.xml') {
      return _fdroidRepoResponse('''
<fdroid><repo name="IzzyOnDroid"/><application id="org.example.app">
  <name>Example App</name>
  <marketvercode>3</marketvercode>
  <package>
    <version>3.0</version>
    <versioncode>3</versioncode>
    <apkname>org.example.app_3.apk</apkname>
  </package>
</application></fdroid>
''');
    }
    if (url == 'https://apt.izzysoft.de/fdroid/rbtlogs/izzy.json') {
      return Response('{}', 200);
    }
    if (url == 'https://apt.izzysoft.de/fdroid/index/apk/org.example.app') {
      return Response('''
<html><head>
<meta property="og:image" content="/fdroid/repo/org.example.app/en-US/icon.png" />
</head><body></body></html>
''', 200);
    }
    return Response('', 404);
  }
}

class _StubFDroidRepo extends FDroidRepo {
  _StubFDroidRepo(this.indexXml);

  final String indexXml;

  @override
  Future<Response> sourceRequest(
    String url,
    Map<String, dynamic> additionalSettings, {
    bool followRedirects = true,
    Object? postBody,
  }) async {
    return Response(indexXml, 200, request: Request('GET', Uri.parse(url)));
  }
}

class _StubGitHub extends GitHub {
  bool latestEndpointRequested = false;

  @override
  Future<Response> sourceRequest(
    String url,
    Map<String, dynamic> additionalSettings, {
    bool followRedirects = true,
    Object? postBody,
  }) async {
    if (url.endsWith('/releases/latest')) {
      latestEndpointRequested = true;
      return Response(
        jsonEncode({
          'tag_name': '1.0',
          'name': '1.0',
          'draft': false,
          'prerelease': false,
          'published_at': '2026-01-01T00:00:00Z',
          'body': '',
          'assets': <Map<String, dynamic>>[],
        }),
        200,
      );
    }
    if (url.endsWith('/releases?per_page=100')) {
      return Response(
        jsonEncode([
          {
            'tag_name': '1.1-Preview-2',
            'name': '1.1-Preview-2',
            'draft': false,
            'prerelease': true,
            'published_at': '2026-01-02T00:00:00Z',
            'body': '',
            'assets': [
              {
                'name': 'example-preview.apk',
                'browser_download_url': 'https://github.com/example/app/releases/download/preview/example-preview.apk',
                'url': 'https://api.github.com/repos/example/app/releases/assets/2',
                'size': 124,
                'digest': 'sha256:preview123',
              },
            ],
          },
          {
            'tag_name': '1.0',
            'name': '1.0',
            'draft': false,
            'prerelease': false,
            'published_at': '2026-01-01T00:00:00Z',
            'body': '',
            'assets': [
              {
                'name': 'example.apk',
                'browser_download_url': 'https://github.com/example/app/releases/download/1.0/example.apk',
                'url': 'https://api.github.com/repos/example/app/releases/assets/1',
                'size': 123,
                'digest': 'sha256:abc123',
              },
            ],
          },
        ]),
        200,
      );
    }
    if (url.endsWith('/attestations/sha256:abc123')) {
      return Response(
        jsonEncode({
          'attestations': [{}],
        }),
        200,
      );
    }
    if (url.endsWith('/attestations/sha256:empty123')) {
      return Response(jsonEncode({'attestations': []}), 200);
    }
    if (url.endsWith('/attestations/sha256:error123')) {
      return Response('', 500);
    }
    return Response('', 404);
  }
}

App _buildCurrentApp({required String latestVersion, int? apkSizeBytes}) {
  return App(
    id: 'com.example.app',
    url: 'https://www.apkmirror.com/apk/example/example',
    author: 'Example',
    name: 'Example',
    installedVersion: null,
    latestVersion: latestVersion,
    apkUrls: const <MapEntry<String, String>>[],
    preferredApkIndex: 0,
    additionalSettings: {'trackOnly': true, 'appId': 'com.example.app'},
    lastUpdateCheck: DateTime.now(),
    pinned: false,
    apkSizeBytes: apkSizeBytes,
  );
}

App _buildCurrentNamedApp({required String name}) {
  return App(
    id: 'org.example.app',
    url: 'https://example.com/app',
    author: 'Example Author',
    name: name,
    installedVersion: null,
    latestVersion: '1.0',
    apkUrls: const <MapEntry<String, String>>[
      MapEntry('example.apk', 'https://example.com/example.apk'),
    ],
    preferredApkIndex: 0,
    additionalSettings: <String, dynamic>{},
    lastUpdateCheck: DateTime.now(),
    pinned: false,
  );
}

App _buildCurrentTempIdNamedApp({required String name}) {
  return App(
    id: '123456789',
    url: 'https://example.com/app',
    author: 'Example Author',
    name: name,
    installedVersion: null,
    latestVersion: '1.0',
    apkUrls: const <MapEntry<String, String>>[
      MapEntry('example.apk', 'https://example.com/example.apk'),
    ],
    preferredApkIndex: 0,
    additionalSettings: <String, dynamic>{},
    lastUpdateCheck: DateTime.now(),
    pinned: false,
  );
}

Response _fdroidRepoResponse(String xml) {
  return Response(
    xml,
    200,
    request: Request(
      'GET',
      Uri.parse('https://apt.izzysoft.de/fdroid/repo/index.xml'),
    ),
  );
}

Map<String, dynamic> _fdroidRepoV2Release(
  int versionCode,
  String versionName, {
  String appId = 'org.example.app',
  List<String> nativecode = const [],
  List<String> releaseChannels = const [],
}) {
  return {
    'added': 1767225600000 + versionCode,
    'file': {
      'name': '/${appId}_$versionCode.apk',
      'sha256': 'hash$versionCode',
      'size': versionCode * 10,
    },
    'manifest': {
      'versionName': versionName,
      'versionCode': versionCode,
      if (nativecode.isNotEmpty) 'nativecode': nativecode,
    },
    if (releaseChannels.isNotEmpty) 'releaseChannels': releaseChannels,
  };
}

/// An index-v2 app whose newest build (3.0) is Beta and whose stable 2.0 is
/// an arch split, one build of which (x86_64, code 22) is also Beta.
Map<String, dynamic> _fdroidRepoV2Index() {
  return {
    'repo': {
      'name': {'en-US': 'Example Repo'},
    },
    'packages': {
      'org.example.app': {
        'metadata': {
          'name': {'en-US': 'Example App'},
          'summary': {'en-US': 'An example'},
          'authorName': 'Example Dev',
          'changelog': 'https://example.org/changes',
          'icon': {
            'en-US': {
              'name': '/org.example.app/en-US/icon.png',
              'sha256': 'iconhash',
              'size': 1,
            },
          },
        },
        'versions': {
          'hash30': _fdroidRepoV2Release(30, '3.0', releaseChannels: ['Beta']),
          'hash22': _fdroidRepoV2Release(
            22,
            '2.0',
            nativecode: ['x86_64'],
            releaseChannels: ['Beta'],
          ),
          'hash21': _fdroidRepoV2Release(21, '2.0', nativecode: ['arm64-v8a']),
          'hash20': _fdroidRepoV2Release(
            20,
            '2.0',
            nativecode: ['armeabi-v7a'],
          ),
        },
      },
    },
  };
}

Response _fdroidVerificationResponse({required bool verified}) {
  return Response(
    jsonEncode({
      '1783233447.4899063': {
        'local': {
          'packageName': 'app.pwhs.universalinstaller',
          'versionCode': 31,
          'versionName': '1.9.11',
        },
        'remote': {
          'packageName': 'app.pwhs.universalinstaller',
          'versionCode': 31,
          'versionName': '1.9.11',
        },
        'url': 'https://f-droid.org/repo/app.pwhs.universalinstaller_31.apk',
        'verified': verified,
      },
    }),
    200,
  );
}

App _previousUniversalInstaller({required String reproducibleStatus}) {
  return App(
    id: 'app.pwhs.universalinstaller',
    url: 'https://f-droid.org/packages/app.pwhs.universalinstaller',
    author: 'Nguyen Quang Minh (NQM)',
    name: 'Universal Installer',
    latestVersion: '1.9.11',
    apkUrls: const <MapEntry<String, String>>[
      MapEntry(
        'app.pwhs.universalinstaller_31.apk',
        'https://f-droid.org/repo/app.pwhs.universalinstaller_31.apk',
      ),
    ],
    preferredApkIndex: 0,
    additionalSettings: const <String, dynamic>{
      'trySelectingSuggestedVersionCode': true,
    },
    rawLatestVersionFromSource: '1.9.11',
    latestReproducibleStatus: reproducibleStatus,
    latestReproducibleVersionCode: 31,
  );
}

class _FakeAndroidDeviceInfoPlatform extends DeviceInfoPlatform {
  @override
  Future<BaseDeviceInfo> deviceInfo() async {
    return BaseDeviceInfo({
      'version': {
        'sdkInt': 35,
        'release': '15',
        'codename': 'REL',
        'incremental': '1',
        'previewSdkInt': 0,
        'securityPatch': '2026-05-01',
        'baseOS': '',
      },
      'board': '',
      'bootloader': '',
      'brand': '',
      'device': '',
      'display': '',
      'fingerprint': '',
      'hardware': '',
      'host': '',
      'id': '',
      'manufacturer': '',
      'model': '',
      'product': '',
      'supported32BitAbis': const ['armeabi-v7a'],
      'supported64BitAbis': const ['arm64-v8a'],
      'supportedAbis': const ['arm64-v8a', 'armeabi-v7a'],
      'tags': '',
      'type': 'user',
      'isPhysicalDevice': true,
      'freeDiskSize': 1,
      'totalDiskSize': 1,
      'isLowRamDevice': false,
      'physicalRamSize': 1,
      'availableRamSize': 1,
      'time': 0,
      'systemFeatures': const <String>[],
    });
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // The F-Droid reproducible-build error path logs via LogsProvider, which
  // opens a sqflite DB. Initialize the ffi factory so that best-effort write
  // succeeds in the test VM instead of throwing (matches version_order_test).
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  DeviceInfoPlatform.instance = _FakeAndroidDeviceInfoPlatform();
  const MethodChannel pathProviderChannel = MethodChannel(
    'plugins.flutter.io/path_provider',
  );
  // No cache directory by default, so the F-Droid index cache stays off.
  void mockPathProvider({String? cacheDirectory}) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (
          MethodCall methodCall,
        ) async {
          if (methodCall.method == 'getApplicationDocumentsDirectory') {
            return Directory.systemTemp.path;
          }
          if (methodCall.method == 'getApplicationCacheDirectory') {
            return cacheDirectory;
          }
          return null;
        });
  }

  mockPathProvider();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('repository HTTP requests share in-flight work but isolate credentials and refreshes', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final requests = <String?>[];
      final ports = <int>[];
      server.listen((request) async {
        requests.add(request.headers.value(HttpHeaders.authorizationHeader));
        ports.add(request.connectionInfo!.remotePort);
        request.response.write('<repo/>');
        await request.response.close();
      });
      final url = 'http://127.0.0.1:${server.port}/index.xml';
      final source = _AuthenticatedRepo();
      await SourceRequestSession.run(() async {
        final responses = await Future.wait(
          List.generate(12, (_) {
            return source.sourceRequest(url, {'auth': 'first'});
          }),
        );
        expect(requests, ['first']);
        expect(
          responses.every((response) => identical(response, responses.first)),
          isTrue,
        );
        await source.sourceRequest(url, {'auth': 'second'});
        await source.sourceRequest(url, {
          'auth': 'first',
          'allowInsecure': true,
        });
        expect(requests, ['first', 'second', 'first']);
        // Responses outside the repository cache still reuse the session's socket.
        await source.sourceRequest('$url?next=1', {'auth': 'first'});
        expect(ports[0], ports[1]);
        expect(ports[0], ports[3]);
      });
      await SourceRequestSession.run(() async {
        await source.sourceRequest(url, {'auth': 'first'});
      });
      expect(requests.length, 5);
    }, _RealHttpOverrides());
  });

  // v1.7.5 sync S4: the index cache sits below the session dedupe, so every
  // app of a repository shares one response (and one parse) per operation,
  // and a later operation costs a 304 instead of the whole index.
  test(
    'repository indexes revalidate from disk, one request per operation',
    () async {
      final Directory cacheDirectory = await Directory.systemTemp.createTemp(
        'obtainx_index_cache',
      );
      mockPathProvider(cacheDirectory: cacheDirectory.path);
      addTearDown(() {
        mockPathProvider();
        cacheDirectory.deleteSync(recursive: true);
      });
      const String index =
          '<fdroid><application id="dev.example"><name>Café 名前</name>'
          '</application></fdroid>';
      await HttpOverrides.runWithHttpOverrides(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final conditions = <String?>[];
        server.listen((request) async {
          final String? ifNoneMatch = request.headers.value(
            HttpHeaders.ifNoneMatchHeader,
          );
          conditions.add(ifNoneMatch);
          if (ifNoneMatch == '"v1"') {
            request.response.statusCode = HttpStatus.notModified;
            request.response.headers.set(HttpHeaders.etagHeader, '"v1"');
          } else {
            request.response.headers.set(HttpHeaders.etagHeader, '"v1"');
            request.response.headers.contentType = ContentType(
              'application',
              'xml',
              charset: 'utf-8',
            );
            request.response.add(utf8.encode(index));
          }
          await request.response.close();
        });
        final url = 'http://127.0.0.1:${server.port}/index.xml';
        final source = _AuthenticatedRepo();
        Future<List<Response>> operation() => SourceRequestSession.run(
          () => Future.wait(
            List.generate(6, (_) => source.sourceRequest(url, {'auth': 'a'})),
          ),
        );

        final List<Response> first = await operation();
        expect(conditions, [null]);
        expect(first.every((r) => identical(r, first.first)), isTrue);
        expect(first.first.body, index);

        final List<Response> second = await operation();
        expect(conditions, [null, '"v1"']);
        expect(second.every((r) => identical(r, second.first)), isTrue);
        expect(second.first.statusCode, 200);
        expect(second.first.bodyBytes, utf8.encode(index));
        expect(second.first.body, index);
        // index.xml is decoded with the response's charset, restored from disk.
        final RepositoryIndex parsed = await parseRepositoryIndex(second.first);
        expect(
          parsed.findApplication('dev.example')?.querySelector('name')?.text,
          'Café 名前',
        );
      }, _RealHttpOverrides());
    },
  );

  test(
    'source resolution reuses templates but returns fresh mutable sources',
    () {
      final SourceProvider provider = SourceProvider();
      const String url = 'https://github.com/example/app';

      final AppSource firstSource = provider.getSource(url);
      final AppSource secondSource = provider.getSource(url);
      final AppSource firstTemplate = provider.getSourceTemplate(url);
      final AppSource secondTemplate = provider.getSourceTemplate(url);

      expect(firstSource, isA<GitHub>());
      expect(secondSource, isA<GitHub>());
      expect(identical(firstSource, secondSource), isFalse);
      expect(identical(firstTemplate, secondTemplate), isTrue);
    },
  );

  test('override resolution mutates only the fresh matched source', () {
    final SourceProvider provider = SourceProvider();
    final AppSource githubTemplate = provider.getSourceTemplate(
      'https://github.com/example/app',
    );
    final AppSource overriddenSource = provider.getSource(
      'https://git.example.com/example/app',
      overrideSource: githubTemplate.sourceIdentifier,
    );

    expect(overriddenSource, isA<GitHub>());
    expect(overriddenSource.hosts, <String>['git.example.com']);
    expect(overriddenSource.hostChanged, isTrue);
    expect(githubTemplate.hosts, contains('github.com'));
  });

  test('same-host GitHub override still normalizes repository URLs', () {
    final SourceProvider provider = SourceProvider();
    final AppSource githubTemplate = provider.getSourceTemplate(
      'https://github.com/example/app',
    );
    final AppSource overriddenSource = provider.getSource(
      'https://github.com/example/app/releases/',
      overrideSource: githubTemplate.sourceIdentifier,
    );

    expect(overriddenSource, isA<GitHub>());
    expect(overriddenSource.hostChanged, isTrue);
    expect(overriddenSource.hostIdenticalDespiteAnyChange, isTrue);
    expect(
      overriddenSource.standardizeUrl(
        'https://github.com/example/app/releases/',
      ),
      'https://github.com/example/app',
    );
  });

  test('GitHub prerelease and latest switches turn each other off', () {
    final List<GeneratedFormSwitch> switches = GitHub()
        .additionalSourceAppSpecificSettingFormItems
        .expand((List<GeneratedFormItem> row) => row)
        .whereType<GeneratedFormSwitch>()
        .toList();
    final GeneratedFormSwitch includePrereleases = switches.firstWhere(
      (GeneratedFormSwitch item) => item.key == 'includePrereleases',
    );
    final GeneratedFormSwitch verifyLatestTag = switches.firstWhere(
      (GeneratedFormSwitch item) => item.key == 'verifyLatestTag',
    );

    expect(includePrereleases.turnsOffKeys, contains('verifyLatestTag'));
    expect(verifyLatestTag.turnsOffKeys, contains('includePrereleases'));
  });

  test(
    'GitHub prerelease selection overrides legacy verify-latest state',
    () async {
      final _StubGitHub source = _StubGitHub();
      final APKDetails details = await source.getLatestAPKDetails(
        'https://github.com/example/app',
        <String, dynamic>{
          'includePrereleases': true,
          'verifyLatestTag': true,
          'sortMethodChoice': 'date',
        },
      );

      expect(source.latestEndpointRequested, false);
      expect(details.version, '1.1-Preview-2');
    },
  );

  test('GitHub and Codeberg downloads retry 401 without the token', () {
    final Map<String, String> headers = <String, String>{
      HttpHeaders.authorizationHeader: 'Bearer invalid-token',
      HttpHeaders.acceptHeader: 'application/octet-stream',
    };
    final ObtainiumError unauthorizedError = ObtainiumError(
      'Unauthorized',
      code: 'HTTP_ERROR',
      data: <String, dynamic>{'statusCode': HttpStatus.unauthorized},
    );

    expect(
      shouldRetryGitHubDownloadWithoutAuthorization(
        source: GitHub(),
        headers: headers,
        error: unauthorizedError,
      ),
      isTrue,
    );
    expect(
      shouldRetryGitHubDownloadWithoutAuthorization(
        source: GitHub(),
        headers: headers,
        error: ObtainiumError(
          'Forbidden',
          code: 'HTTP_ERROR',
          data: <String, dynamic>{'statusCode': HttpStatus.forbidden},
        ),
      ),
      isFalse,
    );
    // Codeberg's requests go through the GitHub source's code (D15).
    expect(
      shouldRetryGitHubDownloadWithoutAuthorization(
        source: Codeberg(),
        headers: headers,
        error: unauthorizedError,
      ),
      isTrue,
    );
    expect(
      shouldRetryGitHubDownloadWithoutAuthorization(
        source: _StubSource(),
        headers: headers,
        error: unauthorizedError,
      ),
      isFalse,
    );
  });

  // Settings sections start collapsed on every cold start now, so the flags
  // the page used to persist are dead; startup removes them.
  test('startup removes the old per-section expanded flags', () async {
    SharedPreferences.setMockInitialValues({
      'settingsSection_updates': false,
      'settingsSection_themes': true,
      'updateInterval': 1440,
    });
    final SettingsProvider settings = SettingsProvider();
    await settings.initializeSettings();
    expect(
      settings.prefs!.getKeys().where(
        (String key) => key.startsWith(obtainXSettingsSectionPrefix),
      ),
      isEmpty,
    );
    expect(settings.prefs!.getInt('updateInterval'), 1440);
  });

  test('a settings import reaches the global filter and haptics', () async {
    final SettingsProvider settings = SettingsProvider();
    await settings.initializeSettings();
    addTearDown(() {
      settings.globalApkFilterRegEx = null;
      settings.tactileFeedbackEnabled = true;
    });
    // As an import or a restore does: prefs written directly, then the
    // provider, already initialized, initialized again.
    await settings.prefs!.setString('globalApkFilterRegEx', 'arm64');
    await settings.prefs!.setBool('tactileFeedbackEnabled', false);
    await settings.initializeSettings();
    expect(activeGlobalApkFilterRegEx, 'arm64');

    final List<MethodCall> haptics = [];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (
      MethodCall call,
    ) async {
      if (call.method == 'HapticFeedback.vibrate') haptics.add(call);
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    hapticSelection();
    await Future<void>.delayed(Duration.zero);
    expect(haptics, isEmpty);
    // The same call does reach the platform with haptics on.
    settings.tactileFeedbackEnabled = true;
    hapticSelection();
    await Future<void>.delayed(Duration.zero);
    expect(haptics, hasLength(1));
  });

  test('a settings import reaches the category and folder caches', () async {
    final SettingsProvider settings = SettingsProvider();
    await settings.initializeSettings();
    await settings.prefs!.setString('categories', '{"Old":4294901760}');
    await settings.prefs!.setString(
      'folderView_f1',
      jsonEncode({'pinUpdates': false}),
    );
    await settings.initializeSettings();
    // Read once, so both answers are held in memory.
    expect(settings.categories, {'Old': 4294901760});
    expect(settings.folderPinUpdates('f1'), isFalse);

    // As an import does: prefs written directly, then initialized again.
    await settings.prefs!.setString('categories', '{"New":4278190335}');
    await settings.prefs!.setString(
      'folderView_f1',
      jsonEncode({'pinUpdates': true}),
    );
    await settings.initializeSettings();
    expect(settings.categories, {'New': 4278190335});
    expect(settings.folderPinUpdates('f1'), isTrue);
  });

  test('a Codeberg token goes only to its own host', () async {
    final Codeberg codeberg = Codeberg();
    const Map<String, dynamic> settings = <String, dynamic>{
      Codeberg.tokenKey: 'forgejo-token',
    };
    final Map<String, String>? own = await codeberg.getRequestHeaders(
      settings,
      'https://codeberg.org/owner/repo/releases/download/v1/app.apk',
      forAPKDownload: true,
    );
    expect(own?[HttpHeaders.authorizationHeader], 'Bearer forgejo-token');
    // A release asset can link to another host, which must not receive it.
    final Map<String, String>? other = await codeberg.getRequestHeaders(
      settings,
      'https://cdn.example.org/app.apk',
      forAPKDownload: true,
    );
    expect(other?[HttpHeaders.authorizationHeader], isNull);
    expect(other?[HttpHeaders.acceptHeader], 'application/octet-stream');
  });

  test('a network failure a source wrapped is not persistent (D10)', () {
    Object wrapped(Object error) {
      try {
        rethrowOrWrapError(error);
      } catch (e) {
        return e;
      }
    }

    // Most sources wrap whatever they catch as an unexpected ObtainiumError.
    final Object offline = wrapped(const SocketException('Failed host lookup'));
    expect(offline, isA<ObtainiumError>());
    expect(checkFailureIsPersistent(offline), isFalse);
    expect(
      checkFailureIsPersistent(wrapped(TimeoutException('slow'))),
      isFalse,
    );
    // A source's own bug is still persistent, wrapped or not.
    expect(checkFailureIsPersistent(wrapped(StateError('bug'))), isTrue);
  });

  // ── Size cache key invalidation ─────────────────────────────────────
  // The contract: the size persisted onto an App is keyed implicitly by
  // (appId, latestVersion). When a refresh returns the same version,
  // any size already on the App should survive (nothing better is
  // available for APKMirror until the AppPage's lazy resolver runs).
  // When the version changes, the stale size MUST be cleared so the
  // next AppPage open re-resolves.

  test('apkSizeBytes is preserved when source version is unchanged', () async {
    final source = _StubAPKMirror(version: '2.0', apkSizeFromSource: null);
    final currentApp = _buildCurrentApp(
      latestVersion: '2.0',
      apkSizeBytes: 12345678,
    );
    final newApp = await SourceProvider().getApp(
      source,
      'https://www.apkmirror.com/apk/example/example',
      {'trackOnly': true, 'appId': 'com.example.app'},
      currentApp: currentApp,
    );
    expect(newApp.apkSizeBytes, 12345678);
    expect(newApp.latestVersion, '2.0');
  });

  test(
    'apkSizeBytes is cleared when source reports a different version',
    () async {
      final source = _StubAPKMirror(version: '3.0', apkSizeFromSource: null);
      final currentApp = _buildCurrentApp(
        latestVersion: '2.0',
        apkSizeBytes: 12345678,
      );
      final newApp = await SourceProvider().getApp(
        source,
        'https://www.apkmirror.com/apk/example/example',
        {'trackOnly': true, 'appId': 'com.example.app'},
        currentApp: currentApp,
      );
      expect(newApp.apkSizeBytes, isNull);
      expect(newApp.latestVersion, '3.0');
    },
  );

  test('apkSizeBytes from source wins over the cached value', () async {
    final source = _StubAPKMirror(version: '3.0', apkSizeFromSource: 99999999);
    final currentApp = _buildCurrentApp(
      latestVersion: '2.0',
      apkSizeBytes: 12345678,
    );
    final newApp = await SourceProvider().getApp(
      source,
      'https://www.apkmirror.com/apk/example/example',
      {'trackOnly': true, 'appId': 'com.example.app'},
      currentApp: currentApp,
    );
    expect(newApp.apkSizeBytes, 99999999);
  });

  test(
    'preferred APK index is clamped after filtering shrinks assets',
    () async {
      const List<MapEntry<String, String>> originalApkUrls = [
        MapEntry('first.apk', 'https://example.com/first.apk'),
        MapEntry('second.apk', 'https://example.com/second.apk'),
        MapEntry('third.apk', 'https://example.com/third.apk'),
        MapEntry('fourth.apk', 'https://example.com/fourth.apk'),
        MapEntry('last.apk', 'https://example.com/last.apk'),
      ];
      const App currentApp = App(
        id: 'org.example.app',
        url: 'https://example.com/app',
        author: 'Example Author',
        name: 'Example App',
        latestVersion: '1.0',
        apkUrls: originalApkUrls,
        preferredApkIndex: 4,
        additionalSettings: <String, dynamic>{},
      );

      final App refreshedApp = await SourceProvider().getApp(
        _StubSource(apkUrls: originalApkUrls),
        currentApp.url,
        <String, dynamic>{'apkFilterRegEx': r'^first\.apk$'},
        currentApp: currentApp,
      );

      expect(refreshedApp.apkUrls, hasLength(1));
      expect(refreshedApp.apkUrls.single.key, 'first.apk');
      expect(refreshedApp.preferredApkIndex, 0);
    },
  );

  // 376672ad (HTML display names) and D22 (#353): sources whose APK names
  // aren't file names, like HTML, match the filter against the URL too.
  test('HTML-style sources also match the download URL', () async {
    const MapEntry<String, String> ironFoxApk = MapEntry(
      'IronFox-153.0.1.apk',
      'https://example.com/arm64-v8a/ironfox-153.0.1-arm64-v8a.apk',
    );

    final App app = await SourceProvider().getApp(
      _StubSource(apkUrls: const [ironFoxApk])..apkFilterMatchesLinkUrl = true,
      'https://example.com/releases',
      <String, dynamic>{'apkFilterRegEx': 'arm64-v8a'},
    );

    expect(app.apkUrls, const [ironFoxApk]);
  });

  test(
    'apkSizeBytes is null on first add when source returns no size',
    () async {
      final source = _StubAPKMirror(version: '1.0', apkSizeFromSource: null);
      final newApp = await SourceProvider().getApp(
        source,
        'https://www.apkmirror.com/apk/example/example',
        {'trackOnly': true, 'appId': 'com.example.app'},
        // No currentApp — simulating first-time add.
      );
      expect(newApp.apkSizeBytes, isNull);
    },
  );

  test(
    'F-Droid repo parser keeps latest release when enforcement is on',
    () async {
      final details = await FDroidRepo.apkDetailsFromIndexXmlResponse(
        _fdroidRepoResponse('''
<fdroid><repo name="IzzyOnDroid"/><application id="org.example.app">
  <name>Example App</name>
  <marketvercode>3</marketvercode>
  <package>
    <version>3.0</version>
    <versioncode>3</versioncode>
    <apkname>org.example.app_3.apk</apkname>
    <hash type="sha256">hash3</hash>
  </package>
  <package>
    <version>2.0</version>
    <versioncode>2</versioncode>
    <apkname>org.example.app_2.apk</apkname>
    <hash type="sha256">hash2</hash>
  </package>
</application></fdroid>
'''),
        'org.example.app',
        <String, dynamic>{'enforceReproducibleBuilds': true},
        'IzzyOnDroid',
        isReproducibleRelease:
            (String appId, int versionCode, String? apkSha256) async {
              return appId == 'org.example.app' &&
                  versionCode == 2 &&
                  apkSha256 == 'hash2';
            },
      );

      expect(details.version, '3.0');
      expect(details.names.name, 'Example App');
      expect(details.isReproducible, isFalse);
      expect(
        details.reproducibleStatus,
        reproducibleBuildStatusNotReproducible,
      );
      expect(
        details.apkUrls.single.value,
        'https://apt.izzysoft.de/fdroid/repo/org.example.app_3.apk',
      );
    },
  );

  test(
    'F-Droid repo parser keeps latest release when enforcement is off',
    () async {
      final details = await FDroidRepo.apkDetailsFromIndexXmlResponse(
        _fdroidRepoResponse('''
<fdroid><repo name="IzzyOnDroid"/><application id="org.example.app">
  <name>Example App</name>
  <marketvercode>3</marketvercode>
  <package>
    <version>3.0</version>
    <versioncode>3</versioncode>
    <apkname>org.example.app_3.apk</apkname>
    <hash type="sha256">hash3</hash>
  </package>
  <package>
    <version>2.0</version>
    <versioncode>2</versioncode>
    <apkname>org.example.app_2.apk</apkname>
    <hash type="sha256">hash2</hash>
  </package>
</application></fdroid>
'''),
        'org.example.app',
        <String, dynamic>{},
        'IzzyOnDroid',
        isReproducibleRelease:
            (String appId, int versionCode, String? apkSha256) async {
              return appId == 'org.example.app' &&
                  versionCode == 2 &&
                  apkSha256 == 'hash2';
            },
      );

      expect(details.version, '3.0');
      expect(details.isReproducible, isFalse);
      expect(
        details.reproducibleStatus,
        reproducibleBuildStatusNotReproducible,
      );
    },
  );

  test(
    'F-Droid repo parser marks missing reproducible metadata as no data',
    () async {
      final details = await FDroidRepo.apkDetailsFromIndexXmlResponse(
        _fdroidRepoResponse('''
<fdroid><repo name="IzzyOnDroid"/><application id="org.example.app">
  <name>Example App</name>
  <marketvercode>3</marketvercode>
  <package>
    <version>3.0</version>
    <versioncode>3</versioncode>
    <apkname>org.example.app_3.apk</apkname>
    <hash type="sha256">hash3</hash>
  </package>
</application></fdroid>
'''),
        'org.example.app',
        <String, dynamic>{},
        'IzzyOnDroid',
      );

      expect(details.version, '3.0');
      expect(details.isReproducible, isNull);
      expect(details.reproducibleStatus, reproducibleBuildStatusNoData);
    },
  );

  test(
    'F-Droid repo parser does not treat an empty binaries element as verified',
    () async {
      final details = await FDroidRepo.apkDetailsFromIndexXmlResponse(
        _fdroidRepoResponse('''
<fdroid><repo name="Example Repo"/><application id="org.example.app">
  <name>Example App</name>
  <marketvercode>3</marketvercode>
  <package>
    <version>3.0</version>
    <versioncode>3</versioncode>
    <apkname>org.example.app_3.apk</apkname>
    <binaries>   </binaries>
  </package>
</application></fdroid>
'''),
        'org.example.app',
        <String, dynamic>{},
        'Example Repo',
      );

      expect(details.reproducibleStatus, reproducibleBuildStatusNoData);
    },
  );

  test(
    'F-Droid repo index-v2 selects like index.xml and fills the same fields',
    () async {
      final index = await parseRepositoryIndexV2(
        Response(
          jsonEncode(_fdroidRepoV2Index()),
          200,
          request: Request(
            'GET',
            Uri.parse('https://repo.example/repo/index-v2.json'),
          ),
        ),
      );
      expect(index, isNotNull);

      // The suggested version is the newest one with a stable build. Every
      // build of it counts (even Beta-marked 22), then device ABIs narrow it.
      final details = await FDroidRepo.apkDetailsFromIndexV2(
        index!,
        'org.example.app',
        <String, dynamic>{},
        'fallback',
      );
      expect(details.version, '2.0');
      expect(details.apkUrls.map((apk) => apk.value), [
        'https://repo.example/repo/org.example.app_21.apk',
      ]);
      expect(details.versionCode, 21);
      expect(details.versionCodesByAsset, {'org.example.app_21.apk': 21});
      expect(details.names.author, 'Example Dev');
      expect(details.names.name, 'Example App');
      expect(
        details.iconUrl,
        'https://repo.example/repo/org.example.app/en-US/icon.png',
      );
      expect(details.changeLog, 'https://example.org/changes');
      expect(details.apkSizeBytes, 210);
      expect(
        details.releaseDate,
        DateTime.fromMillisecondsSinceEpoch(1767225600021),
      );
      expect(details.reproducibleStatus, reproducibleBuildStatusNoData);
      expect(details.isReproducible, isNull);

      final highest = await FDroidRepo.apkDetailsFromIndexV2(
        index,
        'Example App',
        <String, dynamic>{'pickHighestVersionCode': true},
        'fallback',
      );
      expect(
        highest.apkUrls.single.value,
        'https://repo.example/repo/org.example.app_21.apk',
      );

      final newest = await FDroidRepo.apkDetailsFromIndexV2(
        index,
        'org.example.app',
        <String, dynamic>{'trySelectingSuggestedVersionCode': false},
        'fallback',
      );
      expect(newest.version, '3.0');
      expect(newest.versionCode, 30);
    },
  );

  test('F-Droid repo reads index-v2.json only when no index.xml answers, once per refresh', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final requests = <String>[];
      final index = _fdroidRepoV2Index();
      (index['packages'] as Map<String, dynamic>)['org.example.other'] = {
        'metadata': {
          'name': {'en-US': 'Other App'},
        },
        'versions': {
          'hash5': _fdroidRepoV2Release(5, '0.5', appId: 'org.example.other'),
        },
      };
      server.listen((request) async {
        requests.add(request.uri.path);
        if (request.uri.path == '/repo/index-v2.json') {
          request.response.headers.contentType = ContentType.json;
          request.response.write(jsonEncode(index));
        } else {
          request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });
      final repoUrl = 'http://127.0.0.1:${server.port}';
      await SourceRequestSession.run(() async {
        final first = await FDroidRepo().getLatestAPKDetails(repoUrl, {
          'appIdOrName': 'org.example.app',
        });
        final second = await FDroidRepo().getLatestAPKDetails(repoUrl, {
          'appIdOrName': 'org.example.other',
        });
        expect(first.version, '2.0');
        expect(second.version, '0.5');
        expect(
          second.apkUrls.single.value,
          '$repoUrl/repo/org.example.other_5.apk',
        );
      });
      // The session shares the missing URL shapes and the index itself.
      expect(requests, [
        '/index.xml',
        '/repo/index.xml',
        '/fdroid/repo/index.xml',
        '/index-v2.json',
        '/repo/index-v2.json',
      ]);
      final results = await FDroidRepo().search(
        '',
        querySettings: {'url': repoUrl},
      );
      expect(
        results.keys,
        unorderedEquals([
          '$repoUrl/repo?appId=org.example.app',
          '$repoUrl/repo?appId=org.example.other',
        ]),
      );
    }, _RealHttpOverrides());
  });

  test('an F-Droid repo URL pasted with its index file standardizes', () {
    final FDroidRepo source = FDroidRepo();
    expect(
      source.sourceSpecificStandardizeURL(
        'https://example.org/fdroid/repo/index.xml',
      ),
      'https://example.org/fdroid/repo',
    );
    expect(
      source.sourceSpecificStandardizeURL(
        'https://example.org/fdroid/repo/index-v2.json?appId=org.example.app',
      ),
      'https://example.org/fdroid/repo?appId=org.example.app',
    );
    expect(
      source.sourceSpecificStandardizeURL('https://example.org/fdroid/repo'),
      'https://example.org/fdroid/repo',
    );
  });

  test(
    'F-Droid repo source uses shared parser for valid releases and metadata',
    () async {
      final details =
          await _StubFDroidRepo('''
<fdroid><repo name="Example Repo"/><application id="org.example.app">
  <name>Example App</name>
  <icon>example.png</icon>
  <marketvercode>3</marketvercode>
  <package>
    <version>4.0</version>
    <versioncode>4</versioncode>
  </package>
  <package>
    <version>3.0</version>
    <versioncode>3</versioncode>
    <apkname>org.example.app_3.apk</apkname>
    <size>12345</size>
    <binaries>org.example.app_3.apk</binaries>
  </package>
</application></fdroid>
''').getLatestAPKDetails('https://repo.example/fdroid/repo', <String, dynamic>{
            'appIdOrName': 'org.example.app',
          });

      expect(details.version, '3.0');
      expect(details.names.name, 'Example App');
      expect(details.apkSizeBytes, 12345);
      expect(
        details.iconUrl,
        'https://repo.example/fdroid/repo/icons/example.png',
      );
      expect(details.reproducibleStatus, reproducibleBuildStatusVerified);
      expect(
        details.apkUrls.single.value,
        'https://repo.example/fdroid/repo/org.example.app_3.apk',
      );
    },
  );

  test('IzzyOnDroid uses app page metadata as icon fallback', () async {
    final details = await _StubIzzyOnDroid().getLatestAPKDetails(
      'https://apt.izzysoft.de/fdroid/index/apk/org.example.app',
      <String, dynamic>{'appIdOrName': 'org.example.app'},
    );

    expect(details.names.name, 'Example App');
    expect(
      details.iconUrl,
      'https://apt.izzysoft.de/fdroid/repo/org.example.app/en-US/icon.png',
    );
    expect(details.reproducibleStatus, reproducibleBuildStatusNoData);
  });

  test('GitHub verifies release asset attestation from digest', () async {
    final attestationStatus = await _StubGitHub()
        .getAttestationStatusForSha256Digest(
          'https://github.com/example/app',
          'sha256:abc123',
          <String, dynamic>{},
        );

    expect(attestationStatus, githubAttestationStatusVerified);
  });

  test(
    'GitHub marks missing release asset attestation as unsupported',
    () async {
      final attestationStatus = await _StubGitHub()
          .getAttestationStatusForSha256Digest(
            'https://github.com/example/app',
            'sha256:empty123',
            <String, dynamic>{},
          );

      expect(attestationStatus, githubAttestationStatusUnsupported);
    },
  );

  test('GitHub marks attestation API failures as error', () async {
    final attestationStatus = await _StubGitHub()
        .getAttestationStatusForSha256Digest(
          'https://github.com/example/app',
          'sha256:error123',
          <String, dynamic>{},
        );

    expect(attestationStatus, githubAttestationStatusError);
  });

  test(
    'F-Droid API parser uses localized response name when available',
    () async {
      final details = await FDroid().getAPKUrlsFromFDroidPackagesAPIResponse(
        Response(
          jsonEncode({
            'packageName': 'org.example.app',
            'name': {'en-US': 'Readable F-Droid Name'},
            'packages': [
              {'versionName': '1.0', 'versionCode': 1},
            ],
          }),
          200,
        ),
        'http://127.0.0.1:9/repo/org.example.app',
        'https://example.com/packages/org.example.app',
        'F-Droid',
      );

      expect(details.names.name, 'Readable F-Droid Name');
      expect(details.version, '1.0');
      expect(details.isReproducible, isNull);
      expect(details.reproducibleStatus, reproducibleBuildStatusNoData);
    },
  );

  test('App JSON preserves the reproducible verification version code', () {
    final original = _previousUniversalInstaller(
      reproducibleStatus: reproducibleBuildStatusVerified,
    );

    final restored = App.fromJson(original.toJson());

    expect(restored.latestReproducibleStatus, reproducibleBuildStatusVerified);
    expect(restored.latestReproducibleVersionCode, 31);
  });

  test(
    'F-Droid maps a matching successful version report to verified',
    () async {
      final source = _StubFDroidVerification(<Response>[
        _fdroidVerificationResponse(verified: true),
      ]);

      final status = await source.getReproducibleBuildStatus(
        'app.pwhs.universalinstaller',
        31,
        <String, dynamic>{},
      );

      expect(status, reproducibleBuildStatusVerified);
    },
  );

  test('F-Droid maps a matching failed version report to mismatched', () async {
    final source = _StubFDroidVerification(<Response>[
      _fdroidVerificationResponse(verified: false),
    ]);

    final status = await source.getReproducibleBuildStatus(
      'app.pwhs.universalinstaller',
      31,
      <String, dynamic>{},
    );

    expect(status, reproducibleBuildStatusNotReproducible);
  });

  test('F-Droid maps a missing version report to no data', () async {
    final source = _StubFDroidVerification(<Response>[Response('', 404)]);

    final status = await source.getReproducibleBuildStatus(
      'app.pwhs.universalinstaller',
      31,
      <String, dynamic>{},
    );

    expect(status, reproducibleBuildStatusNoData);
  });

  test('F-Droid maps an invalid version report to check error', () async {
    final source = _StubFDroidVerification(<Response>[
      Response('{"unexpected":true}', 200),
    ]);

    final status = await source.getReproducibleBuildStatus(
      'app.pwhs.universalinstaller',
      31,
      <String, dynamic>{},
    );

    expect(status, reproducibleBuildStatusError);
  });

  test('F-Droid maps a verification server failure to check error', () async {
    final source = _StubFDroidVerification(<Response>[Response('', 500)]);

    final status = await source.getReproducibleBuildStatus(
      'app.pwhs.universalinstaller',
      31,
      <String, dynamic>{},
    );

    expect(status, reproducibleBuildStatusError);
  });

  test(
    'F-Droid rechecks no data and observes a delayed verified report',
    () async {
      final source = _StubFDroidVerification(<Response>[
        Response('', 404),
        _fdroidVerificationResponse(verified: true),
      ]);
      source.previouslyCheckedApp = _previousUniversalInstaller(
        reproducibleStatus: reproducibleBuildStatusNoData,
      );

      final firstDetails = await source.getLatestAPKDetails(
        'https://f-droid.org/packages/app.pwhs.universalinstaller',
        <String, dynamic>{'trySelectingSuggestedVersionCode': true},
      );
      final secondDetails = await source.getLatestAPKDetails(
        'https://f-droid.org/packages/app.pwhs.universalinstaller',
        <String, dynamic>{'trySelectingSuggestedVersionCode': true},
      );

      expect(firstDetails.versionCode, 31);
      expect(firstDetails.reproducibleStatus, reproducibleBuildStatusNoData);
      expect(secondDetails.reproducibleStatus, reproducibleBuildStatusVerified);
      expect(source.verificationRequestCount, 2);
    },
  );

  test(
    'F-Droid rechecks legacy verified state without a version code',
    () async {
      final source = _StubFDroidVerification(<Response>[
        _fdroidVerificationResponse(verified: false),
      ]);
      source.previouslyCheckedApp = _previousUniversalInstaller(
        reproducibleStatus: reproducibleBuildStatusVerified,
      ).copyWith(latestReproducibleVersionCode: null);

      final details = await source.getLatestAPKDetails(
        'https://f-droid.org/packages/app.pwhs.universalinstaller',
        <String, dynamic>{'trySelectingSuggestedVersionCode': true},
      );

      expect(
        details.reproducibleStatus,
        reproducibleBuildStatusNotReproducible,
      );
      expect(source.verificationRequestCount, 1);
    },
  );

  test('F-Droid reuses an exact cached verified version report', () async {
    final source = _StubFDroidVerification(<Response>[
      _fdroidVerificationResponse(verified: true),
    ]);
    source.previouslyCheckedApp = _previousUniversalInstaller(
      reproducibleStatus: reproducibleBuildStatusVerified,
    );

    final details = await source.getLatestAPKDetails(
      'https://f-droid.org/packages/app.pwhs.universalinstaller',
      <String, dynamic>{'trySelectingSuggestedVersionCode': true},
    );

    expect(details.reproducibleStatus, reproducibleBuildStatusVerified);
    expect(source.verificationRequestCount, 0);
  });

  test('F-Droid API parser falls back to package page title', () async {
    final details =
        await _StubFDroid(
          '<html><head><title>NewPipe | F-Droid - Free and Open Source Android App Repository</title></head></html>',
        ).getAPKUrlsFromFDroidPackagesAPIResponse(
          Response(
            jsonEncode({
              'packageName': 'org.schabi.newpipe',
              'packages': [
                {'versionName': '0.28.8', 'versionCode': 1013},
              ],
            }),
            200,
          ),
          'http://127.0.0.1:9/repo/org.schabi.newpipe',
          'https://f-droid.org/packages/org.schabi.newpipe',
          'F-Droid',
        );

    expect(details.names.name, 'NewPipe');
  });

  test(
    'F-Droid overridden canonical host still falls back to package page title',
    () async {
      final details =
          await _StubFDroid(
            '<html><head><title>NewPipe | F-Droid - Free and Open Source Android App Repository</title></head></html>',
            hostChanged: true,
            hostIdenticalDespiteAnyChange: true,
          ).getAPKUrlsFromFDroidPackagesAPIResponse(
            Response(
              jsonEncode({
                'packageName': 'org.schabi.newpipe',
                'packages': [
                  {'versionName': '0.28.8', 'versionCode': 1013},
                ],
              }),
              200,
            ),
            'http://127.0.0.1:9/repo/org.schabi.newpipe',
            'https://f-droid.org/packages/org.schabi.newpipe',
            'F-Droid',
          );

      expect(details.names.name, 'NewPipe');
    },
  );

  test(
    'F-Droid prefers the device ABI over the suggested version code',
    () async {
      final details = await _CountingFDroid(_rethinkAbiPageHtml)
          .getAPKUrlsFromFDroidPackagesAPIResponse(
            _rethinkPackagesResponse(),
            'https://f-droid.org/repo/com.celzero.bravedns',
            'https://f-droid.org/packages/com.celzero.bravedns',
            'F-Droid',
            additionalSettings: <String, dynamic>{
              'trySelectingSuggestedVersionCode': true,
            },
          );

      expect(details.apkUrls, hasLength(1));
      expect(
        details.apkUrls.single.value,
        'https://f-droid.org/repo/com.celzero.bravedns_693.apk',
      );
      expect(details.versionCode, 693);
    },
  );

  test('F-Droid rechecks ABI when the version name is unchanged', () async {
    final source = _CountingFDroid(_rethinkAbiPageHtml);
    source.previouslyCheckedApp = const App(
      id: 'com.celzero.bravedns',
      url: 'https://f-droid.org/packages/com.celzero.bravedns',
      author: 'F-Droid',
      name: 'Rethink',
      latestVersion: 'v0.5.7',
      apkUrls: <MapEntry<String, String>>[
        MapEntry(
          'com.celzero.bravedns_699.apk',
          'https://f-droid.org/repo/com.celzero.bravedns_699.apk',
        ),
      ],
      preferredApkIndex: 0,
      additionalSettings: <String, dynamic>{
        'trySelectingSuggestedVersionCode': true,
      },
      rawLatestVersionFromSource: 'v0.5.7',
    );

    final details = await source.getAPKUrlsFromFDroidPackagesAPIResponse(
      _rethinkPackagesResponse(),
      'https://f-droid.org/repo/com.celzero.bravedns',
      'https://f-droid.org/packages/com.celzero.bravedns',
      'F-Droid',
      additionalSettings: <String, dynamic>{
        'trySelectingSuggestedVersionCode': true,
      },
    );

    expect(source.pageRequestCount, 1);
    expect(
      details.apkUrls.single.value,
      'https://f-droid.org/repo/com.celzero.bravedns_693.apk',
    );
  });

  test('F-Droid does not replace a saved APK with the suggested build when ABI data is missing', () async {
    final source = _CountingFDroid('', pageStatusCode: 404);
    source.previouslyCheckedApp = const App(
      id: 'com.celzero.bravedns',
      url: 'https://f-droid.org/packages/com.celzero.bravedns',
      author: 'F-Droid',
      name: 'Rethink',
      latestVersion: 'v0.5.7',
      apkUrls: <MapEntry<String, String>>[
        MapEntry(
          'com.celzero.bravedns_693.apk',
          'https://f-droid.org/repo/com.celzero.bravedns_693.apk',
        ),
      ],
      preferredApkIndex: 0,
      additionalSettings: <String, dynamic>{},
      rawLatestVersionFromSource: 'v0.5.7',
    );

    final details = await source.getAPKUrlsFromFDroidPackagesAPIResponse(
      _rethinkPackagesResponse(),
      'https://f-droid.org/repo/com.celzero.bravedns',
      'https://f-droid.org/packages/com.celzero.bravedns',
      'F-Droid',
      additionalSettings: <String, dynamic>{
        'trySelectingSuggestedVersionCode': true,
      },
    );

    expect(
      details.apkUrls.single.value,
      'https://f-droid.org/repo/com.celzero.bravedns_693.apk',
    );
  });

  test('F-Droid keeps every ABI choice when suggested selection has no architecture data', () async {
    final details = await _CountingFDroid('', pageStatusCode: 404)
        .getAPKUrlsFromFDroidPackagesAPIResponse(
          _rethinkPackagesResponse(),
          'https://f-droid.org/repo/com.celzero.bravedns',
          'https://f-droid.org/packages/com.celzero.bravedns',
          'F-Droid',
          additionalSettings: <String, dynamic>{
            'trySelectingSuggestedVersionCode': true,
          },
        );

    expect(
      details.apkUrls.map((apk) => apk.value),
      containsAll(<String>[
        'https://f-droid.org/repo/com.celzero.bravedns_699.apk',
        'https://f-droid.org/repo/com.celzero.bravedns_693.apk',
        'https://f-droid.org/repo/com.celzero.bravedns_692.apk',
      ]),
    );
  });

  test('source name replaces stale package-id app name', () async {
    final newApp = await SourceProvider().getApp(
      _StubSource(),
      'https://example.com/app',
      <String, dynamic>{},
      currentApp: _buildCurrentNamedApp(name: 'org.example.app'),
    );

    expect(newApp.name, 'Readable Name');
  });

  test('source name replaces stale package-looking app name', () async {
    final newApp = await SourceProvider().getApp(
      _StubSource(),
      'https://example.com/app',
      <String, dynamic>{},
      currentApp: _buildCurrentTempIdNamedApp(name: 'org.example.app'),
    );

    expect(newApp.name, 'Readable Name');
  });

  test('package-id name override is ignored when source name is readable', () {
    final app = App(
      id: 'org.example.app',
      url: 'https://example.com/app',
      author: 'Example Author',
      name: 'Readable Name',
      installedVersion: null,
      latestVersion: '1.0',
      apkUrls: const <MapEntry<String, String>>[
        MapEntry('example.apk', 'https://example.com/example.apk'),
      ],
      preferredApkIndex: 0,
      additionalSettings: <String, dynamic>{'appName': 'org.example.app'},
      lastUpdateCheck: DateTime.now(),
      pinned: false,
    );

    expect(app.finalName, 'Readable Name');
  });

  test(
    'GitLab getLatestAPKDetails extracts changelog from release description',
    () async {
      final gitlab = _StubGitLab(
        jsonEncode([
          {
            'tag_name': '4.8.3',
            'name': 'Aurora Store 4.8.3',
            'description': '## Release 4.8.3\n- Fixed changelog issue',
            'released_at': '2026-07-27T00:00:00Z',
            'assets': {
              'links': [
                {
                  'name': 'app.apk',
                  'url': 'https://gitlab.com/AuroraOSS/AuroraStore/-/releases/4.8.3/downloads/app.apk',
                },
              ],
            },
          },
        ]),
      );

      final details = await gitlab.getLatestAPKDetails(
        'https://gitlab.com/AuroraOSS/AuroraStore',
        const <String, dynamic>{},
      );

      expect(details.changeLog, '## Release 4.8.3\n- Fixed changelog issue');
    },
  );

  group('HTML dynamic download filenames', () {
    test('prefers and decodes RFC 5987 Content-Disposition filenames', () {
      expect(
        extractDownloadFileNameFromContentDisposition(
          'attachment; filename="fallback.apk"; '
          "filename*=UTF-8''LazyMedia%20Deluxe-3.457.apk",
        ),
        'LazyMedia Deluxe-3.457.apk',
      );
    });

    test('sanitizes path components from response filenames', () {
      expect(
        extractDownloadFileNameFromContentDisposition(
          r'attachment; filename="..\..\unsafe:name.apk"',
        ),
        'unsafe_name.apk',
      );
    });

    test('uses Content-Disposition before the final redirected URL', () {
      expect(
        resolveHtmlAssetDisplayName(
          downloadUrl: 'https://example.com/index.php?id=1234',
          version: '3.457',
          appName: 'LazyMedia Deluxe',
          responseMetadata: DownloadResponseMetadata(
            finalUri: Uri.parse('https://cdn.example.com/redirected-name.apk'),
            headers: const {
              'content-disposition': 'attachment; filename="server-name.apk"',
            },
          ),
        ),
        'server-name.apk',
      );
    });

    test('uses a package filename from the final redirected URL', () {
      expect(
        resolveHtmlAssetDisplayName(
          downloadUrl: 'https://example.com/index.php?id=1234',
          version: '3.457',
          appName: 'LazyMedia Deluxe',
          responseMetadata: DownloadResponseMetadata(
            finalUri: Uri.parse(
              'https://cdn.example.com/LazyMedia-Deluxe-3.457.xapk',
            ),
            headers: const {},
          ),
        ),
        'LazyMedia-Deluxe-3.457.xapk',
      );
    });

    test('preserves a package filename from the original download URL', () {
      expect(
        resolveHtmlAssetDisplayName(
          downloadUrl:
              'https://example.com/releases/ironfox-153.0.1-universal.apk',
          version: '153.0.1',
          appName: 'IronFox',
        ),
        'ironfox-153.0.1-universal.apk',
      );
    });

    test('preserves a package filename from the link label', () {
      expect(
        resolveHtmlAssetDisplayName(
          downloadUrl: 'https://example.com/download?id=1234',
          version: '21.0',
          appName: 'Thunderbird',
          linkLabel: 'thunderbird-21.0.apk',
        ),
        'thunderbird-21.0.apk',
      );
    });

    test('falls back to the known app name and version', () {
      expect(
        resolveHtmlAssetDisplayName(
          downloadUrl: 'https://example.com/index.php?id=1234',
          version: '3.457',
          appName: 'LazyMedia Deluxe',
        ),
        'LazyMedia Deluxe-3.457.apk',
      );
    });
  });

  // GitHub Actions artifacts are auth-walled, so re-hosters like nightly.link
  // only ever serve `<artifact>.zip`. Scraping one used to drop every link on
  // the page.
  group('HTML zip assets', () {
    const String page = '''
<a href="https://nightly.link/owner/repo/workflows/android/main/app-release.zip">app-release.zip</a>
<a href="https://example.com/downloads/app-1.2.apk">app-1.2.apk</a>
<a href="https://example.com/downloads/source.tar.gz">source.tar.gz</a>
''';

    test('a zip link is skipped until the app opts in', () async {
      final List<MapEntry<String, String>> links = await grabLinksCommon(
        page,
        Uri.parse('https://example.com/'),
        <String, dynamic>{},
      );
      expect(links.map((MapEntry<String, String> link) => link.key), <String>[
        'https://example.com/downloads/app-1.2.apk',
      ]);
    });

    test('opting in keeps the zip alongside real APKs', () async {
      final List<MapEntry<String, String>> links = await grabLinksCommon(
        page,
        Uri.parse('https://example.com/'),
        <String, dynamic>{'includeZips': true},
      );
      expect(
        links.map((MapEntry<String, String> link) => link.key),
        unorderedEquals(<String>[
          'https://nightly.link/owner/repo/workflows/android/main/app-release.zip',
          'https://example.com/downloads/app-1.2.apk',
        ]),
      );
    });

    test('the HTML source offers both zip options', () {
      expect(
        HTML().combinedAppSpecificSettingFormItems
            .expand((List<GeneratedFormItem> row) => row)
            .map((GeneratedFormItem item) => item.key),
        containsAll(<String>['includeZips', 'zippedApkFilterRegEx']),
      );
    });
  });

  test(
    'getDefaultValuesFromFormItems inflates subform items with full defaults',
    () {
      final html = HTML();
      final defaults = getDefaultValuesFromFormItems(
        html.combinedAppSpecificSettingFormItems,
      );

      final requestHeaders = defaults['requestHeader'] as List?;
      expect(requestHeaders, isNotNull);
      expect(requestHeaders!.length, 1);
      final reqMap = requestHeaders.first as Map<String, dynamic>;
      expect(reqMap.containsKey('requestHeader'), true);
      expect(reqMap['requestHeader'], contains('Mozilla/5.0'));
    },
  );

  test('version-code mode stores the source version code as the latest version', () async {
    // The installed version in this mode is the device's versionCode, so the
    // latest version has to be a code too — otherwise the two are unorderable.
    final source = _StubSource(version: '4.8.3', versionCode: 48300);
    final app = await SourceProvider().getApp(
      source,
      'https://example.com/app',
      <String, dynamic>{
        'appId': 'org.example.app',
        'versionDetection': 'versionCode',
        'useVersionCodeAsOSVersion': true,
      },
    );

    expect(app.latestVersion, '48300');
    // The source's own string is still kept for the RegEx assist helpers.
    expect(app.rawLatestVersionFromSource, '4.8.3');
  });

  test(
    'version-code mode leaves the version string alone without a source code',
    () async {
      final source = _StubSource(version: '4.8.3');
      final app = await SourceProvider().getApp(
        source,
        'https://example.com/app',
        <String, dynamic>{
          'appId': 'org.example.app',
          'versionDetection': 'versionCode',
          'useVersionCodeAsOSVersion': true,
        },
      );

      expect(app.latestVersion, '4.8.3');
    },
  );

  test(
    'an explicit version-string source outranks version-code mode',
    () async {
      final source = _StubSource(version: '4.8.3', versionCode: 48300);
      final app = await SourceProvider().getApp(
        source,
        'https://example.com/app',
        <String, dynamic>{
          'appId': 'org.example.app',
          'versionDetection': 'versionCode',
          'useVersionCodeAsOSVersion': true,
          'versionStringSource': versionStringSourceReleaseTitle,
        },
      );

      expect(app.latestVersion, '4.8.3');
    },
  );

  test('a URL-list fetch looks up the package ID only when asked', () async {
    // Like GitHub: the URL carries no package ID, and finding it is optional.
    final source = _StubSource()..appIdInferIsOptional = true;
    Future<App> fetched({required bool inferAppIds}) =>
        SourceProvider().getAppByURLNaive(
          'https://example.com/app',
          sourceOverride: source,
          inferAppIds: inferAppIds,
        );

    expect((await fetched(inferAppIds: true)).id, 'org.example.app');
    // Without the lookup (GitHub stars, batch search), a temporary ID.
    expect(
      (await fetched(inferAppIds: false)).id,
      matches(RegExp(r'^[0-9a-f]{12}$')),
    );
    final List<dynamic> batch = await SourceProvider().getAppsByURLNaive([
      'https://example.com/app',
    ], sourceOverride: source);
    expect(
      (batch[0] as List<App>).single.id,
      matches(RegExp(r'^[0-9a-f]{12}$')),
    );
  });

  test(
    'a URL-list fetch includes prereleases when that is the default',
    () async {
      final source = _StubPrereleaseSource();
      Future<App> fetched({required bool includePrereleases}) =>
          SourceProvider().getAppByURLNaive(
            'https://example.com/app',
            sourceOverride: source,
            includePrereleases: includePrereleases,
          );

      expect(
        (await fetched(includePrereleases: true))
            .additionalSettings['includePrereleases'],
        true,
      );
      expect(
        (await fetched(includePrereleases: false))
            .additionalSettings['includePrereleases'],
        false,
      );
      // A source without the option doesn't gain it.
      final App plain = await SourceProvider().getAppByURLNaive(
        'https://example.com/app',
        sourceOverride: _StubSource(),
        includePrereleases: true,
      );
      expect(plain.additionalSettings.containsKey('includePrereleases'), false);
    },
  );

  test(
    'a URL-list fetch allows insecure HTTP when that is the default',
    () async {
      final source = _StubSource();
      Future<App> fetched({required bool allowInsecure}) =>
          SourceProvider().getAppByURLNaive(
            'https://example.com/app',
            sourceOverride: source,
            allowInsecure: allowInsecure,
          );

      expect(
        (await fetched(allowInsecure: true))
            .additionalSettings['allowInsecure'],
        true,
      );
      expect(
        (await fetched(allowInsecure: false))
            .additionalSettings['allowInsecure'],
        false,
      );
      // Batch adds (search, Stars imports) take the same default.
      final List<dynamic> batch = await SourceProvider().getAppsByURLNaive(
        ['https://example.com/app'],
        sourceOverride: source,
        allowInsecure: true,
      );
      expect(
        (batch[0] as List<App>).single.additionalSettings['allowInsecure'],
        true,
      );
    },
  );

  test('a batch add includes prereleases when that is the default', () async {
    // Batch search adds and GitHub Stars imports go through here.
    Future<App> added({required bool includePrereleases}) async {
      final List<dynamic> batch = await SourceProvider().getAppsByURLNaive(
        ['https://example.com/app'],
        sourceOverride: _StubPrereleaseSource(),
        includePrereleases: includePrereleases,
      );
      return (batch[0] as List<App>).single;
    }

    expect(
      (await added(includePrereleases: true))
          .additionalSettings['includePrereleases'],
      true,
    );
    expect(
      (await added(includePrereleases: false))
          .additionalSettings['includePrereleases'],
      false,
    );
  });

  test("a link's settings go over the defaults, its package ID over the "
      'lookup', () async {
    final App app = await SourceProvider().getAppByURLNaive(
      'https://example.com/app',
      sourceOverride: _StubPrereleaseSource(),
      inferAppIds: true,
      includePrereleases: true,
      settings: {
        'includePrereleases': false,
        'apkFilterRegEx': r'^example\.apk$',
        'appId': 'org.from.link',
      },
    );

    expect(app.id, 'org.from.link');
    expect(app.additionalSettings['includePrereleases'], false);
    expect(app.additionalSettings['apkFilterRegEx'], r'^example\.apk$');
  });

  test('a track-only source looks up the package ID only if it says '
      'so', () async {
    // Like APKMirror: every app is track-only, and the store page names the
    // package.
    Future<App> fetched({required bool evenWhenTrackOnly}) =>
        SourceProvider().getAppByURLNaive(
          'https://example.com/app',
          sourceOverride: _StubSource()
            ..enforceTrackOnly = true
            ..appIdInferIsOptional = true
            ..inferAppIdEvenWhenTrackOnly = evenWhenTrackOnly,
          inferAppIds: true,
        );

    expect((await fetched(evenWhenTrackOnly: true)).id, 'org.example.app');
    expect(
      (await fetched(evenWhenTrackOnly: false)).id,
      matches(RegExp(r'^[0-9a-f]{12}$')),
    );
  });

  test(
    'source codes follow the filtered and selected APK through reload',
    () async {
      final source = _StubSource(
        version: '4.8.3',
        apkUrls: const [
          MapEntry('arm.apk', 'https://example.com/arm.apk'),
          MapEntry('x86.apk', 'https://example.com/x86.apk'),
        ],
        versionCodesByAsset: {'arm.apk': 48301, 'x86.apk': 48302},
      );
      final app = await SourceProvider().getApp(
        source,
        'https://example.com/app',
        {
          'appId': 'org.example.app',
          'versionDetection': 'versionCode',
          'autoApkFilterByArch': false,
        },
      );
      expect(app.latestVersion, '48302');
      expect(selectedSourceVersionCode(app), 48302);
      final selected = normalizeSelectedSourceVersion(
        app.copyWith(preferredApkIndex: 0, installedVersion: '48301'),
      );
      expect(selected.latestVersion, '48301');
      expect(selectedSourceVersionCode(selected), 48301);
      expect(appIsUpToDateForFiltering(selected), true);
      final restored = App.fromJson(selected.toJson());
      expect(selectedSourceVersionCode(restored), 48301);
      expect(normalizeSelectedSourceVersion(restored), same(restored));
      final filtered = await SourceProvider().getApp(
        source,
        'https://example.com/app',
        {
          'appId': 'org.example.app',
          'versionDetection': 'versionCode',
          'autoApkFilterByArch': false,
          'apkFilterRegEx': 'arm',
        },
      );
      expect(filtered.latestVersion, '48301');
      expect(filtered.apkUrls.single.key, 'arm.apk');
      expect(selectedSourceVersionCode(filtered), 48301);
      expect(
        selectedSourceVersionCode(filtered.copyWith(latestVersion: '48303')),
        isNull,
      );
      expect(
        selectedSourceVersionCode(
          filtered.copyWith(url: 'https://different.com/app'),
        ),
        isNull,
      );
    },
  );

  test(
    'device code and selected source code outrank display-name differences',
    () async {
      final source = _StubSource(version: '4.8.3', versionCode: 48300);
      final app = await SourceProvider().getApp(
        source,
        'https://example.com/app',
        {'appId': 'org.example.app', 'versionDetection': 'auto'},
      );
      final installed = app.copyWith(
        installedVersion: 'store-specific name',
        additionalSettings: {
          ...app.additionalSettings,
          observedPackageIdKey: app.id,
          observedVersionNameKey: 'store-specific name',
          observedVersionCodeKey: 48300,
        },
      );
      expect(versionDecisionForApp(installed).reason, 'selectedApkCode');
      expect(appIsUpToDateForFiltering(installed), true);
      expect(
        appHasActionableUpdate(
          installed.copyWith(
            additionalSettings: {
              ...installed.additionalSettings,
              observedVersionCodeKey: 48200,
            },
          ),
        ),
        true,
      );
      final stale = installed.copyWith(
        installedVersion: 'different device observation',
      );
      expect(versionDecisionForApp(stale).relation, VersionRelation.unknown);
    },
  );

  test('per-app VirusTotal switch is offered in the advanced section', () {
    final List<List<GeneratedFormItem>> rows =
        GitHub().combinedAppSpecificSettingFormItems;
    final int advancedHeaderIndex = rows.indexWhere(
      (List<GeneratedFormItem> row) =>
          row.length == 1 && row.first.key == '__formSectionAdvanced',
    );
    final int scanIndex = rows.indexWhere(
      (List<GeneratedFormItem> row) => row.any(
        (GeneratedFormItem item) => item.key == enableVirusTotalScanKey,
      ),
    );

    expect(advancedHeaderIndex, greaterThanOrEqualTo(0));
    expect(scanIndex, greaterThan(advancedHeaderIndex));

    final GeneratedFormItem item = rows[scanIndex].firstWhere(
      (GeneratedFormItem item) => item.key == enableVirusTotalScanKey,
    );
    expect(item, isA<GeneratedFormSwitch>());
    // Enabled by default in the form: the pages disable it only when VirusTotal
    // scanning isn't usable, so a plain form build must leave it interactive.
    expect((item as GeneratedFormSwitch).disabled, false);
    // Same polarity as the global setting - on means "scan" - so it must default
    // to on, matching what an app that was never configured actually does.
    expect(item.value, true);
  });

  test('a saved app with no VirusTotal key is still scanned', () {
    // The switch defaults to on, so every read must pass defaultValue: true.
    // Apps saved before the key existed have no entry for it, and getBool's own
    // default (false) would read as "don't scan" - silently disabling scanning
    // for every pre-existing app on upgrade.
    expect(
      const TypedSettings(<String, dynamic>{})
          .getBool(enableVirusTotalScanKey, defaultValue: true),
      true,
    );
    expect(
      const TypedSettings(<String, dynamic>{enableVirusTotalScanKey: false})
          .getBool(enableVirusTotalScanKey, defaultValue: true),
      false,
    );
    // Backups round-trip additionalSettings through JSON, where a bool can come
    // back as a string.
    expect(
      const TypedSettings(<String, dynamic>{enableVirusTotalScanKey: 'false'})
          .getBool(enableVirusTotalScanKey, defaultValue: true),
      false,
    );
  });
}

class _StubGitLab extends GitLab {
  _StubGitLab(this.responseJson);
  final String responseJson;

  @override
  Future<Response> sourceRequest(
    String url,
    Map<String, dynamic> additionalSettings, {
    bool followRedirects = true,
    Object? postBody,
  }) async {
    if (url.contains('/api/v4/projects/')) {
      if (!url.contains('/releases') && !url.contains('/tags')) {
        return Response(jsonEncode(<String, dynamic>{'id': 12345}), 200);
      }
      return Response(responseJson, 200);
    }
    return Response('', 404);
  }
}
