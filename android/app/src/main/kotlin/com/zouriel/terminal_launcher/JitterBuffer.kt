package com.zouriel.terminal_launcher

/**
 * A voice between the network and the speaker: playback starts once [prebufferBytes] have
 * arrived (smooths network jitter) and starts over after running dry. Never holds more than
 * [maxBytes]: when audio arrives faster than it plays, the oldest is dropped rather than
 * queued, so the voice never drifts more than that behind. PCM16: sizes stay even.
 */
class JitterBuffer(val prebufferBytes: Int, val maxBytes: Int) {
    init {
        require(prebufferBytes in 0..maxBytes && maxBytes > 0)
    }

    private val chunks = ArrayDeque<ByteArray>()
    private var head = 0 // bytes of the first chunk already taken

    var size = 0
        private set
    var playing = false
        private set
    var dropped = 0L
        private set

    @Synchronized
    fun offer(pcm: ByteArray) {
        val even = pcm.size and 1.inv()
        if (even == 0) return
        chunks.addLast(if (even == pcm.size) pcm.copyOf() else pcm.copyOf(even))
        size += even
        var excess = size - maxBytes
        while (excess > 0) {
            val first = chunks.first()
            val left = first.size - head
            if (left <= excess) {
                chunks.removeFirst()
                head = 0
                size -= left
                dropped += left
                excess -= left
            } else {
                val n = excess + (excess and 1) // whole samples
                head += n
                size -= n
                dropped += n
                excess = 0
            }
        }
    }

    /** Up to [max] bytes to play now, or null: still filling up, or empty (then it fills up again). */
    @Synchronized
    fun take(max: Int): ByteArray? {
        if (!playing) {
            if (size == 0 || size < prebufferBytes) return null
            playing = true
        }
        if (size == 0) {
            playing = false
            return null
        }
        val n = minOf(max and 1.inv(), size)
        if (n <= 0) return null
        val out = ByteArray(n)
        var off = 0
        while (off < n) {
            val first = chunks.first()
            val k = minOf(first.size - head, n - off)
            System.arraycopy(first, head, out, off, k)
            off += k
            head += k
            if (head == first.size) {
                chunks.removeFirst()
                head = 0
            }
        }
        size -= n
        return out
    }

    @Synchronized
    fun clear() {
        chunks.clear()
        head = 0
        size = 0
        playing = false
    }
}
