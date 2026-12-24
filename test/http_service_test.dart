// HttpService redirect, body and error handling.
//
// Upstream's version of this file targets its Cronet/package:http API
// (`HttpService(clientFactory:)`, `request()`), which ObtainX doesn't adopt
// (v1.7.4 sync, D1). These are the same scenarios against the fork's dart:io
// API on loopback servers. A cross-origin redirect here is a different port,
// which is a different origin. The HTTPS → HTTP refusal needs a TLS server,
// so it isn't covered here.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:obtainium/custom_errors.dart';
import 'package:obtainium/services/http_service.dart';

/// flutter_test replaces HttpClient with one that answers 400; the base
/// HttpOverrides creates real clients (the fork's tests do the same).
class _RealHttp extends HttpOverrides {}

/// Echoes what the server saw as JSON.
Future<void> _echo(HttpRequest request) async {
  final body = await utf8.decoder.bind(request).join();
  request.response.headers.contentType = ContentType.json;
  request.response.write(
    jsonEncode({
      'path': request.uri.path,
      'cookie': request.headers.value('cookie'),
      'x-api-key': request.headers.value('x-api-key'),
      'accept': request.headers.value('accept'),
      'content-type': request.headers.value('content-type'),
      'body': body,
    }),
  );
  await request.response.close();
}

Future<void> _redirect(
  HttpRequest request,
  String location, {
  List<String> cookies = const [],
}) async {
  request.response.statusCode = 302;
  request.response.headers.set('location', location);
  for (final cookie in cookies) {
    request.response.headers.add('set-cookie', cookie);
  }
  await request.response.close();
}

void main() {
  late HttpServer origin;
  late HttpServer other;

  String at(HttpServer server, String path) =>
      'http://127.0.0.1:${server.port}$path';

  setUpAll(() async {
    other = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    other.listen(_echo);
    origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    origin.listen((request) async {
      switch (request.uri.path) {
        case '/start':
          await _redirect(request, '/final', cookies: ['session=abc; Path=/']);
        case '/cross':
          await _redirect(
            request,
            at(other, '/final'),
            cookies: ['session=abc; Path=/'],
          );
        case '/badcookie':
          await _redirect(
            request,
            '/final',
            cookies: ['=x', 'session=abc; Path=/'],
          );
        case '/loop':
          await _redirect(request, '/loop');
        case '/cf-challenge':
          request.response.statusCode = 403;
          request.response.headers.set('cf-mitigated', 'challenge');
          await request.response.close();
        default:
          await _echo(request);
      }
    });
  });

  tearDownAll(() async {
    await origin.close(force: true);
    await other.close(force: true);
  });

  Future<http.Response> fetch(
    String method,
    String url, {
    Map<String, String>? headers,
    Object? postBody,
    bool followRedirects = true,
  }) => HttpOverrides.runWithHttpOverrides(() async {
    final service = HttpService();
    final streamed = await service.sourceRequestStreamResponse(
      method,
      url,
      headers,
      const {},
      followRedirects: followRedirects,
      postBody: postBody,
      certificatePinning: false,
    );
    return service.httpClientResponseStreamToFinalResponse(
      streamed.value.key,
      method,
      streamed.key.toString(),
      streamed.value.value,
    );
  }, _RealHttp());

  Map<String, dynamic> seen(http.Response response) =>
      jsonDecode(response.body) as Map<String, dynamic>;

  group('HttpService redirects', () {
    test('follows same-origin redirects and forwards cookies', () async {
      final response = await fetch(
        'GET',
        at(origin, '/start'),
        headers: {'X-Api-Key': 'secret', 'Accept': 'application/json'},
      );

      expect(response.statusCode, 200);
      expect(response.request?.url.path, '/final');
      final echo = seen(response);
      expect(echo['x-api-key'], 'secret');
      expect(echo['accept'], 'application/json');
      expect(echo['cookie'], 'session=abc');
    });

    test(
      'strips caller headers and cookies on cross-origin redirects',
      () async {
        final response = await fetch(
          'GET',
          at(origin, '/cross'),
          headers: {'X-Api-Key': 'secret', 'Accept': 'application/json'},
        );

        final echo = seen(response);
        expect(echo['x-api-key'], isNull);
        expect(echo['cookie'], isNull);
        expect(echo['accept'], 'application/json');
      },
    );

    test('skips a malformed Set-Cookie instead of failing', () async {
      final response = await fetch('GET', at(origin, '/badcookie'));

      expect(response.statusCode, 200);
      expect(seen(response)['cookie'], 'session=abc');
    });

    test('stops after the redirect limit', () async {
      await expectLater(
        fetch('GET', at(origin, '/loop')),
        throwsA(isA<ObtainiumError>()),
      );
    });

    test('returns the redirect response when redirects are disabled', () async {
      final response = await fetch(
        'GET',
        at(origin, '/start'),
        followRedirects: false,
      );

      expect(response.statusCode, 302);
      expect(response.headers['location'], '/final');
    });
  });

  test('encodes map bodies as JSON', () async {
    final response = await fetch(
      'POST',
      at(origin, '/body'),
      postBody: {'a': 1},
    );

    final echo = seen(response);
    expect(echo['content-type'], startsWith('application/json'));
    expect(jsonDecode(echo['body'] as String), {'a': 1});
  });

  test('sends String bodies as UTF-8', () async {
    final response = await fetch(
      'POST',
      at(origin, '/body'),
      postBody: 'naïve ✓ 日本',
    );

    expect(seen(response)['body'], 'naïve ✓ 日本');
  });

  group('HttpService error mapping', () {
    test('maps 404 to NoReleasesError', () {
      final error = HttpService().getHttpError(http.Response('', 404));
      expect(error, isA<NoReleasesError>());
    });

    test('maps 429 with Retry-After to RateLimitError', () {
      final error = HttpService().getHttpError(
        http.Response('', 429, headers: {'retry-after': '120'}),
      );
      expect(error, isA<RateLimitError>());
      expect((error as RateLimitError).remainingMinutes, 2);
    });

    // #344: itch.io answers 429 with no retry time, and that block doesn't
    // lift after 30 minutes. The message must not name a wait the host never
    // gave; background retries still pace themselves.
    test('a 429 without a retry time does not invent one', () {
      final error = HttpService().getHttpError(
        http.Response('<title>429 Too Many Requests</title>', 429),
      );
      expect(error, isA<RateLimitError>());
      final rateLimit = error as RateLimitError;
      expect(rateLimit.remainingMinutes, isNull);
      expect(
        rateLimit.retryWaitMinutes,
        RateLimitError.defaultRetryWaitMinutes,
      );
      expect(
        rateLimit.message,
        "Too many requests (rate limited) - the server didn't say when to try again",
      );
    });

    test('a plain 403 is a refusal, not a rate limit', () {
      final error = HttpService().getHttpError(http.Response('', 403));
      expect(error, isNot(isA<RateLimitError>()));
      expect(error.code, 'HTTP_ERROR');
      expect(error.data['statusCode'], 403);
    });

    test('a 403 that signals throttling is still a rate limit', () {
      final withRetryAfter = HttpService().getHttpError(
        http.Response('', 403, headers: {'retry-after': '600'}),
      );
      expect((withRetryAfter as RateLimitError).remainingMinutes, 10);
      final exhaustedQuota = HttpService().getHttpError(
        http.Response('', 403, headers: {'x-ratelimit-remaining': '0'}),
      );
      expect(exhaustedQuota, isA<RateLimitError>());
      expect((exhaustedQuota as RateLimitError).remainingMinutes, isNull);
      final saysRateLimit = HttpService().getHttpError(
        http.Response('API rate limit exceeded', 403),
      );
      expect(saysRateLimit, isA<RateLimitError>());
    });

    test(
      'a Cloudflare challenge (403/503 + cf-mitigated: challenge) maps to BotVerificationError',
      () {
        for (final statusCode in [403, 503]) {
          final errorWithHost = HttpService().getHttpError(
            http.Response(
              '',
              statusCode,
              headers: {'cf-mitigated': 'challenge'},
              request: http.Request(
                'GET',
                Uri.parse('https://dl.pgsharp.com/app.apk'),
              ),
            ),
          );
          expect(errorWithHost, isA<BotVerificationError>());
          expect(errorWithHost, isA<RateLimitError>());
          expect((errorWithHost as RateLimitError).remainingMinutes, isNull);
          expect(errorWithHost.data['sourceName'], 'dl.pgsharp.com');

          final errorWithoutRequest = HttpService().getHttpError(
            http.Response(
              '',
              statusCode,
              headers: {'cf-mitigated': 'challenge'},
            ),
          );
          expect(errorWithoutRequest, isA<BotVerificationError>());
          expect(errorWithoutRequest.data['sourceName'], 'Cloudflare');
        }
      },
    );

    test(
      'errorForFailedStreamResponse maps Cloudflare challenges to BotVerificationError',
      () async {
        await HttpOverrides.runWithHttpOverrides(() async {
          final service = HttpService();
          final streamed = await service.sourceRequestStreamResponse(
            'GET',
            at(origin, '/cf-challenge'),
            null,
            const {},
            certificatePinning: false,
          );
          try {
            final error = HttpService.errorForFailedStreamResponse(
              streamed.value.value,
              streamed.key,
              contextUrl: 'https://api.pgsharp.com/download',
            );
            expect(error, isA<BotVerificationError>());
            expect(error, isA<RateLimitError>());
            expect(error.data['sourceName'], '127.0.0.1');
            expect(error.url, 'https://api.pgsharp.com/download');
          } finally {
            streamed.value.key.close(force: true);
          }
        }, _RealHttp());
      },
    );

    test('maps other statuses to a generic HTTP error', () {
      final error = HttpService().getHttpError(http.Response('', 500));
      expect(error.code, 'HTTP_ERROR');
    });
  });

  group('rateLimitRetryMinutes', () {
    final DateTime now = DateTime.utc(2026, 11, 21, 12);
    final int nowSeconds = now.millisecondsSinceEpoch ~/ 1000;

    test('reads Retry-After in seconds, never under a minute', () {
      expect(rateLimitRetryMinutes({'retry-after': '120'}, now), 2);
      expect(rateLimitRetryMinutes({'retry-after': '61'}, now), 2);
      expect(rateLimitRetryMinutes({'retry-after': '0'}, now), 1);
    });

    test('reads Retry-After as an HTTP date', () {
      expect(
        rateLimitRetryMinutes({
          'retry-after': 'Sat, 21 Nov 2026 12:10:00 GMT',
        }, now),
        10,
      );
      // Already past: retry as soon as allowed.
      expect(
        rateLimitRetryMinutes({
          'retry-after': 'Sat, 21 Nov 2026 11:00:00 GMT',
        }, now),
        1,
      );
    });

    test('reads X-RateLimit-Reset as a Unix time or as seconds left', () {
      expect(
        rateLimitRetryMinutes({
          'x-ratelimit-reset': '${nowSeconds + 300}',
        }, now),
        5,
      );
      expect(rateLimitRetryMinutes({'x-ratelimit-reset': '300'}, now), 5);
    });

    test('prefers Retry-After over the reset time', () {
      expect(
        rateLimitRetryMinutes({
          'retry-after': '60',
          'x-ratelimit-reset': '${nowSeconds + 3600}',
        }, now),
        1,
      );
    });

    test('gives no time when the headers give none', () {
      expect(rateLimitRetryMinutes({}, now), isNull);
      expect(rateLimitRetryMinutes({'retry-after': 'soon'}, now), isNull);
    });

    test('getHttpError uses it', () {
      final error = HttpService().getHttpError(
        http.Response(
          '',
          429,
          headers: {'retry-after': 'Sat, 21 Nov 2099 12:00:00 GMT'},
        ),
      );
      expect((error as RateLimitError).remainingMinutes, 9999);
    });
  });

  test('pinning follows the setting when the caller passes nothing', () {
    final uri = Uri.parse('https://github.com/a/b');
    HttpService.setDefaultCertificatePinning(false);
    expect(HttpService.needsDedicatedClient(uri), isFalse);
    HttpService.setDefaultCertificatePinning(true);
    expect(HttpService.needsDedicatedClient(uri), isTrue);
    expect(
      HttpService.needsDedicatedClient(uri, certificatePinning: false),
      isFalse,
    );
    HttpService.setDefaultCertificatePinning(false);
  });

  group('HttpService user CA store', () {
    late Directory tempDir;
    late Uint8List samplePem;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('obtainx_user_ca_test_');
      samplePem = await File('assets/ca-certs/isrg-root-x1.crt').readAsBytes();
    });

    tearDown(() async {
      await HttpService.configureUserCaStore(
        enabled: false,
        cacheDirPath: tempDir.path,
      );
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('loads user CAs, caches them, and clears cleanly on disable', () async {
      await HttpService.configureUserCaStore(
        enabled: true,
        cacheDirPath: tempDir.path,
        loadUserCaPem: () async => samplePem,
      );
      final File cacheFile = File(
        '${tempDir.path}/${HttpService.userCaCacheFileName}',
      );
      expect(HttpService.defaultUseAndroidCertStore, isTrue);
      expect(HttpService.hasLoadedUserCaContext, isTrue);
      expect(cacheFile.existsSync(), isTrue);
      expect(await cacheFile.readAsBytes(), samplePem);

      await HttpService.configureUserCaStore(
        enabled: false,
        cacheDirPath: tempDir.path,
      );
      expect(HttpService.defaultUseAndroidCertStore, isFalse);
      expect(HttpService.hasLoadedUserCaContext, isFalse);
      expect(cacheFile.existsSync(), isFalse);
    });

    test('falls back to cached PEM when platform channel is unavailable', () async {
      final File cacheFile = File(
        '${tempDir.path}/${HttpService.userCaCacheFileName}',
      );
      await cacheFile.writeAsBytes(samplePem, flush: true);

      await HttpService.configureUserCaStore(
        enabled: true,
        cacheDirPath: tempDir.path,
        loadUserCaPem: () async => null,
      );
      expect(HttpService.defaultUseAndroidCertStore, isTrue);
      expect(HttpService.hasLoadedUserCaContext, isTrue);
    });

    test('handles empty store and malformed PEM gracefully', () async {
      final File cacheFile = File(
        '${tempDir.path}/${HttpService.userCaCacheFileName}',
      );
      await cacheFile.writeAsBytes(samplePem, flush: true);

      await HttpService.configureUserCaStore(
        enabled: true,
        cacheDirPath: tempDir.path,
        loadUserCaPem: () async => Uint8List(0),
      );
      expect(HttpService.hasLoadedUserCaContext, isFalse);
      expect(cacheFile.existsSync(), isFalse);

      await HttpService.configureUserCaStore(
        enabled: true,
        cacheDirPath: tempDir.path,
        loadUserCaPem: () async => Uint8List.fromList(utf8.encode('not a pem')),
      );
      expect(HttpService.hasLoadedUserCaContext, isFalse);
    });
  });
}
