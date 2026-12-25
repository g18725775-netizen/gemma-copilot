package com.gemmakitt.butler

import android.app.Notification
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification

/// Reads notifications (Viber, Messenger, SMS, missed calls) and hands them
/// to Dart for the allowlist/cooldown/TTS pipeline. Requires the one-time
/// "Notification access" grant.
class ButlerNotificationListener : NotificationListenerService() {

    override fun onNotificationPosted(sbn: StatusBarNotification) {
        if (sbn.isOngoing) return
        if (sbn.packageName == packageName) return

        val extras = sbn.notification?.extras ?: return
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString() ?: ""
        val text = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString() ?: ""
        val bigText = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()

        NotificationBus.push(
            mapOf(
                "package" to sbn.packageName,
                "title" to title,
                "text" to (bigText ?: text),
            )
        )
    }
}
