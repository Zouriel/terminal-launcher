package com.zouriel.terminal_launcher

import android.app.KeyguardManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.os.RemoteException
import android.os.SystemClock
import android.service.voice.VoiceInteractionService
import android.service.voice.VoiceInteractionSession
import android.service.voice.VoiceInteractionSessionService
import android.speech.RecognitionListener
import android.speech.RecognitionService
import android.speech.SpeechRecognizer
import android.util.Log

/**
 * The launcher as the digital assistant app (only when the user turned the voice button on and
 * chose it): the side button's long press, or a headset's voice command, opens a session. With
 * the screen off or locked (or voice on) the session turns voice mode on or off; with the screen
 * on and unlocked it brings up the ready pill (or the home bar) instead ([VoicePillRules.assistPress]).
 * It shows nothing of its own.
 */
class AssistantService : VoiceInteractionService() {
    override fun onReady() {
        super.onReady()
        Log.i("Assistant", "ready")
    }

    /** The long press with the phone locked: the press is handed on over the lock screen. */
    override fun onLaunchVoiceAssistFromKeyguard() {
        VoiceTrigger.launch(this, "lock screen")
    }
}

class AssistantSessionService : VoiceInteractionSessionService() {
    override fun onNewSession(args: Bundle?): VoiceInteractionSession = AssistantSession(this)
}

/**
 * When the screen last came on, so a long press that woke the screen counts as one made with it
 * off. Noted by the bridge's screen receiver (SCREEN_ON comes a little after the screen is on:
 * off and not yet seen on again counts as just woken).
 */
object ScreenWake {
    @Volatile private var onAt: Long? = null
    @Volatile private var offSinceOn = false

    fun off() {
        offSinceOn = true
    }

    fun on() {
        offSinceOn = false
        onAt = SystemClock.elapsedRealtime()
    }

    /** Milliseconds the screen has been on, or null when unknown (taken as long on). */
    fun sinceOnMs(): Long? = if (offSinceOn) 0L else onAt?.let { SystemClock.elapsedRealtime() - it }
}

class AssistantSession(context: Context) : VoiceInteractionSession(context) {
    override fun onShow(args: Bundle?, showFlags: Int) {
        super.onShow(args, showFlags)
        val interactive = context.getSystemService(PowerManager::class.java)?.isInteractive != false
        val press = VoicePillRules.assistPress(
            voiceOn = VoiceTrigger.active,
            screenOn = VoicePillRules.screenOnForPress(interactive, ScreenWake.sinceOnMs()),
            locked = context.getSystemService(KeyguardManager::class.java)?.isKeyguardLocked == true,
            launcherInFront = VoicePill.launcherInFront(),
            engineListening = VoicePill.emit != null,
            canDraw = VoicePill.canDraw(context),
        )
        Log.i("Assistant", "session: $press")
        if (press != AssistPress.VOICE && VoicePill.summon(press)) {
            hide()
            return
        }
        val intent = Intent(context, VoiceTriggerActivity::class.java).putExtra(VoiceTrigger.EXTRA_SOURCE, "assistant")
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                startAssistantActivity(intent)
            } else {
                context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            }
        } catch (e: Exception) {
            Log.w("Assistant", "session: could not start the voice button screen", e)
            VoiceTrigger.launch(context, "assistant")
        }
        hide()
    }
}

/**
 * The assistant app must name a speech recognizer, and Android then uses it for everyone's
 * speech input: this one hands each request on to the phone's own recognizer (Google's or
 * Samsung's), so speech input keeps working while the launcher is the assistant.
 */
class AssistantRecognitionService : RecognitionService() {
    private var proxy: SpeechRecognizer? = null

    private fun target(): ComponentName? {
        val services = packageManager.queryIntentServices(Intent(SERVICE_INTERFACE), 0).mapNotNull { it.serviceInfo }
        val pkg = VoiceTriggerRouting.pickRecognizer(services.map { it.packageName }, packageName) ?: return null
        val s = services.first { it.packageName == pkg }
        return ComponentName(s.packageName, s.name)
    }

    override fun onStartListening(recognizerIntent: Intent, listener: Callback) {
        val to = target()
        if (to == null) {
            safe { listener.error(SpeechRecognizer.ERROR_CLIENT) }
            return
        }
        proxy?.destroy()
        proxy = SpeechRecognizer.createSpeechRecognizer(this, to).apply {
            setRecognitionListener(object : RecognitionListener {
                override fun onReadyForSpeech(params: Bundle?) = safe { listener.readyForSpeech(params ?: Bundle()) }
                override fun onBeginningOfSpeech() = safe { listener.beginningOfSpeech() }
                override fun onRmsChanged(rmsdB: Float) = safe { listener.rmsChanged(rmsdB) }
                override fun onBufferReceived(buffer: ByteArray?) = safe { buffer?.let { listener.bufferReceived(it) } }
                override fun onEndOfSpeech() = safe { listener.endOfSpeech() }
                override fun onError(error: Int) = safe { listener.error(error) }
                override fun onResults(results: Bundle?) = safe { listener.results(results ?: Bundle()) }
                override fun onPartialResults(partialResults: Bundle?) = safe { listener.partialResults(partialResults ?: Bundle()) }
                override fun onEvent(eventType: Int, params: Bundle?) {}
            })
            startListening(recognizerIntent)
        }
    }

    override fun onStopListening(listener: Callback) {
        proxy?.stopListening()
    }

    override fun onCancel(listener: Callback) {
        proxy?.cancel()
    }

    override fun onDestroy() {
        proxy?.destroy()
        proxy = null
        super.onDestroy()
    }

    private inline fun safe(block: () -> Unit) {
        try {
            block()
        } catch (_: RemoteException) {
        }
    }
}
