package com.zouriel.terminal_launcher

import android.Manifest
import android.annotation.SuppressLint
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Typeface
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.text.InputType
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import android.util.Log
import android.util.TypedValue
import android.view.GestureDetector
import android.view.Gravity
import android.view.MotionEvent
import android.view.ScaleGestureDetector
import android.view.View
import android.view.ViewConfiguration
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.ProgressBar
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.core.Camera
import androidx.camera.core.CameraSelector
import androidx.camera.core.FocusMeteringAction
import androidx.camera.core.ImageCapture
import androidx.camera.core.ImageCaptureException
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.resolutionselector.AspectRatioStrategy
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import java.io.ByteArrayOutputStream
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** A photo taken for the agent: where it is in Linux and in the gallery, and the caption burned into it. */
data class CameraShot(val linuxPath: String, val galleryUri: String?, val caption: String) {
    fun toMap(): Map<String, Any?> = mapOf("path" to linuxPath, "galleryUri" to galleryUri, "caption" to caption)
}

/** The flash toggle's three settings, in the order a tap cycles them. */
enum class FlashSetting {
    OFF, ON, AUTO;

    fun next(): FlashSetting = entries[(ordinal + 1) % entries.size]
}

/** Geometry for the camera's caption bar, kept free of Android so it is unit tested. */
object CaptionBurn {
    /** Photos are kept at most this long on their longest side. */
    const val MAX_SIDE = 2560

    /** The bar's fill: black at 50%, as Snapchat's caption. */
    const val BAR_COLOR = 0x80000000.toInt()

    /**
     * The caption bar on the photo itself. The photo ([imageW] × [imageH]) is
     * shown centre-cropped (filling) in a [viewW] × [viewH] view, where the
     * bar's top is [barTop], it is [barH] tall and its text [textSize]; the
     * same bar in the photo's pixels, its text as wide as the part of the
     * photo that was on screen ([Bar.textWidth]) so the burned caption wraps
     * as it did on screen. The bar stays wholly on the photo.
     */
    fun bar(imageW: Int, imageH: Int, viewW: Int, viewH: Int, barTop: Float, barH: Float, textSize: Float): Bar {
        val scale = scale(imageW, imageH, viewW, viewH)
        val offsetY = (viewH - imageH * scale) / 2f
        val h = (barH / scale).coerceAtMost(imageH.toFloat())
        val top = ((barTop - offsetY) / scale).coerceIn(0f, max(0f, imageH - h))
        return Bar(top, h, textSize / scale, min(imageW.toFloat(), viewW / scale))
    }

    /** View pixels per photo pixel when the photo fills the view (centre crop). */
    fun scale(imageW: Int, imageH: Int, viewW: Int, viewH: Int): Float =
        max(viewW.toFloat() / max(1, imageW), viewH.toFloat() / max(1, imageH))

    /** A dragged bar stays on screen. */
    fun clampTop(top: Float, barH: Float, viewH: Float): Float = top.coerceIn(0f, max(0f, viewH - barH))

    /** While typing, the bar sits just above the keyboard (or where it is, when that is higher). */
    fun editingTop(top: Float, barH: Float, viewH: Float, imeH: Float, gap: Float): Float =
        if (imeH <= 0f) top else min(top, viewH - imeH - barH - gap).coerceAtLeast(0f)

    /** The size to keep a [w] × [h] photo at: its longest side at most [maxSide]. */
    fun fit(w: Int, h: Int, maxSide: Int = MAX_SIDE): Pair<Int, Int> {
        val longest = max(w, h)
        if (longest <= maxSide) return w to h
        val k = maxSide.toDouble() / longest
        return max(1, (w * k).roundToInt()) to max(1, (h * k).roundToInt())
    }

    fun fileName(date: Date): String = "photo-${SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(date)}.jpg"

    /** Where the agent finds it in Linux (the rootfs's home). */
    fun linuxPath(name: String): String = "/root/images/$name"

    data class Bar(val top: Float, val height: Float, val textSize: Float, val textWidth: Float)
}

/** Pinch zoom: the next zoom ratio, kept within what the camera can do. */
object CameraZoom {
    fun next(current: Float, factor: Float, min: Float, max: Float): Float =
        (current * factor).coerceIn(min, max(min, max))
}

/**
 * Opens [CameraTaskActivity] and hands back what it took (null: closed
 * without sending). One camera at a time; a new one ends the last's wait.
 */
object CameraTask {
    private const val TAG = "CameraTask"
    const val EXTRA_ROOTFS = "rootfs"
    private var pending: CompletableFuture<CameraShot?>? = null

    @Synchronized
    fun launch(context: Context, rootfs: File): CompletableFuture<CameraShot?> {
        pending?.complete(null)
        val future = CompletableFuture<CameraShot?>()
        pending = future
        try {
            // Its own task: from the voice pill it opens over the app in use,
            // and closing it goes back there, not to the launcher.
            context.startActivity(
                Intent(context, CameraTaskActivity::class.java)
                    .putExtra(EXTRA_ROOTFS, rootfs.absolutePath)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP),
            )
        } catch (e: Exception) {
            Log.w(TAG, "camera could not open", e)
            complete(null)
        }
        return future
    }

    @Synchronized
    fun complete(shot: CameraShot?) {
        pending?.complete(shot)
        pending = null
    }
}

/**
 * The full-screen camera for an image task: the live preview edge to edge, a
 * round shutter, pinch to zoom, double tap to flip, and a small flip button
 * and flash toggle in a corner. Then the photo full screen: tap it for a
 * caption bar (drag it up and down), X to retake, send to keep it. Sent, the
 * captioned photo is saved to the gallery (Pictures/Terminal Launcher) and to
 * ~/images in Linux, and handed to [CameraTask]'s caller.
 */
class CameraTaskActivity : ComponentActivity() {
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private lateinit var root: FrameLayout
    private lateinit var preview: PreviewView
    private lateinit var captureLayer: FrameLayout
    private lateinit var reviewLayer: FrameLayout
    private lateinit var photoView: ImageView
    private lateinit var bar: FrameLayout
    private lateinit var caption: EditText
    private lateinit var flashButton: CameraGlyph
    private lateinit var flipButton: CameraGlyph
    private lateinit var shutter: CameraGlyph
    private lateinit var progress: ProgressBar
    private lateinit var flashCurtain: View

    private var provider: ProcessCameraProvider? = null
    private var camera: Camera? = null
    private var capture: ImageCapture? = null
    private var lens = CameraSelector.LENS_FACING_BACK
    private var flash = FlashSetting.OFF
    private var photo: Bitmap? = null
    private var taking = false
    private var sending = false
    private var editing = false
    private var barTop = 0f
    private var imeH = 0
    private var navH = 0
    private var statusH = 0

    private val askCamera = registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) {
            startCamera()
        } else {
            Toast.makeText(this, "The camera needs permission. Run: phone permission request camera", Toast.LENGTH_LONG).show()
            close(null)
        }
    }

    private fun dp(v: Float) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, resources.displayMetrics)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        window.statusBarColor = Color.TRANSPARENT
        window.navigationBarColor = Color.TRANSPARENT
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            window.attributes = window.attributes.apply {
                layoutInDisplayCutoutMode = android.view.WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
            }
        }
        WindowInsetsControllerCompat(window, window.decorView).apply {
            hide(WindowInsetsCompat.Type.systemBars())
            systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        }
        buildUi()
        setContentView(root)
        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                when {
                    sending -> {}
                    editing -> finishEditing()
                    photo != null -> retake()
                    else -> close(null)
                }
            }
        })
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) {
            startCamera()
        } else {
            askCamera.launch(Manifest.permission.CAMERA)
        }
    }

    // The voice pill is hidden while the camera is in front, as over the launcher.
    override fun onStart() {
        super.onStart()
        VoicePill.launcherStarted(this)
    }

    override fun onStop() {
        VoicePill.launcherStopped(this)
        super.onStop()
    }

    override fun onDestroy() {
        VoicePill.launcherDestroyed(this)
        if (isFinishing) CameraTask.complete(null)
        worker.shutdown()
        super.onDestroy()
    }

    @SuppressLint("ClickableViewAccessibility")
    private fun buildUi() {
        root = FrameLayout(this).apply { setBackgroundColor(Color.BLACK) }
        val accent = LauncherPrefs.overlayAccent(this)

        // The camera: preview, shutter, and a flip button and flash toggle in the top right corner.
        captureLayer = FrameLayout(this)
        preview = PreviewView(this).apply {
            scaleType = PreviewView.ScaleType.FILL_CENTER
            implementationMode = PreviewView.ImplementationMode.COMPATIBLE
        }
        captureLayer.addView(preview, FrameLayout.LayoutParams(-1, -1))
        shutter = CameraGlyph(this, CameraGlyph.Kind.SHUTTER, accent).apply {
            contentDescription = "Take the photo"
            setOnClickListener { takePhoto() }
        }
        captureLayer.addView(shutter, FrameLayout.LayoutParams(dp(78f).toInt(), dp(78f).toInt(), Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL))
        flipButton = CameraGlyph(this, CameraGlyph.Kind.FLIP, accent).apply {
            contentDescription = "Flip the camera"
            setOnClickListener { flip() }
        }
        flashButton = CameraGlyph(this, CameraGlyph.Kind.FLASH, accent).apply {
            contentDescription = "Flash off"
            setOnClickListener { cycleFlash() }
        }
        captureLayer.addView(flipButton, FrameLayout.LayoutParams(dp(40f).toInt(), dp(40f).toInt(), Gravity.TOP or Gravity.END))
        captureLayer.addView(flashButton, FrameLayout.LayoutParams(dp(40f).toInt(), dp(40f).toInt(), Gravity.TOP or Gravity.END))
        flashCurtain = View(this).apply { setBackgroundColor(Color.WHITE); alpha = 0f }
        captureLayer.addView(flashCurtain, FrameLayout.LayoutParams(-1, -1))
        val zoom = ScaleGestureDetector(this, object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
            override fun onScale(detector: ScaleGestureDetector): Boolean {
                val c = camera ?: return false
                val z = c.cameraInfo.zoomState.value ?: return false
                c.cameraControl.setZoomRatio(CameraZoom.next(z.zoomRatio, detector.scaleFactor, z.minZoomRatio, z.maxZoomRatio))
                return true
            }
        })
        val taps = GestureDetector(this, object : GestureDetector.SimpleOnGestureListener() {
            override fun onDown(e: MotionEvent): Boolean = true
            override fun onDoubleTap(e: MotionEvent): Boolean {
                flip()
                return true
            }
            override fun onSingleTapConfirmed(e: MotionEvent): Boolean {
                focusAt(e.x, e.y)
                return true
            }
        })
        preview.setOnTouchListener { _, e ->
            zoom.onTouchEvent(e)
            if (!zoom.isInProgress) taps.onTouchEvent(e)
            true
        }

        // The photo: full screen, a caption bar on tap, X to retake, send.
        reviewLayer = FrameLayout(this).apply { visibility = View.GONE }
        photoView = ImageView(this).apply {
            scaleType = ImageView.ScaleType.CENTER_CROP
            contentDescription = "The photo. Tap to add a caption"
        }
        reviewLayer.addView(photoView, FrameLayout.LayoutParams(-1, -1))
        val photoTaps = GestureDetector(this, object : GestureDetector.SimpleOnGestureListener() {
            override fun onDown(e: MotionEvent): Boolean = true
            override fun onSingleTapUp(e: MotionEvent): Boolean {
                photoTapped(e.y)
                return true
            }
        })
        photoView.setOnTouchListener { _, e -> photoTaps.onTouchEvent(e) }
        caption = EditText(this).apply {
            background = null
            setTextColor(Color.WHITE)
            setHintTextColor(0x99ffffff.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 18f)
            gravity = Gravity.CENTER
            // Wraps on screen, but Enter is "done" (no new lines in a caption).
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
            setHorizontallyScrolling(false)
            maxLines = 4
            imeOptions = EditorInfo.IME_ACTION_DONE
            setPadding(dp(16f).toInt(), dp(8f).toInt(), dp(16f).toInt(), dp(8f).toInt())
            isFocusable = false
            isFocusableInTouchMode = false
            contentDescription = "Caption"
            setOnEditorActionListener { _, action, _ ->
                if (action == EditorInfo.IME_ACTION_DONE) {
                    finishEditing()
                    true
                } else {
                    false
                }
            }
        }
        bar = FrameLayout(this).apply {
            setBackgroundColor(CaptionBurn.BAR_COLOR)
            visibility = View.GONE
            addView(caption, FrameLayout.LayoutParams(-1, -2))
        }
        reviewLayer.addView(bar, FrameLayout.LayoutParams(-1, -2, Gravity.TOP))
        val slop = ViewConfiguration.get(this).scaledTouchSlop
        var downY = 0f
        var startTop = 0f
        var dragged = false
        val barTouch = View.OnTouchListener { _, e ->
            if (editing) return@OnTouchListener false
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> { downY = e.rawY; startTop = barTop; dragged = false }
                MotionEvent.ACTION_MOVE -> {
                    val dy = e.rawY - downY
                    if (!dragged && abs(dy) > slop) dragged = true
                    if (dragged) {
                        barTop = CaptionBurn.clampTop(startTop + dy, bar.height.toFloat(), photoView.height.toFloat())
                        placeBar()
                    }
                }
                MotionEvent.ACTION_UP -> if (!dragged) startEditing()
            }
            true
        }
        bar.setOnTouchListener(barTouch)
        caption.setOnTouchListener(barTouch)
        val closeButton = CameraGlyph(this, CameraGlyph.Kind.CLOSE, accent).apply {
            contentDescription = "Retake"
            setOnClickListener { if (!sending) retake() }
        }
        reviewLayer.addView(closeButton, FrameLayout.LayoutParams(dp(44f).toInt(), dp(44f).toInt(), Gravity.TOP or Gravity.START))
        val sendButton = CameraGlyph(this, CameraGlyph.Kind.SEND, accent).apply {
            contentDescription = "Send to the agent"
            setOnClickListener { send() }
        }
        reviewLayer.addView(sendButton, FrameLayout.LayoutParams(dp(60f).toInt(), dp(60f).toInt(), Gravity.BOTTOM or Gravity.END))
        progress = ProgressBar(this).apply { visibility = View.GONE; isIndeterminate = true }
        reviewLayer.addView(progress, FrameLayout.LayoutParams(dp(48f).toInt(), dp(48f).toInt(), Gravity.CENTER))

        root.addView(captureLayer, FrameLayout.LayoutParams(-1, -1))
        root.addView(reviewLayer, FrameLayout.LayoutParams(-1, -1))

        ViewCompat.setOnApplyWindowInsetsListener(root) { _, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            val gestures = insets.getInsetsIgnoringVisibility(WindowInsetsCompat.Type.systemBars())
            statusH = max(bars.top, gestures.top)
            navH = max(bars.bottom, gestures.bottom)
            imeH = insets.getInsets(WindowInsetsCompat.Type.ime()).bottom
            placeControls(shutter, flipButton, flashButton, closeButton, sendButton)
            placeBar()
            insets
        }
    }

    private fun placeControls(vararg views: View) {
        val edge = dp(16f).toInt()
        for (v in views) {
            val lp = v.layoutParams as FrameLayout.LayoutParams
            when (v) {
                shutter -> lp.bottomMargin = navH + dp(36f).toInt()
                flipButton -> { lp.topMargin = statusH + edge; lp.rightMargin = edge }
                flashButton -> { lp.topMargin = statusH + edge + dp(52f).toInt(); lp.rightMargin = edge }
                else -> if (lp.gravity and Gravity.TOP == Gravity.TOP) {
                    lp.topMargin = statusH + edge; lp.leftMargin = edge
                } else {
                    lp.bottomMargin = navH + dp(28f).toInt(); lp.rightMargin = edge + dp(4f).toInt()
                }
            }
            v.layoutParams = lp
        }
    }

    private fun startCamera() {
        val future = ProcessCameraProvider.getInstance(this)
        future.addListener({
            try {
                provider = future.get()
                bind()
            } catch (e: Exception) {
                Log.w(TAG, "camera unavailable", e)
                Toast.makeText(this, "The camera could not open", Toast.LENGTH_LONG).show()
                close(null)
            }
        }, ContextCompat.getMainExecutor(this))
    }

    private fun bind() {
        val p = provider ?: return
        val selector = CameraSelector.Builder().requireLensFacing(lens).build()
        if (!p.hasCamera(selector)) {
            if (lens == CameraSelector.LENS_FACING_FRONT) lens = CameraSelector.LENS_FACING_BACK else lens = CameraSelector.LENS_FACING_FRONT
            if (!p.hasCamera(CameraSelector.Builder().requireLensFacing(lens).build())) {
                Toast.makeText(this, "This phone has no camera", Toast.LENGTH_LONG).show()
                close(null)
                return
            }
        }
        val ratio = ResolutionSelector.Builder()
            .setAspectRatioStrategy(AspectRatioStrategy.RATIO_16_9_FALLBACK_AUTO_STRATEGY)
            .build()
        val previewCase = Preview.Builder().setResolutionSelector(ratio).build().also { it.surfaceProvider = preview.surfaceProvider }
        val captureCase = ImageCapture.Builder()
            .setResolutionSelector(ratio)
            .setCaptureMode(ImageCapture.CAPTURE_MODE_MINIMIZE_LATENCY)
            .setFlashMode(flashMode())
            .build()
        p.unbindAll()
        camera = p.bindToLifecycle(this, CameraSelector.Builder().requireLensFacing(lens).build(), previewCase, captureCase)
        capture = captureCase
        val hasFlash = camera?.cameraInfo?.hasFlashUnit() == true
        flashButton.visibility = if (hasFlash) View.VISIBLE else View.INVISIBLE
        flipButton.visibility = if (p.hasCamera(CameraSelector.DEFAULT_FRONT_CAMERA) && p.hasCamera(CameraSelector.DEFAULT_BACK_CAMERA)) View.VISIBLE else View.INVISIBLE
    }

    private fun flashMode(): Int = when (flash) {
        FlashSetting.OFF -> ImageCapture.FLASH_MODE_OFF
        FlashSetting.ON -> ImageCapture.FLASH_MODE_ON
        FlashSetting.AUTO -> ImageCapture.FLASH_MODE_AUTO
    }

    private fun cycleFlash() {
        flash = flash.next()
        capture?.flashMode = flashMode()
        flashButton.flash = flash
        flashButton.contentDescription = "Flash ${flash.name.lowercase()}"
    }

    private fun flip() {
        if (taking || photo != null || provider == null) return
        lens = if (lens == CameraSelector.LENS_FACING_BACK) CameraSelector.LENS_FACING_FRONT else CameraSelector.LENS_FACING_BACK
        try {
            bind()
        } catch (e: Exception) {
            Log.w(TAG, "flip failed", e)
        }
    }

    private fun focusAt(x: Float, y: Float) {
        val c = camera ?: return
        try {
            val point = preview.meteringPointFactory.createPoint(x, y)
            c.cameraControl.startFocusAndMetering(FocusMeteringAction.Builder(point).build())
        } catch (_: Exception) {
        }
    }

    private fun takePhoto() {
        val c = capture ?: return
        if (taking) return
        taking = true
        shutter.animate().scaleX(0.86f).scaleY(0.86f).setDuration(90).withEndAction {
            shutter.animate().scaleX(1f).scaleY(1f).setDuration(120).start()
        }.start()
        flashCurtain.alpha = 0.7f
        flashCurtain.animate().alpha(0f).setDuration(220).start()
        val front = lens == CameraSelector.LENS_FACING_FRONT
        c.takePicture(worker, object : ImageCapture.OnImageCapturedCallback() {
            override fun onCaptureSuccess(image: ImageProxy) {
                val bitmap = try {
                    upright(image, front)
                } catch (e: Throwable) {
                    Log.w(TAG, "photo could not be read", e)
                    null
                } finally {
                    image.close()
                }
                main.post {
                    taking = false
                    if (bitmap == null) {
                        Toast.makeText(this@CameraTaskActivity, "The photo failed, try again", Toast.LENGTH_SHORT).show()
                    } else {
                        review(bitmap)
                    }
                }
            }

            override fun onError(exception: ImageCaptureException) {
                Log.w(TAG, "capture failed", exception)
                main.post {
                    taking = false
                    Toast.makeText(this@CameraTaskActivity, "The photo failed, try again", Toast.LENGTH_SHORT).show()
                }
            }
        })
    }

    /** The photo upright, at most [CaptionBurn.MAX_SIDE] long, mirrored for the front camera (as the preview showed it). */
    private fun upright(image: ImageProxy, front: Boolean): Bitmap {
        val raw = image.toBitmap()
        val (w, h) = CaptionBurn.fit(raw.width, raw.height)
        val m = Matrix()
        m.postScale(w.toFloat() / raw.width, h.toFloat() / raw.height)
        m.postRotate(image.imageInfo.rotationDegrees.toFloat())
        if (front) m.postScale(-1f, 1f)
        val out = Bitmap.createBitmap(raw, 0, 0, raw.width, raw.height, m, true)
        if (out !== raw) raw.recycle()
        return out
    }

    private fun review(bitmap: Bitmap) {
        photo = bitmap
        photoView.setImageBitmap(bitmap)
        captureLayer.visibility = View.GONE
        reviewLayer.visibility = View.VISIBLE
        caption.setText("")
        bar.visibility = View.GONE
        // The live preview isn't needed behind the photo.
        provider?.unbindAll()
    }

    private fun retake() {
        finishEditing()
        photoView.setImageDrawable(null)
        photo?.recycle()
        photo = null
        reviewLayer.visibility = View.GONE
        captureLayer.visibility = View.VISIBLE
        try {
            bind()
        } catch (e: Exception) {
            Log.w(TAG, "camera could not restart", e)
            close(null)
        }
    }

    private fun photoTapped(y: Float) {
        if (sending) return
        if (editing) {
            finishEditing()
            return
        }
        if (bar.visibility != View.VISIBLE) {
            bar.visibility = View.VISIBLE
            bar.measure(View.MeasureSpec.makeMeasureSpec(photoView.width, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED))
            barTop = CaptionBurn.clampTop(y - bar.measuredHeight / 2f, bar.measuredHeight.toFloat(), photoView.height.toFloat())
        }
        startEditing()
    }

    private fun startEditing() {
        if (sending) return
        editing = true
        caption.isFocusable = true
        caption.isFocusableInTouchMode = true
        caption.requestFocus()
        caption.setSelection(caption.text.length)
        getSystemService(InputMethodManager::class.java)?.showSoftInput(caption, InputMethodManager.SHOW_IMPLICIT)
        placeBar()
    }

    private fun finishEditing() {
        if (!editing) return
        editing = false
        getSystemService(InputMethodManager::class.java)?.hideSoftInputFromWindow(caption.windowToken, 0)
        caption.clearFocus()
        caption.isFocusable = false
        caption.isFocusableInTouchMode = false
        if (caption.text.isNullOrBlank()) bar.visibility = View.GONE
        bar.post { placeBar() }
    }

    private fun placeBar() {
        if (!::bar.isInitialized) return
        val h = bar.height.toFloat()
        val viewH = photoView.height.toFloat()
        barTop = CaptionBurn.clampTop(barTop, h, viewH)
        bar.translationY = if (editing) CaptionBurn.editingTop(barTop, h, viewH, imeH.toFloat(), dp(8f)) else barTop
    }

    private fun send() {
        val shot = photo ?: return
        if (sending) return
        finishEditing()
        sending = true
        progress.visibility = View.VISIBLE
        val text = caption.text?.toString()?.trim().orEmpty()
        val geometry = if (text.isEmpty()) {
            null
        } else {
            CaptionBurn.bar(shot.width, shot.height, photoView.width, photoView.height, barTop, bar.height.toFloat(), caption.textSize)
        }
        val padding = dp(8f)
        val rootfs = intent.getStringExtra(CameraTask.EXTRA_ROOTFS)?.let(::File)
        worker.execute {
            val result = try {
                val burned = burn(shot, text, geometry, padding / CaptionBurn.scale(shot.width, shot.height, photoView.width, photoView.height))
                val jpeg = ByteArrayOutputStream().use { out ->
                    burned.compress(Bitmap.CompressFormat.JPEG, 92, out)
                    out.toByteArray()
                }
                if (burned !== shot) burned.recycle()
                val name = CaptionBurn.fileName(Date())
                val gallery = saveToGallery(jpeg, name)
                val linux = rootfs?.let { saveToLinux(it, jpeg, name) }
                if (linux == null && gallery == null) null else CameraShot(linux ?: gallery.toString(), gallery?.toString(), text)
            } catch (e: Throwable) {
                Log.w(TAG, "photo could not be saved", e)
                null
            }
            main.post {
                sending = false
                progress.visibility = View.GONE
                if (result == null) {
                    Toast.makeText(this, "The photo could not be saved", Toast.LENGTH_LONG).show()
                } else {
                    close(result)
                }
            }
        }
    }

    /** The caption burned in: the translucent bar across the photo and the text centred on it. */
    private fun burn(source: Bitmap, text: String, bar: CaptionBurn.Bar?, padding: Float): Bitmap {
        if (bar == null || text.isEmpty()) return source
        val out = source.copy(Bitmap.Config.ARGB_8888, true)
        val canvas = Canvas(out)
        val paint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            textSize = bar.textSize
            typeface = Typeface.DEFAULT
        }
        val width = max(1, (bar.textWidth - padding * 4).roundToInt())
        val layout = StaticLayout.Builder.obtain(text, 0, text.length, paint, width)
            .setAlignment(Layout.Alignment.ALIGN_NORMAL)
            .build()
        val h = max(bar.height, layout.height + padding * 2)
        val top = bar.top.coerceIn(0f, max(0f, out.height - h))
        canvas.drawRect(0f, top, out.width.toFloat(), top + h, Paint().apply { color = CaptionBurn.BAR_COLOR })
        canvas.save()
        canvas.translate(0f, top + (h - layout.height) / 2f)
        for (i in 0 until layout.lineCount) {
            val start = layout.getLineStart(i)
            val end = layout.getLineEnd(i)
            val line = text.substring(start, end).trimEnd()
            val x = (out.width - paint.measureText(line)) / 2f
            canvas.drawText(line, x, layout.getLineBaseline(i).toFloat(), paint)
        }
        canvas.restore()
        return out
    }

    private fun saveToGallery(jpeg: ByteArray, name: String): Uri? = try {
        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, name)
            put(MediaStore.Images.Media.MIME_TYPE, "image/jpeg")
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                put(MediaStore.Images.Media.RELATIVE_PATH, "Pictures/Terminal Launcher")
                put(MediaStore.Images.Media.IS_PENDING, 1)
            }
        }
        val uri = contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
        if (uri != null) {
            contentResolver.openOutputStream(uri)?.use { it.write(jpeg) }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                contentResolver.update(uri, ContentValues().apply { put(MediaStore.Images.Media.IS_PENDING, 0) }, null, null)
            }
        }
        uri
    } catch (e: Exception) {
        Log.w(TAG, "not saved to the gallery", e)
        null
    }

    private fun saveToLinux(rootfs: File, jpeg: ByteArray, name: String): String? = try {
        val dir = File(rootfs, "root/images").apply { mkdirs() }
        File(dir, name).writeBytes(jpeg)
        CaptionBurn.linuxPath(name)
    } catch (e: Exception) {
        Log.w(TAG, "not saved to Linux", e)
        null
    }

    private fun close(shot: CameraShot?) {
        CameraTask.complete(shot)
        finish()
    }

    companion object {
        private const val TAG = "CameraTask"
    }
}

/** The camera's few controls, drawn: shutter ring, flip, flash (off/on/auto), close and send. */
@SuppressLint("ViewConstructor")
class CameraGlyph(context: Context, private val kind: Kind, private val accent: Int) : View(context) {
    enum class Kind { SHUTTER, FLIP, FLASH, CLOSE, SEND }

    var flash = FlashSetting.OFF
        set(value) {
            field = value
            invalidate()
        }

    private val d = context.resources.displayMetrics.density
    private val stroke = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
        color = Color.WHITE
        strokeWidth = 2f * d
    }
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
    private val text = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        textAlign = Paint.Align.CENTER
        typeface = Typeface.DEFAULT_BOLD
        textSize = 9f * d
    }
    private val path = Path()
    private val oval = RectF()

    init {
        isClickable = true
        isFocusable = true
    }

    override fun onDraw(canvas: Canvas) {
        val cx = width / 2f
        val cy = height / 2f
        val r = min(width, height) / 2f
        when (kind) {
            Kind.SHUTTER -> {
                stroke.strokeWidth = 5f * d
                canvas.drawCircle(cx, cy, r - 3f * d, stroke)
                fill.color = 0x33ffffff
                canvas.drawCircle(cx, cy, r - 9f * d, fill)
            }
            Kind.FLIP, Kind.FLASH, Kind.CLOSE -> {
                fill.color = 0x55000000
                canvas.drawCircle(cx, cy, r, fill)
                stroke.strokeWidth = 1.8f * d
                when (kind) {
                    Kind.FLIP -> drawFlip(canvas, cx, cy)
                    Kind.FLASH -> drawFlash(canvas, cx, cy)
                    else -> {
                        val k = 7f * d
                        canvas.drawLine(cx - k, cy - k, cx + k, cy + k, stroke)
                        canvas.drawLine(cx + k, cy - k, cx - k, cy + k, stroke)
                    }
                }
            }
            Kind.SEND -> {
                fill.color = accent
                canvas.drawCircle(cx, cy, r, fill)
                stroke.strokeWidth = 2.6f * d
                stroke.color = if (luminance(accent) > 0.55) 0xff141414.toInt() else Color.WHITE
                val k = 9f * d
                canvas.drawLine(cx - k, cy, cx + k, cy, stroke)
                canvas.drawLine(cx + k * 0.2f, cy - k * 0.8f, cx + k, cy, stroke)
                canvas.drawLine(cx + k * 0.2f, cy + k * 0.8f, cx + k, cy, stroke)
                stroke.color = Color.WHITE
            }
        }
    }

    /** Two arrows chasing round a circle. */
    private fun drawFlip(canvas: Canvas, cx: Float, cy: Float) {
        val k = 7f * d
        oval.set(cx - k, cy - k, cx + k, cy + k)
        canvas.drawArc(oval, 200f, 130f, false, stroke)
        canvas.drawArc(oval, 20f, 130f, false, stroke)
        val a = 3f * d
        // Arrow heads at the arcs' ends.
        canvas.drawLine(cx + k * 0.64f, cy - k * 0.77f, cx + k * 0.64f + a, cy - k * 0.77f + a * 0.2f, stroke)
        canvas.drawLine(cx + k * 0.64f, cy - k * 0.77f, cx + k * 0.64f - a * 0.2f, cy - k * 0.77f + a, stroke)
        canvas.drawLine(cx - k * 0.64f, cy + k * 0.77f, cx - k * 0.64f - a, cy + k * 0.77f - a * 0.2f, stroke)
        canvas.drawLine(cx - k * 0.64f, cy + k * 0.77f, cx - k * 0.64f + a * 0.2f, cy + k * 0.77f - a, stroke)
    }

    /** A lightning bolt; struck through when off, with an A when auto. */
    private fun drawFlash(canvas: Canvas, cx: Float, cy: Float) {
        val k = d
        path.rewind()
        path.moveTo(cx + 1.5f * k, cy - 8f * k)
        path.lineTo(cx - 4f * k, cy + 1f * k)
        path.lineTo(cx, cy + 1f * k)
        path.lineTo(cx - 1.5f * k, cy + 8f * k)
        path.lineTo(cx + 4f * k, cy - 1f * k)
        path.lineTo(cx, cy - 1f * k)
        path.close()
        if (flash == FlashSetting.ON) {
            fill.color = Color.WHITE
            canvas.drawPath(path, fill)
        } else {
            canvas.drawPath(path, stroke)
        }
        if (flash == FlashSetting.OFF) canvas.drawLine(cx - 7f * k, cy - 7f * k, cx + 7f * k, cy + 7f * k, stroke)
        if (flash == FlashSetting.AUTO) canvas.drawText("A", cx + 8f * k, cy + 9f * k, text)
    }

    private fun luminance(c: Int): Double =
        (0.2126 * Color.red(c) + 0.7152 * Color.green(c) + 0.0722 * Color.blue(c)) / 255.0
}
