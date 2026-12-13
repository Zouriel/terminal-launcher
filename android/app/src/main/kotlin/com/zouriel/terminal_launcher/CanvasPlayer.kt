package com.zouriel.terminal_launcher

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Surface
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.HttpDataSource
import androidx.media3.datasource.TransferListener
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.source.MergingMediaSource
import io.flutter.view.TextureRegistry
import java.io.File
import java.io.IOException
import java.util.Collections
import java.util.WeakHashMap

// The canvas's videos: one ExoPlayer per video block, for both viewers (the
// launcher's Flutter canvas draws it into a texture; the card over other
// apps into a TextureView). Streams are played as they come, never saved.

/** Where a video plays from: a stored file, or one stream URL (muxed) or two (video, then audio). */
data class VideoSourceSpec(val path: String?, val urls: List<String>, val headers: Map<String, String>) {
    companion object {
        fun from(v: CanvasVideo) = VideoSourceSpec(v.path, v.urls, v.headers)

        fun from(args: Map<*, *>): VideoSourceSpec = VideoSourceSpec(
            args["path"] as? String,
            (args["urls"] as? List<*>)?.filterIsInstance<String>().orEmpty(),
            (args["headers"] as? Map<*, *>)?.entries?.mapNotNull { (k, v) -> if (k is String && v is String) k to v else null }?.toMap().orEmpty(),
        )
    }
}

@OptIn(UnstableApi::class)
object CanvasPlayback {
    /** A browser's user agent unless yt-dlp named the one the stream wants. */
    private const val USER_AGENT = "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Mobile Safari/537.36"

    /** How long a video may take to become playable before the canvas says it failed. */
    const val LOAD_TIMEOUT_MS = 20_000L

    /** Players still loading: when each started and whether it has given up. */
    private class Load(val started: Long) {
        @Volatile var ready = false
        @Volatile var timedOut = false
    }

    private val loads: MutableMap<Player, Load> = Collections.synchronizedMap(WeakHashMap())

    fun player(context: Context, source: VideoSourceSpec): ExoPlayer {
        val player = ExoPlayer.Builder(context.applicationContext).build()
        player.setMediaSource(mediaSource(context, source))
        player.repeatMode = Player.REPEAT_MODE_OFF
        player.playWhenReady = false
        // A stream that never answers (an unreachable address, a camera that
        // is off) would otherwise retry for ever behind "loading…".
        val load = Load(SystemClock.elapsedRealtime())
        loads[player] = load
        player.addListener(object : Player.Listener {
            override fun onPlaybackStateChanged(state: Int) {
                if (state == Player.STATE_READY) load.ready = true
            }
        })
        Handler(player.applicationLooper).postDelayed({
            if (!load.ready && player.playerError == null && player.playbackState == Player.STATE_BUFFERING) {
                load.timedOut = true
                player.stop()
            }
        }, LOAD_TIMEOUT_MS)
        player.prepare()
        return player
    }

    private fun mediaSource(context: Context, source: VideoSourceSpec): MediaSource {
        val http = DefaultHttpDataSource.Factory()
            .setAllowCrossProtocolRedirects(true)
            .setConnectTimeoutMs(15_000)
            .setReadTimeoutMs(20_000)
            .setUserAgent(source.headers.entries.firstOrNull { it.key.equals("User-Agent", true) }?.value ?: USER_AGENT)
            .setDefaultRequestProperties(source.headers.filterKeys { !it.equals("User-Agent", true) })
        val factory = DefaultMediaSourceFactory(DefaultDataSource.Factory(context.applicationContext, PrivatePlainHttp.Factory(http)))
        val path = source.path
        if (path != null) return factory.createMediaSource(MediaItem.fromUri(Uri.fromFile(File(path))))
        val sources = source.urls.take(2).map { factory.createMediaSource(MediaItem.fromUri(it)) }
        require(sources.isNotEmpty()) { "no video" }
        return if (sources.size == 1) sources[0] else MergingMediaSource(true, *sources.toTypedArray())
    }

    /** Milliseconds as "1:05" or "1:02:03". */
    fun time(ms: Long): String {
        val s = (ms.coerceAtLeast(0) / 1000)
        return if (s >= 3600) "%d:%02d:%02d".format(s / 3600, (s / 60) % 60, s % 60) else "%d:%02d".format(s / 60, s % 60)
    }

    /** What went wrong with [player]: its error, or that it never loaded. */
    fun error(player: Player): String? = error(player.playerError) ?: if (loads[player]?.timedOut == true) timedOut() else null

    fun timedOut() = "the video didn't load in ${LOAD_TIMEOUT_MS / 1000} s: check the phone can reach its address"

    fun error(e: PlaybackException?): String? = e?.let {
        when (it.errorCode) {
            PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED, PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT -> "couldn't connect: check the phone can reach its address"
            PlaybackException.ERROR_CODE_IO_BAD_HTTP_STATUS -> "the stream refused (it may have expired: show the link again)"
            PlaybackException.ERROR_CODE_IO_FILE_NOT_FOUND -> "the video is gone"
            PlaybackException.ERROR_CODE_IO_CLEARTEXT_NOT_PERMITTED -> PlainHttp.REFUSED
            PlaybackException.ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED, PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED -> "this video format can't play here"
            else -> "couldn't play: ${it.errorCodeName.removePrefix("ERROR_CODE_").lowercase().replace('_', ' ')}"
        }
    }
}

/**
 * Plain http only to private addresses ([PlainHttp]): checked for every
 * request, so each segment of an HLS playlist is checked too. https passes.
 */
@OptIn(UnstableApi::class)
private class PrivatePlainHttp(private val inner: DataSource) : DataSource {
    class Factory(private val inner: DataSource.Factory) : DataSource.Factory {
        override fun createDataSource(): DataSource = PrivatePlainHttp(inner.createDataSource())
    }

    override fun addTransferListener(transferListener: TransferListener) = inner.addTransferListener(transferListener)

    override fun open(dataSpec: DataSpec): Long {
        if (!PlainHttp.allowed(dataSpec.uri.toString())) {
            throw HttpDataSource.CleartextNotPermittedException(IOException(PlainHttp.REFUSED), dataSpec)
        }
        return inner.open(dataSpec)
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int) = inner.read(buffer, offset, length)
    override fun getUri(): Uri? = inner.uri
    override fun getResponseHeaders(): Map<String, List<String>> = inner.responseHeaders
    override fun close() = inner.close()
}

/** The launcher canvas's players, each drawing into a Flutter texture. Main thread only. */
@OptIn(UnstableApi::class)
class FlutterCanvasPlayers(private val context: Context) {
    var textures: TextureRegistry? = null

    private class Entry(val player: ExoPlayer, val producer: TextureRegistry.SurfaceProducer) {
        var size: VideoSize = VideoSize.UNKNOWN
        var rotation = 0
    }

    private val entries = HashMap<Int, Entry>()
    private var nextId = 1
    private val main = Handler(Looper.getMainLooper())

    fun open(source: VideoSourceSpec): Map<String, Any> {
        val registry = textures ?: throw IllegalStateException("no texture registry")
        val producer = registry.createSurfaceProducer()
        val player = CanvasPlayback.player(context, source)
        val entry = Entry(player, producer)
        producer.setCallback(object : TextureRegistry.SurfaceProducer.Callback {
            override fun onSurfaceAvailable() {
                player.setVideoSurface(producer.surface)
            }

            override fun onSurfaceCleanup() {
                player.setVideoSurface(null as Surface?)
            }
        })
        player.setVideoSurface(producer.surface)
        player.addListener(object : Player.Listener {
            override fun onVideoSizeChanged(videoSize: VideoSize) {
                if (videoSize.width > 0 && videoSize.height > 0) {
                    entry.size = videoSize
                    producer.setSize(videoSize.width, videoSize.height)
                }
            }

            override fun onTracksChanged(tracks: androidx.media3.common.Tracks) {
                val format = player.videoFormat ?: return
                // A texture that can't rotate (ImageReader) is turned by the Flutter side.
                entry.rotation = if (producer.handlesCropAndRotation()) 0 else format.rotationDegrees
            }
        })
        val id = nextId++
        entries[id] = entry
        return mapOf("id" to id, "textureId" to producer.id())
    }

    fun command(id: Int, command: String, value: Number?) {
        val e = entries[id] ?: return
        when (command) {
            "play" -> {
                // One video at a time.
                entries.forEach { (other, o) -> if (other != id) o.player.pause() }
                if (e.player.playbackState == Player.STATE_ENDED) e.player.seekTo(0)
                e.player.play()
            }
            "pause" -> e.player.pause()
            "seek" -> e.player.seekTo((value?.toLong() ?: 0L).coerceAtLeast(0))
            "volume" -> e.player.volume = (value?.toFloat() ?: 1f).coerceIn(0f, 1f)
        }
    }

    fun state(id: Int): Map<String, Any?>? {
        val e = entries[id] ?: return null
        val p = e.player
        val duration = p.duration.takeIf { it != C.TIME_UNSET && it > 0 } ?: 0L
        val (w, h) = if (e.size.width > 0) e.size.width to e.size.height else 0 to 0
        return mapOf(
            "position" to p.currentPosition.coerceAtLeast(0),
            "duration" to duration,
            "buffered" to p.bufferedPosition.coerceAtLeast(0),
            "playing" to p.isPlaying,
            "buffering" to (p.playbackState == Player.STATE_BUFFERING),
            "ended" to (p.playbackState == Player.STATE_ENDED),
            "width" to w,
            "height" to h,
            "rotation" to e.rotation,
            "volume" to p.volume.toDouble(),
            "error" to CanvasPlayback.error(p),
        )
    }

    fun close(id: Int) {
        val e = entries.remove(id) ?: return
        e.player.release()
        e.producer.release()
    }

    /** The launcher went to the background: nothing keeps playing behind it. */
    fun pauseAll() = main.post { entries.values.forEach { it.player.pause() } }
}
