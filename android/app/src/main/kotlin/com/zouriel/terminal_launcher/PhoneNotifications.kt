package com.zouriel.terminal_launcher

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.RemoteInput
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.service.notification.StatusBarNotification
import androidx.core.app.NotificationCompat
import com.zouriel.asl.phone.PhoneCommandHandler
import com.zouriel.asl.phone.PhoneEvents
import com.zouriel.asl.phone.PhoneReply
import com.zouriel.asl.phone.needsPermission
import com.zouriel.asl.phone.android.appLabel
import com.zouriel.asl.phone.phoneFail

data class NotifyRequest(val title: String, val text: String, val id: Int, val buttons: List<String>, val keep: Boolean)

data class NotificationAction(val title: String, val reply: Boolean)
data class NotificationEntry(
    val key: String, val app: String, val appName: String, val title: String, val text: String,
    val time: Long, val actions: List<NotificationAction>,
)

/** `phone notify` arguments and `phone notif` text: pure, so they are unit-tested. */
object NotificationText {
    const val DEFAULT_ID = 7001
    const val MAX_BUTTONS = 3
    const val NOTIFY_USAGE = "usage: phone notify <title> [text] [--id n] [--button label]... [--keep]"

    /** [args] after "notify". */
    fun parseNotify(args: List<String>): NotifyRequest {
        val title = args.firstOrNull() ?: phoneFail(NOTIFY_USAGE)
        val text = ArrayList<String>()
        val buttons = ArrayList<String>()
        var id = DEFAULT_ID
        var keep = false
        var i = 1
        while (i < args.size) {
            when (args[i]) {
                "--id" -> id = args.getOrNull(++i)?.toIntOrNull() ?: phoneFail("--id needs a number; $NOTIFY_USAGE")
                "--button" -> buttons += args.getOrNull(++i) ?: phoneFail("--button needs a label; $NOTIFY_USAGE")
                "--keep" -> keep = true
                else -> text += args[i]
            }
            i++
        }
        if (buttons.size > MAX_BUTTONS) phoneFail("Android shows at most $MAX_BUTTONS buttons")
        return NotifyRequest(title, text.joinToString(" "), id, buttons, keep)
    }

    /** Distinct for every notification and button, so one tap never reports another's. */
    fun requestCode(id: Int, button: Int): Int = id * (MAX_BUTTONS + 1) + button

    fun list(items: List<NotificationEntry>) = PhoneReply.list(
        items, "no notifications",
        { n ->
            mapOf(
                "key" to n.key, "app" to n.app, "appName" to n.appName, "title" to n.title, "text" to n.text,
                "time" to n.time,
                "actions" to n.actions.mapIndexed { i, a -> mapOf("index" to i, "title" to a.title, "reply" to a.reply) },
            )
        },
        { n ->
            val actions = n.actions.mapIndexed { i, a -> "$i ${a.title}${if (a.reply) " (reply)" else ""}" }
            "${n.appName}: ${n.title}${if (n.text.isEmpty()) "" else " | ${n.text.replace('\n', ' ')}"}\n  key: ${n.key}" +
                if (actions.isEmpty()) "" else "\n  actions: ${actions.joinToString(", ")}"
        },
    )
}

/** `phone notify` (our own notifications) and `phone notif` (everyone's). */
class NotificationCommands(private val context: Context) : PhoneCommandHandler {
    override val names = setOf("notify", "notif")

    override fun handle(args: List<String>): PhoneReply =
        if (args[0] == "notify") post(NotificationText.parseNotify(args.drop(1))) else notif(args)

    private fun post(request: NotifyRequest): PhoneReply {
        val manager = context.getSystemService(NotificationManager::class.java)
        if (!manager.areNotificationsEnabled()) {
            phoneFail("notifications are off for the launcher; allow them in Android Settings > Apps > Terminal Launcher > Notifications")
        }
        manager.createNotificationChannel(NotificationChannel("phone", "Phone", NotificationManager.IMPORTANCE_DEFAULT))
        val builder = NotificationCompat.Builder(context, "phone").setSmallIcon(R.drawable.ic_stat_terminal)
            .setContentTitle(request.title).setContentText(request.text).setAutoCancel(true)
        request.buttons.forEachIndexed { index, label ->
            val intent = Intent(context, PhoneNotifyButtonReceiver::class.java)
                // The data makes each PendingIntent its own even if two request codes ever met.
                .setData(Uri.parse("tl-notify://button/${request.id}/$index"))
                .putExtra("id", request.id).putExtra("index", index).putExtra("label", label)
                .putExtra("keep", request.keep)
            val pending = PendingIntent.getBroadcast(
                context, NotificationText.requestCode(request.id, index), intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            builder.addAction(0, label, pending)
        }
        manager.notify(request.id, builder.build())
        return PhoneReply.done("notified (id ${request.id})", mapOf("id" to request.id, "buttons" to request.buttons))
    }

    private fun notif(args: List<String>): PhoneReply {
        val listener = MediaNotificationListenerService.instance
            ?: phoneFail(needsPermission("reading notifications", "music"))
        val active = listener.activeNotifications.orEmpty()
        val action = args.getOrNull(1) ?: "list"
        if (action == "list" && args.size <= 2) return NotificationText.list(active.sortedByDescending { it.postTime }.map(::entry))
        val usage = "usage: phone notif [list] | notif dismiss <key> | notif act <key> <index> [reply text]"
        val key = args.getOrNull(2) ?: phoneFail(usage)
        val sbn = active.firstOrNull { it.key == key } ?: phoneFail("no notification with key $key; see: phone notif")
        return when (action) {
            "dismiss" -> {
                listener.cancelNotification(key)
                PhoneReply.done("dismissed")
            }
            "act" -> act(sbn, args.getOrNull(3)?.toIntOrNull() ?: phoneFail(usage), args.drop(4).joinToString(" "))
            else -> phoneFail(usage)
        }
    }

    private fun act(sbn: StatusBarNotification, index: Int, reply: String): PhoneReply {
        val action = sbn.notification.actions?.getOrNull(index) ?: phoneFail("that notification has no action $index")
        val intent = Intent()
        val inputs = action.remoteInputs
        if (!inputs.isNullOrEmpty()) {
            if (reply.isEmpty()) phoneFail("that action is a reply; add the text: phone notif act <key> $index <text>")
            val results = Bundle().apply { inputs.forEach { putCharSequence(it.resultKey, reply) } }
            RemoteInput.addResultsToIntent(inputs, intent, results)
        }
        try {
            action.actionIntent.send(context, 0, intent)
        } catch (e: PendingIntent.CanceledException) {
            phoneFail("the app withdrew that action; list again with: phone notif")
        }
        return PhoneReply.done(if (inputs.isNullOrEmpty()) "pressed ${action.title}" else "replied")
    }

    private fun entry(sbn: StatusBarNotification): NotificationEntry {
        val n = sbn.notification
        return NotificationEntry(
            sbn.key, sbn.packageName, appLabel(context, sbn.packageName),
            n.extras.getCharSequence(Notification.EXTRA_TITLE)?.toString().orEmpty(),
            n.extras.getCharSequence(Notification.EXTRA_TEXT)?.toString().orEmpty(),
            sbn.postTime,
            n.actions.orEmpty().map { NotificationAction(it.title?.toString().orEmpty(), !it.remoteInputs.isNullOrEmpty()) },
        )
    }
}

/** A button of a `phone notify --button` notification was tapped. */
class PhoneNotifyButtonReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val id = intent.getIntExtra("id", NotificationText.DEFAULT_ID)
        PhoneEvents.hub.emit(
            "notify-button",
            mapOf("id" to id, "button" to intent.getStringExtra("label").orEmpty(), "index" to intent.getIntExtra("index", 0)),
        )
        // A tapped button is an answer: the notification goes, unless --keep.
        if (!intent.getBooleanExtra("keep", false)) context.getSystemService(NotificationManager::class.java).cancel(id)
    }
}
