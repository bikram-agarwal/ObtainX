// HTTP client creation, streaming requests, redirect/error handling.
//
// Intentional divergence (v1.7.4 sync, D1): upstream Obtainium 1.7.2 moved
// to an embedded Cronet stack (package:http + cronet_http, the Android trust
// store, a DCL fallback for GrapheneOS). ObtainX stays on dart:io: Cronet
// adds ~7 MB per APK, needs an F-Droid recipe change, and would have to
// re-implement this file's cancel, timeout, resume and redirect guards. Do
// not port Cronet hunks into this file.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:obtainium/custom_errors.dart';
import 'package:obtainium/http/obtainx_user_agent.dart';
import 'package:obtainium/http/response_bytes.dart';
import 'package:obtainium/services/pinned_certificates.dart';

// ========================================================================
// HttpService — HTTP client creation, streaming requests, and error mapping.
// ========================================================================

class HttpService {
  static const int maxRedirects = 10;

  /// Headers that may be forwarded to a different origin on redirect.
  /// Source-configured auth headers (e.g. PRIVATE-TOKEN, X-Api-Key) and other
  /// caller-supplied headers are dropped, since a redirect can point at an
  /// arbitrary third-party host.
  static const Set<String> safeRedirectHeaders = {
    'accept',
    'accept-charset',
    'accept-encoding',
    'accept-language',
    'cache-control',
    'content-length',
    'content-type',
    'if-modified-since',
    'if-none-match',
    'if-range',
    'origin',
    'pragma',
    'range',
    'referer',
    'user-agent',
    'x-requested-with',
  };

  /// The `enableCertificatePinning` setting, pushed here by SettingsProvider
  /// (on init and on change) so a request whose caller doesn't pass
  /// `certificatePinning` still honours it. Before this, helper paths that
  /// omitted the flag (e.g. some probes) bypassed pinning.
  static bool defaultCertificatePinning = false;

  static void setDefaultCertificatePinning(bool enabled) {
    defaultCertificatePinning = enabled;
  }

  static const MethodChannel _userCaStoreChannel = MethodChannel(
    'dev.imranr.obtainium/user_ca_store',
  );

  /// Filename in the app data directory caching user-installed CA PEM bytes so
  /// headless WorkManager isolates (which do not attach `MainActivity`'s
  /// channels) can honour the user CA setting too.
  static const String userCaCacheFileName = 'user_ca_certs.pem';

  /// The `useAndroidCertStore` setting, pushed here by SettingsProvider so
  /// `dart:io` clients can opt into trusting user-installed Android CAs.
  static bool defaultUseAndroidCertStore = false;
  static Uint8List? _userCaPemBytes;
  static SecurityContext? _userCaSecurityContext;

  @visibleForTesting
  static bool get hasLoadedUserCaContext => _userCaSecurityContext != null;

  static Future<Uint8List?> _loadUserCaPemFromPlatform() async {
    if (!Platform.isAndroid) return null;
    try {
      return await _userCaStoreChannel.invokeMethod<Uint8List>(
        'getUserCaCertificatesPem',
      );
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Applies the opt-in Android user-CA trust setting.
  ///
  /// When [enabled] is true, reads user-installed CAs from Android's
  /// `AndroidCAStore` via `UserCaStoreChannel` (caching them under
  /// [cacheDirPath] for headless WorkManager isolates) and builds a reusable
  /// [SecurityContext] that adds those CAs on top of Dart's bundled roots.
  /// Pinned hosts still build their own isolated [SecurityContext].
  static Future<void> configureUserCaStore({
    required bool enabled,
    String? cacheDirPath,
    Future<Uint8List?> Function()? loadUserCaPem,
  }) async {
    defaultUseAndroidCertStore = enabled;
    final File? cacheFile = cacheDirPath != null && cacheDirPath.isNotEmpty
        ? File('$cacheDirPath/$userCaCacheFileName')
        : null;
    if (!enabled) {
      _userCaPemBytes = null;
      _userCaSecurityContext = null;
      if (cacheFile != null) {
        try {
          if (cacheFile.existsSync()) {
            cacheFile.deleteSync();
          }
        } on FileSystemException {
          // Ignore cache cleanup errors.
        }
      }
      return;
    }

    final Uint8List? platformBytes =
        await (loadUserCaPem ?? _loadUserCaPemFromPlatform)();
    Uint8List? effectiveBytes;
    if (platformBytes != null) {
      effectiveBytes = platformBytes.isNotEmpty ? platformBytes : null;
      if (cacheFile != null) {
        try {
          if (effectiveBytes != null) {
            await cacheFile.writeAsBytes(effectiveBytes, flush: true);
          } else if (cacheFile.existsSync()) {
            cacheFile.deleteSync();
          }
        } on FileSystemException {
          // Caching is best-effort for WorkManager isolates.
        }
      }
    } else if (cacheFile != null) {
      try {
        if (cacheFile.existsSync()) {
          final Uint8List cachedBytes = await cacheFile.readAsBytes();
          if (cachedBytes.isNotEmpty) {
            effectiveBytes = cachedBytes;
          }
        }
      } on FileSystemException {
        effectiveBytes = null;
      }
    }

    if (effectiveBytes == null) {
      _userCaPemBytes = null;
      _userCaSecurityContext = null;
      return;
    }

    try {
      final SecurityContext context = SecurityContext(withTrustedRoots: true);
      context.setTrustedCertificatesBytes(effectiveBytes);
      _userCaPemBytes = effectiveBytes;
      _userCaSecurityContext = context;
    } on TlsException {
      _userCaPemBytes = null;
      _userCaSecurityContext = null;
    }
  }

  final Duration responseTimeout;

  HttpService({this.responseTimeout = sourceResponseTimeout});

  static String extractRootHost(String host) {
    final parts = host.split('.');
    return parts.length > 2 ? parts.sublist(parts.length - 2).join('.') : host;
  }

  /// Whether certificate pinning, when enabled, applies to [host]. The pinned
  /// hosts and their roots live in `pinned_certificates.dart`.
  static bool isPinnedHost(String host) => builtInPinnedHostFor(host) != null;

  /// Whether a request to [url] needs a client with its own trust store, and
  /// so must not run on a shared or pooled client: RuStore hosts always (they
  /// may be signed by the Mintsifry root), pinned hosts while pinning is on.
  static bool needsDedicatedClient(Uri url, {bool? certificatePinning}) =>
      extractRootHost(url.host) == 'rustore.ru' ||
      ((certificatePinning ?? defaultCertificatePinning) &&
          isPinnedHost(url.host));

  Future<SecurityContext?> _createCertPinning(Uri url) async {
    final BuiltInPinnedHost? pinned = builtInPinnedHostFor(url.host);
    if (pinned == null) return null;
    final certsBytes = await pinnedCertificateBytes(pinned);
    final securityContext = SecurityContext();
    for (final certBytes in certsBytes) {
      securityContext.setTrustedCertificatesBytes(certBytes);
    }
    return securityContext;
  }

  /* Basically RuStore switched partially (and in the future it may be fully)
     to russian government Mintsifry CA, which isnt trusted by Android nor
     Chrome Root Store. This is workaround to trust Mintsifry CA for network
     requests made to RuStore domains and subdomains
   */
  static Future<Uint8List>? _mintsifryRootBytes;

  Future<SecurityContext> _ruStoreWorkaroundSecurityContext() async {
    final securityContext = SecurityContext(withTrustedRoots: true);
    final Uint8List cert = await (_mintsifryRootBytes ??= rootBundle
        .load(russianMintsifryAssetPath)
        .then(
          (data) =>
              data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        ));
    securityContext.setTrustedCertificatesBytes(cert);
    if (defaultUseAndroidCertStore && _userCaPemBytes != null) {
      try {
        securityContext.setTrustedCertificatesBytes(_userCaPemBytes!);
      } on TlsException {
        // Ignore unparseable user CAs so RuStore still connects.
      }
    }
    return securityContext;
  }

  HttpClient createHttpClient(bool insecure) {
    final SecurityContext? activeContext = defaultUseAndroidCertStore
        ? _userCaSecurityContext
        : null;
    final client =
        (activeContext != null
              ? HttpClient(context: activeContext)
              : HttpClient())
          ..connectionTimeout = sourceConnectionTimeout;
    if (insecure) {
      client.badCertificateCallback = (
        X509Certificate cert,
        String host,
        int port,
      ) => true;
    }
    return client;
  }

  /// Host-aware [createHttpClient]: a pinned trust store for pinned hosts
  /// while [certificatePinning] is on, the RuStore Mintsifry root on top of the
  /// system roots for RuStore hosts, and the plain client for everything else.
  Future<HttpClient> createHttpClientForUrl(
    Uri url, {
    required bool insecure,
    bool? certificatePinning,
  }) async {
    final bool pinningOn = certificatePinning ?? defaultCertificatePinning;
    SecurityContext? securityContext;
    if (pinningOn) {
      securityContext = await _createCertPinning(url);
    }
    if (securityContext == null && extractRootHost(url.host) == 'rustore.ru') {
      securityContext = await _ruStoreWorkaroundSecurityContext();
    }
    if (securityContext == null) return createHttpClient(insecure);
    final client = HttpClient(context: securityContext)
      ..connectionTimeout = sourceConnectionTimeout;
    if (insecure) {
      client.badCertificateCallback =
          (X509Certificate cert, String host, int port) {
            // Pinned sites (and subdomains of a pinned root) must still
            // reject bad certificates even when insecure mode is enabled.
            return !(pinningOn && isPinnedHost(host));
          };
    }
    return client;
  }

  /// Whether two URIs share the same origin (scheme, host, and port — Dart
  /// normalizes default ports for http/https, so explicit and implicit
  /// default ports compare equal).
  static bool isSameOrigin(Uri a, Uri b) =>
      a.scheme.toLowerCase() == b.scheme.toLowerCase() &&
      a.host.toLowerCase() == b.host.toLowerCase() &&
      a.port == b.port;

  String ensureAbsoluteUrl(String ambiguousUrl, Uri referenceAbsoluteUrl) {
    try {
      ambiguousUrl = ambiguousUrl.trim();
      if (Uri.parse(ambiguousUrl).isAbsolute) {
        return ambiguousUrl;
      }
    } on FormatException {
      // Non-parsable URL, fall through to resolve logic below
    }
    return referenceAbsoluteUrl.resolve(ambiguousUrl).toString();
  }

  /// Performs an HTTP request with redirect following, returning the final URL, client, and streamed response.
  ///
  /// Ordinary hops run on [sharedClient] when given (a request session's
  /// pooled client), otherwise on one client owned by this call. A hop that
  /// [needsDedicatedClient] gets its own client, closed once the hop is done.
  /// The returned client is the one that served the final hop: callers close
  /// it unless it is [sharedClient].
  ///
  /// A redirect from HTTPS to cleartext HTTP is refused unless the app allows
  /// insecure connections or [allowInsecureRedirects] is set (a source opt-in).
  /// A redirect to a different origin forwards only [safeRedirectHeaders] and
  /// no cookies.
  Future<MapEntry<Uri, MapEntry<HttpClient, HttpClientResponse>>>
  sourceRequestStreamResponse(
    String method,
    String url,
    Map<String, String>? requestHeaders,
    Map<String, dynamic> additionalSettings, {
    bool followRedirects = true,
    Object? postBody,
    HttpClient? sharedClient,
    bool allowInsecureRedirects = false,
    bool? certificatePinning,
  }) async {
    certificatePinning ??= defaultCertificatePinning;
    var currentUrl = Uri.parse(url);
    var redirectCount = 0;
    List<Cookie> cookies = [];
    final bool allowInsecure = additionalSettings['allowInsecure'] == true;
    HttpClient? ownedClient;
    try {
      while (redirectCount < maxRedirects) {
        final bool dedicated = needsDedicatedClient(
          currentUrl,
          certificatePinning: certificatePinning,
        );
        final HttpClient httpClient = dedicated
            ? await createHttpClientForUrl(
                currentUrl,
                insecure: allowInsecure,
                certificatePinning: certificatePinning,
              )
            : (sharedClient ??
                  (ownedClient ??= createHttpClient(allowInsecure)));
        try {
          bool openTimedOut = false;
          final pendingRequest = httpClient.openUrl(method, currentUrl).then((
            request,
          ) {
            if (openTimedOut) request.abort();
            return request;
          });
          final request = await pendingRequest.timeout(
            responseTimeout,
            onTimeout: () {
              openTimedOut = true;
              throw TimeoutException(tr('unexpectedError'), responseTimeout);
            },
          );
          withDefaultObtainXUserAgent(requestHeaders)
              .forEach((String headerName, String headerValue) {
                request.headers.set(headerName, headerValue);
              });
          request.cookies.addAll(cookies);
          request.followRedirects = false;
          if (postBody != null) {
            if (postBody is String) {
              // Bytes, not write(): with no charset set, write() encodes as
              // latin1 and mangles anything outside it (upstream 80bc82f8).
              request.add(utf8.encode(postBody));
            } else {
              request.headers.contentType = ContentType.json;
              request.write(jsonEncode(postBody));
            }
          }
          final response = await request.close().timeout(
            responseTimeout,
            onTimeout: () {
              request.abort();
              throw TimeoutException(tr('unexpectedError'), responseTimeout);
            },
          );

          if (followRedirects &&
              (response.statusCode >= 300 && response.statusCode <= 399)) {
            final location = response.headers.value(HttpHeaders.locationHeader);
            if (location != null) {
              final nextUrl = Uri.parse(
                ensureAbsoluteUrl(location, currentUrl),
              );
              await response.timeout(responseTimeout).drain<void>();
              if (currentUrl.scheme == 'https' &&
                  nextUrl.scheme == 'http' &&
                  !allowInsecure &&
                  !allowInsecureRedirects) {
                // Never follow a redirect that downgrades to cleartext HTTP.
                throw ObtainiumError(tr('insecureRedirect'));
              }
              if (!isSameOrigin(currentUrl, nextUrl)) {
                // Do not forward credentials or any other caller-supplied
                // headers to a different origin; keep only protocol-level ones.
                requestHeaders = requestHeaders == null
                    ? null
                    : Map<String, String>.fromEntries(
                        requestHeaders.entries.where(
                          (e) =>
                              safeRedirectHeaders.contains(e.key.toLowerCase()),
                        ),
                      );
                cookies = [];
              } else {
                cookies = _cookiesFromResponse(response);
              }
              currentUrl = nextUrl;
              redirectCount++;
              if (dedicated) httpClient.close();
              continue;
            }
          }

          if (ownedClient != null && !identical(ownedClient, httpClient)) {
            // Earlier hops ran on the owned client; this hop's client is the
            // one handed back, so the owned one is no longer needed.
            ownedClient.close();
            ownedClient = null;
          }
          return MapEntry(currentUrl, MapEntry(httpClient, response));
        } catch (_) {
          if (dedicated) httpClient.close(force: true);
          rethrow;
        }
      }
      throw ObtainiumError(tr('tooManyRedirects'));
    } catch (_) {
      ownedClient?.close(force: true);
      rethrow;
    }
  }

  /// The response's cookies, skipping any malformed `Set-Cookie` value. The
  /// dart:io getter parses them all at once and throws (FormatException or
  /// HttpException) on the first bad one, which used to fail the whole
  /// request (upstream 80bc82f8 catches only FormatException).
  static List<Cookie> _cookiesFromResponse(HttpClientResponse response) {
    final List<String>? values = response.headers[HttpHeaders.setCookieHeader];
    if (values == null || values.isEmpty) return [];
    final List<Cookie> cookies = [];
    for (final String value in values) {
      try {
        cookies.add(Cookie.fromSetCookieValue(value));
      } on FormatException {
        // Malformed cookie: skip it.
      } on HttpException {
        // Malformed cookie: skip it.
      }
    }
    return cookies;
  }

  Future<http.Response> httpClientResponseStreamToFinalResponse(
    HttpClient httpClient,
    String method,
    String url,
    HttpClientResponse response, {
    bool closeClient = true,
  }) async {
    try {
      final bytes =
          (await response
                  .timeout(responseTimeout)
                  .fold<BytesBuilder>(
                    BytesBuilder(copy: false),
                    (b, d) => b..add(d),
                  ))
              .takeBytes();

      final headers = <String, String>{};
      response.headers.forEach((name, values) {
        headers[name] = values.join(', ');
      });

      return http.Response.bytes(
        bytes,
        response.statusCode,
        headers: headers,
        request: http.Request(method, Uri.parse(url)),
      );
    } finally {
      if (closeClient) httpClient.close();
    }
  }

  /// Maps a failed response to the error shown and acted on.
  ///
  /// ObtainX divergence (#344): upstream maps every 403 and 429 to a rate
  /// limit and assumes a wait when the host gives none. Here a 403 is a rate
  /// limit only when something says so, a Cloudflare bot challenge
  /// (`cf-mitigated: challenge`) reports as [BotVerificationError] (still a
  /// [RateLimitError] for backoff, with its own message), and a rate limit
  /// with no retry time says that instead of naming a number the host never
  /// sent.
  ObtainiumError getHttpError(http.Response res) {
    if (res.statusCode == 404) return NoReleasesError();

    final bool isCloudflareChallenge =
        (res.statusCode == 403 || res.statusCode == 503) &&
        res.headers['cf-mitigated']?.toLowerCase().trim() == 'challenge';
    if (isCloudflareChallenge) {
      final String host = res.request?.url.host ?? '';
      return BotVerificationError(host.isNotEmpty ? host : 'Cloudflare');
    }

    final reasonLower = res.reasonPhrase?.toLowerCase() ?? '';
    final body = res.body;
    final bodySample = body.length > 1000
        ? body.substring(0, 1000).toLowerCase()
        : body.toLowerCase();
    // A plain 403 is a refusal, and waiting won't lift it. It counts as a
    // throttle only with a retry time or a spent quota.
    final bool throttled403 =
        res.statusCode == 403 &&
        (res.headers['retry-after'] != null ||
            res.headers['x-ratelimit-remaining']?.trim() == '0');
    final isRateLimit =
        res.statusCode == 429 ||
        throttled403 ||
        reasonLower.contains('rate limit') ||
        reasonLower.contains('too many requests') ||
        bodySample.contains('rate limit') ||
        bodySample.contains('too many requests');

    if (isRateLimit) {
      final int? minutes = rateLimitRetryMinutes(res.headers, DateTime.now());
      return minutes != null
          ? RateLimitError(minutes)
          : RateLimitError.withoutRetryTime();
    }
    return ObtainiumError(
      (res.reasonPhrase != null && res.reasonPhrase!.isNotEmpty)
          ? res.reasonPhrase!
          : tr('errorWithHttpStatusCode', args: [res.statusCode.toString()]),
      code: 'HTTP_ERROR',
      // Lets callers tell a transient server error from a rejected request.
      data: {'statusCode': res.statusCode},
    );
  }

  /// Maps a failed streamed [HttpClientResponse] (probes and file downloads)
  /// to an [ObtainiumError], surfacing Cloudflare bot challenges as
  /// [BotVerificationError] instead of a bare status reason like "Forbidden".
  static ObtainiumError errorForFailedStreamResponse(
    HttpClientResponse response,
    Uri finalUri, {
    String? contextUrl,
  }) {
    final bool isCloudflareChallenge =
        (response.statusCode == 403 || response.statusCode == 503) &&
        response.headers.value('cf-mitigated')?.toLowerCase().trim() ==
            'challenge';
    if (isCloudflareChallenge) {
      final String host = finalUri.host;
      return BotVerificationError(host.isNotEmpty ? host : 'Cloudflare')
          .withUrlContext(contextUrl);
    }
    return ObtainiumError(
      response.reasonPhrase.isNotEmpty
          ? response.reasonPhrase
          : tr(
              'errorWithHttpStatusCode',
              args: [response.statusCode.toString()],
            ),
      code: 'HTTP_ERROR',
      data: <String, dynamic>{'statusCode': response.statusCode},
    ).withUrlContext(contextUrl);
  }
}

/// Minutes until a throttled request may be retried, by [headers] at [now]:
/// at least 1, or null when they give no time.
///
/// `Retry-After` is seconds or an HTTP date (RFC 9110). `X-RateLimit-Reset`
/// is a Unix time on most hosts (GitHub, GitLab), but some send the seconds
/// left instead; a value too small to be a Unix time since 2001 is read as
/// that.
int? rateLimitRetryMinutes(Map<String, String> headers, DateTime now) {
  int minutesFor(int seconds) => (seconds / 60).ceil().clamp(1, 9999);

  final String retryAfter = headers['retry-after']?.trim() ?? '';
  if (retryAfter.isNotEmpty) {
    final int? seconds = int.tryParse(retryAfter);
    if (seconds != null) return minutesFor(seconds);
    try {
      return minutesFor(HttpDate.parse(retryAfter).difference(now).inSeconds);
    } on HttpException {
      // Neither form: fall through to the reset time.
    }
  }
  final int? reset = int.tryParse(headers['x-ratelimit-reset']?.trim() ?? '');
  if (reset != null) {
    const int firstUnixTimeOf2001 = 978307200;
    final int nowSeconds = now.millisecondsSinceEpoch ~/ 1000;
    return minutesFor(
      reset >= firstUnixTimeOf2001 ? reset - nowSeconds : reset,
    );
  }
  return null;
}

/// Delegates to [HttpService.ensureAbsoluteUrl].
String ensureAbsoluteUrl(String ambiguousUrl, Uri referenceAbsoluteUrl) =>
    HttpService().ensureAbsoluteUrl(ambiguousUrl, referenceAbsoluteUrl);

/// Delegates to [HttpService.createHttpClient].
HttpClient createHttpClient(bool insecure) =>
    HttpService().createHttpClient(insecure);

// ------------------------------------------------------------------------
// More top-level delegation helpers (continued)
// ------------------------------------------------------------------------

/// Delegates to [HttpService.sourceRequestStreamResponse].
Future<MapEntry<Uri, MapEntry<HttpClient, HttpClientResponse>>>
sourceRequestStreamResponse(
  String method,
  String url,
  Map<String, String>? requestHeaders,
  Map<String, dynamic> additionalSettings, {
  bool followRedirects = true,
  Object? postBody,
  bool allowInsecureRedirects = false,
  bool? certificatePinning,
}) => HttpService().sourceRequestStreamResponse(
  method,
  url,
  requestHeaders,
  additionalSettings,
  followRedirects: followRedirects,
  postBody: postBody,
  allowInsecureRedirects: allowInsecureRedirects,
  certificatePinning: certificatePinning,
);

/// Delegates to [HttpService.httpClientResponseStreamToFinalResponse].
Future<http.Response> httpClientResponseStreamToFinalResponse(
  HttpClient httpClient,
  String method,
  String url,
  HttpClientResponse response,
) => HttpService().httpClientResponseStreamToFinalResponse(
  httpClient,
  method,
  url,
  response,
);

/// Delegates to [HttpService.getHttpError].
ObtainiumError getObtainiumHttpError(http.Response res) =>
    HttpService().getHttpError(res);

/// Throws an [ObtainiumError] carrying [res]'s status code unless the response
/// is a 200 OK.
void ensureHttpSuccess(http.Response res) {
  if (res.statusCode != 200) {
    throw getObtainiumHttpError(res);
  }
}
