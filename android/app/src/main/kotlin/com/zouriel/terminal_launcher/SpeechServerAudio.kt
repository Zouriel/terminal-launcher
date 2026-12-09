package com.zouriel.terminal_launcher

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.NoiseSuppressor
import android.util.Log

/**
 * The phone's microphone and speaker for a custom voice server over SSH: the server hears and
 * speaks, the phone carries the sound. Call mode (the platform's echo canceller keeps the server
 * from hearing its own voice), the mic as VOICE_COMMUNICATION at 16 kHz in 40 ms chunks, and its voice
 * (24 kHz) through a [JitterBuffer] into a voice-call AudioTrack. [flush] silences it at once
 * (the user talked over it). [onPlaying] says when the speaker starts and stops playing: the server
 * needs it to tell the user talking over it from its own echo.
 */
class SpeechServerAudio(
    context: Context,
    private val onMic: (ByteArray) -> Unit,
    private val onPlaying: (Boolean) -> Unit,
) {
    companion object {
        const val MIC_RATE = 16_000
        const val OUT_RATE = 24_000
        const val MIC_CHUNK = MIC_RATE / 25 * 2 // 40 ms
        private const val FRAME = OUT_RATE / 50 * 2 // 20 ms
        private const val TAG = "SpeechServerAudio"
    }

    private val call = CallAudio(context, TAG)

    // The server sends each sentence faster than it plays: room for minutes, never dropped.
    private val buffer = JitterBuffer(prebufferBytes = OUT_RATE * 2 * 60 / 1000, maxBytes = OUT_RATE * 2 * 180)
    private val meter = PlaybackMeter(OUT_RATE)
    @Volatile private var running = false
    @Volatile private var flushTrack = false
    private var mic: Thread? = null
    private var speaker: Thread? = null

    @Synchronized
    fun start(): Boolean {
        if (running) return true
        val rec = openMic() ?: return false
        call.set(true)
        running = true
        buffer.clear()
        meter.reset()
        mic = Thread({
            try {
                record(rec)
            } catch (e: Exception) {
                Log.w(TAG, "microphone failed", e)
            }
        }, "speech-mic").apply { start() }
        speaker = Thread({
            try {
                play()
            } catch (e: Exception) {
                Log.w(TAG, "speaker failed", e)
            }
        }, "speech-speaker").apply { start() }
        return true
    }

    fun play(pcm: ByteArray) {
        if (running) buffer.offer(pcm)
    }

    // Opus from the server (see [OpusVoiceDecoder]): decoded off the main thread, in order.
    private val opusThread = java.util.concurrent.Executors.newSingleThreadExecutor { r -> Thread(r, "speech-opus") }
    private var opus: OpusVoiceDecoder? = null
    @Volatile private var generation = 0

    /** Plays Opus packets (each a 2-byte LE length + packet) after what's queued. */
    fun playOpus(packets: ByteArray) {
        if (!running) return
        val gen = generation
        opusThread.execute {
            try {
                val dec = opus ?: OpusVoiceDecoder(OUT_RATE).also { opus = it }
                val pcm = dec.decode(packets)
                if (running && gen == generation && pcm.isNotEmpty()) buffer.offer(pcm)
            } catch (e: Exception) {
                Log.w(TAG, "opus decode failed", e)
            }
        }
    }

    /** Stops what's playing now and drops what's queued. */
    fun flush() {
        generation++
        buffer.clear()
        flushTrack = true
    }

    @Synchronized
    fun stop() {
        if (!running) return
        running = false
        mic?.join(1000)
        speaker?.join(1000)
        mic = null
        speaker = null
        buffer.clear()
        call.set(false)
        opusThread.execute {
            opus?.release()
            opus = null
        }
        opusThread.shutdown()
    }

    private fun openMic(): AudioRecord? {
        val min = AudioRecord.getMinBufferSize(MIC_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        if (min <= 0) return null
        val rec = try {
            AudioRecord(
                MediaRecorder.AudioSource.VOICE_COMMUNICATION,
                MIC_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                maxOf(min, MIC_CHUNK * 4),
            )
        } catch (e: SecurityException) {
            Log.w(TAG, "no microphone permission", e)
            return null
        } catch (e: IllegalArgumentException) {
            Log.w(TAG, "microphone didn't open", e)
            return null
        }
        if (rec.state == AudioRecord.STATE_INITIALIZED) return rec
        rec.release()
        return null
    }

    private fun record(rec: AudioRecord) {
        val aec = if (AcousticEchoCanceler.isAvailable()) AcousticEchoCanceler.create(rec.audioSessionId) else null
        val ns = if (NoiseSuppressor.isAvailable()) NoiseSuppressor.create(rec.audioSessionId) else null
        runCatching { aec?.enabled = true }
        runCatching { ns?.enabled = true }
        Log.i(TAG, "mic at $MIC_RATE Hz (echo canceller ${aec?.enabled == true}, noise suppressor ${ns?.enabled == true})")
        val chunk = ByteArray(MIC_CHUNK)
        try {
            rec.startRecording()
            while (running) {
                var off = 0
                while (off < chunk.size && running) {
                    val n = rec.read(chunk, off, chunk.size - off)
                    if (n < 0) return
                    off += n
                }
                if (running) onMic(chunk.copyOf())
            }
        } finally {
            runCatching { rec.stop() }
            aec?.release()
            ns?.release()
            rec.release()
        }
    }

    private fun play() {
        val min = AudioTrack.getMinBufferSize(OUT_RATE, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
        val track = AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build(),
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(OUT_RATE)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .build(),
            )
            .setBufferSizeInBytes(maxOf(min * 2, OUT_RATE / 10 * 2))
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()
        var playing = false
        fun report(now: Boolean) {
            if (now != playing) {
                playing = now
                onPlaying(now)
            }
        }
        try {
            call.route()
            track.play()
            while (running) {
                if (flushTrack) {
                    flushTrack = false
                    // pause + flush drops what the track holds; play again for what comes next.
                    runCatching { track.pause(); track.flush(); track.play() }
                    meter.reset()
                    report(false)
                }
                val pcm = buffer.take(FRAME)
                if (pcm == null) {
                    report(meter.playing(System.nanoTime()))
                    Thread.sleep(5)
                    continue
                }
                report(true)
                var off = 0
                while (off < pcm.size && running && !flushTrack) {
                    val n = track.write(pcm, off, pcm.size - off)
                    if (n <= 0) break
                    off += n
                }
                meter.wrote(off / 2, System.nanoTime())
            }
        } catch (_: InterruptedException) {
        } finally {
            runCatching { track.pause(); track.flush() }
            track.release()
            report(false)
        }
    }
}

/**
 * Whether the speaker is still sounding: each write adds its length to when the sound ends,
 * held a little after that so the short gaps between sentences don't count as silence.
 */
class PlaybackMeter(private val rate: Int, private val holdNanos: Long = 250_000_000L) {
    private var until = 0L
    private var any = false

    @Synchronized
    fun reset() {
        any = false
        until = 0L
    }

    @Synchronized
    fun wrote(frames: Int, nowNanos: Long) {
        if (frames <= 0) return
        until = (if (any) maxOf(until, nowNanos) else nowNanos) + frames * 1_000_000_000L / rate
        any = true
    }

    @Synchronized
    fun playing(nowNanos: Long): Boolean = any && nowNanos < until + holdNanos
}
