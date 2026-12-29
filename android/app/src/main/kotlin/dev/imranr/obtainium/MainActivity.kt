package dev.imranr.obtainium

import android.app.Activity
import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.ComponentName
import android.app.LocaleManager
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.content.pm.ShortcutInfo
import android.content.pm.ShortcutManager
import android.content.res.Configuration
import android.content.res.Resources
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.graphics.drawable.Icon
import android.graphics.fonts.SystemFonts
import android.net.Uri
import android.os.LocaleList
import android.provider.Settings
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.provider.DocumentsContract
import android.system.Os
import android.text.format.DateFormat
import android.util.DisplayMetrics
import androidx.core.content.FileProvider
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import lab.neruno.android_package_manager.toMap
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.PrintWriter
import java.io.StringWriter
import java.util.IllformedLocaleException
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlin.system.exitProcess

private const val CHANNEL = "dev.imranr.obtainium/installer"
private const val EXTERNAL_INSTALL_CHANNEL = "dev.imranr.obtainium/external_install"
private const val DEVICE_APPS_CHANNEL = "dev.imranr.obtainium/device_apps"
private const val POWER_CHANNEL = "dev.imranr.obtainium/power"
private const val SHARE_CHANNEL = "dev.imranr.obtainium/share"
private const val NOTIFICATIONS_CHANNEL = "dev.imranr.obtainium/notifications"
private const val DIAGNOSTICS_CHANNEL = "dev.imranr.obtainium/diagnostics"
private const val SHORTCUTS_CHANNEL = "dev.imranr.obtainium/shortcuts"
private const val DOWNLOAD_WAKE_LOCK_TAG = "ObtainX:DownloadWakeLock"
private const val DOWNLOAD_WIFI_LOCK_TAG = "ObtainX:DownloadWifiLock"
private const val NATIVE_CRASH_LOG_FILE = "obtainx-native-crashes.log"
private const val MAX_NATIVE_CRASH_LOG_BYTES = 256 * 1024L
private const val REQUEST_PROMOTED_ONGOING_EXTRA = "android.requestPromotedOngoing"
private const val SESSION_API_PACKAGE_INSTALLED_ACTION =
    "com.android_package_installer.content.SESSION_API_PACKAGE_INSTALLED"
private const val APK_MIME = "application/vnd.android.package-archive"
private const val RELEASE_DIR = "releases"
private const val INSTALL_TIMEOUT_MS = 120_000L
private const val INSTALL_BROADCAST_BATCH_CONTINUE_DELAY_MS = 200L
/// How long to keep a cache-served release file around after handing it to an
/// installer we're not tracking (no [expectedPkgName]). startActivity() returns
/// as soon as the target activity is requested, well before it has actually
/// opened and read the content:// URI - deleting the file synchronously after
/// that call races the installer's own read and can turn it into a
/// FileNotFoundException. This window is generous enough to outlast that read.
private const val UNTRACKED_RELEASE_FILE_CLEANUP_DELAY_MS = 60_000L
private const val MAX_SYSTEM_DISPLAY_SCALE = 1.2f
private const val OPEN_PERSISTED_DOCUMENT_TREE_REQUEST_CODE = 5107
/// Ignore focus regain if it arrived within this window of the FIRST focus loss (transition bounce).
/// Only the first loss is recorded; subsequent oscillations during TPI teardown are ignored.
private const val FOCUS_REGAIN_CANCEL_MIN_MS = 200L
/// After ObtainX regains window focus (TPI entered onPause), wait this long before completing
/// the install session.
///
/// Why this is needed: popular TPIs such as InstallerX use android:launchMode="singleInstance"
/// and guard onNewIntent against re-use while a session is active:
///   if (session != null && intent.flags.hasFlag(FLAG_ACTIVITY_NEW_TASK)) { return }  // drop
/// The `session` field is never nulled out — it stays non-null through onPause/onStop/onDestroy.
/// A new intent is only accepted by a FRESH instance, which Android creates once the current
/// activity is fully destroyed (onDestroy complete). onWindowFocusChanged(true) fires in ObtainX
/// roughly when the TPI enters onPause; onStop + onDestroy typically take another 150–400ms.
/// 500ms gives a comfortable margin before the next install intent is fired.
private const val FOCUS_REGAIN_SETTLE_MS = 500L
/// If the ACTION_PACKAGE_REPLACED broadcast confirms install success but focus never returns
/// (some TPIs / OEM builds do not reliably deliver onWindowFocusChanged back to ObtainX),
/// complete the session after this fallback rather than waiting the full 120s timeout.
private const val BROADCAST_CONFIRMED_INTERACTIVE_FALLBACK_MS = 5_000L

private fun Context.withCappedDisplayScale(): Context {
    val currentDensityDpi = resources.configuration.densityDpi
    val maximumDensityDpi =
        (DisplayMetrics.DENSITY_DEVICE_STABLE * MAX_SYSTEM_DISPLAY_SCALE).roundToInt()
    if (currentDensityDpi <= maximumDensityDpi) return this

    return createConfigurationContext(
        Configuration().apply {
            densityDpi = maximumDensityDpi
        },
    )
}

class MainActivity : FlutterActivity() {
    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(newBase.withCappedDisplayScale())
    }

    companion object {
        private val changedPackages = linkedSetOf<String>()
        private var packageChangeReceiver: BroadcastReceiver? = null
        private var notificationsMethodChannel: MethodChannel? = null

        /// Held on the companion rather than the activity so [packageChangeReceiver],
        /// which outlives any single activity instance, can forward to Dart without
        /// capturing (and leaking) the activity.
        @Volatile
        private var installerChannel: MethodChannel? = null
        private val downloadCancelLock = Any()
        private val pendingDownloadCancelAppIds = linkedSetOf<String>()
        private var downloadCancelHandlerReady = false

        @Volatile
        private var nativeCrashHandlerInstalled = false

        private fun installNativeCrashHandler(context: Context) {
            if (nativeCrashHandlerInstalled) return
            val appContext = context.applicationContext
            val previousHandler = Thread.getDefaultUncaughtExceptionHandler()
            Thread.setDefaultUncaughtExceptionHandler { thread, throwable ->
                writeNativeCrashLog(
                    appContext,
                    "Uncaught native exception on ${thread.name}",
                    throwable,
                )
                if (previousHandler != null) {
                    previousHandler.uncaughtException(thread, throwable)
                } else {
                    exitProcess(2)
                }
            }
            nativeCrashHandlerInstalled = true
        }

        private fun consumeNativeCrashLog(context: Context): String? {
            val crashLog = File(context.filesDir, NATIVE_CRASH_LOG_FILE)
            if (!crashLog.exists()) return null
            val text = runCatching { crashLog.readText() }.getOrNull()
            runCatching { crashLog.delete() }
            return text?.ifBlank { null }
        }

        private fun writeNativeCrashLog(
            context: Context,
            message: String,
            throwable: Throwable,
        ) {
            runCatching {
                val crashLog = File(context.filesDir, NATIVE_CRASH_LOG_FILE)
                if (crashLog.exists() && crashLog.length() > MAX_NATIVE_CRASH_LOG_BYTES) {
                    crashLog.delete()
                }
                crashLog.appendText(
                    buildString {
                        append(System.currentTimeMillis())
                        append(" | ")
                        append(message)
                        append('\n')
                        append(stackTraceText(throwable))
                        append('\n')
                    },
                )
            }
        }

        private fun stackTraceText(throwable: Throwable): String {
            val stringWriter = StringWriter()
            throwable.printStackTrace(PrintWriter(stringWriter))
            return stringWriter.toString()
        }

        fun cancelDownloadFromNotification(appId: String) {
            var channelToNotify: MethodChannel? = null
            synchronized(downloadCancelLock) {
                if (downloadCancelHandlerReady) {
                    channelToNotify = notificationsMethodChannel
                }
                if (channelToNotify == null) {
                    pendingDownloadCancelAppIds.add(appId)
                }
            }
            channelToNotify?.invokeMethod("cancelDownload", appId)
        }

        /// The Stop action of UpdateCheckForegroundService's notification
        /// (v1.7.5 sync U1, upstream #698), via UpdateCheckActionReceiver. The
        /// check runs on this activity's Dart isolate, which keeps running in
        /// the background, so the same notifications-channel handler that takes
        /// download cancels takes this. Unlike a download cancel nothing is
        /// queued: with no handler ready there is no check to stop, and Dart
        /// ignores a Stop that arrives after its check ended.
        fun stopUpdateCheckFromNotification() {
            var channelToNotify: MethodChannel? = null
            synchronized(downloadCancelLock) {
                if (downloadCancelHandlerReady) {
                    channelToNotify = notificationsMethodChannel
                }
            }
            channelToNotify?.invokeMethod("cancelUpdateCheck", null)
        }

        private fun consumePendingDownloadCancels(): List<String> {
            synchronized(downloadCancelLock) {
                downloadCancelHandlerReady = true
                val pendingAppIds = pendingDownloadCancelAppIds.toList()
                pendingDownloadCancelAppIds.clear()
                return pendingAppIds
            }
        }

        private fun resetNotificationChannel(channel: MethodChannel?) {
            synchronized(downloadCancelLock) {
                notificationsMethodChannel = channel
                if (channel == null) {
                    downloadCancelHandlerReady = false
                }
            }
        }

        private val releaseCacheSweepLock = Any()
        private var orphanedReleaseCacheSweepStarted = false

        /// Copies in cache/releases are removed when the install session ends.
        /// A self-update kills the process before that delete runs, and so does
        /// any other death during the handoff, so the copies stay until something
        /// sweeps them. Run once per process, before a new install can create a
        /// copy: drop anything already older than the installer's read window,
        /// and schedule the rest for when that window has passed. A restart
        /// while an installer still has not opened the content:// URI then
        /// keeps the file until the same delay the handoff itself uses.
        private fun sweepOrphanedReleaseCache(context: Context) {
            synchronized(releaseCacheSweepLock) {
                if (orphanedReleaseCacheSweepStarted) return
                orphanedReleaseCacheSweepStarted = true
            }
            val releasesDir = File(context.cacheDir, RELEASE_DIR)
            if (!releasesDir.isDirectory) return
            val cachedFiles = releasesDir.listFiles() ?: return
            val now = System.currentTimeMillis()
            val handler = Handler(Looper.getMainLooper())
            for (cachedFile in cachedFiles) {
                if (!cachedFile.isFile) continue
                val ageMs = now - cachedFile.lastModified()
                if (ageMs >= UNTRACKED_RELEASE_FILE_CLEANUP_DELAY_MS) {
                    try {
                        cachedFile.delete()
                    } catch (_: Exception) {
                    }
                    continue
                }
                val remainingMs = if (ageMs < 0L) {
                    UNTRACKED_RELEASE_FILE_CLEANUP_DELAY_MS
                } else {
                    UNTRACKED_RELEASE_FILE_CLEANUP_DELAY_MS - ageMs
                }
                handler.postDelayed({
                    try {
                        cachedFile.delete()
                    } catch (_: Exception) {
                    }
                }, remainingMs)
            }
        }
    }

    private class InstallWatcher(
        val methodResult: MethodChannel.Result,
        val handler: Handler,
        val receiver: BroadcastReceiver,
        val releaseCacheFiles: List<File>,
        var responded: Boolean = false,
        var focusLost: Boolean = false,
        var focusLostAtUptimeMs: Long = 0L,
        /// Set when PACKAGE_ADDED/REPLACED matches expected package. We do not complete the session
        /// immediately: doing so would let Dart start the next batch install while InstallerX (or
        /// similar) is still tearing down, causing later intents to be dropped.
        /// Interactive mode (focusLost=true): completes via [onWindowFocusChanged] + FOCUS_REGAIN_SETTLE_MS
        ///   delay, or via BROADCAST_CONFIRMED_INTERACTIVE_FALLBACK_MS if focus never returns.
        /// Background mode (focusLost=false): completes via [onResume] or INSTALL_BROADCAST_BATCH_CONTINUE_DELAY_MS.
        var packageInstallBroadcastReceived: Boolean = false,
    )

    private sealed class InstallSessionOutcome {
        data class Success(val installSucceeded: Boolean) : InstallSessionOutcome()
        data class Error(val code: String, val message: String?) : InstallSessionOutcome()
    }

    private var installWatcher: InstallWatcher? = null
    private val downloadKeepAwakeLock = Any()
    private var downloadKeepAwakeCount = 0
    private var downloadWakeLock: PowerManager.WakeLock? = null
    private var downloadWifiLock: WifiManager.WifiLock? = null
    private var downloadForegroundServiceCount = 0
    // Holds this activity's Dart isolate took on UpdateCheckForegroundService.
    // Released in onDestroy: the isolate dies with the activity and can't.
    private var updateCheckForegroundServiceHolds = 0
    private var openPersistedDocumentTreeResult: MethodChannel.Result? = null
    private var shareChannel: MethodChannel? = null
    private var deviceAppsChannel: MethodChannel? = null
    private var initialSharedTextConsumed = false
    private var pendingSharedText: String? = null

    // Off-main-thread executor for the device-apps queries. Enumerating
    // installed apps and rendering their icons is done here so the platform
    // main thread stays responsive; results are posted back on the main looper
    // (a MethodChannel.Result must be answered on the platform thread).
    private val deviceAppsExecutor: ExecutorService = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onCreate(savedInstanceState: Bundle?) {
        installNativeCrashHandler(this)
        super.onCreate(savedInstanceState)
        sweepOrphanedReleaseCache(applicationContext)
        // Keep observing while the activity is covered or recreated. A new
        // process performs a full Dart load before relying on this journal.
        if (packageChangeReceiver == null) {
            val receiver = object : BroadcastReceiver() {
                override fun onReceive(context: Context, intent: Intent) {
                    if (intent.action == Intent.ACTION_PACKAGE_REMOVED &&
                        intent.getBooleanExtra(Intent.EXTRA_REPLACING, false)) return
                    val changedPackage = intent.data?.schemeSpecificPart ?: return
                    changedPackages.add(changedPackage)
                    // A third-party installer can finish long after its handoff session
                    // ended - InstallerX's "run in background" returns focus to ObtainX
                    // while PackageInstaller is still working - so confirmation must not
                    // depend on that session still being open. The journal above is only
                    // drained on a foreground transition, which in that flow happens
                    // before the install lands. Dart ignores packages it does not track.
                    // Ignore the intermediate PACKAGE_ADDED broadcast Android sends
                    // right before PACKAGE_REPLACED on upgrades, just as PACKAGE_REMOVED
                    // with EXTRA_REPLACING is skipped above.
                    if ((intent.action == Intent.ACTION_PACKAGE_ADDED &&
                            !intent.getBooleanExtra(Intent.EXTRA_REPLACING, false)) ||
                        intent.action == Intent.ACTION_PACKAGE_REPLACED
                    ) {
                        installerChannel?.invokeMethod(
                            "thirdPartyInstallPackageChanged",
                            mapOf("packageName" to changedPackage),
                        )
                    } else if (intent.action == Intent.ACTION_PACKAGE_REMOVED) {
                        installerChannel?.invokeMethod(
                            "packageRemoved",
                            mapOf("packageName" to changedPackage),
                        )
                    }
                }
            }
            ContextCompat.registerReceiver(applicationContext, receiver, IntentFilter().apply {
                addAction(Intent.ACTION_PACKAGE_ADDED)
                addAction(Intent.ACTION_PACKAGE_REMOVED)
                addAction(Intent.ACTION_PACKAGE_REPLACED)
                addAction(Intent.ACTION_PACKAGE_CHANGED)
                addDataScheme("package")
            }, ContextCompat.RECEIVER_EXPORTED)
            packageChangeReceiver = receiver
        }

    }

    private fun completeThirdPartyInstallSession(watcher: InstallWatcher, outcome: InstallSessionOutcome) {
        if (watcher.responded) return
        watcher.responded = true
        if (installWatcher === watcher) {
            installWatcher = null
        }
        watcher.handler.removeCallbacksAndMessages(null)
        try { unregisterReceiver(watcher.receiver) } catch (_: Exception) { }
        val installUnconfirmed = outcome is InstallSessionOutcome.Success && !outcome.installSucceeded
        if (installUnconfirmed) {
            // The session ended without the install being confirmed, which for a
            // backgrounded installer means it is still reading the content:// URI.
            // Deleting now would race that read into a FileNotFoundException.
            val releaseCacheFiles = watcher.releaseCacheFiles
            watcher.handler.postDelayed({
                for (cacheFile in releaseCacheFiles) {
                    try { cacheFile.delete() } catch (_: Exception) { }
                }
            }, UNTRACKED_RELEASE_FILE_CLEANUP_DELAY_MS)
        } else {
            for (cacheFile in watcher.releaseCacheFiles) {
                try { cacheFile.delete() } catch (_: Exception) { }
            }
        }
        when (outcome) {
            is InstallSessionOutcome.Success -> watcher.methodResult.success(outcome.installSucceeded)
            is InstallSessionOutcome.Error -> watcher.methodResult.error(outcome.code, outcome.message, null)
        }
    }

    override fun onDestroy() {
        // An activity torn down mid-handoff (reclaimed or recreated while the
        // installer runs) must still answer its Dart call and release its receiver.
        // An unconfirmed install comes back as handedOff, so its receipt survives
        // and the process-lifetime package receiver can record it later (adapted
        // from upstream 65126176).
        installWatcher?.let { watcher ->
            completeThirdPartyInstallSession(
                watcher,
                InstallSessionOutcome.Success(watcher.packageInstallBroadcastReceived),
            )
        }
        while (updateCheckForegroundServiceHolds > 0) {
            updateCheckForegroundServiceHolds -= 1
            UpdateCheckForegroundService.release()
        }
        super.onDestroy()
    }

    override fun onResume() {
        super.onResume()
        val watcher = installWatcher ?: return
        if (watcher.responded || !watcher.packageInstallBroadcastReceived) return
        if (watcher.focusLost) {
            // Interactive mode: onWindowFocusChanged already posted a FOCUS_REGAIN_SETTLE_MS
            // delayed completion. Completing here would fire before that delay expires,
            // bypassing the TPI teardown buffer and sending the next batch intent too soon.
            return
        }
        // Background mode (focus never lost): complete immediately.
        completeThirdPartyInstallSession(watcher, InstallSessionOutcome.Success(true))
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        val watcher = installWatcher ?: return
        if (!hasFocus) {
            // Only record the initial loss time; don't overwrite on subsequent oscillations
            // (e.g. during TPI teardown animations). The FOCUS_REGAIN_CANCEL_MIN_MS check
            // compares against this timestamp, and resetting it on every loss would make
            // the final focus-regain event fail the check and stall until the timeout.
            if (!watcher.focusLost) {
                watcher.focusLostAtUptimeMs = SystemClock.uptimeMillis()
            }
            watcher.focusLost = true
            return
        }
        // Regained focus — third-party installer overlay dismissed (or user cancelled without installing).
        if (!watcher.focusLost || watcher.responded) return
        if (SystemClock.uptimeMillis() - watcher.focusLostAtUptimeMs < FOCUS_REGAIN_CANCEL_MIN_MS) {
            return
        }
        // Delay session completion so the TPI activity finishes destroying before Dart
        // can fire the next install intent in batch mode. The broadcast may also arrive
        // within this window, converting a Success(false) into Success(true).
        watcher.handler.postDelayed({
            if (installWatcher !== watcher || watcher.responded) return@postDelayed
            completeThirdPartyInstallSession(
                watcher,
                InstallSessionOutcome.Success(watcher.packageInstallBroadcastReceived),
            )
        }, FOCUS_REGAIN_SETTLE_MS)
    }

    /// Launches external activities (URLs, deep links, App Manager, system
    /// Settings, etc.) in their own task so they appear separately from ObtainX
    /// in Android Recents instead of stacking inside ObtainX's task.
    ///
    /// Covers every non-result launch originating from MainActivity — including
    /// Flutter plugins such as url_launcher and android_intent_plus — without
    /// affecting startActivityForResult() flows (SAF folder picker, battery
    /// optimization prompt), internal ObtainX activities, system share sheets
    /// (ACTION_CHOOSER), or Chrome Custom Tabs.
    override fun startActivity(intent: Intent, options: Bundle?) {
        val adjustedIntent =
            if (shouldLaunchExternalInNewTask(intent)) {
                Intent(intent).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            } else {
                intent
            }
        super.startActivity(adjustedIntent, options)
    }

    private fun shouldLaunchExternalInNewTask(intent: Intent): Boolean {
        if ((intent.flags and Intent.FLAG_ACTIVITY_NEW_TASK) != 0) return false
        if (intent.component?.packageName == packageName) return false
        if (intent.`package` == packageName) return false
        if (intent.action == Intent.ACTION_CHOOSER) return false
        if (intent.hasExtra("android.support.customtabs.extra.SESSION")) return false
        return true
    }

    /// Android's per-app language screen for ObtainX (Android 13+), or null on
    /// a device without one to open (some TV builds). Where it exists, it
    /// replaces ObtainX's own language list (lib/services/app_language.dart).
    private fun appLanguageSettingsIntent(): Intent? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return null
        val intent = Intent(
            Settings.ACTION_APP_LOCALE_SETTINGS,
            Uri.fromParts("package", packageName, null),
        )
        return if (intent.resolveActivity(packageManager) != null) intent else null
    }

    /// The context whose locale decides the date order (#355).
    ///
    /// This activity's locale is ObtainX's language from Android's per-app
    /// setting when one is set, else the phone's. A locale with a region
    /// ("English (United Kingdom)", or the phone's own) is used as it is: a
    /// region picked for ObtainX is a choice to honour. A language alone takes
    /// the phone's region, since plain "English" would otherwise mean the US
    /// order on, say, a UK phone.
    private fun dateOrderContext(): Context {
        val appLocale = resources.configuration.locales[0]
        if (appLocale.country.isNotEmpty()) return this
        val phoneRegion = Resources.getSystem().configuration.locales[0].country
        if (phoneRegion.isEmpty()) return this
        val locale = try {
            Locale.Builder().setLocale(appLocale).setRegion(phoneRegion).build()
        } catch (_: IllformedLocaleException) {
            return this
        }
        return createConfigurationContext(
            Configuration(resources.configuration).apply { setLocale(locale) },
        )
    }

    private fun resolveSystemFirstDayOfWeek(
        config: Configuration = resources.configuration,
    ): Int? {
        fun unicodeFirstDayIndex(locale: Locale?): Int? =
            when (locale?.getUnicodeLocaleType("fw")?.lowercase(Locale.ROOT)) {
                "sun" -> 0
                "mon" -> 1
                "tue" -> 2
                "wed" -> 3
                "thu" -> 4
                "fri" -> 5
                "sat" -> 6
                else -> null
            }
        if (!config.locales.isEmpty) {
            unicodeFirstDayIndex(config.locales[0])?.let { return it }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val managerLocales = getSystemService(LocaleManager::class.java)?.systemLocales
            if (managerLocales != null && !managerLocales.isEmpty) {
                unicodeFirstDayIndex(managerLocales[0])?.let { return it }
            }
        }
        unicodeFirstDayIndex(Locale.getDefault(Locale.Category.FORMAT))?.let { return it }
        val systemLocales = Resources.getSystem().configuration.locales
        if (!systemLocales.isEmpty) {
            unicodeFirstDayIndex(systemLocales[0])?.let { return it }
        }
        val effectiveLocales = dateOrderContext().resources.configuration.locales
        val calendarLocale = if (!effectiveLocales.isEmpty) effectiveLocales[0] else Locale.getDefault()
        val firstDay = android.icu.util.Calendar.getInstance(calendarLocale).firstDayOfWeek
        return if (firstDay in android.icu.util.Calendar.SUNDAY..android.icu.util.Calendar.SATURDAY) {
            firstDay - android.icu.util.Calendar.SUNDAY
        } else {
            null
        }
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        val channel = deviceAppsChannel ?: return
        val dateOrder = try {
            String(DateFormat.getDateFormatOrder(dateOrderContext()))
        } catch (_: IllegalArgumentException) {
            null
        }
        val firstDay = try {
            resolveSystemFirstDayOfWeek(newConfig)
        } catch (_: Exception) {
            null
        }
        channel.invokeMethod(
            "onSystemDateSettingsChanged",
            mapOf(
                "dateFormatOrder" to dateOrder,
                "firstDayOfWeek" to firstDay,
            ),
        )
    }

    override fun onNewIntent(intent: Intent) {
        try {
            super.onNewIntent(intent)
        } catch (ex: IllegalStateException) {
            val duplicateInstallerReply =
                intent.action == SESSION_API_PACKAGE_INSTALLED_ACTION &&
                    ex.message == "Reply already submitted"
            // #3018/#3015: super.onNewIntent can throw if the Flutter engine
            // isn't attached yet. A shared-text intent is replayed via
            // deliverPendingSharedText() once configureFlutterEngine runs, so
            // swallow that case rather than crashing.
            val shareIntentBeforeEngineReady = intent.action == Intent.ACTION_SEND
            if (!duplicateInstallerReply && !shareIntentBeforeEngineReady) {
                throw ex
            }
        }
        setIntent(intent)
        val sharedText = getSharedTextFromIntent(intent) ?: return
        enqueueSharedText(sharedText)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        installerChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        installerChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "launchInstallIntent" -> {
                    try {
                        val pathArg = call.argument<String>("path")!!
                        val apkSourcePaths = pathArg.split(',')
                            .map { it.trim() }
                            .filter { it.isNotEmpty() }
                        val targetPackage = call.argument<String>("package")
                        val targetActivity = call.argument<String>("activity")
                        val expectedPkgName = call.argument<String>("expectedPackageName")
                        launchInstallIntent(apkSourcePaths, targetPackage, targetActivity, expectedPkgName, result)
                    } catch (ex: Exception) {
                        result.error("INSTALL_ERROR", ex.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            EXTERNAL_INSTALL_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "listInstallTargets" -> result.success(listInstallTargets())
                "contentUriForFile" -> {
                    val path = call.argument<String>("path")
                    if (path.isNullOrEmpty()) {
                        result.error("BAD_ARGS", "Missing file path", null)
                    } else {
                        try {
                            result.success(contentUriForFile(path))
                        } catch (ex: Exception) {
                            result.error("URI_FAILED", ex.message, null)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
        deviceAppsChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            DEVICE_APPS_CHANNEL,
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getApplicationLabels" -> {
                    val packageNames = call.argument<List<String>>("packageNames")
                    if (packageNames == null) {
                        result.success(emptyMap<String, String>())
                        return@setMethodCallHandler
                    }
                    result.success(getApplicationLabels(packageNames))
                }
                "consumePackageChanges" -> {
                    result.success(changedPackages.toList())
                    changedPackages.clear()
                }
                "getInstalledPackageInfo", "getInstalledPackageInfos" -> {
                    val requestedPackage = call.argument<String>("packageName")
                    val includeSigning = call.argument<Boolean>("includeSigningCertificates") == true
                    val singlePackage = call.method == "getInstalledPackageInfo"
                    deviceAppsExecutor.execute {
                        try {
                            val flags = if (includeSigning) PackageManager.GET_SIGNING_CERTIFICATES else 0
                            @Suppress("DEPRECATION")
                            val value = if (singlePackage) {
                                requestedPackage?.let { packageName ->
                                    try {
                                        packageManager.getPackageInfo(packageName, flags).toMap()
                                    } catch (_: PackageManager.NameNotFoundException) {
                                        null
                                    }
                                }
                            } else {
                                packageManager.getInstalledPackages(flags).map { it.toMap() }
                            }
                            mainHandler.post { result.success(value) }
                        } catch (exception: Exception) {
                            mainHandler.post { result.error("PACKAGE_QUERY_FAILED", exception.message, null) }
                        }
                    }
                }
                "getInstalledAppsLight" -> {
                    // Compact one-pass enumeration: only the fields the bulk-add
                    // list needs, avoiding the heavy full-PackageInfo marshalling
                    // (with ApplicationInfo per app) that stuttered the UI thread.
                    deviceAppsExecutor.execute {
                        val apps = try {
                            getInstalledAppsLight()
                        } catch (_: Exception) {
                            emptyList<Map<String, Any?>>()
                        }
                        mainHandler.post { result.success(apps) }
                    }
                }
                "getAppIcon" -> {
                    val packageName = call.argument<String>("packageName")
                    if (packageName == null) {
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    deviceAppsExecutor.execute {
                        val bytes = getAppIconBytes(packageName)
                        mainHandler.post { result.success(bytes) }
                    }
                }
                "getApkArchiveIcon" -> {
                    val archiveFilePath = call.argument<String>("archiveFilePath")
                    if (archiveFilePath == null) {
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    deviceAppsExecutor.execute {
                        val bytes = getApkArchiveIconBytes(archiveFilePath)
                        mainHandler.post { result.success(bytes) }
                    }
                }
                "getSystemFontFiles" -> {
                    // Every weight/style file of the device's default font
                    // family, so the app can register the whole family (real
                    // bold/medium) — not just the single regular file — and
                    // still follow a user-picked OEM font.
                    deviceAppsExecutor.execute {
                        val files = try {
                            getSystemFontFiles()
                        } catch (_: Exception) {
                            emptyList<String>()
                        }
                        mainHandler.post { result.success(files) }
                    }
                }
                "getSigningCertificates" -> {
                    val packageName = call.argument<String>("packageName")
                    result.success(
                        packageName?.let { getSigningCertificates(it) },
                    )
                }
                "getApkArchiveSignatures" -> {
                    val archiveFilePath = call.argument<String>("archiveFilePath")
                    if (archiveFilePath == null) {
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    // Parsing an archive and verifying its signature block is
                    // too slow for the platform thread.
                    deviceAppsExecutor.execute {
                        val signatures = try {
                            getApkArchiveSignatures(archiveFilePath)
                        } catch (_: Exception) {
                            null
                        }
                        mainHandler.post { result.success(signatures) }
                    }
                }
                "uses24HourFormat" -> {
                    result.success(DateFormat.is24HourFormat(this))
                }
                "dateFormatOrder" -> {
                    // The day/month/year order ObtainX's dates use, e.g.
                    // "dMy" (#355); dateOrderContext says whose.
                    result.success(
                        try {
                            String(DateFormat.getDateFormatOrder(dateOrderContext()))
                        } catch (_: IllegalArgumentException) {
                            null
                        },
                    )
                }
                "firstDayOfWeek" -> {
                    // 0 = Sunday .. 6 = Saturday, honoring Android 14+ Regional
                    // preferences ("First day of week") and falling back to the
                    // effective locale's calendar default.
                    result.success(
                        try {
                            resolveSystemFirstDayOfWeek()
                        } catch (_: Exception) {
                            null
                        },
                    )
                }
                "appLanguageSettingsAvailable" -> {
                    result.success(appLanguageSettingsIntent() != null)
                }
                "openAppLanguageSettings" -> {
                    val settingsIntent = appLanguageSettingsIntent()
                    result.success(
                        settingsIntent != null &&
                            try {
                                startActivity(settingsIntent)
                                true
                            } catch (_: ActivityNotFoundException) {
                                false
                            },
                    )
                }
                "setAppLanguage" -> {
                    val languageTag = call.argument<String>("languageTag")
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
                        languageTag.isNullOrBlank()
                    ) {
                        result.success(false)
                    } else {
                        // Android applies it as a locale change, which this
                        // activity handles itself, so it isn't recreated;
                        // Dart's didChangeLocales picks the language up.
                        getSystemService(LocaleManager::class.java).applicationLocales =
                            LocaleList.forLanguageTags(languageTag)
                        result.success(true)
                    }
                }
                else -> result.notImplemented()
            }
        }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            POWER_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "acquireDownloadKeepAwake" -> {
                    result.success(acquireDownloadKeepAwake())
                }
                "releaseDownloadKeepAwake" -> {
                    releaseDownloadKeepAwake()
                    result.success(null)
                }
                "isDeviceInteractive" -> {
                    val powerManager = getSystemService(Context.POWER_SERVICE) as PowerManager
                    result.success(powerManager.isInteractive)
                }
                else -> result.notImplemented()
            }
        }
        SafStorageChannel.attach(
            context = applicationContext,
            flutterEngine = flutterEngine,
            openPersistedDocumentTree = ::openPersistedDocumentTree,
        )
        UserCaStoreChannel.attach(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            NOTIFICATIONS_CHANNEL,
        ).also { channel ->
            resetNotificationChannel(channel)
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "consumePendingDownloadCancels" -> {
                        result.success(consumePendingDownloadCancels())
                    }
                    "setNotificationAccentColor" -> {
                        val color = call.argument<Number>("color")?.toInt()
                        if (color != null) {
                            setNotificationAccentColor(this, color)
                        }
                        result.success(null)
                    }
                    "showDownloadProgressNotification" -> {
                        try {
                            result.success(showDownloadProgressNotification(call))
                        } catch (ex: Exception) {
                            result.error("NOTIFICATION_ERROR", ex.message, null)
                        }
                    }
                    "startDownloadForegroundService" -> {
                        try {
                            startDownloadForegroundService(call)
                            result.success(true)
                        } catch (ex: Exception) {
                            result.error("DOWNLOAD_SERVICE_ERROR", ex.message, null)
                        }
                    }
                    "stopDownloadForegroundService" -> {
                        try {
                            stopDownloadForegroundService()
                            result.success(true)
                        } catch (ex: Exception) {
                            result.error("DOWNLOAD_SERVICE_ERROR", ex.message, null)
                        }
                    }
                    "startUpdateCheckForegroundService" -> {
                        try {
                            UpdateCheckForegroundService.acquire(
                                this,
                                title = requireNotNull(call.argument<String>("title")),
                                channelCode =
                                    requireNotNull(call.argument<String>("channelCode")),
                                channelName =
                                    requireNotNull(call.argument<String>("channelName")),
                                channelDescription =
                                    requireNotNull(call.argument<String>("channelDescription")),
                                cancelLabel = call.argument<String>("cancelLabel"),
                            )
                            updateCheckForegroundServiceHolds += 1
                            result.success(true)
                        } catch (ex: Exception) {
                            result.error("UPDATE_CHECK_SERVICE_ERROR", ex.message, null)
                        }
                    }
                    "showUpdateCheckProgress" -> {
                        try {
                            UpdateCheckForegroundService.showProgress(
                                completed = call.argument<Int>("completed") ?: 0,
                                total = call.argument<Int>("total") ?: 0,
                            )
                            result.success(null)
                        } catch (ex: Exception) {
                            result.error("NOTIFICATION_ERROR", ex.message, null)
                        }
                    }
                    "stopUpdateCheckForegroundService" -> {
                        if (updateCheckForegroundServiceHolds > 0) {
                            updateCheckForegroundServiceHolds -= 1
                            UpdateCheckForegroundService.release()
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            DIAGNOSTICS_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "consumeNativeCrashLog" -> {
                    result.success(consumeNativeCrashLog(this))
                }
                "getDisplayDiagnostics" -> {
                    result.success(displayDiagnostics())
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            SHORTCUTS_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "setLauncherShortcuts" -> {
                    @Suppress("UNCHECKED_CAST")
                    val shortcuts = call.argument<List<Map<String, String>>>("shortcuts") ?: emptyList()
                    setLauncherShortcuts(shortcuts)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        shareChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            SHARE_CHANNEL,
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "getInitialSharedText" -> {
                        if (initialSharedTextConsumed) {
                            result.success(null)
                            return@setMethodCallHandler
                        }
                        initialSharedTextConsumed = true
                        val sharedText = pendingSharedText ?: getSharedTextFromIntent(intent)
                        pendingSharedText = null
                        result.success(sharedText)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        deliverPendingSharedText()
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        resetNotificationChannel(null)
        installerChannel = null
        deviceAppsChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    /// Densities behind the user's Display size setting, for shared diagnostic logs.
    ///
    /// The activity renders at [withCappedDisplayScale]'s capped density, so a
    /// Flutter-side devicePixelRatio alone cannot tell whether the user picked a
    /// large Display size or the cap silently overrode it. The application
    /// context keeps the uncapped system configuration, so both are reported.
    private fun displayDiagnostics(): Map<String, Any> = mapOf(
        "stableDensityDpi" to DisplayMetrics.DENSITY_DEVICE_STABLE,
        "systemDensityDpi" to applicationContext.resources.configuration.densityDpi,
        "effectiveDensityDpi" to resources.configuration.densityDpi,
        "isInMultiWindowMode" to isInMultiWindowMode,
    )

    private fun enqueueSharedText(sharedText: String) {
        pendingSharedText = sharedText
        deliverPendingSharedText()
    }

    private fun deliverPendingSharedText() {
        val channel = shareChannel ?: return
        val sharedText = pendingSharedText ?: return
        channel.invokeMethod(
            "onSharedText",
            sharedText,
            object : MethodChannel.Result {
                override fun success(result: Any?) {
                    if (pendingSharedText == sharedText) {
                        pendingSharedText = null
                    }
                }

                override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                }

                override fun notImplemented() {
                }
            },
        )
    }

    private fun getSharedTextFromIntent(intent: Intent?): String? {
        // Accept any text/* share (matches the manifest's text/* SEND filter and
        // upstream's broadened handling), not just text/plain.
        if (intent?.action != Intent.ACTION_SEND ||
            intent.type?.startsWith("text/") != true
        ) {
            return null
        }
        // A share that started ObtainX from cold is the root intent of
        // ObtainX's own task (LinkRelayActivity starts it with NEW_TASK).
        // Reopening that task from Recents relaunches with the same intent
        // plus this flag, and must not open Add app on the old share again.
        // app_links skips links relaunched this way, too.
        if ((intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0) {
            return null
        }
        return intent.getCharSequenceExtra(Intent.EXTRA_TEXT)
            ?.toString()
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
    }

    // DocumentsUI resolves EXTRA_INITIAL_URI as a *document* URI, but a picked folder is persisted
    // as a bare tree URI (content://.../tree/<id>), which is not one - the picker silently ignores
    // it and opens wherever it was last left instead. That is most visible when re-picking a folder
    // whose access was lost, where landing on the folder being restored is the whole point. Convert
    // the tree URI to the document URI of its own root so the picker starts there. Resolution is
    // done by DocumentsUI, not by us, so it still works after our own grant is gone.
    private fun initialDocumentUriOf(uriString: String): Uri? {
        return try {
            val uri = Uri.parse(uriString)
            if (DocumentsContract.isTreeUri(uri) && !DocumentsContract.isDocumentUri(this, uri)) {
                DocumentsContract.buildDocumentUriUsingTree(uri, DocumentsContract.getTreeDocumentId(uri))
            } else {
                uri
            }
        } catch (_: Exception) {
            // A malformed persisted URI must not block the picker - just open it with no start location.
            null
        }
    }

    private fun openPersistedDocumentTree(initialUri: String?, result: MethodChannel.Result) {
        if (openPersistedDocumentTreeResult != null) {
            result.error("PICKER_ACTIVE", "A document tree picker is already active.", null)
            return
        }

        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
            addFlags(Intent.FLAG_GRANT_PREFIX_URI_PERMISSION)
            if (!initialUri.isNullOrBlank() && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                initialDocumentUriOf(initialUri)?.let {
                    putExtra(DocumentsContract.EXTRA_INITIAL_URI, it)
                }
            }
        }

        openPersistedDocumentTreeResult = result
        try {
            startActivityForResult(intent, OPEN_PERSISTED_DOCUMENT_TREE_REQUEST_CODE)
        } catch (ex: Exception) {
            openPersistedDocumentTreeResult = null
            result.error("OPEN_TREE_FAILED", ex.message, null)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != OPEN_PERSISTED_DOCUMENT_TREE_REQUEST_CODE) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }

        val pendingResult = openPersistedDocumentTreeResult ?: return
        openPersistedDocumentTreeResult = null

        if (resultCode != Activity.RESULT_OK) {
            pendingResult.success(null)
            return
        }

        val uri = data?.data
        if (uri == null) {
            pendingResult.success(null)
            return
        }

        val permissionFlags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        val grantedPermissionFlags = data.flags and permissionFlags
        if (grantedPermissionFlags != permissionFlags) {
            pendingResult.error(
                "PERSIST_TREE_PERMISSION_FAILED",
                "The selected folder did not grant read and write permissions.",
                null,
            )
            return
        }
        try {
            contentResolver.takePersistableUriPermission(
                uri,
                grantedPermissionFlags,
            )
            pendingResult.success(uri.toString())
        } catch (ex: Exception) {
            pendingResult.error("PERSIST_TREE_PERMISSION_FAILED", ex.message, null)
        }
    }

    @Suppress("DEPRECATION")
    private fun acquireDownloadKeepAwake(): Boolean = synchronized(downloadKeepAwakeLock) {
        var acquiredWakeLock: PowerManager.WakeLock? = null
        var acquiredWifiLock: WifiManager.WifiLock? = null
        try {
            if (downloadWakeLock?.isHeld != true) {
                val powerManager = getSystemService(Context.POWER_SERVICE) as PowerManager
                acquiredWakeLock = powerManager.newWakeLock(
                    PowerManager.PARTIAL_WAKE_LOCK,
                    DOWNLOAD_WAKE_LOCK_TAG,
                ).apply {
                    setReferenceCounted(false)
                    acquire()
                }
            }

            if (downloadWifiLock?.isHeld != true) {
                val wifiManager = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                    ?: throw IllegalStateException("Wifi service unavailable")
                acquiredWifiLock = wifiManager.createWifiLock(
                    WifiManager.WIFI_MODE_FULL_HIGH_PERF,
                    DOWNLOAD_WIFI_LOCK_TAG,
                ).apply {
                    setReferenceCounted(false)
                    acquire()
                }
            }

            if (acquiredWakeLock != null) {
                downloadWakeLock = acquiredWakeLock
            }
            if (acquiredWifiLock != null) {
                downloadWifiLock = acquiredWifiLock
            }
            downloadKeepAwakeCount += 1
            true
        } catch (_: Exception) {
            try {
                if (acquiredWifiLock?.isHeld == true) {
                    acquiredWifiLock.release()
                }
            } catch (_: Exception) { }
            try {
                if (acquiredWakeLock?.isHeld == true) {
                    acquiredWakeLock.release()
                }
            } catch (_: Exception) { }
            false
        }
    }

    private fun releaseDownloadKeepAwake() {
        synchronized(downloadKeepAwakeLock) {
            if (downloadKeepAwakeCount > 0) {
                downloadKeepAwakeCount -= 1
            }
            if (downloadKeepAwakeCount > 0) return@synchronized

            try {
                if (downloadWifiLock?.isHeld == true) {
                    downloadWifiLock?.release()
                }
            } catch (_: Exception) { }
            downloadWifiLock = null

            try {
                if (downloadWakeLock?.isHeld == true) {
                    downloadWakeLock?.release()
                }
            } catch (_: Exception) { }
            downloadWakeLock = null
        }
    }

    private fun showDownloadProgressNotification(call: io.flutter.plugin.common.MethodCall): Boolean {
        val id = call.argument<Int>("id") ?: return false
        val title = call.argument<String>("title") ?: return false
        val message = call.argument<String>("message") ?: ""
        val channelCode = call.argument<String>("channelCode") ?: return false
        val progressPercent = call.argument<Int>("progressPercent") ?: 0
        val indeterminate = call.argument<Boolean>("indeterminate") ?: false
        val shortCriticalText = call.argument<String>("shortCriticalText")

        val contentIntent = openAppPendingIntent(this, id)
        val cancelAppId = call.argument<String>("appId")
        val cancelIntent = if (!indeterminate && !cancelAppId.isNullOrBlank()) {
            PendingIntent.getBroadcast(
                this,
                id,
                Intent(this, DownloadActionReceiver::class.java).apply {
                    action = DownloadActionReceiver.ACTION_CANCEL_DOWNLOAD
                    putExtra(DownloadActionReceiver.EXTRA_APP_ID, cancelAppId)
                },
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        } else {
            null
        }
        val accentColor = getNotificationAccentColor(this)
        val builder = Notification.Builder(this, channelCode)
            .setSmallIcon(R.drawable.ic_notification)
            .setColor(accentColor)
            .setContentTitle(title)
            .setContentText(message)
            .setContentIntent(contentIntent)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setProgress(100, progressPercent.coerceIn(0, 100), indeterminate)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.BAKLAVA) {
            val progressStyle = Notification.ProgressStyle()
                .setProgressIndeterminate(indeterminate)
            if (!indeterminate) {
                progressStyle
                    .setStyledByProgress(true)
                    .setProgress(progressPercent.coerceIn(0, 100))
                    .setProgressSegments(
                        listOf(
                            Notification.ProgressStyle.Segment(100)
                                .setColor(accentColor),
                        ),
                    )
            }
            builder
                .setStyle(progressStyle)
                .addExtras(android.os.Bundle().apply {
                    putBoolean(REQUEST_PROMOTED_ONGOING_EXTRA, true)
                })
        }
        if (cancelIntent != null) {
            builder.addAction(
                R.drawable.ic_notification,
                call.argument<String>("cancelLabel") ?: "Cancel",
                cancelIntent,
            )
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.BAKLAVA && !shortCriticalText.isNullOrBlank()) {
            builder.setShortCriticalText(shortCriticalText)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.BAKLAVA) {
            try {
                builder.javaClass
                    .getMethod("setRequestPromotedOngoing", Boolean::class.javaPrimitiveType)
                    .invoke(builder, true)
            } catch (_: Exception) {
                // Present as ProgressStyle even on Android 16 builds that do not expose the promotion setter.
            }
        }
        val notificationManager = getSystemService(NotificationManager::class.java)
        notificationManager.notify(id, builder.build())
        return true
    }

    private fun startDownloadForegroundService(call: io.flutter.plugin.common.MethodCall) {
        val intent = Intent(this, DownloadForegroundService::class.java).apply {
            putExtra(
                DownloadForegroundService.EXTRA_NOTIFICATION_ID,
                call.argument<Int>("id") ?: 0,
            )
            putExtra(DownloadForegroundService.EXTRA_APP_ID, call.argument<String>("appId"))
            putExtra(DownloadForegroundService.EXTRA_TITLE, call.argument<String>("title"))
            putExtra(DownloadForegroundService.EXTRA_MESSAGE, call.argument<String>("message"))
            putExtra(DownloadForegroundService.EXTRA_CHANNEL_CODE, call.argument<String>("channelCode"))
            putExtra(DownloadForegroundService.EXTRA_CHANNEL_NAME, call.argument<String>("channelName"))
            putExtra(
                DownloadForegroundService.EXTRA_CHANNEL_DESCRIPTION,
                call.argument<String>("channelDescription"),
            )
            putExtra(DownloadForegroundService.EXTRA_CANCEL_LABEL, call.argument<String>("cancelLabel"))
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            startForegroundService(intent)
        } else {
            startService(intent)
        }
        downloadForegroundServiceCount += 1
    }

    private fun stopDownloadForegroundService() {
        if (downloadForegroundServiceCount > 0) {
            downloadForegroundServiceCount -= 1
        }
        if (downloadForegroundServiceCount > 0) {
            return
        }
        stopService(Intent(this, DownloadForegroundService::class.java))
    }


    @Suppress("DEPRECATION")
    /// One-pass compact enumeration of installed apps. Returns only the fields
    /// the bulk-add flow needs (package name, label, system flag, source dir),
    /// so the platform-channel reply is tiny — instead of marshalling a full
    /// PackageInfo + ApplicationInfo per app across the channel and decoding it
    /// on the Flutter UI isolate, which was the source of the bulk-scan hitch.
    private fun getInstalledAppsLight(): List<Map<String, Any?>> {
        val pm = packageManager
        @Suppress("DEPRECATION")
        val packages = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pm.getInstalledPackages(PackageManager.PackageInfoFlags.of(0))
        } else {
            pm.getInstalledPackages(0)
        }
        val out = ArrayList<Map<String, Any?>>(packages.size)
        for (pkg in packages) {
            val appInfo = pkg.applicationInfo ?: continue
            val packageName = pkg.packageName ?: continue
            val isSystem =
                (appInfo.flags and ApplicationInfo.FLAG_SYSTEM) != 0 ||
                    (appInfo.flags and ApplicationInfo.FLAG_UPDATED_SYSTEM_APP) != 0
            val label = try {
                pm.getApplicationLabel(appInfo).toString()
            } catch (_: Exception) {
                packageName
            }
            out.add(
                mapOf(
                    "packageName" to packageName,
                    "label" to label,
                    "isSystem" to isSystem,
                    "sourceDir" to appInfo.sourceDir,
                ),
            )
        }
        return out
    }

    /// Renders an installed app's icon to PNG bytes. Drawing the drawable onto
    /// a canvas composites adaptive icons (API 26+ foreground/background layers)
    /// correctly into a full square bitmap; the Flutter side handles shaping and
    /// downscales on decode. Capped to [maxIconPx] to keep the payload small.
    private fun getAppIconBytes(packageName: String): ByteArray? {
        return try {
            val appInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                packageManager.getApplicationInfo(
                    packageName,
                    PackageManager.ApplicationInfoFlags.of(0),
                )
            } else {
                @Suppress("DEPRECATION")
                packageManager.getApplicationInfo(packageName, 0)
            }
            val drawable = packageManager.getApplicationIcon(appInfo)
            val bitmap = drawableToBitmap(drawable)
            ByteArrayOutputStream().use { stream ->
                bitmap.compress(Bitmap.CompressFormat.PNG, 100, stream)
                stream.toByteArray()
            }
        } catch (_: Exception) {
            null
        }
    }

    /// Renders the launcher icon of an APK file that is not installed, so an app
    /// whose source publishes no icon can still show one.
    ///
    /// getPackageArchiveInfo leaves sourceDir/publicSourceDir unset, and loadIcon
    /// resolves the icon resource through those paths: without them the loader
    /// has no archive to read from and falls back to the default icon. Pointing
    /// both at the APK makes it read the resource out of the archive itself.
    private fun getApkArchiveIconBytes(archiveFilePath: String): ByteArray? {
        return try {
            val packageInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                packageManager.getPackageArchiveInfo(
                    archiveFilePath,
                    PackageManager.PackageInfoFlags.of(0),
                )
            } else {
                @Suppress("DEPRECATION")
                packageManager.getPackageArchiveInfo(archiveFilePath, 0)
            } ?: return null
            val appInfo = packageInfo.applicationInfo ?: return null
            appInfo.sourceDir = archiveFilePath
            appInfo.publicSourceDir = archiveFilePath
            val drawable = appInfo.loadIcon(packageManager)
            val bitmap = drawableToBitmap(drawable)
            ByteArrayOutputStream().use { stream ->
                bitmap.compress(Bitmap.CompressFormat.PNG, 100, stream)
                stream.toByteArray()
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun drawableToBitmap(drawable: Drawable): Bitmap {
        val maxIconPx = 192
        val intrinsicW = drawable.intrinsicWidth
        val intrinsicH = drawable.intrinsicHeight
        var width = if (intrinsicW > 0) intrinsicW else maxIconPx
        var height = if (intrinsicH > 0) intrinsicH else maxIconPx
        val largest = maxOf(width, height)
        if (largest > maxIconPx) {
            val scale = maxIconPx.toFloat() / largest
            width = (width * scale).roundToInt().coerceAtLeast(1)
            height = (height * scale).roundToInt().coerceAtLeast(1)
        }
        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        drawable.setBounds(0, 0, width, height)
        drawable.draw(canvas)
        return bitmap
    }

    /// Returns the file paths of every weight/style in the device's default
    /// font family. The regular file is found by matching Typeface.DEFAULT's
    /// metrics (the same heuristic the old android_system_font plugin used, so
    /// a user-selected OEM font is still honoured); its siblings are then
    /// gathered by shared family stem. Registering all of them under one Flutter
    /// family yields real bold/medium instead of the faux bold you get from a
    /// single regular file. On a modern device where the default is one variable
    /// font file, that single file is returned and Flutter derives weights from
    /// its weight axis.
    private fun getSystemFontFiles(): List<String> {
        val fallback = "/system/fonts/Roboto-Regular.ttf"
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            return listOf(fallback).filter { File(it).exists() }
        }
        val blacklist = "/system/fonts/DroidSansMono.ttf"
        val defaultMetrics = Paint().apply {
            typeface = Typeface.DEFAULT
            textSize = 100f
        }.fontMetrics

        val fonts = SystemFonts.getAvailableFonts()
        var baseFile: File? = null
        for (font in fonts) {
            val file = font.file ?: continue
            if (file.absolutePath == blacklist) continue
            val metrics = Paint().apply {
                typeface = Typeface.createFromFile(file)
                textSize = 100f
            }.fontMetrics
            if (metricsMatch(defaultMetrics, metrics)) {
                baseFile = file
                break
            }
        }
        val base = baseFile ?: return listOf(fallback).filter { File(it).exists() }

        val stem = fontFamilyStem(base.name)
        val paths = LinkedHashSet<String>()
        paths.add(base.absolutePath)
        for (font in fonts) {
            val file = font.file ?: continue
            if (file.parent == base.parent && fontFamilyStem(file.name) == stem) {
                paths.add(file.absolutePath)
            }
        }
        return paths.toList()
    }

    private fun metricsMatch(m1: Paint.FontMetrics, m2: Paint.FontMetrics): Boolean {
        val threshold = 0.0001f
        return abs(m1.ascent - m2.ascent) < threshold &&
            abs(m1.descent - m2.descent) < threshold &&
            abs(m1.leading - m2.leading) < threshold &&
            abs(m1.bottom - m2.bottom) < threshold &&
            abs(m1.top - m2.top) < threshold
    }

    /// "Roboto-Regular.ttf" -> "Roboto"; "NotoSans-BoldItalic.otf" -> "NotoSans".
    /// Groups the weight/style files of one family without mixing in condensed
    /// or otherwise-named variants (e.g. "RobotoFlex").
    private fun fontFamilyStem(fileName: String): String =
        fileName.substringBeforeLast('.').substringBefore('-')

    private fun getApplicationLabels(packageNames: List<String>): Map<String, String> {
        val labelsByPackageName = mutableMapOf<String, String>()
        for (packageName in packageNames) {
            try {
                val applicationInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    packageManager.getApplicationInfo(
                        packageName,
                        PackageManager.ApplicationInfoFlags.of(0),
                    )
                } else {
                    packageManager.getApplicationInfo(packageName, 0)
                }
                labelsByPackageName[packageName] =
                    packageManager.getApplicationLabel(applicationInfo).toString()
            } catch (_: PackageManager.NameNotFoundException) {
                // App was uninstalled between package scan and label lookup.
            }
        }
        return labelsByPackageName
    }

    @Suppress("DEPRECATION")
    private fun getSigningCertificates(packageName: String): Map<String, Any>? {
        val packageInfo = try {
            when {
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU ->
                    packageManager.getPackageInfo(
                        packageName,
                        PackageManager.PackageInfoFlags.of(
                            PackageManager.GET_SIGNING_CERTIFICATES.toLong(),
                        ),
                    )
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.P ->
                    packageManager.getPackageInfo(
                        packageName,
                        PackageManager.GET_SIGNING_CERTIFICATES,
                    )
                else ->
                    packageManager.getPackageInfo(
                        packageName,
                        PackageManager.GET_SIGNATURES,
                    )
            }
        } catch (_: PackageManager.NameNotFoundException) {
            return null
        }

        val hasMultipleSigners =
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
                packageInfo.signingInfo?.hasMultipleSigners() == true
        val signatures = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val signingInfo = packageInfo.signingInfo ?: return null
            if (hasMultipleSigners) {
                signingInfo.apkContentsSigners
            } else {
                signingInfo.signingCertificateHistory
            }
        } else {
            packageInfo.signatures
        }

        return mapOf(
            "hasMultipleSigners" to hasMultipleSigners,
            "signatures" to (signatures?.map { it.toByteArray() } ?: emptyList<ByteArray>()),
        )
    }

    /// Signer certificates (DER bytes) of the APK at [archiveFilePath] on
    /// Android 8/8.1, null elsewhere or when it can't be read (v1.7.4 sync
    /// D16 b). PackageInfo.signingInfo only exists from Android 9, so the
    /// android_package_manager plugin returns no signer there, and a pinned
    /// expected certificate would block every install. GET_SIGNATURES makes
    /// getPackageArchiveInfo collect the archive's certificates on these
    /// versions. Android 9+ reads them through the plugin (upstream #3475).
    @Suppress("DEPRECATION")
    private fun getApkArchiveSignatures(archiveFilePath: String): List<ByteArray>? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) return null
        val packageInfo = packageManager.getPackageArchiveInfo(
            archiveFilePath,
            PackageManager.GET_SIGNATURES,
        ) ?: return null
        return packageInfo.signatures?.map { it.toByteArray() }
    }

    /**
     * One entry per install-capable activity across all apps. Apps that expose
     * several install-capable activities return all of them so the user can
     * pick the specific intent they want.
     */
    private fun listInstallTargets(): List<Map<String, String>> {
        val targets = ArrayList<Map<String, String>>()
        val probe = Uri.parse("content://dev.imranr.obtainium.probe/sample.apk")
        val actions = listOf(Intent.ACTION_VIEW, Intent.ACTION_INSTALL_PACKAGE)
        for (action in actions) {
            @Suppress("DEPRECATION")
            val intent = Intent(action).setDataAndType(probe, APK_MIME)
            for (resolved in packageManager.queryIntentActivities(intent, 0)) {
                val info = resolved.activityInfo ?: continue
                val pkg = info.packageName ?: continue
                if (pkg == packageName) continue
                val activity = info.name ?: continue
                val activityLabel = runCatching {
                    when {
                        resolved.labelRes != 0 || resolved.nonLocalizedLabel != null ->
                            resolved.loadLabel(packageManager)
                        info.labelRes != 0 || info.nonLocalizedLabel != null ->
                            info.loadLabel(packageManager)
                        else -> null
                    }?.toString()?.trim()?.ifEmpty { null }
                }.getOrNull()
                targets.add(
                    buildMap {
                        put("package", pkg)
                        put("activity", activity)
                        if (activityLabel != null) {
                            put("activityLabel", activityLabel)
                        }
                    },
                )
            }
        }
        return targets
    }

    /** Exposes a downloaded file through the app's FileProvider as a content:// URI. */
    private fun contentUriForFile(path: String): String {
        val uri = FileProvider.getUriForFile(this, packageName, File(path))
        return uri.toString()
    }

    @Suppress("DEPRECATION")
    private fun launchInstallIntent(
        apkSourcePaths: List<String>,
        targetPackage: String?,
        targetActivity: String?,
        expectedPkgName: String?,
        methodResult: MethodChannel.Result
    ) {
        if (apkSourcePaths.isEmpty()) {
            methodResult.error("INSTALL_ERROR", "No APK paths", null)
            return
        }
        val sourceFiles = apkSourcePaths.map { path -> File(path) }
        for (source in sourceFiles) {
            if (!source.isFile) {
                methodResult.error("INSTALL_ERROR", "Not a readable file: ${source.path}", null)
                return
            }
        }
        val releaseFiles = sourceFiles.map { copyToReleaseCacheUnique(it) }
        val contentUris = releaseFiles.map { releaseFileToContentUri(it) }

        val installFlag = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            Intent.FLAG_GRANT_READ_URI_PERMISSION
        } else {
            0
        }

        val primaryMime = if (releaseFiles.size == 1) {
            mimeTypeForInstallableFile(releaseFiles[0])
        } else {
            APK_MIME
        }
        // Third-party installers commonly expose the same "open file" entry point used
        // by file managers. Use ACTION_VIEW for every format so installers such as Thor
        // parse APKs as well as XAPK/APKM/ZIP bundles.
        //
        // Intentional divergence — do not "fix": this launch never requests a result
        // (no Intent.EXTRA_RETURN_RESULT / startActivityForResult). Upstream Obtainium
        // adopted that result-request handoff (#3091); ObtainX removed it (b9228270)
        // because installers then close their own Open/Done screen. Completion comes
        // from the package broadcast plus focus/resume below. See localdocs
        // UPSTREAM_SYNC_GUIDE §3.10/§5.
        val intent = Intent(Intent.ACTION_VIEW).apply {
            if (contentUris.size == 1) {
                setDataAndType(contentUris[0], primaryMime)
            } else {
                clipData = ClipData.newUri(contentResolver, "apk", contentUris[0]).apply {
                    for (idx in 1 until contentUris.size) {
                        addItem(ClipData.Item(contentUris[idx]))
                    }
                }
                setDataAndType(contentUris[0], primaryMime)
            }
            flags = installFlag or Intent.FLAG_ACTIVITY_NEW_TASK
            if (!targetPackage.isNullOrEmpty() && !targetActivity.isNullOrEmpty()) {
                component = ComponentName(targetPackage, targetActivity)
            } else if (!targetPackage.isNullOrEmpty()) {
                setPackage(targetPackage)
            }
        }

        // If a saved external installer activity was renamed or removed after the
        // installer app updated, fall back to package-only resolution so Android
        // picks the package's current install activity instead of crashing with
        // ActivityNotFoundException.
        if (!targetPackage.isNullOrEmpty()) {
            val resolvedExplicit = packageManager.resolveActivity(intent, 0)
            if (resolvedExplicit == null) {
                intent.component = null
                intent.setPackage(targetPackage)
                var resolvedFallback = packageManager.resolveActivity(intent, 0)
                if (resolvedFallback == null &&
                    contentUris.size == 1 &&
                    primaryMime == APK_MIME
                ) {
                    intent.action = Intent.ACTION_INSTALL_PACKAGE
                    resolvedFallback = packageManager.resolveActivity(intent, 0)
                    if (resolvedFallback == null) {
                        intent.action = Intent.ACTION_VIEW
                    }
                }
                if (resolvedFallback == null) {
                    for (releaseFile in releaseFiles) {
                        try { releaseFile.delete() } catch (_: Exception) { }
                    }
                    methodResult.error("EXTERNAL_INSTALLER_NOT_FOUND", targetPackage, null)
                    return
                }
            }
        }

        if (expectedPkgName.isNullOrEmpty()) {
            val launched = try {
                startActivity(intent)
                true
            } catch (_: Exception) {
                false
            }
            if (launched) {
                Handler(Looper.getMainLooper()).postDelayed({
                    for (releaseFile in releaseFiles) {
                        try { releaseFile.delete() } catch (_: Exception) { }
                    }
                }, UNTRACKED_RELEASE_FILE_CLEANUP_DELAY_MS)
            } else {
                for (releaseFile in releaseFiles) {
                    try { releaseFile.delete() } catch (_: Exception) { }
                }
            }
            methodResult.success(false)
            return
        }

        val handler = Handler(Looper.getMainLooper())

        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, broadcastIntent: Intent) {
                // Use [installWatcher] only (one assignment before [registerReceiver]) so there is no
                // window where a captured ref and [installWatcher] disagree. Tie this callback to the
                // watcher instance via [InstallWatcher.receiver] so a stale registration after a new
                // install does not mutate the wrong session.
                val session = installWatcher ?: return
                if (session.receiver !== this) return
                val changedPkg = broadcastIntent.data?.schemeSpecificPart ?: return
                if (changedPkg != expectedPkgName || session.responded) return
                if (session.packageInstallBroadcastReceived) return
                session.packageInstallBroadcastReceived = true
                installerChannel?.invokeMethod(
                    "thirdPartyInstallPackageChanged",
                    mapOf("packageName" to changedPkg),
                )
                if (!session.focusLost) {
                    // Background mode: TPI never took focus, complete after short settle.
                    session.handler.postDelayed({
                        if (
                            installWatcher === session &&
                            !session.responded &&
                            session.packageInstallBroadcastReceived &&
                            !session.focusLost
                        ) {
                            completeThirdPartyInstallSession(
                                session,
                                InstallSessionOutcome.Success(true),
                            )
                        }
                    }, INSTALL_BROADCAST_BATCH_CONTINUE_DELAY_MS)
                } else {
                    // Interactive mode: install confirmed, waiting for focus to return.
                    // Schedule a fallback so we don't wait the full 120s if onWindowFocusChanged
                    // never fires (some TPIs don't return focus reliably).
                    session.handler.postDelayed({
                        if (installWatcher === session && !session.responded) {
                            completeThirdPartyInstallSession(
                                session,
                                InstallSessionOutcome.Success(true),
                            )
                        }
                    }, BROADCAST_CONFIRMED_INTERACTIVE_FALLBACK_MS)
                }
            }
        }

        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_PACKAGE_ADDED)
            addAction(Intent.ACTION_PACKAGE_REPLACED)
            addDataScheme("package")
        }
        val sessionWatcher = InstallWatcher(
            methodResult,
            handler,
            receiver,
            releaseFiles,
        )
        // Settle a session still open from an earlier handoff before replacing it:
        // its timeout bails on the identity check, so it would never answer Dart
        // and its receiver would stay registered (adapted from upstream 65126176).
        installWatcher?.let { stale ->
            completeThirdPartyInstallSession(
                stale,
                InstallSessionOutcome.Success(stale.packageInstallBroadcastReceived),
            )
        }
        installWatcher = sessionWatcher
        registerReceiver(receiver, filter)

        handler.postDelayed({
            if (installWatcher !== sessionWatcher || sessionWatcher.responded) return@postDelayed
            completeThirdPartyInstallSession(
                sessionWatcher,
                InstallSessionOutcome.Success(sessionWatcher.packageInstallBroadcastReceived),
            )
        }, INSTALL_TIMEOUT_MS)

        handler.post {
            try {
                startActivity(intent)
            } catch (ex: ActivityNotFoundException) {
                if (installWatcher === sessionWatcher && !sessionWatcher.responded) {
                    val code = if (!targetPackage.isNullOrEmpty()) {
                        "EXTERNAL_INSTALLER_NOT_FOUND"
                    } else {
                        "INSTALL_ERROR"
                    }
                    val message = if (!targetPackage.isNullOrEmpty()) {
                        targetPackage
                    } else {
                        ex.message
                    }
                    completeThirdPartyInstallSession(
                        sessionWatcher,
                        InstallSessionOutcome.Error(code, message),
                    )
                } else {
                    for (releaseFile in releaseFiles) {
                        try { releaseFile.delete() } catch (_: Exception) { }
                    }
                }
            } catch (ex: Exception) {
                if (installWatcher === sessionWatcher && !sessionWatcher.responded) {
                    completeThirdPartyInstallSession(
                        sessionWatcher,
                        InstallSessionOutcome.Error("INSTALL_ERROR", ex.message),
                    )
                } else {
                    // Guard failed: session already finished or replaced — still drop cache copies
                    // (success path keeps files until [completeThirdPartyInstallSession] runs).
                    for (releaseFile in releaseFiles) {
                        try { releaseFile.delete() } catch (_: Exception) { }
                    }
                }
            }
        }
    }

    private fun releaseFileToContentUri(releaseFile: File): Uri {
        val providerAuthority = findCacheProviderAuthority()
        val relativePath = releaseFile.path.drop(cacheDir.path.length)
        return Uri.Builder()
            .scheme("content")
            .authority(providerAuthority)
            .encodedPath(relativePath)
            .build()
    }

    private fun findCacheProviderAuthority(): String {
        val packageInfo = packageManager.getPackageInfo(packageName, PackageManager.GET_PROVIDERS)
        val providerInfo = packageInfo.providers?.find {
            it.name == CacheContentProvider::class.java.name
        } ?: throw IllegalStateException("CacheContentProvider not found in manifest")
        return providerInfo.authority
    }

    private fun copyToReleaseCacheUnique(sourceFile: File): File {
        val releasesDir = File(cacheDir, RELEASE_DIR).apply { mkdirs() }
        val uniquePrefix = UUID.randomUUID().toString()
        val releaseFile = File(releasesDir, "${uniquePrefix}_${sourceFile.name}")
        sourceFile.inputStream().use { input ->
            releaseFile.outputStream().use { output ->
                input.copyTo(output)
            }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            try {
                val cacheRoot = cacheDir.parentFile!!.parentFile!!
                generateSequence(releaseFile) { it.parentFile }
                    .takeWhile { it != cacheRoot }
                    .forEach { file ->
                        val mode = if (file.isDirectory) 0b001001001 else 0b100100100
                        val oldMode = Os.stat(file.path).st_mode and 0b111111111111
                        val newMode = oldMode or mode
                        if (newMode != oldMode) Os.chmod(file.path, newMode)
                    }
            } catch (_: Exception) { }
        }
        return releaseFile
    }

    private fun setLauncherShortcuts(shortcuts: List<Map<String, String>>) {
        val shortcutManager = getSystemService(ShortcutManager::class.java) ?: return
        val iconMap = mapOf(
            "check_updates" to R.drawable.ic_shortcut_refresh,
            "add_app" to R.drawable.ic_shortcut_add,
            "updates_available" to R.drawable.ic_shortcut_updates,
        )
        val dynamicShortcuts = shortcuts.mapIndexedNotNull { index, item ->
            val id = item["id"] ?: return@mapIndexedNotNull null
            val shortLabel = item["shortLabel"] ?: return@mapIndexedNotNull null
            val longLabel = item["longLabel"] ?: shortLabel
            val uri = item["uri"] ?: return@mapIndexedNotNull null
            val iconRes = iconMap[id] ?: return@mapIndexedNotNull null
            // Through LinkRelayActivity, as every obtainium:// link goes: the
            // launcher adds only NEW_TASK to a dynamic shortcut, which stacks a
            // second MainActivity when another screen is on top of it (#354).
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(uri), this, LinkRelayActivity::class.java)
            ShortcutInfo.Builder(this, id)
                .setShortLabel(shortLabel)
                .setLongLabel(longLabel)
                .setIcon(Icon.createWithResource(this, iconRes))
                .setIntent(intent)
                .setRank(index)
                .build()
        }
        shortcutManager.dynamicShortcuts = dynamicShortcuts
    }
}
