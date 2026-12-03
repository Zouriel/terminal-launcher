package com.zouriel.terminal_launcher

import android.app.Notification
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import com.zouriel.asl.phone.PhoneEvents

/**
 * The launcher's one notification listener (`permissions music`). Android needs
 * its ComponentName to list media sessions; `phone notif` and
 * `phone events notification` read notifications through it. Nothing is stored.
 */
class MediaNotificationListenerService : NotificationListenerService() {
    override fun onListenerConnected() {
        instance = this
        onConnected?.invoke()
    }

    override fun onListenerDisconnected() {
        if (instance === this) instance = null
    }

    override fun onNotificationPosted(sbn: StatusBarNotification) = emit("posted", sbn)
    override fun onNotificationRemoved(sbn: StatusBarNotification) = emit("removed", sbn)

    private fun emit(change: String, sbn: StatusBarNotification) {
        val extras = sbn.notification.extras
        PhoneEvents.hub.emit(
            "notification",
            mapOf(
                "change" to change, "key" to sbn.key, "app" to sbn.packageName,
                "title" to extras.getCharSequence(Notification.EXTRA_TITLE)?.toString().orEmpty(),
                "text" to extras.getCharSequence(Notification.EXTRA_TEXT)?.toString().orEmpty(),
            ),
        )
    }

    companion object {
        @Volatile var instance: MediaNotificationListenerService? = null

        /** Set by the launcher: access just granted, so media sessions can be watched. */
        @Volatile var onConnected: (() -> Unit)? = null
    }
}
