package com.zouriel.terminal_launcher

import android.media.MediaCodec
import android.media.MediaFormat
import android.util.Log
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Opus voice (mono, [rate] Hz at the sender) to 16-bit PCM at [rate], with the platform's decoder.
 * A custom voice server can send its voice as Opus instead of raw PCM: about 3 KB/s instead of
 * 48 KB/s, which a slow mobile link carries without stalling. Not thread-safe: one caller at a time.
 */
class OpusVoiceDecoder(private val rate: Int) {
    companion object {
        private const val TAG = "OpusVoiceDecoder"

        @Volatile private var supported: Boolean? = null

        /** Whether this phone has an Opus decoder (checked once). */
        fun isSupported(rate: Int): Boolean = supported ?: runCatching {
            OpusVoiceDecoder(rate).release()
            true
        }.getOrElse {
            Log.w(TAG, "no Opus decoder", it)
            false
        }.also { supported = it }

        private fun le64(v: Long): ByteBuffer =
            ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN).putLong(v).apply { flip() }
    }

    private val codec: MediaCodec
    private val info = MediaCodec.BufferInfo()
    private var outRate = 48_000
    private var outChannels = 1
    private var pts = 0L

    init {
        val head = ByteBuffer.allocate(19).order(ByteOrder.LITTLE_ENDIAN).apply {
            put("OpusHead".toByteArray(Charsets.US_ASCII))
            put(1) // version
            put(1) // channels
            putShort(0) // pre-skip
            putInt(rate) // input rate (informational)
            putShort(0) // gain
            put(0) // mapping family
            flip()
        }
        val format = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_OPUS, 48_000, 1).apply {
            setByteBuffer("csd-0", head)
            setByteBuffer("csd-1", le64(0L))
            setByteBuffer("csd-2", le64(80_000_000L))
        }
        codec = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_AUDIO_OPUS)
        try {
            codec.configure(format, null, null, 0)
            codec.start()
        } catch (e: Exception) {
            codec.release()
            throw e
        }
    }

    /**
     * Decodes [data]: packets, each a 2-byte little-endian length then the packet.
     * Returns the PCM (s16 mono at [rate]) that came out.
     */
    fun decode(data: ByteArray, offset: Int = 0): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        var i = offset
        while (i + 2 <= data.size) {
            val n = (data[i].toInt() and 0xff) or ((data[i + 1].toInt() and 0xff) shl 8)
            i += 2
            if (n <= 0 || i + n > data.size) break
            feed(data, i, n, out)
            i += n
        }
        drain(out, 5_000)
        return out.toByteArray()
    }

    private fun feed(data: ByteArray, off: Int, n: Int, out: java.io.ByteArrayOutputStream) {
        var idx = codec.dequeueInputBuffer(20_000)
        while (idx < 0) {
            drain(out, 0)
            idx = codec.dequeueInputBuffer(20_000)
        }
        codec.getInputBuffer(idx)!!.apply { clear(); put(data, off, n) }
        codec.queueInputBuffer(idx, 0, n, pts, 0)
        pts += 20_000
        drain(out, 0)
    }

    private fun drain(out: java.io.ByteArrayOutputStream, firstWaitUs: Long) {
        var wait = firstWaitUs
        while (true) {
            val idx = codec.dequeueOutputBuffer(info, wait)
            when {
                idx >= 0 -> {
                    val buf = codec.getOutputBuffer(idx)!!
                    buf.position(info.offset)
                    buf.limit(info.offset + info.size)
                    val pcm = ByteArray(info.size)
                    buf.get(pcm)
                    codec.releaseOutputBuffer(idx, false)
                    out.write(convert(pcm))
                    wait = 0
                }
                idx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    val f = codec.outputFormat
                    outRate = f.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                    outChannels = f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                }
                idx == MediaCodec.INFO_TRY_AGAIN_LATER -> return
                else -> {}
            }
        }
    }

    /** The decoder's output (often 48 kHz) to s16 mono at [rate]. */
    private fun convert(pcm: ByteArray): ByteArray {
        if (outRate == rate && outChannels == 1) return pcm
        val src = ByteBuffer.wrap(pcm).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
        val frames = src.remaining() / outChannels
        val mono = ShortArray(frames) { f ->
            var s = 0
            for (c in 0 until outChannels) s += src.get(f * outChannels + c)
            (s / outChannels).toShort()
        }
        if (outRate == rate) return toBytes(mono)
        // The voice was encoded from [rate] audio, so it has nothing above rate/2: average and pick.
        val n = (frames.toLong() * rate / outRate).toInt()
        val res = ShortArray(n) { k ->
            val a = (k.toLong() * outRate / rate).toInt()
            val b = minOf(frames, ((k + 1).toLong() * outRate / rate).toInt())
            var s = 0
            for (j in a until maxOf(b, a + 1).coerceAtMost(frames)) s += mono[j]
            (s / maxOf(1, minOf(b, frames) - a)).toShort()
        }
        return toBytes(res)
    }

    private fun toBytes(s: ShortArray): ByteArray {
        val b = ByteBuffer.allocate(s.size * 2).order(ByteOrder.LITTLE_ENDIAN)
        b.asShortBuffer().put(s)
        return b.array()
    }

    fun release() {
        runCatching { codec.stop() }
        codec.release()
    }
}
