package com.zouriel.terminal_launcher

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.media.ToneGenerator
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.NoiseSuppressor
import android.os.Build
import android.util.Log
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketTimeoutException
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock

/**
 * The phone's microphone and speaker for Antigravity's live voice mode (`agy`, `/voice live`).
 *
 * agy reaches audio through a "mic server" (its own `agy mic-serve`, protocol JETSKI-AUDIO/1)
 * named by ANTIGRAVITY_MIC. Arch runs inside this app, so the app is that server, on
 * 127.0.0.1:[PORT]:
 *  - mic link: agy sends nothing; we stream raw s16le mono at 16 kHz.
 *  - speaker link: agy sends "JETSKI-AUDIO/1 speaker rate=N\n", we answer "\nJETSKI-AUDIO/1 OK\n",
 *    then it sends frames [type:1][length:u32le][payload]; type 'A' is s16le mono at N Hz.
 *
 * While it runs the phone is in call mode (MODE_IN_COMMUNICATION), so the platform's echo
 * canceller keeps agy from hearing its own voice; the voice plays on the loudspeaker unless a
 * headset is connected.
 */
class AgyAudioServer(private val context: Context) {
    companion object {
        const val PORT = 4713
        const val MIC_RATE = 16000
        private const val TAG = "AgyAudio"
    }

    @Volatile private var server: ServerSocket? = null
    private val links = mutableSetOf<Socket>()
    private val micLock = ReentrantLock()
    private var savedMode: Int? = null
    private var savedSpeaker: Boolean? = null
    private var focus: AudioFocusRequest? = null
    private val audio get() = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager

    val running get() = server != null

    @Synchronized
    fun start(): Boolean {
        if (server != null) return true
        val socket = try {
            // An explicit IPv4 address: Android's loopback default is ::1, and agy dials 127.0.0.1.
            ServerSocket().apply {
                reuseAddress = true
                bind(InetSocketAddress(InetAddress.getByName("127.0.0.1"), PORT))
            }
        } catch (e: IOException) {
            Log.w(TAG, "can't listen on $PORT", e)
            return false
        }
        server = socket
        callAudio(true)
        Thread({ acceptLoop(socket) }, "agy-audio").start()
        return true
    }

    @Synchronized
    fun stop() {
        val s = server ?: return
        server = null
        runCatching { s.close() }
        synchronized(links) {
            links.forEach { runCatching { it.close() } }
            links.clear()
        }
        callAudio(false)
    }

    /** A short beep on the call's route (loudspeaker or headset): listening now. */
    fun readyTone() {
        try {
            val tone = ToneGenerator(AudioManager.STREAM_VOICE_CALL, 70)
            tone.startTone(ToneGenerator.TONE_PROP_ACK, 180)
            Thread.sleep(300)
            tone.release()
        } catch (e: Exception) {
            Log.w(TAG, "ready tone failed", e)
        }
    }

    private fun acceptLoop(s: ServerSocket) {
        while (!s.isClosed) {
            val c = try {
                s.accept()
            } catch (_: IOException) {
                break
            }
            synchronized(links) { links.add(c) }
            Thread({
                try {
                    handle(c)
                } catch (e: Exception) {
                    Log.w(TAG, "link ended", e)
                } finally {
                    runCatching { c.close() }
                    synchronized(links) { links.remove(c) }
                }
            }, "agy-audio-link").start()
        }
    }

    private fun handle(c: Socket) {
        c.tcpNoDelay = true
        val input = BufferedInputStream(c.getInputStream(), 1 shl 16)
        // The speaker link starts with a header line; the mic link sends nothing.
        c.soTimeout = 400
        val head = ByteArrayOutputStream()
        try {
            while (head.size() < 128) {
                val b = input.read()
                if (b < 0 || b == '\n'.code) break
                head.write(b)
            }
        } catch (_: SocketTimeoutException) {
        }
        c.soTimeout = 0
        val line = head.toString(Charsets.UTF_8.name()).trim()
        val out = c.getOutputStream()
        if (line.startsWith("JETSKI-AUDIO/1 speaker")) {
            val rate = Regex("rate=(\\d+)").find(line)?.groupValues?.get(1)?.toIntOrNull()?.takeIf { it in 8000..96000 } ?: 24000
            out.write("\nJETSKI-AUDIO/1 OK\n".toByteArray())
            out.flush()
            Log.i(TAG, "speaker link, $rate Hz")
            play(input, rate)
            return
        }
        if (line.startsWith("JETSKI-AUDIO/")) {
            Log.i(TAG, "unknown link header \"$line\"; treating it as the mic")
            out.write("\nJETSKI-AUDIO/1 OK\n".toByteArray())
            out.flush()
        }
        record(out)
    }

    /** Plays the agent's voice from a speaker link until agy closes it. */
    private fun play(input: InputStream, rate: Int) {
        val data = DataInputStream(input)
        val min = AudioTrack.getMinBufferSize(rate, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
        // A short buffer: when agy stops talking (you interrupted it), little is left to play.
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
                    .setSampleRate(rate)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .build(),
            )
            .setBufferSizeInBytes(maxOf(min * 2, rate / 5 * 2))
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()
        var bytes = 0L
        val seen = mutableSetOf<Int>()
        try {
            // Some phones move a new call stream to the earpiece: put it back on the loudspeaker.
            route()
            track.play()
            val hdr = ByteArray(5)
            while (true) {
                try {
                    data.readFully(hdr)
                } catch (_: IOException) {
                    break
                }
                val size = (hdr[1].toInt() and 0xff) or ((hdr[2].toInt() and 0xff) shl 8) or
                    ((hdr[3].toInt() and 0xff) shl 16) or ((hdr[4].toInt() and 0xff) shl 24)
                if (size < 0 || size > (8 shl 20)) {
                    Log.w(TAG, "speaker: bad frame length $size")
                    break
                }
                val payload = ByteArray(size)
                try {
                    data.readFully(payload)
                } catch (_: IOException) {
                    break
                }
                val type = hdr[0].toInt() and 0xff
                if (type == 'A'.code) {
                    bytes += size
                    var off = 0
                    while (off < size) {
                        val n = track.write(payload, off, size - off)
                        if (n <= 0) break
                        off += n
                    }
                } else if (seen.add(type)) {
                    Log.i(TAG, "speaker: frame type '${type.toChar()}' ($size bytes)")
                }
            }
        } finally {
            runCatching { track.pause(); track.flush() }
            track.release()
            Log.i(TAG, "speaker link closed, %.1f s of audio".format(bytes / (2.0 * rate)))
        }
    }

    /** Streams the microphone into a mic link until agy closes it. One at a time. */
    private fun record(out: OutputStream) {
        if (!micLock.tryLock(3, TimeUnit.SECONDS)) {
            Log.w(TAG, "mic is busy with another link")
            return
        }
        try {
            val min = AudioRecord.getMinBufferSize(MIC_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
            val rec = try {
                AudioRecord(
                    MediaRecorder.AudioSource.VOICE_COMMUNICATION,
                    MIC_RATE,
                    AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT,
                    maxOf(min, MIC_RATE / 5 * 2),
                )
            } catch (e: SecurityException) {
                Log.w(TAG, "no microphone permission", e)
                return
            }
            if (rec.state != AudioRecord.STATE_INITIALIZED) {
                Log.w(TAG, "microphone didn't open")
                rec.release()
                return
            }
            val aec = if (AcousticEchoCanceler.isAvailable()) AcousticEchoCanceler.create(rec.audioSessionId) else null
            val ns = if (NoiseSuppressor.isAvailable()) NoiseSuppressor.create(rec.audioSessionId) else null
            runCatching { aec?.enabled = true }
            runCatching { ns?.enabled = true }
            Log.i(TAG, "mic link (echo canceller ${aec != null}, noise suppressor ${ns != null})")
            val buf = ByteArray(MIC_RATE / 50 * 2) // 20 ms
            try {
                rec.startRecording()
                while (server != null) {
                    val n = rec.read(buf, 0, buf.size)
                    if (n < 0) break
                    if (n == 0) continue
                    out.write(buf, 0, n)
                }
            } catch (_: IOException) {
                // agy closed the link
            } finally {
                runCatching { rec.stop() }
                aec?.release()
                ns?.release()
                rec.release()
                Log.i(TAG, "mic link closed")
            }
        } finally {
            micLock.unlock()
        }
    }

    /**
     * The loudspeaker, or a wired/USB headset when one is plugged in. Never a Bluetooth
     * "headset" picked on its own: a watch that takes calls (HUAWEI WATCH GT 4) counts as one,
     * and choosing it left the voice on the earpiece.
     */
    private fun route() {
        val am = audio
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val devices = am.availableCommunicationDevices
                val wired = setOf(
                    AudioDeviceInfo.TYPE_WIRED_HEADSET,
                    AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
                    AudioDeviceInfo.TYPE_USB_HEADSET,
                )
                val target = devices.firstOrNull { it.type in wired }
                    ?: devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
                val ok = target != null && am.setCommunicationDevice(target)
                val now = am.communicationDevice?.type
                Log.i(TAG, "route: wanted ${target?.type}, set $ok, now $now")
                if (target != null && now == target.type) return
                if (target?.type != AudioDeviceInfo.TYPE_BUILTIN_SPEAKER) return
            } else {
                @Suppress("DEPRECATION")
                if (am.isWiredHeadsetOn) return
            }
            @Suppress("DEPRECATION")
            am.isSpeakerphoneOn = true
        } catch (e: Exception) {
            Log.w(TAG, "route failed", e)
        }
    }

    /** Call mode on (echo cancelling, loudspeaker or headset) or back to how it was. */
    private fun callAudio(on: Boolean) {
        val am = audio
        try {
            if (on) {
                savedMode = am.mode
                am.mode = AudioManager.MODE_IN_COMMUNICATION
                @Suppress("DEPRECATION")
                savedSpeaker = am.isSpeakerphoneOn
                route()
                focus = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                            .build(),
                    )
                    .build()
                    .also { am.requestAudioFocus(it) }
            } else {
                focus?.let { am.abandonAudioFocusRequest(it) }
                focus = null
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) am.clearCommunicationDevice()
                @Suppress("DEPRECATION")
                savedSpeaker?.let { am.isSpeakerphoneOn = it }
                savedSpeaker = null
                savedMode?.let { am.mode = it }
                savedMode = null
            }
        } catch (e: Exception) {
            Log.w(TAG, "call audio ${if (on) "on" else "off"} failed", e)
        }
    }
}
