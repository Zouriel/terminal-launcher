package com.zouriel.terminal_launcher

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.PowerManager
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.RemoteInput
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/** The inbox's phone side: notifications, the question bubble, Dart and the clock. */
class InboxPhone private constructor(private val context: Context) : InboxHost {
    private val clock = Executors.newSingleThreadScheduledExecutor { r -> Thread(r, "inbox").apply { isDaemon = true } }
    private val wake = context.getSystemService(PowerManager::class.java)
        ?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "${context.packageName}:inbox")?.apply { setReferenceCounted(false) }

    /** The launcher's own question is the one on screen. */
    @Volatile private var asking = false

    override fun poke() { Companion.poke?.invoke() }

    override fun background(block: () -> Unit) { Thread(block, "inbox-ask").apply { isDaemon = true }.start() }

    override fun tickSoon() {
        // The turn goes on with the screen off; let go by itself when the ticks stop.
        try { wake?.acquire(3 * AgentInbox.TICK_MS) } catch (_: Exception) { }
        clock.schedule({ try { inbox(context).tick() } catch (e: Exception) { log("tick failed: $e") } }, AgentInbox.TICK_MS, TimeUnit.MILLISECONDS)
    }

    override fun log(text: String) { Log.w("TerminalLauncher", "inbox: $text") }

    override fun ask(request: AskRequest): AskTerminalResult? = try {
        PhoneAskCommands.ask(context, request, voice) { asking = true }
    } finally {
        asking = false
    }

    override fun closeAsk() { if (asking) SnapchatAccessibilityService.instance?.dismissAskTimedOut() }

    override fun cancel(m: InboxMessage) { manager()?.cancel(id(m.id)) }

    private fun manager() = context.getSystemService(NotificationManager::class.java)
    private fun id(message: Int) = 7200 + message % 500

    override fun notify(m: InboxMessage, answerable: Boolean) {
        val manager = manager() ?: return
        val channel = if (m.urgent) URGENT else CHANNEL
        manager.createNotificationChannel(
            NotificationChannel(
                channel, if (m.urgent) "Urgent messages from other agents" else "Messages from other agents",
                if (m.urgent) NotificationManager.IMPORTANCE_HIGH else NotificationManager.IMPORTANCE_DEFAULT,
            ).apply { if (m.urgent) { enableVibration(true); vibrationPattern = VIBRATION } },
        )
        val text = if (m.need == null) m.summary else "${InboxText.sentence(m)}\n${m.need}"
        val open = PendingIntent.getActivity(
            context, id(m.id), Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = NotificationCompat.Builder(context, channel)
            .setSmallIcon(R.drawable.ic_stat_terminal)
            .setContentTitle("Inbox: ${m.from}").setContentText(text.replace('\n', ' '))
            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .setPriority(if (m.urgent) NotificationCompat.PRIORITY_HIGH else NotificationCompat.PRIORITY_DEFAULT)
            .setContentIntent(open).setAutoCancel(!answerable)
        if (m.urgent) builder.setVibrate(VIBRATION)
        if (answerable) {
            if (m.options.size in 1..3) {
                m.options.forEachIndexed { i, option -> builder.addAction(0, option, answer(m.id, i, option, PendingIntent.FLAG_IMMUTABLE)) }
            } else {
                // Typed, or picked from the choices offered with the field.
                val input = RemoteInput.Builder(KEY_TEXT).setLabel("Your answer")
                    .apply { if (m.options.isNotEmpty()) setChoices(m.options.toTypedArray()) }.build()
                // The system fills the text in, so this one must be mutable; its intent names our own receiver.
                val mutable = if (android.os.Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0
                builder.addAction(NotificationCompat.Action.Builder(0, "Answer", answer(m.id, 9, null, mutable)).addRemoteInput(input).build())
            }
        }
        try { manager.notify(id(m.id), builder.build()) } catch (e: Exception) { log("not notified: ${e.javaClass.simpleName}") }
    }

    private fun answer(message: Int, index: Int, text: String?, flag: Int): PendingIntent = PendingIntent.getBroadcast(
        context, message * 10 + index,
        Intent(context, InboxReceiver::class.java).setData(Uri.parse("tl-inbox://$message/$index"))
            .putExtra(InboxReceiver.EXTRA_ID, message).putExtra(InboxReceiver.EXTRA_ANSWER, text),
        PendingIntent.FLAG_UPDATE_CURRENT or flag,
    )

    companion object {
        private const val CHANNEL = "agent_inbox"
        private const val URGENT = "agent_inbox_urgent"
        private val VIBRATION = longArrayOf(0, 400, 200, 400)
        const val KEY_TEXT = "answer"

        /** Set by [PlatformBridge] while Dart can be reached. */
        @Volatile var poke: (() -> Unit)? = null
        @Volatile var voice: PhoneAskVoice? = null

        @Volatile private var inbox: AgentInbox? = null

        /** The app's one inbox (a notification's answer may come before the launcher runs). */
        fun inbox(context: Context): AgentInbox = inbox ?: synchronized(this) {
            inbox ?: context.applicationContext.let { app ->
                AgentInbox(File(app.filesDir, "agent-inbox.json"), InboxPhone(app)).also { inbox = it }
            }
        }
    }
}

/** An answer from a message's notification. */
class InboxReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val text = intent.getStringExtra(EXTRA_ANSWER)
            ?: RemoteInput.getResultsFromIntent(intent)?.getCharSequence(InboxPhone.KEY_TEXT)?.toString()
            ?: return
        InboxPhone.inbox(context).answered(intent.getIntExtra(EXTRA_ID, -1), text)
    }

    companion object {
        const val EXTRA_ID = "inbox_id"
        const val EXTRA_ANSWER = "inbox_answer"
    }
}
