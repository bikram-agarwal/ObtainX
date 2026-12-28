package dev.imranr.obtainium

import android.app.Application

class ObtainXApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        // Install before RebootReceiver or ForegroundService can run so
        // AlarmManager wake-ups and legacy lock-option migration are active
        // even on cold boot or app self-update without MainActivity.
        BgUpdateAlarmScheduler.install(this)
    }
}
