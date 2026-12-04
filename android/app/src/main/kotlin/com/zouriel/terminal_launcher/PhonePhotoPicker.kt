package com.zouriel.terminal_launcher

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.net.Uri
import android.os.Bundle
import android.util.Log
import androidx.exifinterface.media.ExifInterface
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.ComponentActivity
import com.zouriel.asl.phone.PhoneCommandHandler
import com.zouriel.asl.phone.PhoneReply
import com.zouriel.asl.phone.phoneFail
import java.io.File
import java.util.UUID
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException

/** Android-free grammar for the system photo picker command. */
object PhonePhotoPickerText {
    const val USAGE = "usage: phone pick-photo"
    fun parse(args: List<String>) { if (args.size != 1) phoneFail(USAGE) }
}

/** A deliberately invisible host for Android's Photo Picker. */
class PhonePhotoPickerActivity : ComponentActivity() {
    private val picker = registerForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        try {
            if (uri == null) finishPick(null) else finishPick(copyToCache(uri))
        } catch (error: Exception) {
            Log.e(TAG, "Photo picker result failed", error)
            finishPick(null)
        }
    }

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        try {
            picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
        } catch (error: Exception) {
            Log.e(TAG, "Photo picker launch failed", error)
            finishPick(null)
        }
    }

    private fun copyToCache(uri: Uri): String? = try {
        val rootfs = File(intent.getStringExtra(EXTRA_ROOTFS) ?: return null)
        val folder = File(rootfs, "root/.cache/phone-gallery").apply { mkdirs() }
        val name = "picked-${UUID.randomUUID()}.jpg"
        val bitmap = contentResolver.openInputStream(uri)?.use(BitmapFactory::decodeStream) ?: return null
        val degrees = contentResolver.openInputStream(uri)?.use { ExifInterface(it).rotationDegrees } ?: 0
        val oriented = if (degrees == 0) bitmap else Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, Matrix().apply { postRotate(degrees.toFloat()) }, true)
        val longest = maxOf(oriented.width, oriented.height)
        val scaled = if (longest > 1024) Bitmap.createScaledBitmap(oriented, (oriented.width * 1024.0 / longest).toInt(), (oriented.height * 1024.0 / longest).toInt(), true) else oriented
        try { File(folder, name).outputStream().use { scaled.compress(Bitmap.CompressFormat.JPEG, 85, it) } }
        finally { if (scaled !== oriented) scaled.recycle(); if (oriented !== bitmap) oriented.recycle(); bitmap.recycle() }
        "/root/.cache/phone-gallery/$name"
    } catch (error: Throwable) {
        Log.e(TAG, "Photo picker result could not be copied", error)
        null
    }

    private fun finishPick(path: String?) { complete(path); finish() }
    override fun onDestroy() { super.onDestroy(); if (isFinishing) complete(null) }

    companion object {
        private const val TAG = "TerminalLauncher"
        private const val EXTRA_ROOTFS = "rootfs"
        private var pending: CompletableFuture<String?>? = null

        @Synchronized fun launch(context: Context, rootfs: File): CompletableFuture<String?>? {
            if (pending != null) return null
            return CompletableFuture<String?>().also { future ->
                pending = future
                try {
                    context.startActivity(Intent(context, PhonePhotoPickerActivity::class.java)
                        .putExtra(EXTRA_ROOTFS, rootfs.path).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                } catch (_: Throwable) { pending = null; future.complete(null) }
            }
        }

        @Synchronized private fun complete(path: String?) {
            pending?.complete(path); pending = null
        }
    }
}

class PhonePhotoPickerCommands(private val context: Context, private val rootfs: File) : PhoneCommandHandler {
    override val names = setOf("pick-photo")
    override fun handle(args: List<String>): PhoneReply {
        PhonePhotoPickerText.parse(args)
        val picked = PhonePhotoPickerActivity.launch(context, rootfs) ?: phoneFail("another photo picker is open")
        val path = try { picked.get(10, TimeUnit.MINUTES) } catch (_: TimeoutException) { null }
        return path?.let { PhoneReply(it, mapOf("path" to it)) } ?: PhoneReply.exit(3, "dismissed")
    }
}
