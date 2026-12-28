package dev.imranr.obtainium

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * Receives periodic [AlarmManager] wake-ups for the foreground background-update
 * service and forwards them to [BgUpdateAlarmScheduler].
 */
class BgUpdateAlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context?, intent: Intent?) {
        if (context == null || intent?.action != BgUpdateAlarmScheduler.ACTION_BG_UPDATE_TICK) {
            return
        }
        BgUpdateAlarmScheduler.onAlarmTick(context.applicationContext)
    }
}
