package com.zouriel.terminal_launcher

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.os.Handler
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import com.zouriel.asl.phone.handlers.SpeechText
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock

/**
 * One voice-mode listen's state, free of Android so it is unit tested: it
 * tells [emit] when the user starts speaking (`voiceSpeech:start`) and stops
 * (`voiceSpeech:end`, at most once per start, also when the listen ends
 * without the recognizer saying so), and gives the text heard, or why not.
 */
class VoiceListenSession(private val emit: (String) -> Unit) {
    // Set by the recognizer on the main thread, read by the waiting thread.
    @Volatile private var speaking = false
    @Volatile private var heard: String? = null
    @Volatile private var partial: String? = null
    @Volatile private var error: Int? = null

    /** A result or an error came: the listen is over. */
    @Volatile
    var done = false
        private set

    fun beginningOfSpeech() {
        if (done || speaking) return
        speaking = true
        emit(START)
    }

    fun endOfSpeech() {
        if (!speaking) return
        speaking = false
        emit(END)
    }

    fun partial(text: String?) {
        if (!text.isNullOrBlank()) partial = text
    }

    fun results(text: String?) {
        heard = text?.takeIf { it.isNotBlank() }
        finish()
    }

    fun error(code: Int) {
        error = code
        finish()
    }

    /** The listen ended (result, error or timeout): a speech still open ends too. */
    fun finish() {
        done = true
        endOfSpeech()
    }

    /** ok with the words heard (the last partial ones if no final result came), or not ok with why. */
    fun outcome(): Pair<Boolean, String> {
        val text = heard ?: partial
        return if (text != null) true to text else false to SpeechText.listenError(error ?: 6)
    }

    companion object {
        const val START = "voiceSpeech:start"
        const val END = "voiceSpeech:end"
    }
}

/**
 * Voice mode's listen on the phone's speech recognizer: like `phone listen`,
 * plus the speech start/end events the rail line shows as "you're speaking".
 */
object VoiceListen {
    private val busy = ReentrantLock()

    /** Ends the listen under way, if any (see [cancel]). */
    @Volatile private var stopCurrent: (() -> Unit)? = null

    /** Voice off: the listen under way ends now, with what it heard so far dropped by the caller. */
    fun cancel() {
        stopCurrent?.invoke()
    }

    /** Blocks up to [seconds] (+8 s to finish); call off the main thread. */
    fun listen(context: Context, main: Handler, seconds: Int, emit: (String) -> Unit): Pair<Boolean, String> {
        if (context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            return false to SpeechText.listenError(9)
        }
        if (!SpeechRecognizer.isRecognitionAvailable(context)) {
            return false to "this phone has no speech recognition service; install one (e.g. the Google app)"
        }
        if (!busy.tryLock()) return false to SpeechText.listenError(8)
        try {
            val session = VoiceListenSession(emit)
            val over = CountDownLatch(1)
            var recognizer: SpeechRecognizer? = null
            fun first(bundle: Bundle?) =
                bundle?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()
            val listener = object : RecognitionListener {
                override fun onResults(results: Bundle?) { session.results(first(results)); over.countDown() }
                override fun onPartialResults(partialResults: Bundle?) = session.partial(first(partialResults))
                override fun onError(code: Int) { session.error(code); over.countDown() }
                override fun onBeginningOfSpeech() = session.beginningOfSpeech()
                override fun onEndOfSpeech() = session.endOfSpeech()
                override fun onReadyForSpeech(params: Bundle?) = Unit
                override fun onRmsChanged(rmsdB: Float) = Unit
                override fun onBufferReceived(buffer: ByteArray?) = Unit
                override fun onEvent(eventType: Int, params: Bundle?) = Unit
            }
            main.post {
                try {
                    val created = SpeechRecognizer.createSpeechRecognizer(context)
                    recognizer = created
                    created.setRecognitionListener(listener)
                    created.startListening(
                        Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
                            .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                            .putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true),
                    )
                } catch (_: Exception) {
                    session.error(5)
                    over.countDown()
                }
            }
            stopCurrent = { over.countDown() }
            try {
                if (!over.await(seconds.toLong(), TimeUnit.SECONDS)) {
                    main.post { recognizer?.stopListening() }
                    over.await(8, TimeUnit.SECONDS)
                }
            } finally {
                stopCurrent = null
                main.post {
                    recognizer?.destroy()
                    // Listeners run on the main thread: finishing here keeps the order.
                    session.finish()
                }
            }
            return session.outcome()
        } finally {
            busy.unlock()
        }
    }
}
