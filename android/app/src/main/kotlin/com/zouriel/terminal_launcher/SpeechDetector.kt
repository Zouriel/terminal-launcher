package com.zouriel.terminal_launcher

import kotlin.math.log10
import kotlin.math.sqrt

/**
 * Tells when someone starts and stops speaking into a 16-bit mono mic stream,
 * by its level: louder than [startDb] for [startMs] starts speech, quieter
 * than [stopDb] for [stopMs] ends it. Only for showing "you're speaking" (agy
 * hears for itself), so a simple level gate with hysteresis is enough. Pure:
 * unit tested with made-up audio.
 */
class SpeechDetector(
    private val rate: Int,
    private val emit: (String) -> Unit,
    private val startDb: Double = -38.0,
    private val stopDb: Double = -45.0,
    private val startMs: Int = 60,
    private val stopMs: Int = 700,
) {
    var speaking = false
        private set
    private var loudMs = 0
    private var quietMs = 0

    /** One chunk of little-endian 16-bit samples ([length] bytes of [buf]). */
    fun feed(buf: ByteArray, length: Int) {
        val samples = length / 2
        if (samples == 0) return
        var sum = 0.0
        for (i in 0 until samples) {
            val v = ((buf[2 * i + 1].toInt() shl 8) or (buf[2 * i].toInt() and 0xff)).toShort().toInt()
            sum += v.toDouble() * v
        }
        val rms = sqrt(sum / samples) / 32768.0
        val db = if (rms <= 0.0) -120.0 else 20 * log10(rms)
        val ms = samples * 1000 / rate
        if (!speaking) {
            loudMs = if (db > startDb) loudMs + ms else 0
            if (loudMs >= startMs) {
                speaking = true
                quietMs = 0
                emit(VoiceListenSession.START)
            }
        } else {
            quietMs = if (db < stopDb) quietMs + ms else 0
            if (quietMs >= stopMs) end()
        }
    }

    /** Muted or the link closed: a speech under way ends now. */
    fun end() {
        loudMs = 0
        quietMs = 0
        if (!speaking) return
        speaking = false
        emit(VoiceListenSession.END)
    }
}
