import 'dart:async';
import 'dart:io' show HandshakeException, HttpException, SocketException;

import 'package:easy_localization/easy_localization.dart';
import 'package:android_package_installer/android_package_installer.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' show ClientException;
import 'package:obtainium/components/liquid_glass_surface.dart'
    show AppAlertDialog, showAppDialog;
import 'package:obtainium/main.dart';
import 'package:obtainium/providers/logs_provider.dart';
import 'package:obtainium/providers/settings_provider.dart'
    show hapticHeavyImpact;
import 'package:obtainium/providers/source_provider.dart';
import 'package:obtainium/theme/app_dialog_theme.dart';
import 'package:obtainium/widgets/app_fix_target.dart';
import 'package:obtainium/widgets/app_toast.dart';

export 'package:obtainium/widgets/app_fix_target.dart' show AppFixTarget;

class ObtainiumError {
  final String code;
  final String _message;
  final StackTrace? stack;
  final Map<String, dynamic> data;
  bool unexpected;

  /// The app/source URL this error relates to, if known. Attached as context so
  /// that logs and error messages can identify which app/URL an error came from
  /// even when the error itself was thrown deep inside a source with no app
  /// reference. Not part of the localized [message]; only surfaced via
  /// [toString].
  String? url;

  /// The exception [rethrowOrWrapError] wrapped, so a caller can still tell a
  /// network failure from a real one.
  final Object? cause;

  /// Optional in-app destination where the user can resolve this error.
  final AppFixTarget? fixTarget;

  ObtainiumError(
    this._message, {
    this.code = 'UNKNOWN',
    this.unexpected = false,
    this.stack,
    this.data = const {},
    this.url,
    this.cause,
    this.fixTarget,
  });

  ObtainiumError.withCode(
    this.code, {
    this._message = '',
    this.unexpected = false,
    this.stack,
    this.data = const {},
    this.url,
    this.cause,
    this.fixTarget,
  });

  String get message =>
      code == 'UNKNOWN' ||
          code == 'UNEXPECTED' ||
          code == 'CHECK_UPDATES_FAILED' ||
          code == 'HTTP_ERROR'
      ? _message
      : localizeErrorCode(code, data);

  /// Attaches [contextUrl] as the offending URL if none is set yet, so logs and
  /// messages can identify the app/URL involved. Returns this for chaining.
  ObtainiumError withUrlContext(String? contextUrl) {
    if ((url == null || url!.isEmpty) &&
        contextUrl != null &&
        contextUrl.isNotEmpty) {
      url = contextUrl;
    }
    return this;
  }

  @override
  String toString() =>
      url != null && url!.isNotEmpty ? '$message ($url)' : message;
}

/// A network failure that can pass on another try (no connection, a TLS
/// handshake, a timeout, a dropped response), as opposed to a source's answer.
bool isTransientNetworkError(Object error) =>
    error is SocketException ||
    error is HandshakeException ||
    error is TimeoutException ||
    error is ClientException ||
    error is HttpException;

Never rethrowOrWrapError(
  Object error, {
  String? sourceName,
  StackTrace? stack,
}) {
  if (error is ObtainiumError) {
    if (error.unexpected) {
      final resolvedStack = error.stack ?? StackTrace.current;
      unawaited(
        LogsProvider().add(
          'Unexpected ObtainiumError: ${error.toString()}\n$resolvedStack',
          level: LogLevel.error,
        ),
      );
      // Rethrow as itself (upstream 8c33f251): re-wrapping lost the subclass,
      // e.g. a CheckUpdatesException's per-app errors and its empty-message
      // code, which left the error dialog blank.
      throw error;
    }
    throw error;
  }
  final capturedStack = stack ?? StackTrace.current;
  unawaited(
    LogsProvider().add(
      'Wrapping unexpected error: $error\n$capturedStack',
      level: LogLevel.error,
    ),
  );
  throw ObtainiumError(
    sourceName != null ? '$sourceName: $error' : error.toString(),
    code: 'UNEXPECTED',
    unexpected: true,
    stack: capturedStack,
    cause: error,
  );
}

/// A non-2xx HTTP response during a file download, carrying the status code so
/// callers can decide whether the failure is retryable (e.g. 429/5xx).
class HTTPStatusError extends ObtainiumError {
  final int statusCode;
  HTTPStatusError(this.statusCode, String message)
    : super(message, code: 'HTTP_ERROR');
}

/// A host turned a request away for sending too many.
class RateLimitError extends ObtainiumError {
  /// How long the host asked us to wait, or null when it gave no retry time.
  final int? remainingMinutes;

  /// How long background retries wait when the host gave no retry time. The
  /// user isn't shown this number: it used to be printed as if the host had
  /// said it, and itch.io's no-hint 429 doesn't lift after 30 minutes (#344).
  static const int defaultRetryWaitMinutes = 30;

  RateLimitError(int this.remainingMinutes)
    : super.withCode(
        'RATE_LIMIT',
        data: {'remainingMinutes': remainingMinutes},
      );

  /// The host sent no Retry-After or reset time, so the message says so
  /// instead of promising a wait.
  RateLimitError.withoutRetryTime()
    : remainingMinutes = null,
      super.withCode('RATE_LIMIT');

  /// A throttle with no retry time, reported under its own [code] and
  /// message ([BotVerificationError]).
  RateLimitError._reportedAs(super.code, {required super.data})
    : remainingMinutes = null,
      super.withCode();

  /// Minutes to wait before retrying in the background.
  int get retryWaitMinutes => remainingMinutes ?? defaultRetryWaitMinutes;
}

class InvalidURLError extends ObtainiumError {
  InvalidURLError(String sourceName)
    : super.withCode('INVALID_URL', data: {'sourceName': sourceName});
}

class CredsNeededError extends ObtainiumError {
  CredsNeededError(String sourceName)
    : super.withCode(
        'CREDS_NEEDED',
        data: {'sourceName': sourceName},
        fixTarget: AppFixTarget.settingsAccessTokens,
      );
}

/// The source returned a bot verification / CAPTCHA challenge instead of app
/// data.
///
/// A [RateLimitError], as a Cloudflare challenge is (HttpService.getHttpError):
/// asking again within seconds meets the same challenge, so background checks
/// wait [RateLimitError.defaultRetryWaitMinutes] before retrying, and it isn't
/// counted against update health. The message stays its own.
class BotVerificationError extends RateLimitError {
  BotVerificationError(String sourceName)
    : super._reportedAs('BOT_VERIFICATION', data: {'sourceName': sourceName});
}

class NoReleasesError extends ObtainiumError {
  NoReleasesError({String? note})
    : super.withCode('NO_RELEASES', data: {'note': note ?? ''});
}

class NoAPKError extends ObtainiumError {
  NoAPKError() : super.withCode('NO_APK');
}

/// The latest release is younger than the configured minimum update age and
/// the source cannot provide an older release (#3303). Thrown only when adding
/// an app; an update check suppresses the young release instead.
class MinUpdateAgeError extends ObtainiumError {
  MinUpdateAgeError(DateTime releaseDate, int minAgeDays)
    : super.withCode(
        'MIN_UPDATE_AGE',
        data: {
          'releaseDate': releaseDate.toIso8601String(),
          'minAgeDays': minAgeDays,
        },
      );
}

/// RuStore lists some apps only as aggregated cards pulled from an external
/// source and does not host an APK for them (see #3298). Upstream removed
/// this error in v1.7.2 (#3422); ObtainX keeps it so such cards fail with a
/// clear message instead of a generic "no APK" (v1.7.4 sync).
class RuStoreAggregatedAppError extends ObtainiumError {
  RuStoreAggregatedAppError() : super.withCode('RUSTORE_AGGREGATED_APP');
}

class NoVersionError extends ObtainiumError {
  NoVersionError() : super.withCode('NO_VERSION');
}

class UnsupportedURLError extends ObtainiumError {
  UnsupportedURLError() : super.withCode('UNSUPPORTED_URL');
}

class DowngradeError extends ObtainiumError {
  DowngradeError(int currentVersionCode, int newVersionCode)
    : super.withCode(
        'DOWNGRADE',
        data: {
          'currentVersionCode': currentVersionCode,
          'newVersionCode': newVersionCode,
        },
      );
}

class InstallError extends ObtainiumError {
  InstallError(int code)
    : super.withCode(
        'INSTALL_FAILED',
        data: {
          'errorCode': code,
          // Strip the enum's 'STATUS_' prefix so messages read
          // 'FAILURE_ABORTED', not 'STATUS_FAILURE_ABORTED' (parity with main).
          'message': PackageInstallerStatus.byCode(code).name
              .replaceFirst('STATUS_', ''),
        },
      );
}

/// The downloaded APK's signing certificate does not match the expected hash
/// (user-provided) or the installed app's certificate.
class SigningCertMismatchError extends ObtainiumError {
  SigningCertMismatchError({
    required bool hardBlock,
    required Set<String> expected,
    required Set<String> actual,
  }) : super.withCode(
         'SIGNING_CERT_MISMATCH',
         data: {
           'hardBlock': hardBlock,
           'expected': expected.toList(),
           'actual': actual.toList(),
         },
       );
}

class IDChangedError extends ObtainiumError {
  IDChangedError(String newId)
    : super.withCode('ID_CHANGED', data: {'newId': newId});
}

class RepositoryRenamedError extends ObtainiumError {
  final String oldUrl;
  final String newUrl;
  RepositoryRenamedError(this.oldUrl, this.newUrl)
    : super.withCode(
        'REPO_RENAMED',
        data: {'oldUrl': oldUrl, 'newUrl': newUrl},
      );
}

class CheckUpdatesException extends ObtainiumError {
  final List<App> updates;
  final MultiAppMultiError errors;
  CheckUpdatesException(this.updates, this.errors)
    : super.withCode('CHECK_UPDATES_FAILED', unexpected: true);
  @override
  String toString() => errors.toString();
}

// Fork-only error types (retained from the fork's custom_errors).
class DownloadCancelledError extends ObtainiumError {
  DownloadCancelledError() : super(tr('cancelled'));
}

/// Thrown when a background/silent install is skipped because its
/// VirusTotal scan came back flagged or errored and there was no one to ask
/// (see the install-flow rules in apps_provider.dart). Carries [status]/
/// [detail] so the catch site can fire a notification naming the specific
/// reason, distinct from a generic install failure.
class MalwareScanBlockedError extends ObtainiumError {
  final String status;
  final String? detail;
  MalwareScanBlockedError(this.status, this.detail, {required String appName})
    : super(
        tr(
          status == malwareScanStatusFlagged
              ? 'malwareScanFlaggedSkippedTitle'
              : 'malwareScanErrorSkippedTitle',
          args: [appName],
        ),
      );
}

class NotImplementedError extends ObtainiumError {
  NotImplementedError() : super.withCode('NOT_IMPLEMENTED');
}

class MultiAppMultiError extends ObtainiumError {
  Map<String, dynamic> rawErrors = {};
  Map<String, List<String>> idsByErrorString = {};
  Map<String, String> appIdNames = {};

  MultiAppMultiError() : super.withCode('MULTI_ERROR', unexpected: true);

  void add(String appId, dynamic error, {String? appName}) {
    if (error is SocketException) {
      // Use the concise message rather than the verbose OS-level toString.
      error = error.message;
    }
    rawErrors[appId] = error;
    final string = error.toString();
    // An app re-added with a different error must leave its old group, or the
    // dialog lists it twice (upstream 8c33f251).
    for (final entry in idsByErrorString.entries) {
      entry.value.remove(appId);
    }
    idsByErrorString.removeWhere((k, v) => v.isEmpty);
    // Into the group's own list: taking an existing group out of the map and
    // adding to it there lost the group (two apps failing the same way, while
    // offline say, reported no error at all).
    (idsByErrorString[string] ??= []).add(appId);
    if (appName != null) {
      appIdNames[appId] = appName;
    }
  }

  String errorString(String appId, {bool includeIdsWithNames = false}) =>
      '${appIdNames.containsKey(appId) ? '${appIdNames[appId]}${includeIdsWithNames ? ' ($appId)' : ''}' : appId}: ${rawErrors[appId].toString()}';

  String errorsAppsString(
    String errString,
    List<String> appIds, {
    bool includeIdsWithNames = false,
  }) =>
      '$errString [${list2FriendlyString(appIds.map((id) => appIdNames.containsKey(id) == true ? '${appIdNames[id]}${includeIdsWithNames ? ' ($id)' : ''}' : id).toList())}]';

  String _notificationErrorSummary(int remaining) => remaining <= 0
      ? ''
      : '\n\n${remaining == 1 ? tr('andOneMoreError') : plural('andNMoreErrors', remaining)}';

  /// Joins all error groups for a single notification, capping the body below
  /// Android's notification text limit and summarizing any surplus groups.
  String notificationErrorString({int maxChars = 900}) {
    final entries = idsByErrorString.entries.toList();
    if (entries.isEmpty) return '';
    final groupTexts = entries
        .map((entry) => errorsAppsString(entry.key, entry.value))
        .toList();
    final full = groupTexts.join('\n\n');
    if (full.length <= maxChars) return full;

    const summaryReserve = 80;
    final contentBudget = maxChars - summaryReserve;
    var included = '';
    var includedGroups = 0;
    for (final text in groupTexts) {
      final candidate = included.isEmpty ? text : '$included\n\n$text';
      if (candidate.length > contentBudget) break;
      included = candidate;
      includedGroups++;
    }
    if (includedGroups == 0) {
      final cutoff = (contentBudget - 1).clamp(0, groupTexts.first.length);
      included = '${groupTexts.first.substring(0, cutoff).trimRight()}…';
      return '$included${_notificationErrorSummary(groupTexts.length - 1)}';
    }
    return '$included${_notificationErrorSummary(groupTexts.length - includedGroups)}';
  }

  @override
  String toString() => idsByErrorString.entries
      .map((e) => errorsAppsString(e.key, e.value))
      .join('\n\n');
}

String localizeErrorCode(String code, Map<String, dynamic>? data) {
  return switch (code) {
    'NO_RELEASES' =>
      data?['note'] != null && (data!['note'] as String).isNotEmpty
          ? '${tr('noReleaseFound')}\n\n${data['note']}'
          : tr('noReleaseFound'),
    'RATE_LIMIT' => switch (data?['remainingMinutes']) {
      final int minutes => plural('tooManyRequestsTryAgainInMinutes', minutes),
      _ => tr('tooManyRequestsNoRetryTime'),
    },
    'INVALID_URL' => tr(
      'invalidURLForSource',
      args: [data?['sourceName'] ?? ''],
    ),
    'CREDS_NEEDED' => tr(
      'requiresCredentialsInSettings',
      args: [data?['sourceName'] ?? ''],
    ),
    'BOT_VERIFICATION' => tr(
      'botVerificationBlocked',
      args: [data?['sourceName'] ?? ''],
    ),
    'NO_APK' => tr('noAPKFound'),
    'MIN_UPDATE_AGE' => tr(
      'releaseTooYoungForMinAge',
      args: ['${data?['minAgeDays'] ?? ''}'],
    ),
    'RUSTORE_AGGREGATED_APP' => tr('rustoreAggregatedAppNoApk'),
    'NO_VERSION' => tr('noVersionFound'),
    'UNSUPPORTED_URL' => tr('urlMatchesNoSource'),
    'DOWNGRADE' =>
      '${tr('cantInstallOlderVersion')} (versionCode ${data?['currentVersionCode'] ?? '?'} → ${data?['newVersionCode'] ?? '?'})',
    'INSTALL_FAILED' => data?['message']?.toString() ?? tr('installFailed'),
    'SIGNING_CERT_MISMATCH' =>
      data?['hardBlock'] == true
          ? tr('signingCertMismatchHardBlock')
          : tr('signingCertMismatchMessage'),
    'ID_CHANGED' => '${tr('appIdMismatch')} - ${data?['newId'] ?? ''}',
    'REPO_RENAMED' => tr('repoRenamed'),
    'NOT_IMPLEMENTED' => tr('functionNotImplemented'),
    _ => data?['message']?.toString() ?? tr('unexpectedError'),
  };
}

Locale? _appCurrentLocale;

void setAppLocale(Locale? locale) => _appCurrentLocale = locale;

String? get currentLanguageCode => _appCurrentLocale?.languageCode;

bool isEnglish() {
  if (_appCurrentLocale != null) return _appCurrentLocale!.languageCode == 'en';
  return false;
}

String list2FriendlyString(List<String> list) {
  final isUsingEnglish = isEnglish();
  return list.length == 2
      ? '${list[0]} ${tr('and')} ${list[1]}'
      : list
            .asMap()
            .entries
            .map(
              (e) =>
                  e.value +
                  (e.key == list.length - 1
                      ? ''
                      : e.key == list.length - 2
                      ? '${isUsingEnglish ? ',' : ''} ${tr('and')} '
                      : ', '),
            )
            .join('');
}

class CancellationException implements Exception {
  final String? message;
  const CancellationException([this.message]);

  @override
  String toString() => message ?? tr('cancelled');
}

/// Extracts a single in-app fix destination from [error], if one applies.
AppFixTarget? resolveErrorFixTarget(dynamic error) {
  if (error is MultiAppMultiError) {
    final Set<AppFixTarget> targets = error.rawErrors.values
        .whereType<ObtainiumError>()
        .map((ObtainiumError item) => item.fixTarget)
        .whereType<AppFixTarget>()
        .toSet();
    return targets.length == 1 ? targets.single : null;
  }
  if (error is ObtainiumError) {
    return error.fixTarget;
  }
  return null;
}

// Fork-only UI helpers: surface an error/message as a snackbar (recoverable)
// or a copyable dialog (unexpected). Used across the fork's pages.
void showMessage(
  dynamic e, {
  bool isError = false,
  ThemeData? theme,
  bool scaffoldHasBottomBar = false,
  AppFixTarget? fixTarget,
  Duration? duration,
}) {
  final ScaffoldMessengerState? messenger = scaffoldMessengerKey.currentState;
  final NavigatorState? navigator = globalNavigatorKey.currentState;
  final AppFixTarget? effectiveFixTarget =
      fixTarget ?? resolveErrorFixTarget(e);
  // The one error haptic (upstream 06cb4ac8); call sites must not add another.
  // Skip when no UI is mounted (e.g. background isolate).
  if (isError && (messenger != null || navigator != null)) {
    hapticHeavyImpact();
  }
  if (e is CancellationException) {
    unawaited(LogsProvider().add(e.toString(), level: LogLevel.info));
    if (messenger != null) {
      messenger.showSnackBar(
        buildAppSnackBar(
          messenger.context,
          e.toString(),
          theme: theme,
          scaffoldHasBottomBar: scaffoldHasBottomBar,
        ),
      );
    }
    return;
  }
  unawaited(
    LogsProvider().add(
      e.toString(),
      level: isError ? LogLevel.error : LogLevel.info,
    ),
  );
  if (e is String || (e is ObtainiumError && !e.unexpected)) {
    if (messenger != null) {
      messenger.showSnackBar(
        buildAppSnackBar(
          messenger.context,
          e is ObtainiumError ? e.message : e.toString(),
          type: isError ? ToastType.error : ToastType.info,
          duration:
              duration ??
              (effectiveFixTarget != null
                  ? const Duration(seconds: 7)
                  : const Duration(seconds: 4)),
          persist: effectiveFixTarget != null ? false : null,
          actionLabel: effectiveFixTarget?.actionLabel,
          onAction: effectiveFixTarget == null
              ? null
              : () => triggerAppFixTarget(effectiveFixTarget),
          theme: theme,
          scaffoldHasBottomBar: scaffoldHasBottomBar,
        ),
      );
    }
  } else {
    if (navigator == null || !navigator.mounted) return;
    unawaited(
      showAppDialog<void>(
        context: navigator.context,
        builder: (BuildContext dialogContext) {
          final Widget dialog = AppAlertDialog(
            scrollable: true,
            contentPadding: appDialogContentPadding,
            title: Text(
              e is MultiAppMultiError
                  ? tr(isError ? 'someErrors' : 'updates')
                  : tr(isError ? 'unexpectedError' : 'unknown'),
            ),
            content: GestureDetector(
              onLongPress: () {
                unawaited(Clipboard.setData(ClipboardData(text: e.toString())));
                final ScaffoldMessengerState? clipboardMessenger =
                    scaffoldMessengerKey.currentState;
                if (clipboardMessenger != null) {
                  clipboardMessenger.showSnackBar(
                    buildAppSnackBar(
                      clipboardMessenger.context,
                      tr('copiedToClipboard'),
                      theme: theme,
                    ),
                  );
                }
              },
              child: Text(e.toString()),
            ),
            actions: [
              if (effectiveFixTarget != null)
                TextButton(
                  onPressed: () {
                    Navigator.of(dialogContext).pop();
                    triggerAppFixTarget(effectiveFixTarget);
                  },
                  child: Text(effectiveFixTarget.actionLabel),
                ),
              TextButton(
                onPressed: () {
                  Navigator.of(dialogContext).pop();
                },
                child: Text(tr('ok')),
              ),
            ],
          );
          return theme == null ? dialog : Theme(data: theme, child: dialog);
        },
      ),
    );
  }
}

void showError(
  dynamic e, {
  ThemeData? theme,
  AppFixTarget? fixTarget,
  Duration? duration,
}) {
  showMessage(
    e,
    isError: true,
    theme: theme,
    fixTarget: fixTarget,
    duration: duration,
  );
}
