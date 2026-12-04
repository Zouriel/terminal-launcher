package com.zouriel.terminal_launcher

import android.Manifest
import android.content.ContentUris
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.os.Build
import android.provider.MediaStore
import androidx.exifinterface.media.ExifInterface
import com.zouriel.asl.phone.PhoneCommandHandler
import com.zouriel.asl.phone.PhoneReply
import com.zouriel.asl.phone.android.needPermission
import com.zouriel.asl.phone.phoneFail
import java.io.File
import java.time.Instant

data class GalleryRequest(val count: Int, val sinceDays: Int?, val source: GallerySource?)
enum class GallerySource { SCREENSHOTS, CAMERA }

/** Android-free command parsing and line formatting for `phone gallery`. */
object PhoneGalleryText {
    const val DEFAULT_COUNT = 20
    private const val USAGE = "usage: phone gallery [n] [--since <days>] [--screenshots|--camera]"

    fun parse(args: List<String>): GalleryRequest {
        var count = DEFAULT_COUNT; var since: Int? = null; var source: GallerySource? = null; var sawCount = false
        var i = 1
        while (i < args.size) {
            when (val arg = args[i]) {
                "--since" -> since = args.getOrNull(++i)?.toIntOrNull()?.takeIf { it >= 0 }
                    ?: phoneFail("--since needs a non-negative number of days; $USAGE")
                "--screenshots", "--camera" -> {
                    if (source != null) phoneFail("choose only one of --screenshots or --camera; $USAGE")
                    source = if (arg == "--screenshots") GallerySource.SCREENSHOTS else GallerySource.CAMERA
                }
                else -> {
                    if (sawCount) phoneFail(USAGE)
                    count = arg.toIntOrNull()?.takeIf { it in 1..100 } ?: phoneFail("n must be 1 to 100; $USAGE")
                    sawCount = true
                }
            }
            i++
        }
        return GalleryRequest(count, since, source)
    }

    fun line(path: String, takenMs: Long, bucket: String, width: Int, height: Int, uri: String): String =
        listOf(path, Instant.ofEpochMilli(takenMs).toString(), bucket, "${width}x${height}", uri).joinToString("\t")
}

/** Copies compact MediaStore previews into Arch for an agent to inspect. */
class PhoneGalleryCommands(private val context: Context, private val rootfs: File) : PhoneCommandHandler {
    override val names = setOf("gallery")

    override fun handle(args: List<String>): PhoneReply {
        val request = PhoneGalleryText.parse(args)
        context.needPermission("reading photos", "gallery", imagePermission())
        val folder = File(rootfs, "root/.cache/phone-gallery")
        if (!folder.isDirectory && !folder.mkdirs()) phoneFail("couldn't create the phone gallery cache")
        val hasRelativePath = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q
        val projection = mutableListOf(MediaStore.Images.Media._ID, MediaStore.Images.Media.DATE_TAKEN, MediaStore.Images.Media.DATE_ADDED,
            MediaStore.Images.Media.BUCKET_DISPLAY_NAME, MediaStore.Images.Media.WIDTH, MediaStore.Images.Media.HEIGHT).apply {
                if (hasRelativePath) add(MediaStore.Images.Media.RELATIVE_PATH)
            }.toTypedArray()
        val clauses = mutableListOf<String>(); val values = mutableListOf<String>()
        request.sinceDays?.let { clauses += "${MediaStore.Images.Media.DATE_TAKEN} >= ?"; values += (System.currentTimeMillis() - it * 86_400_000L).toString() }
        when (request.source) {
            GallerySource.SCREENSHOTS -> if (hasRelativePath) {
                clauses += "(${MediaStore.Images.Media.BUCKET_DISPLAY_NAME} LIKE ? OR ${MediaStore.Images.Media.RELATIVE_PATH} LIKE ?)"; values += "%Screenshot%"; values += "%Screenshot%"
            } else { clauses += "${MediaStore.Images.Media.BUCKET_DISPLAY_NAME} LIKE ?"; values += "%Screenshot%" }
            GallerySource.CAMERA -> if (hasRelativePath) {
                clauses += "(${MediaStore.Images.Media.BUCKET_DISPLAY_NAME} = ? OR ${MediaStore.Images.Media.RELATIVE_PATH} LIKE ?)"; values += "Camera"; values += "DCIM/Camera/%"
            } else { clauses += "${MediaStore.Images.Media.BUCKET_DISPLAY_NAME} = ?"; values += "Camera" }
            null -> Unit
        }
        val lines = mutableListOf<String>()
        context.contentResolver.query(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, projection, clauses.takeIf { it.isNotEmpty() }?.joinToString(" AND "), values.takeIf { it.isNotEmpty() }?.toTypedArray(), "${MediaStore.Images.Media.DATE_TAKEN} DESC, ${MediaStore.Images.Media.DATE_ADDED} DESC")?.use { cursor ->
            val id = cursor.getColumnIndexOrThrow(MediaStore.Images.Media._ID); val taken = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.DATE_TAKEN)
            val added = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.DATE_ADDED); val bucket = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.BUCKET_DISPLAY_NAME)
            val width = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.WIDTH); val height = cursor.getColumnIndexOrThrow(MediaStore.Images.Media.HEIGHT)
            while (cursor.moveToNext() && lines.size < request.count) {
                val mediaId = cursor.getLong(id); val uri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, mediaId)
                val output = File(folder, "image-$mediaId.jpg")
                try { context.contentResolver.openInputStream(uri)?.use { input ->
                    val bitmap = BitmapFactory.decodeStream(input) ?: return@use
                    val oriented = orient(bitmap, context.contentResolver.openInputStream(uri)?.use { ExifInterface(it).rotationDegrees } ?: 0)
                    try { writePreview(oriented, output) } finally { if (oriented !== bitmap) oriented.recycle(); bitmap.recycle() }
                } ?: continue } catch (_: Exception) { output.delete(); continue }
                if (!output.isFile) continue
                val takenMs = cursor.getLong(taken).takeIf { it > 0 } ?: cursor.getLong(added) * 1000
                lines += PhoneGalleryText.line("/root/.cache/phone-gallery/${output.name}", takenMs, cursor.getString(bucket).orEmpty().ifBlank { "(unknown)" }, cursor.getInt(width), cursor.getInt(height), uri.toString())
            }
        } ?: phoneFail("Android could not read the photo library")
        return PhoneReply(lines.joinToString("\n"), mapOf("count" to lines.size))
    }

    /** The ask carousel uses precisely the same cached, inspectable previews as `phone gallery`. */
    fun previewPaths(count: Int): List<String> {
        val reply = handle(listOf("gallery", count.toString()))
        return reply.text.lineSequence().map { it.substringBefore('\t') }.filter { it.isNotBlank() }.toList()
    }

    private fun writePreview(bitmap: Bitmap, output: File) {
        val longest = maxOf(bitmap.width, bitmap.height)
        val scaled = if (longest > 1024) { val ratio = 1024.0 / longest; Bitmap.createScaledBitmap(bitmap, (bitmap.width * ratio).toInt().coerceAtLeast(1), (bitmap.height * ratio).toInt().coerceAtLeast(1), true) } else bitmap
        try { output.outputStream().use { scaled.compress(Bitmap.CompressFormat.JPEG, 85, it) } } finally { if (scaled !== bitmap) scaled.recycle() }
    }
    private fun orient(bitmap: Bitmap, degrees: Int): Bitmap = if (degrees == 0) bitmap else
        Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, Matrix().apply { postRotate(degrees.toFloat()) }, true)
    private fun imagePermission() = if (Build.VERSION.SDK_INT >= 33) Manifest.permission.READ_MEDIA_IMAGES else Manifest.permission.READ_EXTERNAL_STORAGE
}
