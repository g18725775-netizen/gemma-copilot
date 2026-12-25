package com.gemmakitt.butler

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build

/// Relaunch the always-on voice service after reboot on Android 13 and below.
/// On Android 14+ (API 34+), starting a microphone foreground service from
/// BOOT_COMPLETED is blocked by the OS unless the app is opened by the user.
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_BOOT_COMPLETED) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) return
        try {
            context.startForegroundService(
                Intent(context, WakeWordService::class.java)
                    .putExtra("wakeWord", "copilot")
                    .putExtra("preferWired", true),
            )
        } catch (_: Exception) {
            // Not much can be done at boot; the UI can start it manually.
        }
    }
}
