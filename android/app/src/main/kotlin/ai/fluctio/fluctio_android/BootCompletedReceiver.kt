package ai.fluctio.fluctio_android

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/// Resumes the opt-in always-on delivery after a reboot without the app
/// ever being opened: the service persists its base/cookie (PREF_FILE)
/// exactly for this path, and onStartCommand's null-intent branch (system
/// restart) picks them up. Works only because the service is specialUse —
/// Android 15+ bars dataSync services from BOOT_COMPLETED starts
/// (ForegroundServiceStartNotAllowedException).
class BootCompletedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_BOOT_COMPLETED) return
        val prefs = context.getSharedPreferences(
            NotifyForegroundService.PREF_FILE, Context.MODE_PRIVATE,
        )
        // Never configured (mode never switched on): nothing to resume.
        if (prefs.getString(NotifyForegroundService.PREF_BASE, "").isNullOrEmpty()) return
        context.startForegroundService(Intent(context, NotifyForegroundService::class.java))
    }
}
