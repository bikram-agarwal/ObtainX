// Manages state related to the list of Apps tracked by Obtainium.
//
// Exposes related functions such as those used to add, remove, download, and install Apps.

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:android_package_manager/android_package_manager.dart';
// Uses the pinned plugin's wire format for queries dispatched on our worker.
// ignore: implementation_imports
import 'package:android_package_manager/src/entities/impl/package_info.dart';
import 'package:battery_plus/battery_plus.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:crypto/crypto.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:obtainium/custom_errors.dart';
import 'package:obtainium/models/progress_bar_state.dart';
import 'package:obtainium/http/obtainx_user_agent.dart';
import 'package:obtainium/http/response_bytes.dart';
import 'package:obtainium/services/app_check_store.dart';
import 'package:obtainium/providers/logs_provider.dart';
import 'package:obtainium/providers/update_history_provider.dart';
import 'package:obtainium/providers/notifications_provider.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_storage/shared_storage.dart' as saf;
import 'package:flutter_fgbg/flutter_fgbg.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:http/http.dart';

import 'package:obtainium/providers/apps_provider_import_export.dart';
import 'package:obtainium/providers/apps_provider_install.dart';
import 'package:obtainium/providers/apps_provider_lifecycle.dart';
import 'package:obtainium/providers/apps_provider_updates.dart';
import 'package:obtainium/utils/bg_update_guards.dart';
import 'package:obtainium/utils/cache_dir_utils.dart';
import 'package:obtainium/utils/translation_loader.dart';
import 'package:obtainium/version/app_version.dart';
export 'package:obtainium/version/app_version.dart';

export 'apps_provider_icon_backup.dart';
export 'apps_provider_import_export.dart';
export 'apps_provider_install.dart';
export 'apps_provider_lifecycle.dart';
export 'apps_provider_updates.dart';

// Named constants for magic numbers and hardcoded values
const int _defaultRetries = 3;
const int _retryDelaySeconds = 5;
const Duration _backgroundRetryWait = Duration(minutes: 5);
const int _partialHashCheckStartingSize = 1024;
const int _partialHashCheckLowerLimit = 128;
const int _partialHashCheckDecrement = 256;
const int _maxDownloadPolls = 43;
const int _downloadPollIntervalSeconds = 7;
const int _progressUpdateIntervalMs = 1000;
const int _downloadBufferSize = 32 * 1024;
const int _downloadProgressFallback = 30;
const int _bgUpdateMaxAttempts = 4;
const int _bgUpdateMaxRetryWaitSeconds = 30;
const int _bgClientExceptionRetryWaitSeconds = 15 * 60;

/// Seconds a background check waits before retrying an app whose check
/// failed with [error] on attempt [attempt] (0 for the first try), or null
/// when it isn't retried in this run: the failure is then reported, or for a
/// rate limit past its last attempt, dropped quietly.
@visibleForTesting
int? backgroundRetryWaitSeconds(Object error, {required int attempt}) {
  if (attempt >= _bgUpdateMaxAttempts) return null;
  // A failure a quick retry won't fix (a plain 403 refusal, a broken source),
  // or a source that answered with nothing usable: asking again seconds later
  // only repeats the same request at the host and gets the same answer (#339).
  if (checkFailureIsPersistent(error) || sourceAnsweredWithoutUpdate(error)) {
    return null;
  }
  // A rate limit is waited out in full: capped, every retry landed inside the
  // window and was wasted (upstream #3113).
  if (error is RateLimitError) return error.retryWaitMinutes * 60;
  // The cap also applies to a ClientException's wait, as upstream's does.
  final int wait = error is ClientException
      ? _bgClientExceptionRetryWaitSeconds
      : attempt + 1;
  return wait > _bgUpdateMaxRetryWaitSeconds
      ? _bgUpdateMaxRetryWaitSeconds
      : wait;
}

/// Legacy key written by ObtainX 2.9.7's reset-install-status action.
///
/// Reconciliation removes it and restores the actual device version so affected
/// apps are not pinned to "not installed" until their next reinstall.
const String installStatusResetKey = 'installStatusResetAtInstallTime';

/// Set when the user explicitly marks a track-only app as installed.
///
/// Track-only apps are often watched without being installed through ObtainX at
/// all (or under a package ID that never matches anything on the device), so
/// absence from the device is not evidence of an uninstall once the user has
/// asserted otherwise. Reconciliation treats this like a temporary package ID
/// and leaves the recorded version alone; it is cleared when the package turns
/// up on the device or the app is uninstalled through ObtainX.
const String trackOnlyUserMarkedInstalledKey = 'trackOnlyUserMarkedInstalled';

final packageManager = AndroidPackageManager();
final packageInfoFlags = PackageInfoFlags({PMFlag.getSigningCertificates});
final packageInfoFlagsLight = PackageInfoFlags({});

App resetInstallStatusToDeviceVersion(App app, PackageInfo? installedInfo) {
  final Map<String, dynamic> additionalSettings =
      Map<String, dynamic>.from(app.additionalSettings)
        ..remove(installStatusResetKey)
        ..remove(pendingInstallReleaseKey)
        ..remove(confirmedInstallReleaseKey)
        ..remove(acknowledgedSourceReleaseKey)
        ..remove(trackOnlyUserMarkedInstalledKey)
        ..remove('trackOnlyUndeterminedInstalledVersion');
  final String? installedVersion = app.usesVersionCodeAsOsVersion
      ? installedInfo?.versionCode?.toString()
      : installedInfo?.versionName;
  return app.copyWith(
    installedVersion: installedVersion,
    additionalSettings: additionalSettings,
  );
}

List<String> certificateHashesFromSignatures(Iterable<List<int>> signatures) {
  return signatures
      .map((signature) {
        final digest = sha256.convert(signature);
        return digest.bytes
            .map((byte) => byte.toRadixString(16).padLeft(2, '0').toUpperCase())
            .join(':');
      })
      .toList(growable: false);
}

/// Live download state for an app: the progress percent (listenable, with -1
/// meaning "installing" and null meaning "idle") plus the bytes downloaded and
/// total size when known. Held by reference and shared across [AppInMemory]
/// copies so UI listeners bound to an earlier instance keep updating even after
/// saveApps replaces the map entry with a copy.
class DownloadState {
  final ValueNotifier<double?> progress = ValueNotifier(null);
  int? receivedBytes;
  int? totalBytes;
}

/// Runtime wrapper for [App] holding download state and OS package info.
class AppInMemory {
  late App app;
  final DownloadState download;
  PackageInfo? installedInfo;
  Uint8List? icon;
  String? sourceType;

  ValueNotifier<double?> get downloadProgressNotifier => download.progress;

  double? get downloadProgress => download.progress.value;
  set downloadProgress(double? value) => download.progress.value = value;

  int? get downloadReceivedBytes => download.receivedBytes;
  set downloadReceivedBytes(int? value) => download.receivedBytes = value;

  int? get downloadTotalBytes => download.totalBytes;
  set downloadTotalBytes(int? value) => download.totalBytes = value;

  AppInMemory(
    this.app,
    double? downloadProgress,
    this.installedInfo,
    this.icon, {
    this.sourceType,
    DownloadState? download,
  }) : download =
           download ?? (DownloadState()..progress.value = downloadProgress);

  AppInMemory deepCopy() => AppInMemory(
    app.copyWith(),
    downloadProgress,
    installedInfo,
    icon,
    sourceType: sourceType,
    download: download,
  );

  AppInMemory copyWith({
    App? app,
    PackageInfo? installedInfo,
    Uint8List? icon,
    String? sourceType,
  }) => AppInMemory(
    app ?? this.app,
    downloadProgress,
    installedInfo ?? this.installedInfo,
    icon ?? this.icon,
    sourceType: sourceType ?? this.sourceType,
    download: download,
  );

  String get listingKey => app.listingKey;

  /// Store this listing currently tracks, resolved live when the cached
  /// [sourceType] has not been filled in yet.
  String get sourceIdentifier => sourceType ?? sourceIdentifierForApp(app);

  String get name => app.finalName;
  String get author => app.finalAuthor;

  bool get needsRefreshBeforeDownload =>
      app.settings.getBool('refreshBeforeDownload') ||
      (app.apkUrls.isNotEmpty && app.apkUrls.first.value == 'placeholder');

  bool get hasMultipleSigners {
    return installedInfo?.signingInfo?.hasMultipleSigners ?? false;
  }

  List<String> get certificateHashes {
    // https://developer.android.com/reference/android/content/pm/SigningInfo#getApkContentsSigners()
    final signatures = hasMultipleSigners
        ? installedInfo?.signingInfo?.apkContentSigners
        : installedInfo?.signingInfo?.signingCertificateHistory;

    return certificateHashesFromSignatures(signatures ?? const <List<int>>[]);
  }
}

/// In-memory library keyed by [App.listingKey], so one Android package can be
/// tracked from several stores at once.
///
/// A package's only listing is keyed by its package ID, which keeps every
/// existing caller (and record file name) working unchanged. Lookups by
/// package ID also resolve while that package has exactly one listing.
class AppListings extends MapBase<String, AppInMemory> {
  final Map<String, AppInMemory> _byListingKey = {};

  @override
  AppInMemory? operator [](Object? key) {
    if (key is! String) return null;
    final AppInMemory? direct = _byListingKey[key];
    if (direct != null) return direct;
    final List<AppInMemory> packageListings = listingsForPackage(key).toList();
    return packageListings.length == 1 ? packageListings.first : null;
  }

  @override
  void operator []=(String key, AppInMemory value) {
    value.sourceType ??= sourceIdentifierForApp(value.app);
    final String listingKey = value.listingKey;
    if (key != listingKey) {
      // A package-ID rename legitimately re-keys a listing, and it carries the
      // same listing ID across the move, so the stale key has to go. Any other
      // mismatch means [key] holds a *different* store's listing of this
      // package, which must survive - dropping it silently destroyed the
      // second listing of every multi-store app on load.
      final AppInMemory? occupant = _byListingKey[key];
      if (occupant != null &&
          occupant.app.listingId == value.app.listingId &&
          occupant.app.id != value.app.id) {
        _byListingKey.remove(key);
      }
    }
    _byListingKey[listingKey] = value;
  }

  @override
  void clear() => _byListingKey.clear();

  @override
  Iterable<String> get keys => _byListingKey.keys;

  @override
  AppInMemory? remove(Object? key) {
    if (key is! String) return null;
    final AppInMemory? direct = _byListingKey.remove(key);
    if (direct != null) return direct;
    final List<AppInMemory> packageListings = listingsForPackage(key).toList();
    if (packageListings.length != 1) return null;
    return _byListingKey.remove(packageListings.first.listingKey);
  }

  @override
  bool containsKey(Object? key) {
    if (key is! String) return false;
    return _byListingKey.containsKey(key) || listingsForPackage(key).isNotEmpty;
  }

  /// Exact-key membership, ignoring the package-ID fallback in [containsKey].
  bool containsListingKey(String listingKey) =>
      _byListingKey.containsKey(listingKey);

  /// Every tracked listing of [packageId], one per store.
  Iterable<AppInMemory> listingsForPackage(String packageId) =>
      _byListingKey.values.where((listing) => listing.app.id == packageId);
}

class DownloadedApk {
  String appId;
  File file;
  final InstallReleaseSnapshot? release;
  DownloadedApk(this.appId, this.file, {this.release});
}

/// [splitApks]: a base APK plus split APKs downloaded from separate URLs into
/// one directory (upstream #3298; only RuStore produces them). Its [DownloadedDir.file]
/// is the base APK inside [DownloadedDir.extracted], not a container.
enum DownloadedDirType { xapk, zip, tarball, splitApks }

class DownloadedDir {
  String appId;
  File file;
  Directory extracted;
  DownloadedDirType type;
  final InstallReleaseSnapshot? release;
  DownloadedDir(
    this.appId,
    this.file,
    this.extracted,
    this.type, {
    this.release,
  });
}

/// Removes all matching elements and appends the last match to the end.
/// This is intentionally deduplicating — only one instance is re-added.
List<T> _moveToEnd<T extends Object>(List<T> arr, bool Function(T) match) {
  T? temp;
  arr.removeWhere((element) {
    if (match(element)) {
      temp = element;
      return true;
    }
    return false;
  });
  if (temp != null) {
    arr.add(temp as T);
  }
  return arr;
}

List<String> moveStrToEnd(List<String> arr, String str, {String? strB}) =>
    _moveToEnd(arr, (e) => e == str || e == strB);

Future<File> downloadFileWithRetry(
  String url,
  String fileName,
  bool fileNameHasExt,
  Function? onProgress,
  String destDir, {
  bool useExisting = true,
  Map<String, String>? headers,
  int retries = _defaultRetries,
  bool allowInsecure = false,
  bool allowInsecureRedirects = false,
  bool certificatePinning = false,
  LogsProvider? logs,
  CancellationToken? cancellationToken,
  // Upstream #2894's retry hold, kept only as a fallback: a download normally
  // runs under the native download foreground service, which keeps network
  // access while ObtainX is in the background, so holding its retries would
  // turn a 5-second retry into a stall of up to 5 minutes. Pass true only for
  // a download running without that service.
  bool holdRetry = false,
}) async {
  try {
    return await downloadFile(
      url,
      fileName,
      fileNameHasExt,
      onProgress,
      destDir,
      useExisting: useExisting,
      headers: headers,
      allowInsecure: allowInsecure,
      allowInsecureRedirects: allowInsecureRedirects,
      certificatePinning: certificatePinning,
      logs: logs,
      cancellationToken: cancellationToken,
    );
  } catch (e) {
    // A cancellation is not one of the retryable error types, so it naturally
    // falls through to rethrow below. 429/5xx responses are transient, and a
    // short read keeps its .part file so the retry resumes it with a Range
    // request (upstream 6df95aac, d028ab9a).
    if (retries > 0 &&
        (e is ClientException ||
            e is SocketException ||
            e is TimeoutException ||
            e is HttpException ||
            _isRetryableDownloadError(e))) {
      // The original error is reported when the app doesn't come back.
      if (holdRetry &&
          !await waitForForegroundBeforeRetry(
            cancellationToken: cancellationToken,
            logs: logs,
          )) {
        rethrow;
      }
      await Future.delayed(const Duration(seconds: _retryDelaySeconds));
      return await downloadFileWithRetry(
        url,
        fileName,
        fileNameHasExt,
        onProgress,
        destDir,
        useExisting: useExisting,
        headers: headers,
        retries: (retries - 1),
        allowInsecure: allowInsecure,
        allowInsecureRedirects: allowInsecureRedirects,
        certificatePinning: certificatePinning,
        logs: logs,
        cancellationToken: cancellationToken,
        holdRetry: holdRetry,
      );
    } else {
      rethrow;
    }
  }
}

/// Before a held download retry, waits up to [timeout] for ObtainX to return
/// to the foreground: Android cuts a backgrounded app's network access, so a
/// retry made while the user is away fails again (upstream #2894). Returns
/// whether to retry; false means the app stayed away and the error stands.
///
/// [isForeground] and [events] default to flutter_fgbg's current state and
/// event stream. A cancellation while waiting throws [CancellationException]
/// at once rather than when the wait ends.
Future<bool> waitForForegroundBeforeRetry({
  CancellationToken? cancellationToken,
  LogsProvider? logs,
  bool Function()? isForeground,
  Stream<FGBGType>? events,
  Duration timeout = _backgroundRetryWait,
}) async {
  final bool Function() inForeground =
      isForeground ?? () => FGBGEvents.last == FGBGType.foreground;
  if (inForeground()) return true;
  unawaited(
    logs?.add(
      'Download interrupted in the background, waiting for the app to return '
      'before retrying',
    ),
  );
  final Future<FGBGType> returned = (events ?? FGBGEvents.instance.stream)
      .firstWhere((FGBGType event) => event == FGBGType.foreground)
      .timeout(timeout, onTimeout: () => FGBGType.background)
      // No usable event stream: decided below by the state as it is now.
      .catchError((Object _) => FGBGType.background);
  final FGBGType outcome = await Future.any(<Future<FGBGType>>[
    returned,
    if (cancellationToken != null)
      cancellationToken.whenCancelled.then((_) => FGBGType.background),
  ]);
  // A cancellation is the user's choice, not a failure: surface it as one so
  // no error is shown for a download stopped on purpose.
  cancellationToken?.throwIfCancelled();
  if (outcome == FGBGType.foreground) return true;
  // The process can be frozen while away, so the timeout may fire before a
  // queued foreground event is delivered: retry if the app is back now.
  if (inForeground()) return true;
  unawaited(
    logs?.add(
      'App did not return within ${timeout.inMinutes} minutes, reporting the '
      'download error',
    ),
  );
  return false;
}

/// A download failure worth retrying: HTTP 429/5xx (statusCode kept in
/// `data`, which the GitHub 401 retry also reads) or a short read.
bool _isRetryableDownloadError(Object e) {
  if (e is! ObtainiumError) return false;
  if (e.code == 'INCOMPLETE_DOWNLOAD') return true;
  if (e.code != 'HTTP_ERROR') return false;
  final Object? statusCode = e.data['statusCode'];
  return statusCode is int && (statusCode == 429 || statusCode >= 500);
}

class DownloadResponseMetadata {
  const DownloadResponseMetadata({
    required this.finalUri,
    required this.headers,
  });

  final Uri finalUri;
  final Map<String, String> headers;

  String? get suggestedFileName =>
      extractDownloadFileNameFromContentDisposition(
        headers['content-disposition'],
      );
}

String? sanitizeDownloadFileName(String? rawFileName) {
  if (rawFileName == null) {
    return null;
  }
  String fileName = rawFileName.trim();
  if (fileName.length >= 2 &&
      ((fileName.startsWith('"') && fileName.endsWith('"')) ||
          (fileName.startsWith("'") && fileName.endsWith("'")))) {
    fileName = fileName.substring(1, fileName.length - 1);
  }
  try {
    fileName = Uri.decodeComponent(fileName);
  } on FormatException {
    // Keep the server-provided text when percent encoding is malformed.
  }
  fileName = fileName.replaceAll(r'\', '/').split('/').last.trim();
  fileName = fileName
      .replaceAll(RegExp(r'[\x00-\x1F\x7F]'), '')
      .replaceAll(RegExp(r'[<>:"/\\|?*]'), '_')
      .replaceAll(RegExp(r'[. ]+$'), '');
  return fileName.isEmpty || fileName == '.' || fileName == '..'
      ? null
      : fileName;
}

/// Extracts and sanitizes an RFC 6266/RFC 5987 response filename.
String? extractDownloadFileNameFromContentDisposition(
  String? contentDisposition,
) {
  if (contentDisposition == null || contentDisposition.trim().isEmpty) {
    return null;
  }
  final RegExpMatch? encodedMatch = RegExp(
    r'(?:^|;)\s*filename\*\s*=\s*([^;]+)',
    caseSensitive: false,
  ).firstMatch(contentDisposition);
  if (encodedMatch != null) {
    String encodedFileName = encodedMatch.group(1)!.trim();
    encodedFileName = encodedFileName.replaceFirst(
      RegExp(r"^[^']*'[^']*'"),
      '',
    );
    final String? normalized = sanitizeDownloadFileName(encodedFileName);
    if (normalized != null) {
      return normalized;
    }
  }

  final RegExpMatch? plainMatch = RegExp(
    r'(?:^|;)\s*filename\s*=\s*(?:"([^"]*)"|([^;]*))',
    caseSensitive: false,
  ).firstMatch(contentDisposition);
  return sanitizeDownloadFileName(plainMatch?.group(1) ?? plainMatch?.group(2));
}

DownloadResponseMetadata _downloadResponseMetadata(
  Uri finalUri,
  HttpClientResponse response,
) {
  final Map<String, String> headers = <String, String>{};
  response.headers.forEach((String name, List<String> values) {
    headers[name] = values.join(', ');
  });
  return DownloadResponseMetadata(finalUri: finalUri, headers: headers);
}

/// [headers] (or none) plus `Range: [range]`, as a copy.
Map<String, String> _withRangeHeader(
  Map<String, String>? headers,
  String range,
) {
  final Map<String, String> result = <String, String>{...?headers};
  result.removeWhere(
    (String key, String _) => key.toLowerCase() == HttpHeaders.rangeHeader,
  );
  result[HttpHeaders.rangeHeader] = range;
  return result;
}

/// A probe GET through [HttpService]'s redirect handler, so a cross-origin
/// redirect drops the source's credentials and cookies (upstream ec334d22),
/// and pinned or RuStore hosts get their own trust store. The caller closes
/// the returned client.
Future<MapEntry<Uri, MapEntry<HttpClient, HttpClientResponse>>> _probeRequest(
  String url,
  Map<String, String>? headers, {
  required bool allowInsecure,
  required bool allowInsecureRedirects,
  required bool certificatePinning,
}) => HttpService().sourceRequestStreamResponse(
  'GET',
  url,
  headers == null ? null : Map<String, String>.of(headers),
  {'allowInsecure': allowInsecure},
  allowInsecureRedirects: allowInsecureRedirects,
  certificatePinning: certificatePinning,
);

/// Fetches only enough of a download response to inspect headers and redirects.
Future<DownloadResponseMetadata?> probeDownloadResponseMetadata(
  String url, {
  Map<String, String>? headers,
  bool allowInsecure = false,
  bool allowInsecureRedirects = false,
  bool certificatePinning = false,
}) async {
  final streamed = await _probeRequest(
    url,
    _withRangeHeader(headers, 'bytes=0-0'),
    allowInsecure: allowInsecure,
    allowInsecureRedirects: allowInsecureRedirects,
    certificatePinning: certificatePinning,
  );
  final HttpClient client = streamed.value.key;
  final HttpClientResponse response = streamed.value.value;
  try {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      return null;
    }
    return _downloadResponseMetadata(streamed.key, response);
  } finally {
    client.close(force: true);
  }
}

Future<String> checkPartialDownloadHashDynamic(
  String url, {
  int startingSize = _partialHashCheckStartingSize,
  int lowerLimit = _partialHashCheckLowerLimit,
  Map<String, String>? headers,
  bool allowInsecure = false,
  bool allowInsecureRedirects = false,
  bool certificatePinning = false,
  void Function(DownloadResponseMetadata metadata)? onResponseMetadata,
}) async {
  bool metadataReported = false;
  void reportMetadata(DownloadResponseMetadata metadata) {
    if (!metadataReported) {
      metadataReported = true;
      onResponseMetadata?.call(metadata);
    }
  }

  for (int i = startingSize; i >= lowerLimit; i -= _partialHashCheckDecrement) {
    // Both requests fetch the same byte range to confirm the hash is
    // stable. The loop decrements on mismatch; when two consecutive
    // requests agree, the hash is considered valid.
    final List<String> ab = await Future.wait([
      checkPartialDownloadHash(
        url,
        i,
        headers: headers,
        allowInsecure: allowInsecure,
        allowInsecureRedirects: allowInsecureRedirects,
        certificatePinning: certificatePinning,
        onResponseMetadata: reportMetadata,
      ),
      checkPartialDownloadHash(
        url,
        i,
        headers: headers,
        allowInsecure: allowInsecure,
        allowInsecureRedirects: allowInsecureRedirects,
        certificatePinning: certificatePinning,
        onResponseMetadata: reportMetadata,
      ),
    ]);
    if (ab[0] == ab[1]) {
      return ab[0];
    }
  }
  throw NoVersionError();
}

Future<String> checkPartialDownloadHash(
  String url,
  int bytesToGrab, {
  Map<String, String>? headers,
  bool allowInsecure = false,
  bool allowInsecureRedirects = false,
  bool certificatePinning = false,
  void Function(DownloadResponseMetadata metadata)? onResponseMetadata,
}) async {
  if (bytesToGrab <= 0) throw ArgumentError.value(bytesToGrab, 'bytesToGrab');
  final streamed = await _probeRequest(
    url,
    _withRangeHeader(headers, 'bytes=0-${bytesToGrab - 1}'),
    allowInsecure: allowInsecure,
    allowInsecureRedirects: allowInsecureRedirects,
    certificatePinning: certificatePinning,
  );
  final HttpClient client = streamed.value.key;
  final HttpClientResponse response = streamed.value.value;
  try {
    if (response.statusCode < 200 || response.statusCode > 299) {
      throw HttpService.errorForFailedStreamResponse(
        response,
        streamed.key,
        contextUrl: url,
      );
    }
    onResponseMetadata?.call(_downloadResponseMetadata(streamed.key, response));
    final bytes = await readBytePrefix(response, bytesToGrab);
    if (bytes.isEmpty) throw NoVersionError();
    return 'sha256:$bytesToGrab:${sha256.convert(bytes)}';
  } finally {
    client.close(force: true);
  }
}

Future<String?> checkETagHeader(
  String url, {
  Map<String, String>? headers,
  bool allowInsecure = false,
  bool allowInsecureRedirects = false,
  bool certificatePinning = false,
  void Function(DownloadResponseMetadata metadata)? onResponseMetadata,
}) async {
  final streamed = await _probeRequest(
    url,
    headers,
    allowInsecure: allowInsecure,
    allowInsecureRedirects: allowInsecureRedirects,
    certificatePinning: certificatePinning,
  );
  final HttpClient client = streamed.value.key;
  final HttpClientResponse response = streamed.value.value;
  try {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      return null;
    }
    onResponseMetadata?.call(_downloadResponseMetadata(streamed.key, response));
    final etag = response.headers
        .value(HttpHeaders.etagHeader)
        ?.replaceAll('"', '');
    return etag != null
        ? sha256.convert(utf8.encode(etag)).toString().substring(0, 12)
        : null;
  } finally {
    client.close(force: true);
  }
}

void deleteFile(File file) {
  try {
    file.deleteSync();
  } on PathAccessException catch (e) {
    throw ObtainiumError(
      tr('fileDeletionError', args: [e.path ?? tr('unknown')]),
    );
  }
}

/// Waits for a concurrent download to finish by polling the temp file size.
/// Returns the completed file if one is available, or null if a fresh download is needed.
Future<File?> _waitForConcurrentDownload(
  File tempDownloadedFile,
  File downloadedFile,
  LogsProvider? logs,
  CancellationToken? cancellationToken,
) async {
  unawaited(
    logs?.add(
      'Partial download exists - will wait: ${tempDownloadedFile.uri.pathSegments.last}',
    ),
  );
  int currentTempFileSize = await tempDownloadedFile.length();
  int pollCount = 0;
  while (pollCount < _maxDownloadPolls) {
    pollCount++;
    cancellationToken?.throwIfCancelled();
    await Future.any([
      Future<void>.delayed(
        const Duration(seconds: _downloadPollIntervalSeconds),
      ),
      if (cancellationToken != null) cancellationToken.whenCancelled,
    ]);
    cancellationToken?.throwIfCancelled();
    if (tempDownloadedFile.existsSync()) {
      final int newTempFileSize;
      try {
        newTempFileSize = await tempDownloadedFile.length();
      } on FileSystemException {
        return downloadedFile.existsSync() ? downloadedFile : null;
      }
      if (newTempFileSize > currentTempFileSize) {
        currentTempFileSize = newTempFileSize;
        unawaited(
          logs?.add(
            'Existing partial download still in progress: ${tempDownloadedFile.uri.pathSegments.last}',
          ),
        );
      } else {
        unawaited(
          logs?.add(
            'Ignoring existing partial download: ${tempDownloadedFile.uri.pathSegments.last}',
          ),
        );
        break;
      }
    } else {
      return downloadedFile.existsSync() ? downloadedFile : null;
    }
  }
  if (downloadedFile.existsSync()) {
    unawaited(
      logs?.add(
        'Existing partial download completed - not repeating: ${tempDownloadedFile.uri.pathSegments.last}',
      ),
    );
    return downloadedFile;
  }
  unawaited(
    logs?.add(
      'Existing partial download not in progress: ${tempDownloadedFile.uri.pathSegments.last}',
    ),
  );
  return null;
}

/// Downloads a file to [destDir] with progress reporting, resuming partial downloads when supported.
Future<File> downloadFile(
  String url,
  String fileName,
  bool fileNameHasExt,
  Function? onProgress,
  String destDir, {
  bool useExisting = true,
  Map<String, String>? headers,
  bool allowInsecure = false,
  bool allowInsecureRedirects = false,
  bool certificatePinning = false,
  LogsProvider? logs,
  CancellationToken? cancellationToken,
}) async {
  final bool keepAwakeAcquired =
      await NativeFeatures.acquireDownloadKeepAwake();
  try {
    return await _downloadFile(
      url,
      fileName,
      fileNameHasExt,
      onProgress,
      destDir,
      useExisting: useExisting,
      headers: headers,
      allowInsecure: allowInsecure,
      allowInsecureRedirects: allowInsecureRedirects,
      certificatePinning: certificatePinning,
      logs: logs,
      cancellationToken: cancellationToken,
    );
  } finally {
    if (keepAwakeAcquired) {
      await NativeFeatures.releaseDownloadKeepAwake();
    }
  }
}

Future<File> _downloadFile(
  String url,
  String fileName,
  bool fileNameHasExt,
  Function? onProgress,
  String destDir, {
  bool useExisting = true,
  Map<String, String>? headers,
  bool allowInsecure = false,
  bool allowInsecureRedirects = false,
  bool certificatePinning = false,
  LogsProvider? logs,
  CancellationToken? cancellationToken,
}) async {
  final reqHeaders = withDefaultObtainXUserAgent(headers);
  final responseClient = createHttpClient(allowInsecure);
  // The client of the request in flight when its final hop needed its own trust
  // store (RuStore, or a pinned host): not [responseClient], so cancelling and
  // cleanup must close it too.
  HttpClient? hopClient;
  IOSink? sink;
  void abortDownload() {
    responseClient.close(force: true);
    hopClient?.close(force: true);
  }

  Uri finalUri = Uri.parse(url);
  Future<HttpClientResponse> sendRequest() async {
    final streamed = await HttpService().sourceRequestStreamResponse(
      'GET',
      url,
      reqHeaders,
      {'allowInsecure': allowInsecure},
      sharedClient: responseClient,
      allowInsecureRedirects: allowInsecureRedirects,
      certificatePinning: certificatePinning,
    );
    finalUri = streamed.key;
    hopClient = identical(streamed.value.key, responseClient)
        ? null
        : streamed.value.key;
    return streamed.value.value;
  }

  cancellationToken?.addListener(abortDownload);
  try {
    cancellationToken?.throwIfCancelled();
    var response = await sendRequest();
    final resHeaders = <String, String>{};
    response.headers.forEach((name, values) {
      resHeaders[name] = values.join(', ');
    });
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpService.errorForFailedStreamResponse(
        response,
        finalUri,
        contextUrl: url,
      );
    }

    // Use the headers to decide what the file extension is, and
    // whether it supports partial downloads (range request), and
    // what the total size of the file is (if provided)
    final String? suggestedFileName =
        extractDownloadFileNameFromContentDisposition(
          resHeaders['content-disposition'],
        );
    String ext =
        suggestedFileName != null &&
            AppSource.isApkOrContainerFile(
              suggestedFileName,
              includeArchives: true,
              includeTarballs: true,
            )
        ? suggestedFileName.split('.').last
        : 'apk';
    if (ext.endsWith('"')) {
      ext = ext.substring(0, ext.length - 1);
    }
    final urlPath = Uri.tryParse(url)?.path ?? url;
    if (AppSource.isApkOrContainerFile(
      urlPath,
      includeArchives: true,
      includeTarballs: true,
    )) {
      // Preserve the real extension (.apk/.xapk/.apkm/.apks, and .zip/.tar.*
      // containers, upstream #3208) so bundles are still detected and
      // extracted downstream rather than forced to .apk and handed to the APK
      // parser.
      ext = urlPath.split('.').last.toLowerCase();
    } else if (ext == 'attachment') {
      ext = 'apk';
    }
    // Never trust a source-provided fileName: always reduce it to a plain
    // basename so it cannot escape destDir, whatever the caller passed
    // (upstream 96ae51b5).
    fileName = fileName.replaceAll(r'\', '/').split('/').last;
    if (fileName.isEmpty || fileName == '.' || fileName == '..') {
      throw ObtainiumError(tr('unexpectedError'))..url = url;
    }
    File downloadedFile = File('$destDir/$fileName.$ext');
    if (fileNameHasExt) {
      // If the user says the filename already has an ext, ignore whatever you inferred from above
      downloadedFile = File('$destDir/$fileName');
    }

    bool rangeFeatureEnabled = false;
    if (resHeaders['accept-ranges']?.isNotEmpty == true) {
      rangeFeatureEnabled =
          resHeaders['accept-ranges']?.trim().toLowerCase() == 'bytes';
    }
    // If you have an existing file that is usable,
    // decide whether you can use it (either return full or resume partial)
    int? fullContentLength =
        response.contentLength < 0 ||
            response.compressionState ==
                HttpClientResponseCompressionState.decompressed
        ? null
        : response.contentLength;
    if (useExisting && await downloadedFile.exists()) {
      final length = await downloadedFile.length();
      if (fullContentLength == null || length == fullContentLength) {
        return downloadedFile;
      } else {
        useExisting = false;
      }
    }

    final File tempDownloadedFile = File('${downloadedFile.path}.part');

    // If there is already a temp file, a download may already be in progress - account for this (see #2073)
    final bool tempFileExists = await tempDownloadedFile.exists();
    if (tempFileExists && useExisting) {
      final result = await _waitForConcurrentDownload(
        tempDownloadedFile,
        downloadedFile,
        logs,
        cancellationToken,
      );
      if (result != null) return result;
    }

    // If the range feature is not available (or you need to start a ranged req from 0),
    // complete the already-started request, else cancel it and start a ranged request,
    // and open the file for writing in the appropriate mode
    int rangeStart = 0;
    if (useExisting && rangeFeatureEnabled && fullContentLength != null) {
      try {
        rangeStart = await tempDownloadedFile.length();
      } on FileSystemException {
        // No resumable partial file.
      }
    }
    if (fullContentLength != null && rangeStart >= fullContentLength) {
      rangeStart = 0;
    }
    bool sentRangeRequest = false;
    if (rangeFeatureEnabled && fullContentLength != null && rangeStart > 0) {
      reqHeaders.addAll({
        'range': 'bytes=$rangeStart-${fullContentLength - 1}',
      });
      // Only a resume needs a second request. Cancel the initial body without
      // downloading it, then reopen at the partial file's byte offset.
      await response.listen((_) {}).cancel();
      hopClient?.close(force: true);
      response = await sendRequest();
      sentRangeRequest = true;
    }
    // If we requested a byte range to resume a partial download but the server
    // ignored it and returned the full file (200 instead of 206 Partial
    // Content), appending would corrupt the file - discard the partial data and
    // start the download over from the beginning.
    if (sentRangeRequest && response.statusCode == HttpStatus.ok) {
      rangeStart = 0;
      fullContentLength =
          response.contentLength < 0 ||
              response.compressionState ==
                  HttpClientResponseCompressionState.decompressed
          ? null
          : response.contentLength;
    }
    if (sentRangeRequest && response.statusCode == HttpStatus.partialContent) {
      final contentRange = response.headers.value(
        HttpHeaders.contentRangeHeader,
      );
      final range = contentRange == null
          ? null
          : RegExp(r'^bytes (\d+)-(\d+)/(\d+)$').firstMatch(contentRange);
      if (range == null ||
          int.tryParse(range.group(1)!) != rangeStart ||
          int.tryParse(range.group(3)!) != fullContentLength ||
          int.tryParse(range.group(2)!) != fullContentLength! - 1) {
        throw ObtainiumError(
          tr('downloadFailed'),
          code: 'INVALID_CONTENT_RANGE',
        );
      }
    }
    var received = 0;
    double? progress;
    DateTime? lastProgressUpdate; // Track last progress update time
    if (rangeStart > 0 && fullContentLength != null) {
      received = rangeStart;
    }

    const downloadUIUpdateInterval = Duration(
      milliseconds: _progressUpdateIntervalMs,
    );
    const downloadBufferSizeLocal = _downloadBufferSize;

    // Check status code BEFORE finishing the download stream so we can
    // abort early on errors and avoid wasting bandwidth reading a body
    // the server already rejected.
    if (response.statusCode < 200 || response.statusCode > 299) {
      throw HttpService.errorForFailedStreamResponse(
        response,
        finalUri,
        contextUrl: url,
      );
    }

    sink = tempDownloadedFile.openWrite(
      mode: rangeStart > 0 ? FileMode.writeOnlyAppend : FileMode.writeOnly,
    );
    final downloadBuffer = BytesBuilder();
    try {
      await response
          .timeout(sourceResponseTimeout)
          .map((chunk) {
            cancellationToken?.throwIfCancelled();
            received += chunk.length;
            final now = DateTime.now();
            if (onProgress != null &&
                (lastProgressUpdate == null ||
                    now.difference(lastProgressUpdate!) >=
                        downloadUIUpdateInterval)) {
              progress = fullContentLength != null
                  ? (received / fullContentLength * 100).clamp(0, 100)
                  : _downloadProgressFallback.toDouble();
              onProgress(progress, received, fullContentLength);
              lastProgressUpdate = now;
            }
            return chunk;
          })
          .transform(
            StreamTransformer<List<int>, List<int>>.fromHandlers(
              handleData: (List<int> data, EventSink<List<int>> s) {
                downloadBuffer.add(data);
                if (downloadBuffer.length >= downloadBufferSizeLocal) {
                  s.add(downloadBuffer.takeBytes());
                }
              },
              handleDone: (EventSink<List<int>> s) {
                if (downloadBuffer.isNotEmpty) {
                  s.add(downloadBuffer.takeBytes());
                }
                s.close();
              },
            ),
          )
          .pipe(sink);
    } catch (e) {
      // Release the file handle, ignoring "file already closed" races that can
      // happen when the stream is torn down mid-write. The .part file is kept so
      // the download can be resumed later.
      try {
        await sink.close();
      } catch (_) {
        sink = null;
      }
      // Surface a cancellation as such (even if the underlying stream error was
      // a file/socket error caused by the abort) so callers handle it silently.
      if (e is CancellationException ||
          (cancellationToken?.isCancelled ?? false)) {
        throw const CancellationException();
      }
      rethrow;
    }
    await sink.close();
    sink = null;
    cancellationToken?.throwIfCancelled();
    if (fullContentLength != null && received != fullContentLength) {
      throw ObtainiumError(tr('downloadFailed'), code: 'INCOMPLETE_DOWNLOAD');
    }
    progress = null;
    if (onProgress != null) {
      onProgress(progress, null, null);
    }
    try {
      if (tempDownloadedFile.existsSync()) {
        if (downloadedFile.existsSync()) {
          try {
            tempDownloadedFile.renameSync(downloadedFile.path);
          } catch (firstErr) {
            try {
              downloadedFile.deleteSync();
              tempDownloadedFile.renameSync(downloadedFile.path);
            } catch (secondErr) {
              unawaited(
                logs?.add(
                  'Rename of temp download failed: $firstErr / $secondErr. Temp file left at ${tempDownloadedFile.path}',
                  level: LogLevel.warning,
                ),
              );
            }
          }
        } else {
          tempDownloadedFile.renameSync(downloadedFile.path);
        }
      }
    } on FileSystemException {
      // File disappeared between existence check and operation.
      // The temp file may have been cleaned up by another process.
      // Return the downloaded file if it still exists; otherwise the
      // caller will re-download.
      if (!downloadedFile.existsSync() && !tempDownloadedFile.existsSync()) {
        rethrow;
      }
    }
    return downloadedFile;
  } catch (_) {
    cancellationToken?.throwIfCancelled();
    rethrow;
  } finally {
    cancellationToken?.removeListener(abortDownload);
    responseClient.close(force: true);
    hopClient?.close(force: true);
    unawaited(
      sink?.close().catchError((_) {
        logs?.add('Failed to close download sink', level: LogLevel.warning);
      }),
    );
  }
}

/// Best-effort probe of a download's size via its Content-Length header. Returns
/// null when the server doesn't report it (or the request fails), so callers can
/// treat the size as unknown ("when possible").
Future<int?> getDownloadSize(
  String url, {
  Map<String, String>? headers,
  bool allowInsecure = false,
  bool allowInsecureRedirects = false,
  bool certificatePinning = false,
}) async {
  HttpClient? client;
  try {
    final streamed = await _probeRequest(
      url,
      headers,
      allowInsecure: allowInsecure,
      allowInsecureRedirects: allowInsecureRedirects,
      certificatePinning: certificatePinning,
    );
    client = streamed.value.key;
    final HttpClientResponse response = streamed.value.value;
    if (response.statusCode < 200 || response.statusCode >= 300) {
      return null;
    }
    // -1 when unknown; a transparently decompressed body has no usable length.
    final int length = response.contentLength;
    return length > 0 &&
            response.compressionState !=
                HttpClientResponseCompressionState.decompressed
        ? length
        : null;
  } on SocketException {
    return null;
  } on TimeoutException {
    return null;
  } on ClientException {
    return null;
  } on HandshakeException {
    return null;
  } on HttpException {
    return null;
  } on ObtainiumError {
    // A refused redirect (e.g. HTTPS to HTTP) or too many redirects.
    return null;
  } catch (e) {
    unawaited(
      LogsProvider().add(
        'Unexpected error in getDownloadSize: $e',
        level: LogLevel.error,
      ),
    );
    return null;
  } finally {
    client?.close(force: true);
  }
}

Future<List<PackageInfo>> getAllInstalledInfo({bool light = false}) async {
  try {
    final packages = await NativeFeatures._deviceAppsChannel.invokeListMethod(
      'getInstalledPackageInfos',
      {'includeSigningCertificates': !light},
    );
    return packages
            ?.map((entry) => PackageInfoImpl(Map<String, dynamic>.from(entry)))
            .toList() ??
        [];
  } on MissingPluginException {
    // Headless engines do not have MainActivity's channel.
    return await packageManager.getInstalledPackages(
          flags: light ? packageInfoFlagsLight : packageInfoFlags,
        ) ??
        [];
  }
}

/// How an app about to be added will be named and drawn once saved; see
/// [AppsProviderLifecycle.newAppLook].
class NewAppLook {
  const NewAppLook({required this.name, this.icon, this.downloadedIcon});

  final String name;
  final Uint8List? icon;

  /// [icon], when it was downloaded for this and isn't stored yet. Adding the
  /// app stores it ([AppsProviderLifecycle.storeDeducedAppIcon]) rather than
  /// downloading it again.
  final Uint8List? downloadedIcon;
}

/// [app], just fetched, with how its installed version is read recorded, as
/// Add app has always saved it (see [AppsProvider.addNewListing]).
///
/// A track-only app takes its installed version from the device, or is marked
/// as not knowing its package yet. Otherwise, an app whose version can't be
/// compared with the installed one starts as up to date.
Future<App> appPreparedForAdding(App app) async {
  app.additionalSettings['useVersionCodeAsOSVersion'] =
      app.versionDetectionMode == VersionDetectionMode.versionCode;
  if (app.additionalSettings['trackOnly'] == true) {
    app = app.copyWith(installedVersion: null);
    if (isTempId(app)) {
      app.additionalSettings['trackOnlyTemporaryPackageId'] = true;
      app.additionalSettings['trackOnlyUndeterminedInstalledVersion'] = true;
    } else {
      app.additionalSettings['trackOnlyTemporaryPackageId'] = false;
      final installedInfo = await getInstalledInfo(app.id, printErr: false);
      if (installedInfo != null) {
        app = app.copyWith(
          installedVersion: app.usesVersionCodeAsOsVersion
              ? installedInfo.versionCode.toString()
              : installedInfo.versionName,
        );
        app.additionalSettings['trackOnlyUndeterminedInstalledVersion'] = false;
      } else {
        app.additionalSettings['trackOnlyUndeterminedInstalledVersion'] = true;
      }
    }
  } else if (!app.usesStandardVersionDetection &&
      // An app added without a check (D10) has no real latest version yet;
      // pinning "installed = Unknown" would show a false update after its
      // first real check.
      !hasOnlyPlaceholderApks(app)) {
    app = app.copyWith(installedVersion: app.latestVersion);
  }
  return app;
}

Future<PackageInfo?> getInstalledInfo(
  String? packageName, {
  bool printErr = true,
  bool light = true,
  bool includeOwnDebugBuild = false,
  bool throwOnError = false,
}) async {
  if (packageName != null) {
    // In debug builds the running app is `<id>.debug`; when asked, try that
    // first so first-run self-add finds the locally-installed debug build.
    final List<String> namesToTry = <String>[packageName];
    if (kDebugMode && includeOwnDebugBuild && packageName == obtainiumId) {
      namesToTry.insert(0, '$obtainiumId.debug');
    }
    try {
      for (final String name in namesToTry) {
        PackageInfo? info;
        try {
          final data = await NativeFeatures._deviceAppsChannel.invokeMapMethod(
            'getInstalledPackageInfo',
            {'packageName': name, 'includeSigningCertificates': !light},
          );
          if (data != null) {
            info = PackageInfoImpl(Map<String, dynamic>.from(data));
          }
        } on MissingPluginException {
          // Preserve the headless-engine fallback: this pinned plugin's
          // getPackageInfo does not catch native NameNotFoundException.
          // MainActivity's worker handles absence safely and uses targeted
          // queries; without it, enumerate once for all candidate names.
          final installed = await getAllInstalledInfo(light: light);
          for (final candidate in namesToTry) {
            for (final package in installed) {
              if (package.packageName == candidate) return package;
            }
          }
          return null;
        }
        if (info != null) return info;
      }
    } catch (e) {
      if (printErr) {
        debugPrint('getInstalledInfo($packageName): $e');
      }
      if (throwOnError) rethrow;
    }
  }
  return null;
}

Future<Directory> getAppStorageDir() async {
  try {
    final extDir = await getExternalStorageDirectory();
    if (extDir != null) {
      if (!extDir.existsSync()) {
        extDir.createSync(recursive: true);
      }
      return extDir;
    }
  } catch (_) {}
  return await getApplicationDocumentsDirectory();
}

/// The external cache directory on the same volume as [primaryExternal] (the
/// app's primary external files directory), or null when none is.
///
/// `getExternalCacheDirectories()` lists every volume's cache, and the first
/// one isn't always on the primary volume. An APK cached on an SD card can't
/// be shared with an installer, because the FileProvider's external paths
/// only cover primary storage (upstream #3356).
Directory? selectPrimaryExternalCache(
  List<Directory>? cacheDirs,
  Directory? primaryExternal,
) {
  if (cacheDirs == null || cacheDirs.isEmpty || primaryExternal == null) {
    return null;
  }
  final String primaryDataDir = primaryExternal.absolute.parent.parent.path;
  for (final Directory dir in cacheDirs) {
    if (dir.absolute.parent.parent.path == primaryDataDir) {
      return dir;
    }
  }
  return null;
}

/// The listing in [listings] that already tracks [app]'s package from the same
/// store, or null when that store is free.
///
/// The same package from a *different* store is allowed, so this - not the
/// package ID alone - is what decides whether adding, renaming, or swapping an
/// app would duplicate a listing. [ignoreKey] drops one listing from the
/// comparison, for when an existing listing is being edited and so must not
/// collide with itself.
///
/// Only [ignoreKey] excuses a listing: an app being *added* carries no listing
/// ID yet, so its key is the bare package ID, which is also the key of the
/// package's first listing. Excusing that key implicitly (rather than only when
/// a caller asks for it) hid the one listing every duplicate add collides with,
/// so re-adding an already tracked store silently created a second record.
AppInMemory? sameStoreListingIn(
  AppListings listings,
  App app, {
  String? ignoreKey,
}) {
  final String storeIdentity = storeIdentityForApp(app);
  for (final AppInMemory listing in listings.listingsForPackage(app.id)) {
    if (ignoreKey != null && listing.listingKey == ignoreKey) continue;
    if (storeIdentityForApp(listing.app) == storeIdentity) return listing;
  }
  return null;
}

/// The duplicate error for a listing that collides with [existing], naming it
/// (upstream #3038).
ObtainiumError appAlreadyAddedError(AppInMemory existing) => ObtainiumError(
  '${tr('appAlreadyAdded')}: ${existing.name} (${existing.app.id})',
);

/// Returns [app] carrying the listing ID it should be stored under in
/// [listings].
///
/// The first listing of a package keeps a null listing ID (key = package ID).
/// Any further store for that package gets a stable `package@Source` ID,
/// suffixed if that is somehow taken, so the two records never collide.
App allocateListingIdIn(AppListings listings, App app) {
  if (app.listingId != null) return app;
  if (!listings.containsListingKey(app.id)) return app;
  final String base = appListingKey(app.id, sourceIdentifierForApp(app));
  if (!listings.containsListingKey(base)) return app.copyWith(listingId: base);
  for (int suffix = 2; ; suffix++) {
    final String candidate = '$base$appListingKeySeparator$suffix';
    if (!listings.containsListingKey(candidate)) {
      return app.copyWith(listingId: candidate);
    }
  }
}

/// Null requests a full reconciliation; an empty list means no reload work.
List<String>? appIdsForResumeReload({
  required DateTime now,
  required DateTime? lastFullLoad,
  required bool diskChanged,
  required bool backgroundSaved,
  required List<String>? changedPackages,
  required Set<String> trackedIds,
}) {
  if (backgroundSaved ||
      diskChanged ||
      changedPackages == null ||
      lastFullLoad == null ||
      now.difference(lastFullLoad) >=
          AppsProvider.fullResumeReconciliationInterval) {
    return null;
  }
  return changedPackages.toSet().where(trackedIds.contains).toList();
}

typedef AppPageError = ({
  String? title,
  String message,
  AppFixTarget? fixTarget,
});

class AppsProvider with ChangeNotifier {
  // Static, app-lifetime cross-instance save-notification bus; intentionally
  // never closed. The foreground instance subscribes so it can detect saves
  // made by background tasks and reload as needed.
  // ignore: close_sinks
  static final StreamController<void> _eventsController =
      StreamController<void>.broadcast();

  // In memory App state (should always be kept in sync with local storage versions)
  final AppListings apps = AppListings();
  bool loadingApps = false;

  // Active per-app download cancellation tokens, keyed by app ID.
  final Map<String, CancellationToken> _downloadCancellations = {};

  /// Non-null when the provider failed to initialize. Callers can check this
  /// before assuming the provider is in a usable state.
  String? initError;

  /// Non-null while a [checkUpdates] batch is in flight. Batches never overlap:
  /// a later call waits for this one to finish, then checks its own IDs.
  Completer<List<App>>? updateCheckCompleter;

  /// Counts started [checkUpdates] batches, so a refresh queued behind one
  /// can tell when its own batch has started.
  int updateCheckBatch = 0;
  final ValueNotifier<ProgressBarState> refreshProgressNotifier = ValueNotifier(
    const ProgressIdle(),
  );
  ProgressBarState get refreshProgress => refreshProgressNotifier.value;
  set refreshProgress(ProgressBarState value) =>
      refreshProgressNotifier.value = value;

  /// The running [checkUpdates] batch's cancellation, or null when none runs
  /// (upstream #698). Cancelling lets the apps already being checked finish
  /// and leaves the rest for the next check. ObtainX triggers it from the Stop
  /// action of the "checking for updates" notification (v1.7.5 sync U1).
  CancellationToken? updateCheckCancellation;

  /// Stops the running update check, if any. See [updateCheckCancellation].
  void cancelUpdateCheck() => updateCheckCancellation?.cancel();
  LogsProvider logs = LogsProvider();
  late final UpdateHistoryProvider updateHistory;

  int _cachedPendingUpdateCount = 0;
  bool _pendingUpdateCountDirty = true;
  int appsListRevision = 0;

  // Serializes concurrent loadApps() calls without busy-waiting.
  Completer<void>? appsLoadingCompleter;

  // Completes once the launch-time loadApps() has run, or init has finished or
  // failed without one. See [waitForInitialLoad].
  final Completer<void> _initialLoadDone = Completer<void>();

  // Coalesces bursts of saveApps()/removeApps() into a single auto-export.
  Timer? _autoExportDebounce;
  DateTime? _autoExportFirstPendingAt;
  bool _autoExportRunning = false;

  // Set in dispose() to guard against deferred callbacks running post-disposal.
  bool _disposed = false;

  // Tracks whether a background save occurred since the last load.
  bool _needsBgReload = false;
  StreamSubscription<void>? _eventSubscription;

  // Variables to keep track of the app foreground status (installs can't run in the background)
  bool isForeground = true;
  bool _isBg = false;
  int _foregroundResumeGeneration = 0;

  /// Watermark used by incremental full-directory loads. Public so the
  /// lifecycle extension can reuse unchanged JSON files across resumes.
  DateTime? lastFullDiskLoadAt;
  DateTime? appDirectoryModifiedAt;
  DateTime? appCheckStoreModifiedAt;
  static const fullResumeReconciliationInterval = Duration(minutes: 5);

  /// Whether this provider runs in the background (WorkManager) isolate rather
  /// than the main UI isolate.
  bool get isBg => _isBg;
  Stream<FGBGType>? foregroundStream;
  StreamSubscription<FGBGType>? foregroundSubscription;
  late final SettingsProvider settingsProvider;
  bool _lastTreatNewAssetSameVersionAsUpdate = false;
  Directory? _apkDir;
  Directory? _iconsCacheDir;
  Directory? _userAppIconsDir;
  Directory? _deducedAppIconsDir;
  Directory? cachedAppsDir;
  AppCheckStore? appCheckStore;

  // Per-app-detail-page transient error banners, keyed by app ID. Populated by
  // [setAppPageError]/[clearAppPageError]; read by the app detail page.
  final Map<String, AppPageError> appPageErrors = {};

  // Detail-page auto-check bookkeeping (see AppsProviderUpdates'
  // tryBeginDetailPageAutoCheck / finishDetailPageAutoCheck). Public so the
  // updates extension can reach them across library files.
  final Set<String> detailPageAutoChecksInFlight = <String>{};
  final Map<String, DateTime> lastDetailPageAutoCheckStartedAt =
      <String, DateTime>{};

  // Deferred "remove from ObtainX" (no uninstall) bookkeeping. The JSON is
  // stashed under app_data/pending_removal, the UI updates immediately, and the
  // disk purge fires after a short delay unless the user undoes it. Public so
  // the lifecycle extension can reach them across library files.
  final Map<String, Timer> deferredObtainiumTimers = {};

  // Packages the user explicitly asked to uninstall from the device while
  // keeping their ObtainX listing(s). Used when ACTION_PACKAGE_REMOVED lands so
  // the listing is marked uninstalled rather than deleted by
  // removeOnExternalUninstall.
  final Set<String> pendingInAppUninstallOnlyPackages = <String>{};
  final Map<String, AppInMemory> deferredObtainiumSnapshots = {};

  // Apps handed to a third-party installer that returned without confirming the
  // install. Each timer only bounds how long the row keeps showing "Installing"
  // so a dismissed installer can't leave it spinning forever - it is purely
  // cosmetic. Confirmation arrives on the system package broadcast and never
  // waits on these. Public so the install extension can reach them.
  final Map<String, Timer> thirdPartyInstallIndicatorTimers = {};

  Directory get apkDir {
    if (_apkDir == null) {
      throw StateError(
        'apkDir not initialized - wait for async init to complete',
      );
    }
    return _apkDir!;
  }

  /// Whether [iconsCacheDir] is usable yet (set by the async init).
  bool get iconsCacheDirReady => _iconsCacheDir != null;

  Directory get iconsCacheDir {
    if (_iconsCacheDir == null) {
      throw StateError(
        'iconsCacheDir not initialized - wait for async init to complete',
      );
    }
    return _iconsCacheDir!;
  }

  /// User-chosen PNG icon overrides. Lives under app storage (not [iconsCacheDir])
  /// so it survives Android "clear cache".
  Directory get userAppIconsDir {
    if (_userAppIconsDir == null) {
      throw StateError(
        'userAppIconsDir not initialized - wait for async init to complete',
      );
    }
    return _userAppIconsDir!;
  }

  /// Icons deduced for apps whose source publishes none: extracted from a
  /// downloaded APK, or fetched from another store's listing. Lives under app
  /// storage (not [iconsCacheDir]) because re-deriving one costs a download or
  /// a network round-trip, so Android "clear cache" must not wipe it.
  Directory get deducedAppIconsDir {
    if (_deducedAppIconsDir == null) {
      throw StateError(
        'deducedAppIconsDir not initialized - wait for async init to complete',
      );
    }
    return _deducedAppIconsDir!;
  }

  /// Count of installed apps with an actionable or attention-needed update.
  /// Data mutations invalidate the cache; download/icon progress notifications
  /// do not need to rescan the entire collection.
  int get pendingUpdateCount {
    if (_pendingUpdateCountDirty) {
      _cachedPendingUpdateCount = findExistingUpdates(
        installedOnly: true,
        excludeOnDemandOnly: true,
        includeVersionOrderUncertain: true,
      ).length;
      _pendingUpdateCountDirty = false;
    }
    return _cachedPendingUpdateCount;
  }

  void markAppsChanged() {
    appsListRevision++;
    _pendingUpdateCountDirty = true;
    // Any change to the app set or its check timestamps invalidates the cached
    // due time; the next background wake-up recomputes it from the real apps.
    settingsProvider.bgNextCheckDue = null;
  }

  /// Records a transient error banner for [appId]'s detail page.
  void setAppPageError(String appId, Object error, {String? title}) {
    appPageErrors[appId] = (
      title: title,
      message: error.toString(),
      fixTarget: resolveErrorFixTarget(error),
    );
    notifyListeners();
  }

  /// Clears any transient error banner for [appId]'s detail page.
  void clearAppPageError(String appId) {
    if (appPageErrors.remove(appId) != null) {
      notifyListeners();
    }
  }

  Iterable<AppInMemory> getAppValues() {
    _reloadIfBgSaved();
    return apps.values;
  }

  void _reloadIfBgSaved() {
    if (!_needsBgReload) return;
    _needsBgReload = false;
    loadApps().catchError((e) {
      unawaited(
        logs.add(
          'Reload after background save failed: $e',
          level: LogLevel.error,
        ),
      );
    });
  }

  Future<void> refreshAppsOnResume() async {
    await waitForAppsToLoad();
    final directory = await getAppsDir();
    final modified = (await directory.stat()).modified;
    final checkStoreModified = await appCheckStore?.modified();
    List<String>? changedPackages;
    try {
      changedPackages = await NativeFeatures._deviceAppsChannel
          .invokeListMethod<String>('consumePackageChanges');
    } on MissingPluginException {
      // Older native hosts and background engines retain full reconciliation.
    } on PlatformException {
      // A failed journal read is not evidence that no packages changed.
    }
    final reloadIds = appIdsForResumeReload(
      now: DateTime.now(),
      lastFullLoad: lastFullDiskLoadAt,
      diskChanged:
          appDirectoryModifiedAt != modified ||
          appCheckStoreModifiedAt != checkStoreModified,
      backgroundSaved: _needsBgReload,
      changedPackages: changedPackages,
      trackedIds: apps.values.map((listing) => listing.app.id).toSet(),
    );
    try {
      if (reloadIds == null) {
        _needsBgReload = false;
        await loadApps(silent: true);
        return;
      }
      for (final id in reloadIds) {
        await loadApps(singleId: id, silent: true);
      }
    } catch (_) {
      // The native journal was consumed. Retry with a full scan next time.
      _needsBgReload = true;
      rethrow;
    }
  }

  /// Public wrapper around the protected [notifyListeners] so the provider's
  /// part-file extensions can request listeners to rebuild.
  void notify() => notifyListeners();

  /// Registers a cancellation token for an in-flight download of [appId].
  CancellationToken registerDownloadCancellation(String appId) {
    final token = CancellationToken();
    _downloadCancellations[appId] = token;
    return token;
  }

  /// Clears the cancellation token once a download of [appId] finishes.
  void clearDownloadCancellation(String appId) {
    _downloadCancellations.remove(appId);
  }

  /// Requests cancellation of an ongoing download for [appId], if any.
  void cancelDownload(String appId) {
    if (_disposed) return;
    _downloadCancellations[appId]?.cancel();
    final entry = apps[appId];
    if (entry != null && entry.downloadProgress != null) {
      entry.downloadProgress = null;
    }
    notify();
  }

  /// Waits for any in-flight [loadApps] to finish, so concurrent callers
  /// serialize instead of busy-waiting on a polling loop.
  Future<void> waitForAppsToLoad() async {
    final completer = appsLoadingCompleter;
    if (completer != null) {
      await completer.future;
      await waitForAppsToLoad();
    }
  }

  /// Waits for the launch-time [loadApps], including the stretch of init
  /// before it starts, when [waitForAppsToLoad] has nothing to wait on yet.
  ///
  /// For UI entry points that can run on a cold start - a deep link above
  /// all - which would otherwise read the still-empty library as the real one.
  /// Not for anything that init itself awaits, which would deadlock.
  Future<void> waitForInitialLoad() async {
    await _initialLoadDone.future;
    await waitForAppsToLoad();
  }

  /// Schedules a debounced automatic export. Coalesces the many per-app
  /// save/remove operations that happen in bursts into a single export.
  /// No-op (cheaply returns) if auto-export is disabled inside [export].
  void scheduleAutoExport() {
    if (_disposed || !settingsProvider.autoExportOnChanges) return;
    final now = DateTime.now();
    _autoExportFirstPendingAt ??= now;
    _autoExportDebounce?.cancel();
    // Save batches arrive every three seconds during a refresh. Wait until the
    // operation finishes, but still checkpoint at least every thirty seconds.
    final remaining =
        const Duration(seconds: 30) -
        now.difference(_autoExportFirstPendingAt!);
    final delay = updateCheckCompleter == null
        ? const Duration(seconds: 2)
        : (remaining.isNegative ? Duration.zero : remaining);
    _autoExportDebounce = Timer(delay, () async {
      if (_disposed || _autoExportRunning) return;
      _autoExportFirstPendingAt = null;
      _autoExportRunning = true;
      try {
        await export(isAuto: true);
      } catch (error) {
        unawaited(
          logs.add('Auto-export failed: $error', level: LogLevel.warning),
        );
      } finally {
        _autoExportRunning = false;
        if (_autoExportFirstPendingAt != null) scheduleAutoExport();
      }
    });
  }

  void finishPendingAutoExport() {
    if (_autoExportFirstPendingAt != null) scheduleAutoExport();
  }

  AppsProvider({
    bool isBg = false,
    SettingsProvider? settingsProvider,
    LogsProvider? logsProvider,
    UpdateHistoryProvider? updateHistoryProvider,
  }) {
    _isBg = isBg;
    this.settingsProvider = settingsProvider ?? SettingsProvider();
    _lastTreatNewAssetSameVersionAsUpdate =
        this.settingsProvider.treatNewAssetSameVersionAsUpdate;
    this.settingsProvider.addListener(_onSettingsProviderChanged);
    logs = logsProvider ?? LogsProvider();
    updateHistory = updateHistoryProvider ?? UpdateHistoryProvider();
    // Subscribe to changes in the app foreground status
    foregroundStream = FGBGEvents.instance.stream.asBroadcastStream();
    foregroundSubscription = foregroundStream?.listen((event) async {
      isForeground = event == FGBGType.foreground;
      final generation = ++_foregroundResumeGeneration;
      if (isForeground) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
        if (!isForeground ||
            _disposed ||
            generation != _foregroundResumeGeneration) {
          return;
        }
        try {
          await refreshAppsOnResume();
        } catch (error) {
          _needsBgReload = true;
          unawaited(
            logs.add(
              'Foreground reconciliation failed: $error',
              level: LogLevel.warning,
            ),
          );
        }
      }
    });
    if (!_isBg) {
      _eventSubscription = _eventsController.stream.listen((_) {
        _needsBgReload = true;
      });
      // Let the download notification's Cancel action reach this provider,
      // including taps routed through the FLN background isolate.
      NativeFeatures.registerDownloadCancelHandler(
        cancelDownload,
        onUpdateCheckStop: cancelUpdateCheck,
      );
      NotificationsProvider.onDownloadCancelRequested = cancelDownload;
      NotificationsProvider.listenForDownloadCancelFromMain();
      // Let the download-complete notification's Install action hand the
      // release asset it just downloaded off to the system installer.
      NotificationsProvider.onInstallDownloadedFileRequested =
          installDownloadedAssetFile;
      // Record third-party installs as soon as the system confirms them, instead
      // of only when the handoff session manages to report success (#222).
      listenForThirdPartyInstallResults();
    }
    () async {
      await this.settingsProvider.initializeSettings();
      _lastTreatNewAssetSameVersionAsUpdate =
          this.settingsProvider.treatNewAssetSameVersionAsUpdate;
      Directory? cacheRoot;
      try {
        cacheRoot = selectPrimaryExternalCache(
          await getExternalCacheDirectories(),
          await getExternalStorageDirectory(),
        );
      } catch (_) {}
      // Upstream #3488 (v1.7.5 sync D-05): an external cache some ROMs can't
      // write to falls back to the internal cache (its `apks` and `icons`
      // folders), which the FileProvider shares too (`internal_cache` in
      // file_paths.xml). Before, createSync threw here and the whole init
      // failed, so no app loaded. [cacheRoot] stays the primary volume's cache
      // (#3356).
      final cacheDirs = resolveCacheDirectories(
        externalCacheRoot: cacheRoot,
        internalCacheRoot: await getApplicationCacheDirectory(),
      );
      _apkDir = cacheDirs.apkDir;
      _iconsCacheDir = cacheDirs.iconsDir;
      _userAppIconsDir = Directory(
        '${(await getAppStorageDir()).path}/user_icons',
      );
      if (!_userAppIconsDir!.existsSync()) {
        _userAppIconsDir!.createSync(recursive: true);
      }
      _deducedAppIconsDir = Directory(
        '${(await getAppStorageDir()).path}/deduced_icons',
      );
      if (!_deducedAppIconsDir!.existsSync()) {
        _deducedAppIconsDir!.createSync(recursive: true);
      }
      if (!isBg) {
        await loadApps();
        _completeInitialLoad();
        // One-shot legacy user-icon migration: kept OFF the cold-start critical
        // path so it never delays the first app-list render. It also self-skips
        // on later launches via a prefs flag (see the method).
        unawaited(migrateUserIconsFromLegacyCacheDir());
        final cutoff = DateTime.now().subtract(const Duration(days: 7));
        await for (var entity in apkDir.list()) {
          if (entity is File &&
              entity.path.endsWith('.part') &&
              (await entity.stat()).modified.isBefore(cutoff)) {
            if (!areDownloadsRunning()) {
              await entity.delete();
            }
          }
        }
      } else {
        await migrateUserIconsFromLegacyCacheDir();
      }
      _completeInitialLoad();
    }().catchError((e) {
      initError = e.toString();
      _completeInitialLoad();
      unawaited(
        logs.add('AppsProvider async init error: $e', level: LogLevel.error),
      );
    });
  }

  void _completeInitialLoad() {
    if (!_initialLoadDone.isCompleted) _initialLoadDone.complete();
  }

  void _onSettingsProviderChanged() {
    if (_disposed) return;
    final bool currentFlag = settingsProvider.treatNewAssetSameVersionAsUpdate;
    if (currentFlag != _lastTreatNewAssetSameVersionAsUpdate) {
      _lastTreatNewAssetSameVersionAsUpdate = currentFlag;
      markAppsChanged();
      notify();
    }
  }

  @override
  void dispose() {
    settingsProvider.removeListener(_onSettingsProviderChanged);
    // Unhook the static notification callbacks only while they still point at
    // this instance, and stop its in-flight downloads (upstream 8c33f251).
    if (NotificationsProvider.onDownloadCancelRequested == cancelDownload) {
      NotificationsProvider.onDownloadCancelRequested = null;
    }
    if (NotificationsProvider.onInstallDownloadedFileRequested ==
        installDownloadedAssetFile) {
      NotificationsProvider.onInstallDownloadedFileRequested = null;
    }
    for (final CancellationToken token in _downloadCancellations.values) {
      token.cancel();
    }
    _downloadCancellations.clear();
    _disposed = true;
    foregroundSubscription?.cancel();
    _autoExportDebounce?.cancel();
    _eventSubscription?.cancel();
    if (!_isBg) {
      stopListeningForThirdPartyInstallResults();
    }
    for (final Timer timer in deferredObtainiumTimers.values) {
      timer.cancel();
    }
    deferredObtainiumTimers.clear();
    for (final Timer timer in thirdPartyInstallIndicatorTimers.values) {
      timer.cancel();
    }
    thirdPartyInstallIndicatorTimers.clear();
    refreshProgressNotifier.dispose();
    // Pending JSON under app_data/pending_removal is intentionally left on disk;
    // the next loadApps commits the removal for any id without a live deferral.
    super.dispose();
  }

  /// Returns [app] carrying the listing ID it should be stored under in the
  /// library; see [allocateListingIdIn].
  App withAllocatedListingId(App app) => allocateListingIdIn(apps, app);

  Future<List<List<String>>> addAppsByURL(
    List<String> urls, {
    AppSource? sourceOverride,
  }) async {
    final List<dynamic> results = await SourceProvider().getAppsByURLNaive(
      urls,
      alreadyAddedUrls: apps.values.map((e) => e.app.url).toSet(),
      sourceOverride: sourceOverride,
      includePrereleases: settingsProvider.includePrereleasesByDefault,
    );
    final List<App> pps = results[0];
    final Map<String, dynamic> errorsMap = results[1];
    for (var app in pps) {
      final AppInMemory? existingListing = sameStoreListingIn(apps, app);
      if (existingListing != null) {
        // Name the listing it collides with (upstream #3038); the error is
        // already keyed by the package id.
        errorsMap.addAll({
          app.id: '${tr('appAlreadyAdded')}: ${existingListing.name}',
        });
      } else {
        await saveApps([withAllocatedListingId(app)], onlyIfExists: false);
      }
    }
    final List<List<String>> errors = errorsMap.keys
        .map((e) => [e, errorsMap[e].toString()])
        .toList();
    return errors;
  }

  /// Saves [app], just fetched by [SourceProvider.getApp], as a new listing,
  /// and returns it as saved. Add app's own steps, shared so that every way of
  /// adding an app ends the same: [appPreparedForAdding], then saved under its
  /// own listing ID and put in any matching smart folders.
  Future<App> addNewListing(App app) async {
    // Tracking this package from a second store needs its own listing ID
    // so the two records never overwrite each other.
    app = withAllocatedListingId(await appPreparedForAdding(app));
    await saveApps([app], onlyIfExists: false);
    final App? liveApp = apps[app.listingKey]?.app;
    if (liveApp != null) {
      await assignMatchingFoldersToAppIfNeeded(liveApp);
    }
    return app;
  }

  /// Saves apps already fetched for an add ([SourceProvider.getAppByURLNaive])
  /// through [addNewListing], skipping any whose store listing is tracked by
  /// now. Returns those saved.
  ///
  /// [downloadedIcons], by package ID, are the icons already downloaded to
  /// show them ([NewAppLook.downloadedIcon]); they're kept as the apps' icons
  /// instead of being downloaded again.
  Future<List<App>> addFetchedApps(
    List<App> fetched, {
    Map<String, Uint8List> downloadedIcons = const {},
  }) async {
    final List<App> added = [];
    for (final App app in fetched) {
      if (sameStoreListingIn(apps, app) != null) continue;
      final App listing = await addNewListing(app);
      final Uint8List? icon = downloadedIcons[listing.id];
      if (icon != null) await storeDeducedAppIcon(listing.id, icon);
      added.add(listing);
    }
    return added;
  }
}

/// Acquires a non-blocking cross-isolate lock file named [lockFileName] in
/// [lockDirectory] (defaulting to [Directory.systemTemp]). Returns `true` if
/// [action] ran, or `false` if another live isolate already holds the lock.
///
/// A lock file older than [staleAfter] is treated as orphaned (e.g., from an
/// OOM-killed worker) and replaced.
@visibleForTesting
Future<bool> tryRunWithExclusiveLockFile({
  required String lockFileName,
  required Future<void> Function() action,
  Directory? lockDirectory,
  Duration staleAfter = const Duration(minutes: 15),
}) async {
  final Directory dir = lockDirectory ?? Directory.systemTemp;
  final File lockFile = File('${dir.path}/$lockFileName');
  bool acquired = false;

  for (int attempt = 0; attempt < 2 && !acquired; attempt++) {
    try {
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      lockFile.createSync(exclusive: true);
      acquired = true;
    } on PathExistsException {
      bool removedStale = false;
      try {
        final DateTime modified = lockFile.lastModifiedSync();
        if (DateTime.now().difference(modified) > staleAfter) {
          lockFile.deleteSync();
          removedStale = true;
        }
      } on FileSystemException {
        // Lock was already released by the other isolate; retry once.
        removedStale = true;
      }
      if (!removedStale) {
        return false;
      }
    } on FileSystemException {
      // Directory unwritable or transient FS error; run anyway rather than
      // disabling the guarded operation.
      break;
    }
  }

  try {
    await action();
    return true;
  } finally {
    if (acquired) {
      try {
        if (lockFile.existsSync()) {
          lockFile.deleteSync();
        }
      } on FileSystemException {
        // Ignore cleanup races.
      }
    }
  }
}

/// Acquires a non-blocking cross-isolate lock file so concurrent WorkManager
/// and foreground-service wakes never run [bgUpdateCheck] at the same time
/// (#445).
@visibleForTesting
Future<bool> tryRunWithBgUpdateLock({
  required Future<void> Function() action,
  Directory? lockDirectory,
  Duration staleAfter = const Duration(minutes: 15),
}) => tryRunWithExclusiveLockFile(
  lockFileName: '.obtainx_bg_update.lock',
  action: action,
  lockDirectory: lockDirectory,
  staleAfter: staleAfter,
);

/// Acquires a non-blocking cross-isolate lock file so the UI engine and a
/// background engine never race on deleting and writing `-auto.json` exports
/// simultaneously (#446).
Future<bool> tryRunWithAutoExportLock({
  required Future<void> Function() action,
  Directory? lockDirectory,
  Duration staleAfter = const Duration(minutes: 5),
}) => tryRunWithExclusiveLockFile(
  lockFileName: '.obtainx_auto_export.lock',
  action: action,
  lockDirectory: lockDirectory,
  staleAfter: staleAfter,
);

/// Whether a run that may only check held back an install a later run could
/// do: a pending update a background run would install silently. Updates that
/// need the user (several APKs to choose from, an app exempt from background
/// updates, an installer that can't go silent) never install in the
/// background, so they must not keep every 15-minute wake-up loading in full
/// (#317).
Future<bool> _anySilentlyInstallableUpdatePending(
  AppsProvider appsProvider,
) async {
  for (final String id in appsProvider.findExistingUpdates(
    installedOnly: true,
    excludeOnDemandOnly: true,
  )) {
    final App? app = appsProvider.apps[id]?.app;
    if (app != null && await appsProvider.canInstallSilentlyInBackground(app)) {
      return true;
    }
  }
  return false;
}

/// Installs [appIds] silently, and returns whether any of them is still
/// waiting afterwards (postponed because the screen is on, or failed), so the
/// next wake-up tries again.
Future<bool> _runBGInstallMode(
  List<String> appIds,
  AppsProvider appsProvider,
  NotificationsProvider notificationsProvider,
  LogsProvider logs,
) async {
  unawaited(logs.add('BG install task: Started.'));
  if (appIds.isEmpty) {
    unawaited(logs.add('BG install task: No pending installs.'));
    return false;
  }
  if (await NativeFeatures.isDeviceInteractive()) {
    unawaited(
      logs.add(
        'BG install task: Device is active (screen on). Postponing background installations.',
      ),
    );
    return true;
  }
  unawaited(
    logs.add('BG install task: Installing ${appIds.length} apps silently.'),
  );
  bool failed = false;
  try {
    await appsProvider.downloadAndInstallLatestApps(
      appIds,
      null,
      notificationsProvider: notificationsProvider,
      forceParallelDownloads: true,
    );
  } catch (e) {
    if (e is MultiAppMultiError) {
      // The apps that did install are no longer pending, so the next wake-up
      // attempts only the ones that failed.
      failed = true;
      e.idsByErrorString.forEach((key, value) {
        // Logged as well as notified: otherwise a failed download reads as a
        // clean "Done installing updates" in the log (#317).
        unawaited(
          logs.add(
            'BG install task: Failed: ${e.errorsAppsString(key, value)}',
            level: LogLevel.warning,
          ),
        );
      });
      // One notification for the whole run, listing every error group
      // (upstream #3362), instead of one per group stacking in the tray.
      // Install failures keep their own type: upstream posts them as check
      // errors.
      unawaited(
        notificationsProvider.notify(
          ErrorInstallingUpdatesNotification(e.notificationErrorString()),
        ),
      );
    } else {
      unawaited(logs.add('Fatal error in BG install task: ${e.toString()}'));
      rethrow;
    }
  }
  unawaited(logs.add('BG install task: Done installing updates.'));
  return failed;
}

/// Background update check and installation orchestrator.
///
/// In "update mode" (toCheck is non-empty): checks [toCheck] apps in parallel,
/// notifies the user of any non-silent updates, and retries failed checks.
///
/// In "install mode" (toCheck is empty): downloads and silently installs all
/// pending updates, placing Obtainium last in the install queue.
Future<void> bgUpdateCheck(
  String taskId,
  Map<String, dynamic>? params, {
  LogsProvider? logs,
  NotificationsProvider? notifs,
  SettingsProvider? settings,
  bool forceAll = false,
  Future<void> Function()? onWorkStarted,
}) async {
  final bgLogs = logs ?? LogsProvider();
  WidgetsFlutterBinding.ensureInitialized();
  params ??= {};
  final SettingsProvider settingsProvider = settings ?? SettingsProvider();
  await settingsProvider.initializeSettings();

  // This task wakes every 15 minutes, not once per update interval, so most
  // wake-ups have nothing to do: no check is due and no background install is
  // waiting (see [bgNextCheckDue], cleared while one is). Deciding that first,
  // before loading translations or any app record, keeps those wake-ups to a
  // settings read and one log line. Skipping the app records also avoids the
  // check timestamp database, whose contention made a concurrent foreground
  // load wait on a lock. An explicit request (manual check, or a retry carrying
  // its own list) always proceeds.
  final DateTime? nextDue = settingsProvider.bgNextCheckDue;
  if (!forceAll &&
      params['toCheck'] == null &&
      nextDue != null &&
      DateTime.now().isBefore(nextDue)) {
    unawaited(
      bgLogs.add('BG task $taskId: Nothing due before $nextDue; skipped.'),
    );
    return;
  }

  Future<void> runLockedBody() async {
    await _bgUpdateCheckBody(
      taskId,
      params!,
      bgLogs: bgLogs,
      notifs: notifs,
      settingsProvider: settingsProvider,
      forceAll: forceAll,
      onWorkStarted: onWorkStarted,
    );
  }

  if (forceAll) {
    await runLockedBody();
    return;
  }

  final bool ran = await tryRunWithBgUpdateLock(action: runLockedBody);
  if (!ran) {
    unawaited(
      bgLogs.add(
        'BG task $taskId: Skipped (another background check is already running).',
      ),
    );
  }
}

Future<void> _bgUpdateCheckBody(
  String taskId,
  Map<String, dynamic> params, {
  required LogsProvider bgLogs,
  NotificationsProvider? notifs,
  required SettingsProvider settingsProvider,
  required bool forceAll,
  Future<void> Function()? onWorkStarted,
}) async {
  await EasyLocalization.ensureInitialized();
  await TranslationLoader.load();
  unawaited(bgLogs.add('BG task started $taskId: $params'));

  // The network and the background guards need no app record, so a wake-up
  // that may not check skips loading them.
  final netResult = await (Connectivity().checkConnectivity());
  if (netResult.contains(ConnectivityResult.none) ||
      netResult.isEmpty ||
      (netResult.contains(ConnectivityResult.vpn) && netResult.length == 1)) {
    unawaited(bgLogs.add('BG update task: No network.'));
    return;
  }

  // "While charging" means plugged in. A phone plugged in at 100% reports
  // full, and one held at a charge limit (Samsung's "Protect battery", say)
  // reports connectedNotCharging; neither is actively charging, and treating
  // them as unplugged meant installs never ran overnight. Upstream counts only
  // `charging`; keep this set.
  final bool pluggedIn = const {
    BatteryState.charging,
    BatteryState.full,
    BatteryState.connectedNotCharging,
  }.contains(await Battery().batteryState);
  // Evaluated here in both WorkManager and foreground-service mode. Only
  // WorkManager gets "do nothing" as a constraint (see main.dart's periodic
  // task registration); the foreground service wakes regardless, and used to
  // check anyway.
  final BgGuardDecision guards = evaluateBgGuards(
    wifiMode: settingsProvider.bgGuardOnWiFi,
    chargingMode: settingsProvider.bgGuardWhileCharging,
    onUnmeteredNetwork:
        netResult.contains(ConnectivityResult.wifi) ||
        netResult.contains(ConnectivityResult.ethernet),
    charging: pluggedIn,
  );
  if (guards.skipChecks) {
    if (!forceAll) {
      unawaited(
        bgLogs.add(
          'BG update task: Skipped (background guards do nothing while off '
          'Wi-Fi or unplugged).',
        ),
      );
      return;
    }
    unawaited(
      bgLogs.add('BG update task: Manual run overriding a "do nothing" guard.'),
    );
  } else if (!guards.allowInstalls) {
    unawaited(
      bgLogs.add(
        'BG update task: Background guards allow checks only, no installs.',
      ),
    );
  }
  // A manual run only checks (upstream 1b0b45e9).
  final bool canInstall = canInstallInBackground(
    forceAll: forceAll,
    decision: guards,
  );
  if (forceAll) {
    unawaited(
      bgLogs.add('BG update task: Manual run: checks only, no installs.'),
    );
  }

  final NotificationsProvider notificationsProvider =
      notifs ?? NotificationsProvider();
  final AppsProvider appsProvider = AppsProvider(
    isBg: true,
    settingsProvider: settingsProvider,
    logsProvider: bgLogs,
  );

  await appsProvider.loadApps();

  if (appsProvider.settingsProvider.updateInterval == 0) {
    if (!forceAll) {
      unawaited(bgLogs.add('BG update task: Skipped (interval=0)'));
      return;
    }
    unawaited(
      bgLogs.add(
        'BG update task: Running manual check despite disabled settings',
      ),
    );
  }

  final List<MapEntry<String, int>> toCheck = <MapEntry<String, int>>[
    ...(params['toCheck']
            ?.map(
              (entry) => MapEntry<String, int>(
                entry['key'] as String,
                entry['value'] as int,
              ),
            )
            .toList() ??
        appsProvider
            .getAppsSortedByUpdateCheckTime(
              onlyCheckInstalledOrTrackOnlyApps: appsProvider
                  .settingsProvider
                  .onlyCheckInstalledOrTrackOnlyApps,
              forceAll: forceAll,
            )
            .map((e) => MapEntry(e, 0))),
  ];

  final silentlyInstallable = <String>[];
  bool workStartedNotified = false;
  Future<void> notifyWorkStarted() async {
    if (workStartedNotified) return;
    workStartedNotified = true;
    await onWorkStarted?.call();
  }

  if (toCheck.isNotEmpty) {
    await notifyWorkStarted();
    final result = await bgRunUpdateCheck(
      taskId,
      toCheck,
      appsProvider,
      notificationsProvider,
      bgLogs,
    );

    final List<App> trackOnlyToNotify = [];
    final List<App> toNotify = [];
    final List<App> reviewToNotify = [];
    for (var i = 0; i < result.updates.length; i++) {
      // checkUpdates reports "the source's version string changed", not "the
      // device is behind". Re-read the post-save app so the verdict is computed
      // from the same state the app list renders, then apply the shared update
      // predicate: without it a version reformat notifies (and silently
      // installs) an update the UI itself does not show. By listing key: an
      // app tracked from two stores shares its package id with its other
      // listing.
      final App update =
          appsProvider.apps[result.updates[i].listingKey]?.app ??
          result.updates[i];
      final bool installable = appUpdateIsUserVisible(update);
      final bool notifiable = appUpdateIsUserVisible(
        update,
        includeVersionOrderUncertain: true,
      );
      if (!installable && !notifiable) {
        unawaited(
          bgLogs.add(
            'BG update task: ${update.id} version string changed '
            '(${update.installedVersion} → ${update.latestVersion}) but no update '
            'is available for the installed build; not notifying or installing.',
          ),
        );
        continue;
      }
      if (!installable) {
        if (!update.settings.getBool('skipUpdateNotifications')) {
          reviewToNotify.add(update);
        }
        continue;
      }
      final willInstallInBackground = await appsProvider
          .canInstallSilentlyInBackground(update);
      if (!canInstall || !willInstallInBackground) {
        if (notifiable && !update.settings.getBool('skipUpdateNotifications')) {
          unawaited(
            bgLogs.add(
              'BG update task notifying for ${update.id} (canInstall $canInstall, canInstallSilentlyInBackground $willInstallInBackground).',
            ),
          );
          if (update.settings.getBool('trackOnly')) {
            trackOnlyToNotify.add(update);
          } else {
            toNotify.add(update);
          }
        }
      } else {
        // Listing keys, as [AppsProvider.findExistingUpdates] gives below.
        silentlyInstallable.add(update.listingKey);
      }
    }

    if (toNotify.isNotEmpty) {
      unawaited(notificationsProvider.notify(UpdateNotification(toNotify)));
    }
    if (trackOnlyToNotify.isNotEmpty) {
      unawaited(
        notificationsProvider.notify(
          TrackOnlyUpdateNotification(trackOnlyToNotify),
        ),
      );
    }
    if (reviewToNotify.isNotEmpty) {
      unawaited(
        notificationsProvider.notify(VersionReviewNotification(reviewToNotify)),
      );
    }

    unawaited(
      bgLogs.add(
        'BG update task: Notified ${toNotify.length} updates, '
        '${trackOnlyToNotify.length} track-only, '
        '${reviewToNotify.length} releases needing review, '
        '${result.toThrow.rawErrors.length} errors',
      ),
    );

    if (result.toThrow.rawErrors.isNotEmpty && result.errors != null) {
      // One notification for the run, every error group in it (upstream
      // #3362), at the fixed ID so the next run's replaces it. toThrow carries
      // the app names, taken from the check's errors.
      unawaited(
        notificationsProvider.notify(
          ErrorCheckingUpdatesNotification(
            result.toThrow.notificationErrorString(),
          ),
        ),
      );
    }
  } else {
    unawaited(bgLogs.add('BG update task: No apps due for checking.'));
  }
  // Pending updates are only worth gathering when background installs are on
  // (#3070); checks themselves run whenever the interval is set.
  final bool backgroundInstallsEnabled =
      appsProvider.settingsProvider.enableBackgroundUpdates;
  if (canInstall && backgroundInstallsEnabled && params['toCheck'] == null) {
    final discovered = appsProvider.findExistingUpdates(
      installedOnly: true,
      excludeOnDemandOnly: true,
    );
    final existing = silentlyInstallable.toSet();
    for (final id in discovered) {
      if (existing.contains(id)) continue;
      if (await appsProvider.canInstallSilentlyInBackground(
        appsProvider.apps[id]!.app,
      )) {
        silentlyInstallable.add(id);
      }
    }
    unawaited(
      bgLogs.add(
        'BG install task: Found ${silentlyInstallable.length} apps to install (${existing.length} from checks, ${silentlyInstallable.length - existing.length} pre-existing).',
      ),
    );
  }
  // Whether a background install is still waiting after this run: one that
  // failed or was postponed for the screen, or one held back because this run
  // may only check (a "check only" guard, or a manual run).
  if (canInstall && silentlyInstallable.isNotEmpty) {
    await notifyWorkStarted();
  }
  final bool installWaiting = canInstall
      ? await _runBGInstallMode(
          silentlyInstallable,
          appsProvider,
          notificationsProvider,
          bgLogs,
        )
      : backgroundInstallsEnabled &&
            await _anySilentlyInstallableUpdatePending(appsProvider);
  // A retry carrying its own list never looked at the other pending installs,
  // so it leaves the due time as its saves left it (cleared) and the next
  // wake-up works it out in full.
  if (params['toCheck'] == null) {
    // Recorded after every save this run has made, so the next wake-up can
    // skip its load. Cleared by [AppsProvider.markAppsChanged] on any later
    // change, and left clear while an install is waiting, so the next wake-up
    // tries it again rather than the next due check (#317). A run Android
    // stops midway never gets here, so the due time stays clear or already past
    // and the next wake-up runs too, resuming the partial downloads where the
    // server allows it.
    appsProvider.settingsProvider.bgNextCheckDue = installWaiting
        ? null
        : appsProvider.earliestNextUpdateCheckDue();
  }
  // This engine is about to go away, so close its own connection rather than
  // leave it open for the life of the process. Closing is only safe because
  // each engine has a connection of its own (see [AppCheckStore]): a shared
  // one closed the UI isolate's too (#317).
  await appsProvider.appCheckStore?.close();
  await appsProvider.updateHistory.close();
  unawaited(bgLogs.add('BG task completed $taskId.'));
  AppsProvider._eventsController.add(null);
}

/// Runs background update checks for [toCheck], retrying short transient
/// failures in-process up to [_bgUpdateMaxAttempts] and recording per-app
/// backoff for [RateLimitError]s so the 15-minute periodic wake-up handles
/// them without fanning out extra WorkManager tasks (#445).
@visibleForTesting
Future<
  ({List<App> updates, MultiAppMultiError? errors, MultiAppMultiError toThrow})
>
bgRunUpdateCheck(
  String taskId,
  List<MapEntry<String, int>> toCheck,
  AppsProvider appsProvider,
  NotificationsProvider notificationsProvider,
  LogsProvider logs, {
  Future<void> Function(Duration)? retryDelay,
  DateTime Function()? nowProvider,
  Future<List<App>> Function({
    required List<String> specificIds,
    required Set<String> retriedIds,
  })?
  checkUpdatesFn,
  Future<void> Function(List<App> appsToSave)? saveAppsFn,
}) async {
  final Future<void> Function(Duration) wait =
      retryDelay ?? Future<void>.delayed;
  final DateTime Function() clock = nowProvider ?? DateTime.now;
  final Future<List<App>> Function({
    required List<String> specificIds,
    required Set<String> retriedIds,
  })
  runCheckUpdates =
      checkUpdatesFn ??
      ({required List<String> specificIds, required Set<String> retriedIds}) =>
          appsProvider.checkUpdates(
            specificIds: specificIds,
            sp: appsProvider.settingsProvider,
            retriedIds: retriedIds,
          );
  final Future<void> Function(List<App> appsToSave) persistApps =
      saveAppsFn ??
      (List<App> appsToSave) => appsProvider.saveApps(
        appsToSave,
        attemptToCorrectInstallStatus: false,
        updateInstalledInfo: false,
      );
  unawaited(logs.add('BG update task: Started (${toCheck.length}).'));

  final Map<String, App> updatesByKey = <String, App>{};
  MultiAppMultiError? lastErrors;
  final MultiAppMultiError toThrow = MultiAppMultiError();
  final CheckingUpdatesNotification notif = CheckingUpdatesNotification(
    plural('apps', toCheck.length),
  );

  List<MapEntry<String, int>> pendingToCheck = List<MapEntry<String, int>>.from(
    toCheck,
  );
  final Map<String, BgRateLimitBackoff> rateLimitBackoff =
      Map<String, BgRateLimitBackoff>.from(
        appsProvider.settingsProvider.bgRateLimitBackoff,
      );
  bool rateLimitBackoffChanged = false;
  final int intervalMinutes = appsProvider.settingsProvider.updateInterval;

  try {
    unawaited(notificationsProvider.notify(notif, cancelExisting: true));
    while (pendingToCheck.isNotEmpty) {
      final List<MapEntry<String, int>> nextInProcessRetry = [];
      int retryAfterXSeconds = 0;
      final Set<String> failedKeysThisPass = <String>{};

      try {
        final List<App> passUpdates = await runCheckUpdates(
          specificIds: pendingToCheck.map((e) => e.key).toList(),
          // A retry re-asks, within seconds, a source whose failure this run
          // already counted: four retries mustn't read as five failed checks.
          retriedIds: {
            for (final MapEntry<String, int> entry in pendingToCheck)
              if (entry.value > 0) entry.key,
          },
        );
        for (final App app in passUpdates) {
          updatesByKey[app.listingKey] = app;
        }
      } catch (e) {
        if (e is CheckUpdatesException) {
          for (final App app in e.updates) {
            updatesByKey[app.listingKey] = app;
          }
          lastErrors = e.errors;
          final DateTime checkedAt = clock();
          final Set<String> exhaustedKeys = <String>{};

          e.errors.rawErrors.forEach((key, err) {
            failedKeysThisPass.add(key);
            unawaited(
              logs.add(
                'BG update task: Got error on checking for $key \'${err.toString()}\'.',
              ),
            );

            final toCheckApp = pendingToCheck.firstWhere(
              (element) => element.key == key,
              orElse: () => MapEntry(key, 0),
            );
            final int attempt = err is RateLimitError
                ? (rateLimitBackoff[key]?.attempts ?? 0)
                : toCheckApp.value;
            final int? retryWait = backgroundRetryWaitSeconds(
              err,
              attempt: attempt,
            );
            if (err is RateLimitError) {
              if (retryWait != null) {
                final int cappedSeconds =
                    intervalMinutes > 0 && retryWait > intervalMinutes * 60
                    ? intervalMinutes * 60
                    : retryWait;
                rateLimitBackoff[key] = BgRateLimitBackoff(
                  until: checkedAt.add(Duration(seconds: cappedSeconds)),
                  attempts: attempt + 1,
                );
                rateLimitBackoffChanged = true;
              } else {
                if (rateLimitBackoff.remove(key) != null) {
                  rateLimitBackoffChanged = true;
                }
                // Rate-limit retry budget is spent: advance lastUpdateCheck so
                // the app waits a full interval instead of re-triggering every
                // 15 minutes (#445).
                exhaustedKeys.add(key);
              }
            } else if (retryWait != null) {
              if (rateLimitBackoff.remove(key) != null) {
                rateLimitBackoffChanged = true;
              }
              nextInProcessRetry.add(MapEntry(toCheckApp.key, attempt + 1));
              if (retryWait > retryAfterXSeconds) {
                retryAfterXSeconds = retryWait;
              }
            } else {
              if (rateLimitBackoff.remove(key) != null) {
                rateLimitBackoffChanged = true;
              }
              toThrow.add(key, err, appName: e.errors.appIdNames[key]);
              exhaustedKeys.add(key);
            }
          });

          // The retry budget is spent for these, so move their check time even
          // after a transient or rate-limit failure: a source unreachable for
          // the whole retry window then waits a full interval, as a persistent
          // failure does (v1.6.17 sync D10, #445).
          final List<App> exhausted = [
            for (final String key in exhaustedKeys)
              if (appsProvider.apps[key]?.app case final App liveApp)
                liveApp.copyWith(lastUpdateCheck: checkedAt),
          ];
          if (exhausted.isNotEmpty) {
            await persistApps(exhausted);
          }
        } else {
          unawaited(logs.add('Fatal error in BG update task: ${e.toString()}'));
          rethrow;
        }
      }

      // Any app checked in this pass that did not fail clears any prior
      // rate-limit backoff.
      for (final MapEntry<String, int> entry in pendingToCheck) {
        if (!failedKeysThisPass.contains(entry.key) &&
            rateLimitBackoff.remove(entry.key) != null) {
          rateLimitBackoffChanged = true;
        }
      }

      if (nextInProcessRetry.isEmpty) {
        break;
      }
      unawaited(
        logs.add(
          'BG update task $taskId: Retrying ${nextInProcessRetry.length} '
          'apps in ${retryAfterXSeconds}s.',
        ),
      );
      if (retryAfterXSeconds > 0) {
        await wait(Duration(seconds: retryAfterXSeconds));
      }
      pendingToCheck = nextInProcessRetry;
    }
  } finally {
    if (rateLimitBackoffChanged) {
      appsProvider.settingsProvider.bgRateLimitBackoff = rateLimitBackoff;
    }
    unawaited(notificationsProvider.cancel(notif.id));
  }

  unawaited(logs.add('BG update task: Done checking for updates.'));
  return (
    updates: updatesByKey.values.toList(),
    errors: lastErrors,
    toThrow: toThrow,
  );
}

class CancellationToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  final Set<VoidCallback> _listeners = {};
  final _cancellation = Completer<void>();
  Future<void> get whenCancelled => _cancellation.future;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _cancellation.complete();
    for (final listener in _listeners.toList()) {
      listener();
    }
    _listeners.clear();
  }

  void addListener(VoidCallback listener) {
    if (_cancelled) {
      listener();
    } else {
      _listeners.add(listener);
    }
  }

  void removeListener(VoidCallback listener) {
    _listeners.remove(listener);
  }

  void throwIfCancelled() {
    if (_cancelled) throw const CancellationException();
  }
}

// Platform channel helpers for native OS features (e.g. system font loading).

class NativeFeatures {
  static const MethodChannel _powerChannel = MethodChannel(
    'dev.imranr.obtainium/power',
  );
  static const MethodChannel _storageChannel = MethodChannel(
    'dev.imranr.obtainium/storage',
  );
  static const MethodChannel _notificationsChannel = MethodChannel(
    'dev.imranr.obtainium/notifications',
  );
  static const MethodChannel _diagnosticsChannel = MethodChannel(
    'dev.imranr.obtainium/diagnostics',
  );
  static const MethodChannel _deviceAppsChannel = MethodChannel(
    'dev.imranr.obtainium/device_apps',
  );
  static bool _systemFontLoadAttempted = false;
  // True once a real multi-weight 'SystemFont' family has been registered and
  // should be used in place of Flutter's default. See [loadSystemFont].
  static bool _systemFontApplied = false;

  /// Whether the app should render with the explicitly-loaded system font
  /// family ('SystemFont') instead of Flutter's default. False until (and
  /// unless) [loadSystemFont] adopts a multi-weight device font.
  static bool get systemFontApplied => _systemFontApplied;
  static bool _downloadCancelHandlerRegistered = false;

  static void registerDownloadCancelHandler(
    FutureOr<void> Function(String appId) handler, {
    VoidCallback? onUpdateCheckStop,
  }) {
    if (_downloadCancelHandlerRegistered) return;
    _downloadCancelHandlerRegistered = true;
    _notificationsChannel.setMethodCallHandler((call) async {
      // The Stop action of the "checking for updates" notification (v1.7.5
      // sync U1): MainActivity.stopUpdateCheckFromNotification.
      if (call.method == 'cancelUpdateCheck') {
        onUpdateCheckStop?.call();
        return;
      }
      if (call.method != 'cancelDownload') {
        throw MissingPluginException();
      }
      final appId = call.arguments?.toString();
      if (appId == null || appId.isEmpty) return;
      await handler(appId);
    });
    unawaited(_consumePendingDownloadCancels(handler));
  }

  static Future<void> _consumePendingDownloadCancels(
    FutureOr<void> Function(String appId) handler,
  ) async {
    try {
      final pendingAppIds =
          await _notificationsChannel.invokeListMethod<String>(
            'consumePendingDownloadCancels',
          ) ??
          const <String>[];
      for (final String appId in pendingAppIds) {
        if (appId.isNotEmpty) {
          await handler(appId);
        }
      }
    } on PlatformException {
      // Notification actions remain best-effort on older native runners.
    } on MissingPluginException {
      // Non-Android builds and older native runners do not expose this method.
    }
  }

  /// Launcher icon of a downloaded, not-yet-installed APK, as PNG bytes.
  ///
  /// Rendered natively from the archive (adaptive icons composited, size-capped)
  /// so an app from a source that publishes no icon still gets one.
  static Future<Uint8List?> getApkArchiveIcon(String archiveFilePath) async {
    try {
      return await _deviceAppsChannel.invokeMethod<Uint8List>(
        'getApkArchiveIcon',
        {'archiveFilePath': archiveFilePath},
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<ByteData> _readFileBytes(String path) async {
    final bytes = await File(path).readAsBytes();
    return ByteData.view(bytes.buffer);
  }

  /// Registers the device's default font family (all weight/style files) under
  /// the Flutter family name 'SystemFont', so the app can follow a user-picked
  /// OEM font with real bold/medium weights.
  ///
  /// Deliberately adopts 'SystemFont' ONLY when the device provides two or more
  /// weight files. A lone file means a modern variable font: Flutter's default
  /// (fontFamily: null) already derives real weights from its variation axis,
  /// whereas registering the single file ourselves would give faux-synthesized
  /// bold. So in that case we do nothing and stay on the default — which is the
  /// same system font anyway. Idempotent; safe to call more than once.
  static Future<void> loadSystemFont() async {
    if (_systemFontLoadAttempted) return;
    _systemFontLoadAttempted = true;
    try {
      final List<String>? files = await _deviceAppsChannel
          .invokeListMethod<String>('getSystemFontFiles');
      if (files == null || files.length < 2) return;
      final fontLoader = FontLoader('SystemFont');
      for (final String path in files) {
        fontLoader.addFont(_readFileBytes(path));
      }
      await fontLoader.load();
      _systemFontApplied = true;
    } on MissingPluginException {
      // Non-Android build or background engine: keep the default font.
    } catch (_) {
      // Any font read / registration failure: keep the default font.
    }
  }

  static Future<String?> consumeNativeCrashLog() async {
    if (!Platform.isAndroid) return null;
    try {
      final log = await _diagnosticsChannel.invokeMethod<String>(
        'consumeNativeCrashLog',
      );
      if (log == null || log.trim().isEmpty) return null;
      return log;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Raw display densities from the platform, or null when unavailable.
  ///
  /// Keys: stableDensityDpi, systemDensityDpi, effectiveDensityDpi,
  /// isInMultiWindowMode. See MainActivity.displayDiagnostics().
  static Future<Map<String, Object?>?> getDisplayDiagnostics() async {
    if (!Platform.isAndroid) return null;
    try {
      return (await _diagnosticsChannel.invokeMapMethod<String, Object?>(
        'getDisplayDiagnostics',
      ));
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  static Future<bool> acquireDownloadKeepAwake() async {
    try {
      return await _powerChannel.invokeMethod<bool>(
            'acquireDownloadKeepAwake',
          ) ??
          false;
    } on PlatformException {
      // Downloads should still proceed if the platform cannot hold a lock.
      return false;
    } on MissingPluginException {
      // Non-Android builds do not provide this channel.
      return false;
    }
  }

  static Future<void> releaseDownloadKeepAwake() async {
    try {
      await _powerChannel.invokeMethod('releaseDownloadKeepAwake');
    } on PlatformException {
      // Best-effort cleanup; Android also releases locks if the process dies.
    } on MissingPluginException {
      // Non-Android builds do not provide this channel.
    }
  }

  static Future<bool> isDeviceInteractive() async {
    try {
      return await _powerChannel.invokeMethod<bool>('isDeviceInteractive') ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  static Future<Uri?> openPersistedDocumentTree({Uri? initialUri}) async {
    try {
      final uriString = await _storageChannel.invokeMethod<String>(
        'openPersistedDocumentTree',
        <String, String?>{'initialUri': initialUri?.toString()},
      );
      if (uriString == null || uriString.isEmpty) {
        return null;
      }
      return Uri.parse(uriString);
    } on PlatformException catch (e) {
      // Nothing handles ACTION_OPEN_DOCUMENT_TREE on this device (some TV
      // boxes): say so rather than silently doing nothing (upstream #3227).
      if (e.code == 'OPEN_TREE_FAILED') {
        throw ObtainiumError(tr('noFilePickerAvailable'));
      }
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  static Future<bool> hasPersistedDocumentTreePermission(Uri uri) async {
    try {
      return await _storageChannel.invokeMethod<bool>(
            'hasPersistedDocumentTreePermission',
            <String, String>{'uri': uri.toString()},
          ) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  // The SAF calls below run off the Android main thread through
  // [_storageChannel], which is attached to both MainActivity's engine and the
  // foreground-service engine via `SafStorageChannel`. Foreground callers must
  // NOT fall back to `saf.delete`, which runs `DocumentsContract.deleteDocument`
  // synchronously on the Android main thread and triggers input-dispatch ANRs
  // (#379, #446). WorkManager's background engine doesn't have
  // `SafStorageChannel` attached, so background callers (`isBg`) opt into
  // [allowPluginFallback] so auto-export still replaces its file instead of
  // creating `(1)`/`(2)` duplicates (#465).

  /// Deletes a SAF document off the Android main thread.
  ///
  /// Returns `false` if the storage channel is unavailable unless
  /// [allowPluginFallback] is `true` (used by WorkManager background tasks).
  static Future<bool> deleteDocument(
    Uri uri, {
    bool allowPluginFallback = false,
  }) async {
    try {
      return await _storageChannel.invokeMethod<bool>(
            'deleteDocument',
            <String, String>{'uri': uri.toString()},
          ) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      if (!allowPluginFallback) return false;
      try {
        return await saf.delete(uri) ?? false;
      } catch (_) {
        return false;
      }
    }
  }

  /// The document named [displayName] in the SAF folder [treeUri], or null.
  ///
  /// One query, where the plugin's findFile makes one per file in the folder.
  /// Throws [PlatformException] when the folder can't be read.
  static Future<Uri?> findDocument(Uri treeUri, String displayName) async {
    try {
      final String? found = await _storageChannel.invokeMethod<String>(
        'findDocument',
        <String, String>{
          'treeUri': treeUri.toString(),
          'displayName': displayName,
        },
      );
      return found == null ? null : Uri.parse(found);
    } on MissingPluginException {
      return (await saf.findFile(treeUri, displayName))?.uri;
    }
  }

  /// Copies [source] into the SAF folder [treeUri] as [displayName], replacing
  /// a document of that name, and returns whether it landed. A copy that fails
  /// partway leaves no partial document behind.
  ///
  /// False when the folder can't take a new document. Throws
  /// [PlatformException] when the copy fails, and [MissingPluginException] in
  /// the background worker's engine, which copies with the plugin instead.
  static Future<bool> copyFileToDocument(
    File source,
    Uri treeUri,
    String displayName, {
    required String mimeType,
  }) async =>
      await _storageChannel.invokeMethod<bool>(
        'copyFileToDocument',
        <String, String>{
          'path': source.path,
          'treeUri': treeUri.toString(),
          'displayName': displayName,
          'mimeType': mimeType,
        },
      ) ??
      false;

  static int? _lastNotificationAccentColor;

  /// Pushes the active theme's light-scheme primary (tone 40) color to Android
  /// so native notifications — including Android 16 Live Updates / Samsung Now
  /// Bar chips — stay legible and match the active theme.
  static Future<void> setNotificationAccentColor(int colorArgb) async {
    if (!Platform.isAndroid) return;
    if (_lastNotificationAccentColor == colorArgb) return;
    _lastNotificationAccentColor = colorArgb;
    try {
      await _notificationsChannel.invokeMethod<void>(
        'setNotificationAccentColor',
        <String, Object?>{'color': colorArgb},
      );
    } on PlatformException {
      _lastNotificationAccentColor = null;
    } on MissingPluginException {
      // Non-Android builds and older runners do not provide this channel.
    }
  }

  static Future<void> showDownloadProgressNotification({
    required int id,
    required String appId,
    required String title,
    required String message,
    required String channelCode,
    required int progressPercent,
    required bool indeterminate,
    required String cancelLabel,
    String? shortCriticalText,
  }) async {
    if (!Platform.isAndroid) return;
    try {
      await _notificationsChannel.invokeMethod(
        'showDownloadProgressNotification',
        <String, Object?>{
          'id': id,
          'appId': appId,
          'title': title,
          'message': message,
          'channelCode': channelCode,
          'progressPercent': progressPercent,
          'indeterminate': indeterminate,
          'cancelLabel': cancelLabel,
          'shortCriticalText': shortCriticalText,
        },
      );
    } on PlatformException {
      // The regular Flutter notification remains the fallback.
    } on MissingPluginException {
      // Non-Android builds and older runners do not provide this channel.
    }
  }

  static Future<bool> startDownloadForegroundService({
    required int id,
    required String appId,
    required String title,
    required String message,
    required String channelCode,
    required String channelName,
    required String channelDescription,
    required String cancelLabel,
  }) async {
    if (!Platform.isAndroid) return false;
    try {
      return await _notificationsChannel.invokeMethod<bool>(
            'startDownloadForegroundService',
            <String, Object?>{
              'id': id,
              'appId': appId,
              'title': title,
              'message': message,
              'channelCode': channelCode,
              'channelName': channelName,
              'channelDescription': channelDescription,
              'cancelLabel': cancelLabel,
            },
          ) ??
          false;
    } on PlatformException {
      // The download can still proceed; wake locks and progress notification remain best effort.
      return false;
    } on MissingPluginException {
      // Non-Android builds and older runners do not provide this channel.
      return false;
    }
  }

  static Future<void> stopDownloadForegroundService() async {
    if (!Platform.isAndroid) return;
    try {
      await _notificationsChannel.invokeMethod('stopDownloadForegroundService');
    } on PlatformException {
      // Android will tear the service down if the process dies.
    } on MissingPluginException {
      // Non-Android builds and older runners do not provide this channel.
    }
  }

  /// Keeps this process running while a user-started update check finishes
  /// in the background (#360). Returns false if Android refused, in which case
  /// the check runs as before and stalls if the app is left.
  static Future<bool> startUpdateCheckForegroundService({
    required String title,
    required String channelCode,
    required String channelName,
    required String channelDescription,
  }) async {
    try {
      return await _notificationsChannel.invokeMethod<bool>(
            'startUpdateCheckForegroundService',
            <String, Object?>{
              'title': title,
              'channelCode': channelCode,
              'channelName': channelName,
              'channelDescription': channelDescription,
              // The notification's Stop action (v1.7.5 sync U1).
              'cancelLabel': tr('cancel'),
            },
          ) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  static Future<void> showUpdateCheckProgress({
    required int completed,
    required int total,
  }) async {
    try {
      await _notificationsChannel.invokeMethod(
        'showUpdateCheckProgress',
        <String, Object?>{'completed': completed, 'total': total},
      );
    } on PlatformException {
      // Progress is cosmetic; the service keeps the check alive without it.
    } on MissingPluginException {
      // Non-Android builds and older runners do not provide this channel.
    }
  }

  static Future<void> stopUpdateCheckForegroundService() async {
    try {
      await _notificationsChannel.invokeMethod(
        'stopUpdateCheckForegroundService',
      );
    } on PlatformException {
      // Android will tear the service down if the process dies.
    } on MissingPluginException {
      // Non-Android builds and older runners do not provide this channel.
    }
  }
}
