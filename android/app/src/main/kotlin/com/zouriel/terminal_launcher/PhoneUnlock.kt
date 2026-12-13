package com.zouriel.terminal_launcher

import android.app.Activity
import android.app.KeyguardManager
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.view.Window
import com.zouriel.asl.phone.PhoneCommandHandler
import com.zouriel.asl.phone.PhoneReply
import com.zouriel.asl.phone.phoneFail
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException

enum class UnlockAction { WAKE_SCREEN, UNLOCKED, DISMISS_KEYGUARD, ASK_FOR_AUTH }

/** Android-free command grammar and state choice, kept here for unit tests. */
object PhoneUnlockText {
    const val DEFAULT_TIMEOUT_SECONDS = 300L
    const val USAGE = "usage: phone unlock [--timeout seconds]"

    fun parse(args: List<String>): Long {
        if (args.size == 1) return DEFAULT_TIMEOUT_SECONDS
        if (args.size == 3 && args[1] == "--timeout") {
            return args[2].toLongOrNull()?.takeIf { it > 0 }
                ?: phoneFail("--timeout needs a positive number of seconds; $USAGE")
        }
        phoneFail(USAGE)
    }

    fun action(screenOn: Boolean, keyguardLocked: Boolean, deviceLocked: Boolean): UnlockAction = when {
        !screenOn -> UnlockAction.WAKE_SCREEN
        !keyguardLocked -> UnlockAction.UNLOCKED
        // This includes an insecure keyguard and a secure keyguard currently
        // trusted by Extend Unlock / Smart Lock.
        !deviceLocked -> UnlockAction.DISMISS_KEYGUARD
        else -> UnlockAction.ASK_FOR_AUTH
    }
}

/** A no-UI activity that is allowed to wake the display and dismiss a trusted keyguard. */
class PhoneUnlockActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setTurnScreenOn(true)
            setShowWhenLocked(true)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(android.view.WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON or android.view.WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED)
        }
        requestWindowFeature(Window.FEATURE_NO_TITLE)
        window.setBackgroundDrawableResource(android.R.color.transparent)
    }

    override fun onResume() {
        super.onResume()
        val keyguard = getSystemService(KeyguardManager::class.java)
        if (intent.getBooleanExtra(EXTRA_DISMISS, false) && keyguard?.isKeyguardLocked == true) {
            keyguard.requestDismissKeyguard(this, object : KeyguardManager.KeyguardDismissCallback() {
                override fun onDismissSucceeded() = finishSoon()
                override fun onDismissCancelled() = finishSoon()
                override fun onDismissError() = finishSoon()
            })
        } else {
            finishSoon()
        }
    }

    private fun finishSoon() {
        Handler(Looper.getMainLooper()).postDelayed({ finish() }, 250)
    }

    companion object {
        private const val EXTRA_DISMISS = "dismiss"

        fun launch(context: Context, dismiss: Boolean) {
            context.startActivity(Intent(context, PhoneUnlockActivity::class.java)
                .putExtra(EXTRA_DISMISS, dismiss)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
    }
}

class PhoneUnlockCommands(private val context: Context, private val voice: PhoneAskVoice? = null) : PhoneCommandHandler {
    override val names = setOf("unlock")

    override fun handle(args: List<String>): PhoneReply {
        val timeoutSeconds = PhoneUnlockText.parse(args)
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(timeoutSeconds)
        val keyguard = context.getSystemService(KeyguardManager::class.java)
            ?: phoneFail("could not read the phone lock state")
        val power = context.getSystemService(PowerManager::class.java)
        val service = SnapchatAccessibilityService.instance
            ?.takeIf { SnapchatAccessibilityService.isServiceRunning(context) }

        var asked = false
        var notifiedScheduled = false
        var answer: java.util.concurrent.CompletableFuture<AskTerminalResult>? = null
        var triedWake = false
        var triedSwipe = false
        val scheduledTitle = ScheduledTaskManager.activeTaskTitle
        while (System.nanoTime() < deadline) {
            when (PhoneUnlockText.action(power?.isInteractive == true, keyguard.isKeyguardLocked, keyguard.isDeviceLocked)) {
                UnlockAction.WAKE_SCREEN -> {
                    // An activity with these flags is the supported way to wake on modern Android.
                    if (!triedWake) {
                        triedWake = true
                        PhoneUnlockActivity.launch(context, dismiss = false)
                    }
                }
                UnlockAction.UNLOCKED -> {
                    if (asked) service?.dismissAskUnlocked()
                    if (notifiedScheduled) ScheduledTaskManager.cancelUnlockNeededNotification(context)
                    return PhoneReply.done("unlocked")
                }
                UnlockAction.DISMISS_KEYGUARD -> {
                    if (!triedSwipe) PhoneUnlockActivity.launch(context, dismiss = true)
                    // Some keyguards need a gesture even after requestDismissKeyguard.
                    if (!triedSwipe) {
                        triedSwipe = true
                        service?.swipeUpForUnlock()
                    }
                }
                UnlockAction.ASK_FOR_AUTH -> {
                    if (scheduledTitle != null && !notifiedScheduled) {
                        ScheduledTaskManager.notifyUnlockNeeded(context, scheduledTitle)
                        notifiedScheduled = true
                    }
                    if (!asked) {
                        if (service == null) {
                            if (scheduledTitle == null) {
                                phoneFail("phone unlock needs the accessibility permission; run: phone permission request accessibility (or in the ~ tab: permissions accessibility)")
                            }
                            // For a scheduled task, keep polling keyguard state up to timeout while the notification alerts the user.
                            asked = true
                        } else {
                            val prompt = if (scheduledTitle != null) {
                                "Scheduled: $scheduledTitle needs you to unlock"
                            } else {
                                "Unlock your phone so I can continue"
                            }
                            answer = service.showAsk(
                                AskRequest(prompt, AskKind.AUTH, emptyList(), timeoutSeconds, dismissAuth = true),
                                voice,
                            )
                            if (answer == null && scheduledTitle == null) {
                                phoneFail("another question is open")
                            }
                            asked = true
                        }
                    }
                }
            }
            answer?.takeIf { it.isDone }?.getNow(null)?.let { result ->
                if (notifiedScheduled) ScheduledTaskManager.cancelUnlockNeededNotification(context)
                return PhoneReply.exit(result.exitCode, result.message.ifEmpty { "dismissed" })
            }
            try { Thread.sleep(500) } catch (_: InterruptedException) { Thread.currentThread().interrupt(); break }
        }
        if (asked) service?.dismissAskTimedOut()
        if (scheduledTitle != null) ScheduledTaskManager.notifyUnlockTimedOut(context, scheduledTitle)
        return PhoneReply.exit(2, "timed out")
    }
}
