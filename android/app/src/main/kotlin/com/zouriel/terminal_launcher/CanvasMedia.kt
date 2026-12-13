package com.zouriel.terminal_launcher

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaScannerConnection
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import androidx.core.content.FileProvider
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.HttpURLConnection
import java.net.URL

// The canvas's Save and Share buttons, and loading links (a picture shown
// from a URL is read into memory; nothing is written until Save is tapped).

/** What a Save or Share button acts on. */
data class CanvasMediaRef(
    /** image, video or pdf. */
    val kind: String,
    val path: String? = null,
    val url: String? = null,
    /** The page a stream came from (shared rather than the stream's own URL). */
    val page: String? = null,
    val headers: Map<String, String> = emptyMap(),
) {
    companion object {
        fun from(args: Map<*, *>) = CanvasMediaRef(
            (args["kind"] as? String) ?: "image",
            args["path"] as? String,
            args["url"] as? String,
            args["page"] as? String,
            (args["headers"] as? Map<*, *>)?.entries?.mapNotNull { (k, v) -> if (k is String && v is String) k to v else null }?.toMap().orEmpty(),
        )
    }
}

/** Where saved media goes and what it is called; pure, so it is unit tested. */
object CanvasSaveTarget {
    const val FOLDER = "Terminal Launcher"

    /** The public folder for [kind]: Pictures, Movies or Download, each with a Terminal Launcher folder. */
    fun folder(kind: String): String = when (kind) {
        "video" -> Environment_DIRECTORY_MOVIES
        "pdf" -> Environment_DIRECTORY_DOWNLOADS
        else -> Environment_DIRECTORY_PICTURES
    } + "/" + FOLDER

    /** A file name: from the link's or file's name when it has a sensible one, else kind + time. */
    fun name(kind: String, source: String?, mime: String, nowMs: Long): String {
        val ext = extFor(mime) ?: when (kind) { "video" -> "mp4"; "pdf" -> "pdf"; else -> "jpg" }
        val base = source?.substringBefore('?')?.substringBefore('#')?.substringAfterLast('/')?.substringBeforeLast('.')
            ?.filter { it.isLetterOrDigit() || it in "-_ " }?.trim()?.take(60)
        val stem = if (base.isNullOrBlank() || base.startsWith("show-") || base == "videoplayback") "${kind}-$nowMs" else base
        return "$stem.$ext"
    }

    /** The type of a stored file, from its first bytes (the cache's names have no meaning). */
    fun mime(kind: String, head: ByteArray, contentType: String? = null): String {
        contentType?.substringBefore(';')?.trim()?.lowercase()?.takeIf { it.startsWith("image/") || it.startsWith("video/") || it == "application/pdf" }?.let { return it }
        fun ascii(i: Int, s: String) = head.size >= i + s.length && s.indices.all { head[i + it].toInt().toChar() == s[it] }
        return when {
            head.size > 3 && head[0] == 0x89.toByte() && ascii(1, "PNG") -> "image/png"
            head.size > 2 && head[0] == 0xff.toByte() && head[1] == 0xd8.toByte() -> "image/jpeg"
            ascii(0, "GIF8") -> "image/gif"
            ascii(0, "RIFF") && ascii(8, "WEBP") -> "image/webp"
            ascii(0, "%PDF-") -> "application/pdf"
            ascii(4, "ftyp") -> if (ascii(8, "qt")) "video/quicktime" else "video/mp4"
            head.size > 3 && head[0] == 0x1a.toByte() && head[1] == 0x45.toByte() -> if (kind == "video") "video/webm" else "video/x-matroska"
            kind == "video" -> "video/mp4"
            kind == "pdf" -> "application/pdf"
            else -> "image/jpeg"
        }
    }

    fun extFor(mime: String): String? = when (mime) {
        "image/png" -> "png"
        "image/jpeg" -> "jpg"
        "image/gif" -> "gif"
        "image/webp" -> "webp"
        "video/mp4" -> "mp4"
        "video/webm" -> "webm"
        "video/x-matroska" -> "mkv"
        "video/quicktime" -> "mov"
        "application/pdf" -> "pdf"
        else -> null
    }

    // Environment's constants, so this object stays loadable in JVM tests.
    private const val Environment_DIRECTORY_PICTURES = "Pictures"
    private const val Environment_DIRECTORY_MOVIES = "Movies"
    private const val Environment_DIRECTORY_DOWNLOADS = "Download"
}

object CanvasMedia {
    private const val MAX_DOWNLOAD = 2L * 1024 * 1024 * 1024
    private const val USER_AGENT = "Mozilla/5.0 (Linux; Android 14) TerminalLauncher"

    /** Opens [url] with [headers]; the caller closes the connection. */
    fun open(url: String, headers: Map<String, String> = emptyMap(), method: String = "GET", timeoutMs: Int = 15_000): HttpURLConnection {
        PlainHttp.check(url)
        val c = URL(url).openConnection() as HttpURLConnection
        c.instanceFollowRedirects = true
        c.connectTimeout = timeoutMs
        c.readTimeout = timeoutMs
        c.requestMethod = method
        c.setRequestProperty("User-Agent", USER_AGENT)
        headers.forEach { (k, v) -> c.setRequestProperty(k, v) }
        return c
    }

    /** A link's content type from a HEAD request (null when it can't be told quickly). */
    fun contentType(url: String): String? = try {
        val c = open(url, method = "HEAD", timeoutMs = 5_000)
        try {
            if (c.responseCode in 200..299) c.contentType else null
        } finally {
            c.disconnect()
        }
    } catch (_: Exception) {
        null
    }

    /** Downloads [url] into [target] (at most [maxBytes]); false when it couldn't. */
    fun download(url: String, target: File, maxBytes: Long, headers: Map<String, String> = emptyMap()): Boolean = try {
        val c = open(url, headers)
        try {
            if (c.responseCode !in 200..299) false else {
                c.inputStream.use { input -> target.outputStream().use { copy(input, it, maxBytes) } }
                true
            }
        } finally {
            c.disconnect()
        }
    } catch (_: Exception) {
        target.delete()
        false
    }

    /** A picture from a link, decoded near [maxSide] and kept in memory only. */
    fun bitmapFromUrl(url: String, maxSide: Int): Bitmap? = try {
        val c = open(url)
        try {
            if (c.responseCode !in 200..299) null else {
                val bytes = c.inputStream.use { input ->
                    val out = java.io.ByteArrayOutputStream()
                    copy(input, out, PhoneShowText.MAX_IMAGE_BYTES)
                    out.toByteArray()
                }
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
                val sample = ViewerDecode.sampleSize(bounds.outWidth, bounds.outHeight, maxSide)
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample })
            }
        } finally {
            c.disconnect()
        }
    } catch (_: Exception) {
        null
    }

    private fun copy(input: InputStream, out: OutputStream, max: Long) {
        val buf = ByteArray(64 * 1024)
        var total = 0L
        while (true) {
            val n = input.read(buf)
            if (n < 0) break
            total += n
            if (total > max) throw IOException("too large")
            out.write(buf, 0, n)
        }
    }

    /**
     * Saves into the phone's gallery (Pictures, Movies or Download, in a
     * Terminal Launcher folder). A link is downloaded now, on the tap.
     * Blocking: call off the main thread. Returns what to tell the user.
     */
    fun save(context: Context, ref: CanvasMediaRef): String {
        val path = ref.path
        val tmp: File?
        val source: File
        var contentType: String? = null
        if (path != null) {
            source = File(path)
            tmp = null
            if (!source.isFile) throw IOException("the file is gone")
        } else {
            val url = ref.url ?: throw IOException("nothing to save")
            tmp = File(context.cacheDir, "canvas-save-${System.currentTimeMillis()}")
            val c = open(url, ref.headers)
            try {
                if (c.responseCode !in 200..299) throw IOException("the link refused (${c.responseCode})")
                contentType = c.contentType
                c.inputStream.use { input -> tmp.outputStream().use { copy(input, it, MAX_DOWNLOAD) } }
            } finally {
                c.disconnect()
            }
            source = tmp
        }
        try {
            val head = source.inputStream().use { s -> ByteArray(16).let { b -> b.copyOf(maxOf(0, s.read(b))) } }
            val mime = CanvasSaveTarget.mime(ref.kind, head, contentType)
            val name = CanvasSaveTarget.name(ref.kind, ref.url ?: ref.path, mime, System.currentTimeMillis())
            val folder = CanvasSaveTarget.folder(ref.kind)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val collection = when {
                    mime.startsWith("video/") -> MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
                    mime == "application/pdf" -> MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
                    else -> MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
                }
                val values = ContentValues().apply {
                    put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                    put(MediaStore.MediaColumns.MIME_TYPE, mime)
                    put(MediaStore.MediaColumns.RELATIVE_PATH, folder)
                    put(MediaStore.MediaColumns.IS_PENDING, 1)
                }
                val resolver = context.contentResolver
                val uri = resolver.insert(collection, values) ?: throw IOException("the gallery refused it")
                try {
                    resolver.openOutputStream(uri)?.use { out -> source.inputStream().use { it.copyTo(out) } } ?: throw IOException("the gallery refused it")
                    resolver.update(uri, ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }, null, null)
                } catch (e: Exception) {
                    resolver.delete(uri, null, null)
                    throw e
                }
            } else {
                @Suppress("DEPRECATION")
                val dir = File(Environment.getExternalStorageDirectory(), folder)
                if (!dir.isDirectory && !dir.mkdirs()) throw IOException("couldn't make $folder")
                val target = File(dir, name)
                source.copyTo(target, overwrite = true)
                MediaScannerConnection.scanFile(context, arrayOf(target.path), arrayOf(mime), null)
            }
            return "saved to $folder"
        } finally {
            tmp?.delete()
        }
    }

    /**
     * The share sheet: a stored file as itself; a picture from a link is
     * fetched first; a stream shares its page's link (or the stream URL).
     * Blocking for a link: call off the main thread. Starts the sheet itself.
     */
    fun share(context: Context, ref: CanvasMediaRef) {
        val intent = Intent(Intent.ACTION_SEND)
        var file = ref.path?.let(::File)?.takeIf { it.isFile }
        if (file == null && ref.kind == "image" && ref.url != null) {
            val dir = File(context.cacheDir, "phone-show").apply { mkdirs() }
            val target = File(dir, "show-${System.currentTimeMillis()}-0-share")
            if (download(ref.url, target, PhoneShowText.MAX_IMAGE_BYTES, ref.headers)) file = target
        }
        if (file != null) {
            val head = file.inputStream().use { s -> ByteArray(16).let { b -> b.copyOf(maxOf(0, s.read(b))) } }
            val mime = CanvasSaveTarget.mime(ref.kind, head)
            // Named copies so the receiving app sees a sensible name and type.
            val named = File(File(context.cacheDir, "canvas-share").apply { mkdirs(); listFiles()?.forEach { it.delete() } }, CanvasSaveTarget.name(ref.kind, ref.url ?: ref.path, mime, System.currentTimeMillis()))
            file.copyTo(named, overwrite = true)
            val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", named)
            intent.type = mime
            intent.putExtra(Intent.EXTRA_STREAM, uri)
            intent.clipData = android.content.ClipData.newRawUri("", uri)
            intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        } else {
            val link = ref.page ?: ref.url ?: throw IOException("nothing to share")
            intent.type = "text/plain"
            intent.putExtra(Intent.EXTRA_TEXT, link)
        }
        val chooser = Intent.createChooser(intent, null).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        context.startActivity(chooser)
    }
}

/** A PDF's pages as pictures for the canvas (android.graphics.pdf.PdfRenderer). */
object CanvasPdf {
    /** Each page about this wide: sharp on a phone, a few hundred KB as JPEG. */
    private const val PAGE_WIDTH = 1240

    /** Renders up to [max] pages into the files [page] names; returns the document's page count. */
    fun render(context: Context, pdf: File, max: Int, page: (Int) -> File): Int {
        android.os.ParcelFileDescriptor.open(pdf, android.os.ParcelFileDescriptor.MODE_READ_ONLY).use { fd ->
            android.graphics.pdf.PdfRenderer(fd).use { renderer ->
                val count = renderer.pageCount
                for (i in 0 until minOf(count, max)) {
                    renderer.openPage(i).use { p ->
                        val w = PAGE_WIDTH
                        val h = (w.toLong() * p.height / maxOf(1, p.width)).toInt().coerceIn(1, w * 4)
                        val bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                        bitmap.eraseColor(android.graphics.Color.WHITE)
                        p.render(bitmap, null, null, android.graphics.pdf.PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                        page(i + 1).outputStream().use { bitmap.compress(Bitmap.CompressFormat.JPEG, 90, it) }
                        bitmap.recycle()
                    }
                }
                return count
            }
        }
    }
}
