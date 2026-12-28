// Exposes functions that can be used to send notifications to the user.
//
// Contains a set of pre-defined ObtainiumNotification objects that should be used throughout the app.

import 'dart:async';
import 'dart:isolate';
import 'dart:ui';

import 'package:easy_localization/easy_localization.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:obtainium/components/liquid_glass_surface.dart'
    show AppAlertDialog;
import 'package:obtainium/main.dart';
import 'package:obtainium/providers/settings_provider.dart';
import 'package:obtainium/theme/app_dialog_theme.dart';
import 'package:obtainium/providers/source_provider.dart';
import 'package:obtainium/utils/format_utils.dart';

// Fixed notification IDs. Kept small and distinct so notifications of different
// kinds never overwrite each other; per-download notifications live in a
// separate, widened ID space below (see [downloadNotificationBaseId]).
const int updateNotificationId = 2;
const int silentUpdateNotificationId = 3;
const int errorCheckingUpdatesNotificationId = 5;
const int trackOnlyUpdateNotificationId = 7;
const int silentUpdateAttemptNotificationId = 8;
// ObtainX-only notification IDs, placed after the upstream fixed IDs so they
// don't collide with them. Upstream now owns id 8 for silent-update attempts,
// so these were bumped up from their original fork values (8 and 9).
const int malwareScanSkippedNotificationId = 9;
const int errorInstallingUpdatesNotificationId = 10;
const int versionReviewNotificationId = 11;
// 12 is taken by UpdateCheckForegroundService (#360), which posts natively.
const int downloadNotificationBaseId = 100;

/// Cancels the update notification [id] once nothing it could list is pending
/// ([pendingUpdateIds] is empty), after a successful check (upstream #3415).
/// ObtainX posts track-only updates separately, so it also clears
/// [trackOnlyUpdateNotificationId]; see
/// `AppsProviderUpdates.clearStaleUpdateNotifications`.
Future<void> clearStaleUpdateNotification(
  NotificationsProvider notificationsProvider,
  List<String> pendingUpdateIds, {
  int id = updateNotificationId,
}) async {
  if (pendingUpdateIds.isEmpty) {
    await notificationsProvider.cancel(id);
  }
}

/// Size of the ID space for per-download notifications. Kept just under the
/// 32-bit signed max (minus [downloadNotificationBaseId]) so download IDs stay
/// positive and clear of the small fixed IDs above, while making collisions
/// between concurrently downloading apps as unlikely as a raw hashCode.
const int downloadNotificationIdRange = 2000000000;

/// ID space for download-complete notifications. Narrower than the progress
/// range on purpose: flutter_local_notifications derives an action's
/// PendingIntent request code as `id * 16`, and a request code that overflows a
/// 32-bit int can alias another notification's action - which for the Install
/// action below would mean installing the wrong file (PendingIntent equality
/// ignores extras). base + range stays under 2^31 / 16.
const int downloadedFileNotificationBaseId = 1000000;
const int downloadedFileNotificationIdRange = 100000000;

/// Stable notification ID for a string key within [base]'s range.
int notificationIdForKey(String key, int base, int range) =>
    base + (key.hashCode.abs() % range);

/// Prefix for the download-notification Cancel action id; the app ID is appended
/// so the tap handler knows which download to stop.
const String cancelDownloadActionPrefix = 'cancel_download::';

/// Prefix marking a notification payload that carries a listing key; tapping
/// such a notification opens that app's page (upstream #3190).
const String appIdTapPayloadPrefix = 'appIdTap::';

/// Prefix for the download-complete notification's Install action id; the
/// downloaded file's absolute path is appended so the tap handler knows what
/// to hand off to the system installer.
const String installDownloadedFileActionPrefix = 'install_file::';

/// Name under which the main isolate registers a port to receive download-cancel
/// requests forwarded from the notification-action background isolate.
const String _downloadCancelPortName = 'obtainium_download_cancel';
ReceivePort? _downloadCancelPort;

/// The app ID targeted by a download-cancel notification action, or null if
/// [actionId] isn't a download-cancel action.
String? _cancelActionAppId(String? actionId) {
  if (actionId == null || !actionId.startsWith(cancelDownloadActionPrefix)) {
    return null;
  }
  final appId = actionId.substring(cancelDownloadActionPrefix.length);
  return appId.isEmpty ? null : appId;
}

/// The downloaded file path targeted by an install notification action, or
/// null if [actionId] isn't an install action.
String? _installActionFilePath(String? actionId) {
  if (actionId == null ||
      !actionId.startsWith(installDownloadedFileActionPrefix)) {
    return null;
  }
  final filePath = actionId.substring(installDownloadedFileActionPrefix.length);
  return filePath.isEmpty ? null : filePath;
}

/// Runs in a separate isolate when a notification action button is tapped (FLN
/// routes action taps here, not to the foreground handler). It can't touch app
/// state, so it forwards the cancel request to the main isolate via a named port.
@pragma('vm:entry-point')
void notificationTapBackground(NotificationResponse response) {
  final appId = _cancelActionAppId(response.actionId);
  if (appId != null) {
    IsolateNameServer.lookupPortByName(_downloadCancelPortName)?.send(appId);
  }
}

String _buildUpdateMessage(
  List<App> updates, {
  String? emptyKey,
  required String singleKey,
  required String pluralKey,
  bool includeVersion = false,
}) {
  if (updates.isEmpty) return emptyKey != null ? tr(emptyKey) : '';
  final name = updates[0].finalName;
  final version = updates[0].latestVersion;
  if (updates.length == 1) {
    final args = includeVersion ? [name, version] : [name];
    return tr(singleKey, args: args);
  }
  final count = updates.length - 1;
  return plural(pluralKey, count, args: [name, count.toString()]);
}

class ObtainiumNotification {
  late int id;
  late String title;
  late String message;
  late String channelCode;
  late String channelName;
  late String channelDescription;
  Importance importance;
  int? progPercent;
  bool onlyAlertOnce;
  String? payload;

  /// The listing key a tap opens (replaces [payload]); null for no app.
  String? appId;
  List<AndroidNotificationAction>? androidActions;
  StyleInformation? style;

  ObtainiumNotification(
    this.id,
    this.title,
    this.message,
    this.channelCode,
    this.channelName,
    this.channelDescription,
    this.importance, {
    this.onlyAlertOnce = false,
    this.progPercent,
    this.payload,
    this.appId,
    this.androidActions,
    this.style,
  });
}

/// The listing a notification about [updates] opens when tapped: only a
/// single-app notification opens one. A listing key, never the package ID,
/// which names the wrong listing for an app tracked from two stores.
String? _tapListingKey(List<App> updates) =>
    updates.length == 1 ? updates.first.listingKey : null;

class UpdateNotification extends ObtainiumNotification {
  UpdateNotification(List<App> updates, {int? id})
    : super(
        id ?? updateNotificationId,
        tr('updatesAvailable'),
        _buildUpdateMessage(
          updates,
          emptyKey: 'noNewUpdates',
          singleKey: 'xHasAnUpdate',
          pluralKey: 'xAndNMoreUpdatesAvailable',
        ),
        'UPDATES_AVAILABLE',
        tr('updatesAvailableNotifChannel'),
        tr('updatesAvailableNotifDescription'),
        Importance.max,
        appId: _tapListingKey(updates),
      );
}

/// Update notification for track-only apps — apps ObtainX watches but does not
/// install. Kept separate from [UpdateNotification] (distinct id) so users can
/// tell "updates ObtainX can install" apart from "updates to fetch manually".
class TrackOnlyUpdateNotification extends ObtainiumNotification {
  TrackOnlyUpdateNotification(List<App> updates, {int? id})
    : super(
        id ?? trackOnlyUpdateNotificationId,
        tr('trackOnlyUpdatesAvailable'),
        _buildUpdateMessage(
          updates,
          emptyKey: 'noNewUpdates',
          singleKey: 'xHasAnUpdate',
          pluralKey: 'xAndNMoreUpdatesAvailable',
        ),
        'UPDATES_AVAILABLE',
        tr('updatesAvailableNotifChannel'),
        tr('updatesAvailableNotifDescription'),
        Importance.max,
        appId: _tapListingKey(updates),
      );
}

class VersionReviewNotification extends ObtainiumNotification {
  VersionReviewNotification(List<App> releases)
    : super(
        versionReviewNotificationId,
        tr('versionOrderUnclear'),
        releases.map((app) => app.finalName).join(', '),
        'UPDATES_AVAILABLE',
        tr('updatesAvailableNotifChannel'),
        tr('updatesAvailableNotifDescription'),
        Importance.defaultImportance,
      );
}

class SilentUpdateNotification extends ObtainiumNotification {
  SilentUpdateNotification(List<App> updates, bool succeeded, {int? id})
    : super(
        id ?? silentUpdateNotificationId,
        succeeded ? tr('appsUpdated') : tr('appsNotUpdated'),
        _buildUpdateMessage(
          updates,
          singleKey: succeeded ? 'xWasUpdatedToY' : 'xWasNotUpdatedToY',
          pluralKey: succeeded
              ? 'xAndNMoreUpdatesInstalled'
              : 'xAndNMoreUpdatesFailed',
          includeVersion: true,
        ),
        'APPS_UPDATED',
        tr('appsUpdatedNotifChannel'),
        tr('appsUpdatedNotifDescription'),
        Importance.defaultImportance,
        appId: _tapListingKey(updates),
      );
}

class SilentUpdateAttemptNotification extends ObtainiumNotification {
  SilentUpdateAttemptNotification(List<App> updates, {int? id})
    : super(
        id ?? silentUpdateAttemptNotificationId,
        tr('appsPossiblyUpdated'),
        _buildUpdateMessage(
          updates,
          singleKey: 'xWasPossiblyUpdatedToY',
          pluralKey: 'xAndNMoreUpdatesPossiblyInstalled',
          includeVersion: true,
        ),
        'APPS_POSSIBLY_UPDATED',
        tr('appsPossiblyUpdatedNotifChannel'),
        tr('appsPossiblyUpdatedNotifDescription'),
        Importance.defaultImportance,
        appId: _tapListingKey(updates),
      );
}

class ErrorCheckingUpdatesNotification extends ObtainiumNotification {
  ErrorCheckingUpdatesNotification(String error, {int? id})
    : super(
        id ?? errorCheckingUpdatesNotificationId,
        tr('errorCheckingUpdates'),
        error,
        'BG_UPDATE_CHECK_ERROR',
        tr('errorCheckingUpdatesNotifChannel'),
        tr('errorCheckingUpdatesNotifDescription'),
        Importance.high,
        payload: "${tr('errorCheckingUpdates')}\n$error",
        style: BigTextStyleInformation(error),
      );
}

/// Fired ONCE per background/silent update batch, listing every app that was
/// skipped because its VirusTotal scan came back flagged or couldn't be
/// completed - see the install-flow rules in apps_provider.dart. Batched
/// rather than one notification per app so a run with several flagged/failed
/// scans doesn't spam the notification tray. Not fired for interactive
/// installs, which show a dialog per app instead.
class MalwareScanSkippedNotification extends ObtainiumNotification {
  MalwareScanSkippedNotification(
    List<({String appName, String status, String? detail})> skipped, {
    int? id,
  }) : super(
         id ?? malwareScanSkippedNotificationId,
         skipped.length == 1
             ? tr(
                 skipped[0].status == malwareScanStatusFlagged
                     ? 'malwareScanFlaggedSkippedTitle'
                     : 'malwareScanErrorSkippedTitle',
                 args: [skipped[0].appName],
               )
             : plural(
                 'malwareScanSkippedPluralTitle',
                 skipped.length - 1,
                 args: [skipped[0].appName, (skipped.length - 1).toString()],
               ),
         '',
         'APK_MALWARE_SCAN_SKIPPED',
         tr('malwareScanSkippedNotifChannel'),
         tr('malwareScanSkippedNotifDescription'),
         Importance.high,
       ) {
    message = skipped
        .map(
          (s) =>
              '${s.appName}: ${s.detail ?? tr(s.status == malwareScanStatusFlagged ? 'malwareScanFlaggedTitle' : 'malwareScanErrorTitle')}',
        )
        .join('\n');
    payload = '$title\n$message';
  }
}

/// Fired when installing an already-downloaded update fails - kept distinct
/// from [ErrorCheckingUpdatesNotification], which is reserved for failures
/// of the update *check* itself. Conflating the two used to mislabel every
/// install failure (bad download, downgrade blocked, VirusTotal-blocked,
/// etc.) as "Error checking for updates", which is simply wrong - the check
/// succeeded; installing what it found is what failed.
class ErrorInstallingUpdatesNotification extends ObtainiumNotification {
  ErrorInstallingUpdatesNotification(String error, {int? id})
    : super(
        id ?? errorInstallingUpdatesNotificationId,
        tr('errorInstallingUpdate'),
        error,
        'BG_INSTALL_ERROR',
        tr('errorInstallingUpdateNotifChannel'),
        tr('errorInstallingUpdateNotifDescription'),
        Importance.high,
        payload: "${tr('errorInstallingUpdate')}\n$error",
        // Expandable, like the check-error one: it lists every failed group
        // of the run (#3362).
        style: BigTextStyleInformation(error),
      );
}

class AppsRemovedNotification extends ObtainiumNotification {
  AppsRemovedNotification(List<List<String>> namedReasons)
    : super(
        6,
        tr('appsRemoved'),
        '',
        'APPS_REMOVED',
        tr('appsRemovedNotifChannel'),
        tr('appsRemovedNotifDescription'),
        Importance.max,
      ) {
    final buffer = StringBuffer();
    for (var r in namedReasons) {
      buffer.writeln(tr('xWasRemovedDueToErrorY', args: [r[0], r[1]]));
    }
    message = buffer.toString().trim();
  }
}

class DownloadNotification extends ObtainiumNotification {
  static const int _baseId = downloadNotificationBaseId;

  /// [idKey] must be stable for the download (a listing key, or a listing key
  /// plus asset URL), so two listings or apps with the same display name don't
  /// share a progress notification (upstream c7cb068b). Without one, the ID
  /// comes from the Cancel action's app ID, then the name, as before.
  static int idForKey(String idKey) =>
      notificationIdForKey(idKey, _baseId, downloadNotificationIdRange);

  DownloadNotification(
    String appName,
    int progPercent, {
    String? appId,
    String? idKey,
    int? receivedBytes,
    int? totalBytes,
  }) : super(
         idForKey(idKey ?? appId ?? appName),
         tr('downloadingX', args: [appName]),
         formatDownloadSize(receivedBytes, totalBytes) ?? '',
         'APP_DOWNLOADING',
         tr('downloadingXNotifChannel', args: [tr('app')]),
         tr('downloadNotifDescription'),
         Importance.min,
         onlyAlertOnce: true,
         progPercent: progPercent,
         androidActions: appId != null
             ? [
                 AndroidNotificationAction(
                   '$cancelDownloadActionPrefix$appId',
                   tr('cancel'),
                   showsUserInterface: false,
                   cancelNotification: true,
                 ),
               ]
             : null,
       );
}

/// Fired when a release asset finishes downloading to the public Download
/// folder. When the asset is an installable app file - a plain APK or any
/// container (XAPK/APKS/APKM/zip/tarball) - [installFilePath] is set and the
/// notification offers an Install action. That action is a plain handoff to
/// whatever the device resolves for the file (its default installer, or a
/// chooser) - the same as tapping the file in a file manager. ObtainX takes no
/// part in whatever happens after the handoff.
class DownloadedNotification extends ObtainiumNotification {
  DownloadedNotification(
    String fileName,
    String downloadUrl, {
    String? installFilePath,
    super.appId,
  }) : super(
         downloadedFileNotificationBaseId +
             (downloadUrl.hashCode.abs() % downloadedFileNotificationIdRange),
         tr('downloadedX', args: [fileName]),
         '',
         'FILE_DOWNLOADED',
         tr('downloadedXNotifChannel', args: [tr('app')]),
         tr('downloadedX', args: [tr('app')]),
         Importance.defaultImportance,
         androidActions: installFilePath != null
             ? [
                 AndroidNotificationAction(
                   '$installDownloadedFileActionPrefix$installFilePath',
                   tr('install'),
                   // The handoff needs an Activity to launch the install
                   // intent from, so this brings the app forward rather than
                   // handling it in the background isolate. ObtainX itself
                   // never renders a screen for this - it forwards the tap to
                   // the system installer intent and is done.
                   showsUserInterface: true,
                   cancelNotification: true,
                 ),
               ]
             : null,
       );
}

ObtainiumNotification get completeInstallationNotification =>
    ObtainiumNotification(
      1,
      tr('completeAppInstallation'),
      tr('obtainiumMustBeOpenToInstallApps'),
      'COMPLETE_INSTALL',
      tr('completeAppInstallationNotifChannel'),
      tr('completeAppInstallationNotifDescription'),
      Importance.max,
    );

class CheckingUpdatesNotification extends ObtainiumNotification {
  CheckingUpdatesNotification(String appName)
    : super(
        4,
        tr('checkingForUpdates'),
        appName,
        'BG_UPDATE_CHECK',
        tr('checkingForUpdatesNotifChannel'),
        tr('checkingForUpdatesNotifDescription'),
        Importance.min,
      );
}

class NotificationsProvider {
  FlutterLocalNotificationsPlugin notifications =
      FlutterLocalNotificationsPlugin();

  bool isInitialized = false;

  /// Invoked when the user taps a download notification's Cancel action.
  static void Function(String appId)? onDownloadCancelRequested;

  /// Invoked when the user taps a download-complete notification's Install
  /// action, with the downloaded file's path.
  static Future<void> Function(String filePath)?
  onInstallDownloadedFileRequested;

  /// [checkLaunchByNotif] is called from a post-frame callback that runs on
  /// every root rebuild, but the launch intent keeps reporting the same
  /// notification response - so only act on it once per launch.
  bool _launchNotifChecked = false;

  Map<Importance, Priority> importanceToPriority = {
    Importance.defaultImportance: Priority.defaultPriority,
    Importance.high: Priority.high,
    Importance.low: Priority.low,
    Importance.max: Priority.max,
    Importance.min: Priority.min,
    Importance.none: Priority.min,
    Importance.unspecified: Priority.defaultPriority,
  };

  Future<void> initialize() async {
    if (isInitialized) return;
    isInitialized =
        await notifications.initialize(
          settings: const InitializationSettings(
            android: AndroidInitializationSettings('ic_notification'),
          ),
          onDidReceiveNotificationResponse: (NotificationResponse response) {
            final cancelAppId = _cancelActionAppId(response.actionId);
            if (cancelAppId != null) {
              onDownloadCancelRequested?.call(cancelAppId);
              return;
            }
            final installFilePath = _installActionFilePath(response.actionId);
            if (installFilePath != null) {
              unawaited(
                onInstallDownloadedFileRequested?.call(installFilePath),
              );
              return;
            }
            _showNotificationPayload(response.payload);
          },
          onDidReceiveBackgroundNotificationResponse: notificationTapBackground,
        ) ??
        false;
  }

  /// Called from the main isolate so that download-cancel requests forwarded by
  /// [notificationTapBackground] are received and dispatched to
  /// [onDownloadCancelRequested].
  static void listenForDownloadCancelFromMain() {
    final prevPort = IsolateNameServer.lookupPortByName(
      _downloadCancelPortName,
    );
    if (prevPort != null) {
      IsolateNameServer.removePortNameMapping(_downloadCancelPortName);
    }
    // Close the previous port: each registration otherwise leaked one
    // (upstream 8c33f251).
    _downloadCancelPort?.close();
    final port = _downloadCancelPort = ReceivePort();
    IsolateNameServer.registerPortWithName(
      port.sendPort,
      _downloadCancelPortName,
    );
    port.listen((message) {
      if (message is String && message.isNotEmpty) {
        onDownloadCancelRequested?.call(message);
      }
    });
  }

  /// Opens the app page of a listing, for a tapped single-app notification
  /// (upstream #3190, routed through ObtainX's own navigation). Registered by
  /// HomePage; a tap that arrives before that (one that launched the app) is
  /// kept until it registers.
  static void Function(String listingKey)? get onOpenAppRequested =>
      _onOpenAppRequested;
  static set onOpenAppRequested(void Function(String listingKey)? handler) {
    _onOpenAppRequested = handler;
    final String? pending = _pendingOpenAppListingKey;
    if (handler != null && pending != null) {
      _pendingOpenAppListingKey = null;
      handler(pending);
    }
  }

  /// Active theme accent color (light-scheme primary, tone 40) applied to
  /// Android notifications so icons and accents match the current theme.
  static Color activeAccentColor = obtainiumThemeColor;

  static void Function(String listingKey)? _onOpenAppRequested;
  static String? _pendingOpenAppListingKey;

  Future<void> checkLaunchByNotif() async {
    if (_launchNotifChecked) return;
    final NotificationAppLaunchDetails? launchDetails = await notifications
        .getNotificationAppLaunchDetails();
    if (!(launchDetails?.didNotificationLaunchApp ?? false)) return;
    _launchNotifChecked = true;
    final NotificationResponse? response = launchDetails!.notificationResponse;
    // An action tap on a cold start is only reported here - the plugin delivers
    // it to onDidReceiveNotificationResponse just for a warm start.
    final installFilePath = _installActionFilePath(response?.actionId);
    if (installFilePath != null) {
      unawaited(onInstallDownloadedFileRequested?.call(installFilePath));
      return;
    }
    _showNotificationPayload(response?.payload, doublePop: true);
  }

  void _showNotificationPayload(String? payload, {bool doublePop = false}) {
    if (payload != null && payload.startsWith(appIdTapPayloadPrefix)) {
      final String listingKey = payload.substring(appIdTapPayloadPrefix.length);
      if (listingKey.isEmpty) return;
      final void Function(String listingKey)? openApp = _onOpenAppRequested;
      if (openApp != null) {
        openApp(listingKey);
      } else {
        _pendingOpenAppListingKey = listingKey;
      }
      return;
    }
    if (payload?.isNotEmpty == true) {
      final lines = payload!.split('\n');
      final title = lines.first;
      final content = lines.sublist(1).join('\n');
      globalNavigatorKey.currentState?.push(
        PageRouteBuilder(
          pageBuilder: (context, _, _) => AppAlertDialog(
            title: Text(title),
            contentPadding: appDialogContentPadding,
            content: Text(content),
            actions: [
              TextButton(
                onPressed: () {
                  Navigator.of(context).pop(null);
                  if (doublePop) {
                    Navigator.of(context).pop(null);
                  }
                },
                child: Text(tr('ok')),
              ),
            ],
          ),
        ),
      );
    }
  }

  Future<void> cancel(int id) async {
    if (!isInitialized) {
      await initialize();
    }
    await notifications.cancel(id: id);
  }

  Future<void> notifyRaw(
    int id,
    String title,
    String message,
    String channelCode,
    String channelName,
    String channelDescription,
    Importance importance, {
    bool cancelExisting = false,
    int? progPercent,
    bool onlyAlertOnce = false,
    String? payload,
    List<AndroidNotificationAction>? androidActions,
    StyleInformation? style,
  }) async {
    if (cancelExisting) {
      await cancel(id);
    }
    if (!isInitialized) {
      await initialize();
    }
    await notifications.show(
      id: id,
      title: title,
      body: message,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          channelCode,
          channelName,
          channelDescription: channelDescription,
          importance: importance,
          priority:
              importanceToPriority[importance] ?? Priority.defaultPriority,
          color: activeAccentColor,
          groupKey: '$obtainiumId.$channelCode',
          progress: progPercent ?? 0,
          maxProgress: 100,
          showProgress: progPercent != null,
          onlyAlertOnce: onlyAlertOnce,
          indeterminate: progPercent != null && progPercent < 0,
          actions: androidActions,
          styleInformation: style,
        ),
      ),
      payload: payload,
    );
  }

  Future<void> notify(
    ObtainiumNotification notif, {
    bool cancelExisting = false,
  }) => notifyRaw(
    notif.id,
    notif.title,
    notif.message,
    notif.channelCode,
    notif.channelName,
    notif.channelDescription,
    notif.importance,
    cancelExisting: cancelExisting,
    onlyAlertOnce: notif.onlyAlertOnce,
    progPercent: notif.progPercent,
    payload: notif.appId != null
        ? '$appIdTapPayloadPrefix${notif.appId}'
        : notif.payload,
    androidActions: notif.androidActions,
    style: notif.style,
  );
}
