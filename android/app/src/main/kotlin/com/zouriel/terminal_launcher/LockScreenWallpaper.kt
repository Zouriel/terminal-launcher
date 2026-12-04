package com.zouriel.terminal_launcher

import android.app.WallpaperManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.graphics.Rect
import android.net.Uri
import android.os.Build
import android.util.DisplayMetrics
import android.view.WindowManager
import androidx.exifinterface.media.ExifInterface
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.InputStream

/** Pure crop geometry keeps the lock wallpaper focused on the middle of a photo. */
data class WallpaperCrop(val left: Int, val top: Int, val right: Int, val bottom: Int) {
    fun asRect() = Rect(left, top, right, bottom)
}

object LockWallpaperCrop {
    fun center(sourceWidth: Int, sourceHeight: Int, screenWidth: Int, screenHeight: Int): WallpaperCrop {
        require(sourceWidth > 0 && sourceHeight > 0 && screenWidth > 0 && screenHeight > 0)
        val sourceRatio = sourceWidth.toDouble() / sourceHeight
        val screenRatio = screenWidth.toDouble() / screenHeight
        return if (sourceRatio > screenRatio) {
            val width = (sourceHeight * screenRatio).toInt().coerceIn(1, sourceWidth)
            val left = (sourceWidth - width) / 2
            WallpaperCrop(left, 0, left + width, sourceHeight)
        } else {
            val height = (sourceWidth / screenRatio).toInt().coerceIn(1, sourceHeight)
            val top = (sourceHeight - height) / 2
            WallpaperCrop(0, top, sourceWidth, top + height)
        }
    }
}

/** Decodes a bounded, EXIF-oriented image and writes only FLAG_LOCK. */
object LockScreenWallpaper {
    fun set(context: Context, pathOrContentUri: String) {
        val screen = screenSize(context)
        val source = open(context, pathOrContentUri) ?: throw IllegalArgumentException("could not open wallpaper image")
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        source().use { BitmapFactory.decodeStream(it, null, bounds) }
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) throw IllegalArgumentException("not an image")
        val options = BitmapFactory.Options().apply {
            inSampleSize = sampleSize(bounds.outWidth, bounds.outHeight, screen.first, screen.second)
        }
        val bitmap = source().use { BitmapFactory.decodeStream(it, null, options) }
            ?: throw IllegalArgumentException("could not decode wallpaper image")
        val oriented = orient(bitmap, exifRotation(source))
        try {
            val crop = LockWallpaperCrop.center(oriented.width, oriented.height, screen.first, screen.second)
            WallpaperManager.getInstance(context).setBitmap(
                oriented, crop.asRect(), true, WallpaperManager.FLAG_LOCK,
            )
        } finally {
            if (oriented !== bitmap) oriented.recycle()
            bitmap.recycle()
        }
    }

    fun preview(context: Context, maxWidth: Int): ByteArray? = try {
        val file = WallpaperManager.getInstance(context).getWallpaperFile(WallpaperManager.FLAG_LOCK) ?: return null
        file.use { descriptor -> FileInputStream(descriptor.fileDescriptor).use { input ->
            val bitmap = BitmapFactory.decodeStream(input) ?: return null
            try {
                val scale = minOf(1f, maxWidth.toFloat() / bitmap.width.coerceAtLeast(1))
                val scaled = if (scale == 1f) bitmap else Bitmap.createScaledBitmap(bitmap, (bitmap.width * scale).toInt().coerceAtLeast(1), (bitmap.height * scale).toInt().coerceAtLeast(1), true)
                try { ByteArrayOutputStream().use { out -> scaled.compress(Bitmap.CompressFormat.PNG, 90, out); out.toByteArray() } }
                finally { if (scaled !== bitmap) scaled.recycle() }
            } finally { bitmap.recycle() }
        } }
    } catch (_: Throwable) { null }

    internal fun sampleSize(width: Int, height: Int, screenWidth: Int, screenHeight: Int): Int {
        var sample = 1
        while (sample <= Int.MAX_VALUE / 2) {
            val candidate = sample * 2
            if (width / candidate < 1 || height / candidate < 1) break
            val cropped = LockWallpaperCrop.center(
                width / candidate,
                height / candidate,
                screenWidth,
                screenHeight,
            )
            if (cropped.right - cropped.left < screenWidth || cropped.bottom - cropped.top < screenHeight) break
            sample = candidate
        }
        return sample
    }

    private fun screenSize(context: Context): Pair<Int, Int> {
        val windowManager = context.getSystemService(WindowManager::class.java)
        val bounds = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            windowManager.currentWindowMetrics.bounds
        } else {
            val metrics = DisplayMetrics()
            @Suppress("DEPRECATION")
            windowManager.defaultDisplay.getRealMetrics(metrics)
            android.graphics.Rect(0, 0, metrics.widthPixels, metrics.heightPixels)
        }
        return bounds.width().coerceAtLeast(1) to bounds.height().coerceAtLeast(1)
    }

    private fun open(context: Context, value: String): (() -> InputStream)? = when {
        value.startsWith("content://") -> { val uri = Uri.parse(value); { context.contentResolver.openInputStream(uri) ?: throw IllegalArgumentException("could not open wallpaper image") } }
        else -> { val file = File(value); if (!file.isFile) null else { { file.inputStream() } } }
    }

    private fun exifRotation(source: () -> InputStream): Int = try { source().use { ExifInterface(it).rotationDegrees } } catch (_: Throwable) { 0 }
    private fun orient(bitmap: Bitmap, degrees: Int): Bitmap = if (degrees == 0) bitmap else Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, Matrix().apply { postRotate(degrees.toFloat()) }, true)
}

/** `phone lockscreen <path-or-content-uri>`; paths inside Arch are mapped here. */
object PhoneLockScreenText {
    const val USAGE = "usage: phone lockscreen <path-or-content-uri>"
    fun parse(args: List<String>): String {
        if (args.size != 2 || args[1].isBlank()) com.zouriel.asl.phone.phoneFail(USAGE)
        return args[1]
    }
}

class PhoneLockScreenCommands(private val context: Context, private val rootfs: File) : com.zouriel.asl.phone.PhoneCommandHandler {
    override val names = setOf("lockscreen")
    override fun handle(args: List<String>): com.zouriel.asl.phone.PhoneReply {
        val requested = PhoneLockScreenText.parse(args)
        val value = requested.let { if (it.startsWith("content://")) it else com.zouriel.asl.phone.PhoneBridgeServer.mapPath(rootfs, it) }
        LockScreenWallpaper.set(context, value)
        android.util.Log.i("TerminalLauncher", "lock screen updated")
        return com.zouriel.asl.phone.PhoneReply("lock screen updated", mapOf("path" to args[1]))
    }
}
