package com.zouriel.terminal_launcher

import android.accessibilityservice.AccessibilityService
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Paint
import android.graphics.Picture
import android.graphics.Rect
import android.os.Build
import android.os.SystemClock
import android.util.Log
import android.view.Display
import com.zouriel.asl.phone.PhoneCommandHandler
import com.zouriel.asl.phone.PhoneReply
import com.zouriel.asl.phone.phoneFail
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit

enum class ScreenshotFormat(val extension: String) { PNG("png"), JPEG("jpg"), WEBP("webp") }

data class ScreenshotRequest(
    val path: String?,
    val scale: Float = .5f,
    /** Explicit `--format`; null means "from the path's extension, else PNG". */
    val format: ScreenshotFormat? = null,
    /** Explicit `--quality`; null means the format's default. */
    val quality: Int? = null,
)

/** Android-free grammar and policy for `phone screenshot`. The bridge maps an explicit path first. */
object PhoneScreenshotText {
    const val USAGE = "usage: phone screenshot [path] [--scale <0.1-1>] [--format png|jpg|webp] [--quality <1-100>]" +
        " (format defaults to the path's extension, else png; quality applies to jpg/webp, default 80)"
    const val DEFAULT_LOSSY_QUALITY = 80

    /** Android refuses a second takeScreenshot within this many ms (AccessibilityService, hidden constant). */
    const val MIN_INTERVAL_MS = 333L
    /** Margin added to a known remaining interval so the request lands just after it. */
    const val INTERVAL_SLACK_MS = 30L
    /** Wait before retrying after ERROR_TAKE_SCREENSHOT_INTERVAL_TIME_SHORT (someone else captured). */
    const val RETRY_DELAY_MS = 350L
    const val MAX_TRIES = 3

    fun parse(args: List<String>): ScreenshotRequest {
        var path: String? = null
        var scale = .5f
        var format: ScreenshotFormat? = null
        var quality: Int? = null
        var i = 1
        while (i < args.size) {
            when (val arg = args[i]) {
                "--scale" -> scale = args.getOrNull(++i)?.toFloatOrNull()?.takeIf { it in .1f..1f }
                    ?: phoneFail("--scale must be from 0.1 to 1; $USAGE")
                "--format" -> format = args.getOrNull(++i)?.let(::formatNamed)
                    ?: phoneFail("--format must be png, jpg or webp; $USAGE")
                "--quality" -> quality = args.getOrNull(++i)?.toIntOrNull()?.takeIf { it in 1..100 }
                    ?: phoneFail("--quality must be from 1 to 100; $USAGE")
                else -> {
                    if (path != null || arg.startsWith("--")) phoneFail(USAGE)
                    path = arg
                }
            }
            i++
        }
        return ScreenshotRequest(path, scale, format, quality)
    }

    fun formatNamed(name: String): ScreenshotFormat? = when (name.lowercase(Locale.US)) {
        "png" -> ScreenshotFormat.PNG
        "jpg", "jpeg" -> ScreenshotFormat.JPEG
        "webp" -> ScreenshotFormat.WEBP
        else -> null
    }

    /** `--format` wins; otherwise .jpg/.jpeg/.webp pick their format and anything else stays PNG. */
    fun formatFor(request: ScreenshotRequest): ScreenshotFormat {
        request.format?.let { return it }
        val name = request.path?.substringAfterLast('/') ?: return ScreenshotFormat.PNG
        if (!name.contains('.')) return ScreenshotFormat.PNG
        return when (name.substringAfterLast('.').lowercase(Locale.US)) {
            "jpg", "jpeg" -> ScreenshotFormat.JPEG
            "webp" -> ScreenshotFormat.WEBP
            else -> ScreenshotFormat.PNG
        }
    }

    /** PNG is lossless and keeps its old setting; lossy formats default to [DEFAULT_LOSSY_QUALITY]. */
    fun qualityFor(format: ScreenshotFormat, request: ScreenshotRequest): Int =
        if (format == ScreenshotFormat.PNG) 100 else request.quality ?: DEFAULT_LOSSY_QUALITY

    fun scaledSize(width: Int, height: Int, scale: Float): Pair<Int, Int> =
        (width * scale).toInt().coerceAtLeast(1) to (height * scale).toInt().coerceAtLeast(1)

    /**
     * How long to wait before asking Android for a screenshot, given when our
     * last accepted request was made ([lastRequestAtMs], same clock as [nowMs]).
     */
    fun waitBeforeCaptureMs(lastRequestAtMs: Long?, nowMs: Long): Long {
        if (lastRequestAtMs == null) return 0
        val elapsed = nowMs - lastRequestAtMs
        if (elapsed < 0 || elapsed > MIN_INTERVAL_MS) return 0
        return MIN_INTERVAL_MS - elapsed + INTERVAL_SLACK_MS
    }

    fun defaultPath(date: Date, format: ScreenshotFormat = ScreenshotFormat.PNG) =
        "/root/screenshots/screen-${SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(date)}.${format.extension}"
}

class PhoneScreenshotCommands(private val context: Context, private val rootfs: File) : PhoneCommandHandler {
    override val names = setOf("screenshot")

    override fun handle(args: List<String>): PhoneReply {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) phoneFail("phone screenshot needs Android 11 (API 30) or newer")
        val request = PhoneScreenshotText.parse(args)
        val format = PhoneScreenshotText.formatFor(request)
        val quality = PhoneScreenshotText.qualityFor(format, request)
        val service = SnapchatAccessibilityService.instance
            ?.takeIf { SnapchatAccessibilityService.isServiceRunning(context) }
            ?: phoneFail("phone screenshot needs the accessibility permission; run: phone permission request accessibility (or in the ~ tab: permissions accessibility)")
        val output = request.path?.let(::File) ?: defaultOutput(format)
        output.parentFile?.let { if (!it.isDirectory && !it.mkdirs()) phoneFail("couldn't create screenshot folder") }
        // Capture exactly what is on screen. In particular, waiting for an ask
        // bubble to render as hidden can deadlock on apps with no frames here.
        // One capture at a time keeps the interval bookkeeping exact.
        capture(service, output, request.scale, format, quality)
        return PhoneReply(archPath(output), mapOf("path" to archPath(output)))
    }

    private fun capture(service: AccessibilityService, output: File, scale: Float, format: ScreenshotFormat, quality: Int) {
        try {
            grab(service) { source ->
                val converted = SystemClock.uptimeMillis()
                val bitmap = toSoftware(source, scale)
                val size = "${bitmap.width}x${bitmap.height}"
                try { output.outputStream().use { bitmap.compress(compressFormat(format), quality, it) } }
                finally { bitmap.recycle() }
                Log.i(TAG, "convert+encode=${SystemClock.uptimeMillis() - converted}ms bytes=${output.length()} " +
                    "$size ${format.extension} q$quality")
            }
        } catch (error: PhoneScreenshotFailed) {
            output.delete(); phoneFail(error.message ?: "couldn't write screenshot")
        }
    }

    /** A screenshot that failed (the message is for the user). */
    open class PhoneScreenshotFailed(message: String) : Exception(message)
    /** No answer from Android in time; the next one may well come. */
    class PhoneScreenshotLate : PhoneScreenshotFailed("the screenshot took too long")

    companion object {
        const val TAG = "PhoneScreenshot"
        val lock = Any()
        /** Background thread for the screenshot callback, retries and the copy/scale/encode work. */
        val worker: ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor { runnable ->
            Thread(runnable, "phone-screenshot").apply { isDaemon = true }
        }
        /** Uptime of our last request Android accepted, for its minimum interval. */
        @Volatile var lastRequestAt: Long? = null

        /**
         * One screenshot, one at a time, keeping Android's minimum interval:
         * [process] gets the full-size hardware bitmap on the worker thread
         * (recycled after it returns). Throws [PhoneScreenshotFailed].
         * Returns the ms from the request to the picture arriving. [waitMs]: how
         * long to wait for it (Android never answers while the display is being set up anew).
         */
        fun grab(service: AccessibilityService, waitMs: Long = 15_000, process: (Bitmap) -> Unit): Long = synchronized(lock) {
            val done = CompletableFuture<String?>()
            val started = SystemClock.uptimeMillis()
            val preWait = PhoneScreenshotText.waitBeforeCaptureMs(lastRequestAt, started)
            var captureMs = 0L
            fun take(attempt: Int) {
                val requestedAt = SystemClock.uptimeMillis()
                try {
                    // The callback and all bitmap work run on [worker], never the main thread.
                    service.takeScreenshot(Display.DEFAULT_DISPLAY, worker,
                        object : AccessibilityService.TakeScreenshotCallback {
                            override fun onSuccess(result: AccessibilityService.ScreenshotResult) {
                                lastRequestAt = requestedAt
                                captureMs = SystemClock.uptimeMillis() - started
                                try {
                                    result.hardwareBuffer.use { hardware ->
                                        val source = Bitmap.wrapHardwareBuffer(hardware, result.colorSpace)
                                            ?: throw IllegalStateException("Android returned an empty screenshot")
                                        try { process(source) } finally { source.recycle() }
                                    }
                                    Log.i(TAG, "capture=${captureMs}ms total=${SystemClock.uptimeMillis() - started}ms " +
                                        "tries=$attempt preWait=${preWait}ms")
                                    done.complete(null)
                                } catch (error: Throwable) {
                                    done.complete(error.message ?: "couldn't write screenshot")
                                }
                            }

                            override fun onFailure(errorCode: Int) {
                                if (errorCode == AccessibilityService.ERROR_TAKE_SCREENSHOT_INTERVAL_TIME_SHORT && attempt < PhoneScreenshotText.MAX_TRIES) {
                                    Log.i(TAG, "interval too short (try $attempt); retrying in ${PhoneScreenshotText.RETRY_DELAY_MS}ms")
                                    worker.schedule({ take(attempt + 1) }, PhoneScreenshotText.RETRY_DELAY_MS, TimeUnit.MILLISECONDS)
                                } else done.complete("Android couldn't take a screenshot (error $errorCode)")
                            }
                        })
                } catch (error: Throwable) {
                    done.complete(error.message ?: "Android couldn't take a screenshot")
                }
            }
            if (preWait > 0) worker.schedule({ take(1) }, preWait, TimeUnit.MILLISECONDS) else take(1)
            val problem = try { done.get(waitMs, TimeUnit.MILLISECONDS) } catch (_: Exception) { throw PhoneScreenshotLate() }
            if (problem != null) throw PhoneScreenshotFailed(problem)
            captureMs
        }

        /** [source] at [scale] in ordinary memory (see the sized overload). */
        fun toSoftware(source: Bitmap, scale: Float): Bitmap {
            if (scale >= 1f) return source.copy(Bitmap.Config.ARGB_8888, false)
                ?: throw IllegalStateException("couldn't read the screenshot")
            val (width, height) = PhoneScreenshotText.scaledSize(source.width, source.height, scale)
            return toSoftware(source, width, height)
        }

        /**
         * One software copy at [width] x [height]. Scaling draws the hardware bitmap
         * on the GPU (a recorded Picture), so only the scaled pixels are read back;
         * if that path is unavailable, fall back to copy-then-scale.
         */
        fun toSoftware(source: Bitmap, width: Int, height: Int): Bitmap {
            try {
                val picture = Picture()
                picture.beginRecording(width, height).drawBitmap(source, Rect(0, 0, source.width, source.height),
                    Rect(0, 0, width, height), Paint(Paint.FILTER_BITMAP_FLAG))
                picture.endRecording()
                val scaled = Bitmap.createBitmap(picture, width, height, Bitmap.Config.HARDWARE)
                try {
                    scaled.copy(Bitmap.Config.ARGB_8888, false)?.let { return it }
                } finally { scaled.recycle() }
            } catch (error: Throwable) {
                Log.w(TAG, "GPU scale failed; scaling on the CPU", error)
            }
            val full = source.copy(Bitmap.Config.ARGB_8888, false) ?: throw IllegalStateException("couldn't read the screenshot")
            val scaled = Bitmap.createScaledBitmap(full, width, height, true)
            if (scaled !== full) full.recycle()
            return scaled
        }

        @Suppress("DEPRECATION")
        fun compressFormat(format: ScreenshotFormat) = when (format) {
            ScreenshotFormat.PNG -> Bitmap.CompressFormat.PNG
            ScreenshotFormat.JPEG -> Bitmap.CompressFormat.JPEG
            // API 30+ is already required above.
            ScreenshotFormat.WEBP -> Bitmap.CompressFormat.WEBP_LOSSY
        }
    }

    private fun defaultOutput(format: ScreenshotFormat): File {
        return File(rootfs, PhoneScreenshotText.defaultPath(Date(), format).removePrefix("/"))
    }

    private fun archPath(file: File): String {
        val root = rootfs.canonicalFile
        val target = file.canonicalFile
        return if (target.toPath().startsWith(root.toPath())) "/" + root.toPath().relativize(target.toPath()).toString() else target.path
    }

}
