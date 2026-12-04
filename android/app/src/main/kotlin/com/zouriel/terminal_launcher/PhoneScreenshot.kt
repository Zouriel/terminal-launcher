package com.zouriel.terminal_launcher

import android.accessibilityservice.AccessibilityService
import android.content.Context
import android.graphics.Bitmap
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.Display
import com.zouriel.asl.phone.PhoneCommandHandler
import com.zouriel.asl.phone.PhoneReply
import com.zouriel.asl.phone.phoneFail
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit

data class ScreenshotRequest(val path: String?, val scale: Float = .5f, val hideBubble: Boolean = true)

/** Android-free grammar for `phone screenshot`. The bridge maps an explicit path first. */
object PhoneScreenshotText {
    const val USAGE = "usage: phone screenshot [path] [--scale <0.1-1>] [--hide-bubble]"

    fun parse(args: List<String>): ScreenshotRequest {
        var path: String? = null
        var scale = .5f
        var hideBubble = true
        var i = 1
        while (i < args.size) {
            when (val arg = args[i]) {
                "--scale" -> scale = args.getOrNull(++i)?.toFloatOrNull()?.takeIf { it in .1f..1f }
                    ?: phoneFail("--scale must be from 0.1 to 1; $USAGE")
                "--hide-bubble" -> hideBubble = true
                else -> {
                    if (path != null || arg.startsWith("--")) phoneFail(USAGE)
                    path = arg
                }
            }
            i++
        }
        return ScreenshotRequest(path, scale, hideBubble)
    }

    fun defaultPath(date: Date) = "/root/screenshots/screen-${SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(date)}.png"
}

class PhoneScreenshotCommands(private val context: Context, private val rootfs: File) : PhoneCommandHandler {
    override val names = setOf("screenshot")

    override fun handle(args: List<String>): PhoneReply {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) phoneFail("phone screenshot needs Android 11 (API 30) or newer")
        val request = PhoneScreenshotText.parse(args)
        val service = SnapchatAccessibilityService.instance
            ?.takeIf { SnapchatAccessibilityService.isServiceRunning(context) }
            ?: phoneFail("phone screenshot needs the running accessibility service; in the ~ tab run: permissions accessibility")
        val output = request.path?.let(::File) ?: defaultOutput()
        output.parentFile?.let { if (!it.isDirectory && !it.mkdirs()) phoneFail("couldn't create screenshot folder") }
        val restore = if (request.hideBubble) service.hideAskBubblesForScreenshot() else null
        try {
            capture(service, output, request.scale)
        } finally {
            restore?.invoke()
        }
        return PhoneReply(archPath(output), mapOf("path" to archPath(output)))
    }

    private fun capture(service: AccessibilityService, output: File, scale: Float) {
        val done = CompletableFuture<String?>()
        fun take(retry: Boolean) {
            service.takeScreenshot(Display.DEFAULT_DISPLAY, context.mainExecutor,
                object : AccessibilityService.TakeScreenshotCallback {
                    override fun onSuccess(result: AccessibilityService.ScreenshotResult) {
                        try {
                            val hardware = result.hardwareBuffer
                            val source = Bitmap.wrapHardwareBuffer(hardware, result.colorSpace)
                                ?: throw IllegalStateException("Android returned an empty screenshot")
                            val bitmap = source.copy(Bitmap.Config.ARGB_8888, false)
                            source.recycle(); hardware.close()
                            val scaled = if (scale == 1f) bitmap else Bitmap.createScaledBitmap(bitmap,
                                (bitmap.width * scale).toInt().coerceAtLeast(1), (bitmap.height * scale).toInt().coerceAtLeast(1), true)
                            try { output.outputStream().use { scaled.compress(Bitmap.CompressFormat.PNG, 100, it) } }
                            finally { if (scaled !== bitmap) scaled.recycle(); bitmap.recycle() }
                            done.complete(null)
                        } catch (error: Throwable) {
                            output.delete(); done.complete(error.message ?: "couldn't write screenshot")
                        }
                    }

                    override fun onFailure(errorCode: Int) {
                        if (!retry && errorCode == AccessibilityService.ERROR_TAKE_SCREENSHOT_INTERVAL_TIME_SHORT) {
                            Handler(Looper.getMainLooper()).postDelayed({ take(true) }, 1_000)
                        } else done.complete("Android couldn't take a screenshot (error $errorCode)")
                    }
                })
        }
        take(false)
        done.get(15, TimeUnit.SECONDS)?.let(::phoneFail)
    }

    private fun defaultOutput(): File {
        return File(rootfs, PhoneScreenshotText.defaultPath(Date()).removePrefix("/"))
    }

    private fun archPath(file: File): String {
        val root = rootfs.canonicalFile
        val target = file.canonicalFile
        return if (target.toPath().startsWith(root.toPath())) "/" + root.toPath().relativize(target.toPath()).toString() else target.path
    }
}
