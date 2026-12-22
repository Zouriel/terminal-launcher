package com.zouriel.terminal_launcher

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.util.Log
import androidx.core.app.NotificationCompat

/**
 * The answer to a request typed at home, as a notification: used when it
 * arrives over another app and the launcher may not draw there. A tap opens
 * the launcher's history on that request.
 */
object AnswerNotice {
    const val EVENT_PREFIX = "voicePill:historyAt:"
    private const val CHANNEL = "agent_answer"
    private const val ID = 7190
    private const val EXTRA_AT = "agent_answer_at"

    fun allowed(context: Context): Boolean =
        context.getSystemService(NotificationManager::class.java)?.areNotificationsEnabled() == true

    /** [at]: when the request was logged (microseconds), which names its history entry. */
    fun show(context: Context, request: String, answer: String, at: Long) {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        manager.createNotificationChannel(NotificationChannel(CHANNEL, "Agent answers", NotificationManager.IMPORTANCE_DEFAULT))
        val open = PendingIntent.getActivity(
            context, ID,
            Intent(context, MainActivity::class.java).putExtra(EXTRA_AT, at)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_terminal)
            .setContentTitle(request.ifBlank { "Agent" })
            .setContentText(answer.replace('\n', ' '))
            .setStyle(NotificationCompat.BigTextStyle().bigText(answer))
            .setContentIntent(open)
            .setAutoCancel(true)
            .build()
        try {
            manager.notify(ID, notification)
        } catch (e: Exception) {
            Log.w("TerminalLauncher", "answer not notified", e)
        }
    }

    /** The launcher is in front: the answer is there. */
    fun cancel(context: Context) {
        context.getSystemService(NotificationManager::class.java)?.cancel(ID)
    }

    /** The request a tapped notification was about, taken from [intent] once. */
    fun consume(intent: Intent?): Long? {
        if (intent == null || !intent.hasExtra(EXTRA_AT)) return null
        val at = intent.getLongExtra(EXTRA_AT, 0L)
        intent.removeExtra(EXTRA_AT)
        return at
    }
}
