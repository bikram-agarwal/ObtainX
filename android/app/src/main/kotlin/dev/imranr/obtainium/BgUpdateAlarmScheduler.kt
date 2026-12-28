package dev.imranr.obtainium

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import com.pravera.flutter_foreground_task.FlutterForegroundTaskLifecycleListener
import com.pravera.flutter_foreground_task.FlutterForegroundTaskStarter
import com.pravera.flutter_foreground_task.PreferencesKey as PrefsKey
import com.pravera.flutter_foreground_task.models.ForegroundTaskEventType
import com.pravera.flutter_foreground_task.models.ForegroundTaskOptions
import com.pravera.flutter_foreground_task.service.ForegroundService
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Drives periodic wake-ups for the foreground background-update service
 * (`useFGService`) via [AlarmManager] and holds CPU/Wi-Fi locks only while a
 * check, download, or install is actually running (#425).
 *
 * `flutter_foreground_task`'s built-in `allowWakeLock` / `allowWifiLock` flags
 * hold both locks for the entire lifetime of the service so its coroutine
 * `delay()` loop can keep ticking while the screen is off, which prevents the
 * device from ever entering deep sleep. Instead, we configure the plugin with
 * `allowWakeLock = false`, `allowWifiLock = false`, and
 * `eventAction = NOTHING`, and schedule `ELAPSED_REALTIME_WAKEUP` alarms here.
 *
 * All callbacks here run on the main thread (Application.onCreate,
 * BroadcastReceiver.onReceive, plugin lifecycle hooks, MethodChannel handlers,
 * and the safety-timeout Handler).
 */
object BgUpdateAlarmScheduler : FlutterForegroundTaskLifecycleListener {
    const val ACTION_BG_UPDATE_TICK = "dev.imranr.obtainium.ACTION_BG_UPDATE_TICK"
    const val CHANNEL_NAME = "dev.imranr.obtainium/bg_update_service"
    const val TICK_COMMAND = "bg_check"

    private const val WAKE_LOCK_TAG = "ObtainX:BgUpdateWakeLock"
    private const val WIFI_LOCK_TAG = "ObtainX:BgUpdateWifiLock"
    private const val ALARM_REQUEST_CODE = 66601

    // Must stay in sync with `_backgroundWakePeriod` in lib/main.dart.
    private const val WAKE_PERIOD_MS = 15 * 60 * 1000L

    // Hard safety cap so a crashed/hung Dart run can never leak a lock.
    private const val RUN_LOCK_TIMEOUT_MS = 60 * 60 * 1000L

    private val mainHandler = Handler(Looper.getMainLooper())
    private val safetyTimeoutRunnable = Runnable { releaseLocksAndClearRun() }

    private var installed = false
    private lateinit var appContext: Context
    private var methodChannel: MethodChannel? = null
    private var storageChannel: MethodChannel? = null
    private var userCaStoreChannel: MethodChannel? = null

    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private var activeRunId: Int? = null
    private var nextRunId = 0

    fun install(context: Context) {
        if (installed) return
        installed = true
        appContext = context.applicationContext
        migrateLegacyForegroundTaskOptions(appContext)
        ForegroundService.addTaskLifecycleListener(this)
    }

    /**
     * Clears legacy `allowWakeLock` / `allowWifiLock` / `REPEAT` options from
     * `flutter_foreground_task`'s SharedPreferences before `RebootReceiver` or
     * `ForegroundService` can read them after an app upgrade.
     */
    internal fun migrateLegacyForegroundTaskOptions(context: Context) {
        val prefs = context.getSharedPreferences(
            PrefsKey.FOREGROUND_TASK_OPTIONS_PREFS,
            Context.MODE_PRIVATE,
        )
        if (prefs.all.isEmpty()) return

        val existing = ForegroundTaskOptions.getData(context)
        if (!existing.allowWakeLock &&
            !existing.allowWifiLock &&
            existing.eventAction.type == ForegroundTaskEventType.NOTHING
        ) {
            return
        }

        val updates = mutableMapOf<String, Any>(
            PrefsKey.ALLOW_WAKE_LOCK to false,
            PrefsKey.ALLOW_WIFI_LOCK to false,
            PrefsKey.TASK_EVENT_ACTION to mapOf(
                "taskEventType" to ForegroundTaskEventType.NOTHING.value,
            ),
        )
        existing.stopWithTask?.let { updates[PrefsKey.STOP_WITH_TASK] = it }
        ForegroundTaskOptions.updateData(context, updates)
    }

    override fun onEngineCreate(flutterEngine: FlutterEngine?) {
        methodChannel?.setMethodCallHandler(null)
        methodChannel = null
        storageChannel?.setMethodCallHandler(null)
        storageChannel = null
        userCaStoreChannel?.setMethodCallHandler(null)
        userCaStoreChannel = null
        if (flutterEngine == null) return

        storageChannel = SafStorageChannel.attach(appContext, flutterEngine)
        userCaStoreChannel = UserCaStoreChannel.attach(flutterEngine)

        val channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL_NAME,
        )
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "beginRun" -> {
                    val runId = beginRun(appContext)
                    result.success(runId)
                }
                "acquireWifiLock" -> {
                    val runId = (call.arguments as? Number)?.toInt()
                    if (runId != null && runId == activeRunId) {
                        acquireWifiLock(appContext)
                    }
                    result.success(null)
                }
                "endRun" -> {
                    val runId = (call.arguments as? Number)?.toInt()
                    if (runId == null || runId == activeRunId) {
                        releaseLocksAndClearRun()
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        methodChannel = channel
    }

    override fun onTaskStart(starter: FlutterForegroundTaskStarter) {
        scheduleNextAlarm(appContext)
    }

    override fun onTaskRepeatEvent() {
        // Unused: wake-ups are driven by AlarmManager via onAlarmTick.
    }

    override fun onTaskDestroy() {
        cancelAlarm(appContext)
        releaseLocksAndClearRun()
    }

    override fun onEngineWillDestroy() {
        methodChannel?.setMethodCallHandler(null)
        methodChannel = null
        storageChannel?.setMethodCallHandler(null)
        storageChannel = null
        userCaStoreChannel?.setMethodCallHandler(null)
        userCaStoreChannel = null
        cancelAlarm(appContext)
        releaseLocksAndClearRun()
    }

    fun onAlarmTick(context: Context) {
        val appCtx = context.applicationContext
        if (!ForegroundService.isRunningServiceState.value) {
            cancelAlarm(appCtx)
            releaseLocksAndClearRun()
            return
        }

        scheduleNextAlarm(appCtx)

        val runId = beginRun(appCtx) ?: return
        ForegroundService.sendData(
            mapOf(
                "command" to TICK_COMMAND,
                "runId" to runId,
            ),
        )
    }

    private fun beginRun(context: Context): Int? {
        if (activeRunId != null) return null
        val runId = ++nextRunId
        activeRunId = runId
        acquireWakeLock(context)
        mainHandler.removeCallbacks(safetyTimeoutRunnable)
        mainHandler.postDelayed(safetyTimeoutRunnable, RUN_LOCK_TIMEOUT_MS)
        return runId
    }

    private fun scheduleNextAlarm(context: Context) {
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager
            ?: return
        val triggerAtElapsed = SystemClock.elapsedRealtime() + WAKE_PERIOD_MS
        alarmManager.setAndAllowWhileIdle(
            AlarmManager.ELAPSED_REALTIME_WAKEUP,
            triggerAtElapsed,
            alarmPendingIntent(context),
        )
    }

    private fun cancelAlarm(context: Context) {
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager
            ?: return
        alarmManager.cancel(alarmPendingIntent(context))
    }

    private fun alarmPendingIntent(context: Context): PendingIntent {
        val intent = Intent(context, BgUpdateAlarmReceiver::class.java).apply {
            action = ACTION_BG_UPDATE_TICK
        }
        return PendingIntent.getBroadcast(
            context,
            ALARM_REQUEST_CODE,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    private fun acquireWakeLock(context: Context) {
        if (wakeLock?.isHeld == true) return
        try {
            val powerManager = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
                ?: return
            wakeLock = powerManager.newWakeLock(
                PowerManager.PARTIAL_WAKE_LOCK,
                WAKE_LOCK_TAG,
            ).apply {
                setReferenceCounted(false)
                acquire(RUN_LOCK_TIMEOUT_MS)
            }
        } catch (_: Exception) {
            wakeLock = null
        }
    }

    @Suppress("DEPRECATION")
    private fun acquireWifiLock(context: Context) {
        if (wifiLock?.isHeld == true) return
        try {
            val wifiManager =
                context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                    ?: return
            val lockMode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                WifiManager.WIFI_MODE_FULL_LOW_LATENCY
            } else {
                WifiManager.WIFI_MODE_FULL_HIGH_PERF
            }
            wifiLock = wifiManager.createWifiLock(lockMode, WIFI_LOCK_TAG).apply {
                setReferenceCounted(false)
                acquire()
            }
        } catch (_: Exception) {
            wifiLock = null
        }
    }

    private fun releaseLocksAndClearRun() {
        mainHandler.removeCallbacks(safetyTimeoutRunnable)
        activeRunId = null
        try {
            if (wifiLock?.isHeld == true) wifiLock?.release()
        } catch (_: Exception) {
        }
        wifiLock = null
        try {
            if (wakeLock?.isHeld == true) wakeLock?.release()
        } catch (_: Exception) {
        }
        wakeLock = null
    }
}
