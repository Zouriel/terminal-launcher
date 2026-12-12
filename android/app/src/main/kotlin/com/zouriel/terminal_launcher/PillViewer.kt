package com.zouriel.terminal_launcher

import android.annotation.SuppressLint
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.text.TextUtils
import android.util.Log
import android.util.TypedValue
import android.view.Choreographer
import android.view.GestureDetector
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.ScaleGestureDetector
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import java.io.File
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

// `phone show` over other apps: a card that springs out of the voice pill
// (or where the pill would be, when voice is off) and back into it.

/** The viewer card's place: its window, the card in it, and where it grows from. */
data class ViewerLayout(
    val window: PillRect,
    /** The card, in window coordinates. */
    val card: PillBox,
    /** The pill's centre in card coordinates: the card scales about it. */
    val pivotX: Float,
    val pivotY: Float,
    /** The card's scale when closed: the pill's size over the card's. */
    val startScaleX: Float,
    val startScaleY: Float,
)

/** The viewer's geometry and zoom maths, free of Android views so they are unit tested. */
object PillViewerLayout {
    /** At most this much of the screen's height. */
    const val MAX_HEIGHT_FRACTION = 0.7f

    /**
     * The card for a pill at [anchor] ([PillLayout.defaultPill] when voice is
     * off): [wanted] tall (kept between a small minimum and 70% of the
     * screen), up to 420dp wide and 8dp from the screen's sides, centred on
     * the pill. It grows down from the pill's top, or up from its bottom when
     * there's no room below. The window leaves room round the card for the
     * spring's overshoot (BlobSpring overshoots about 4%).
     */
    fun layout(anchor: PillRect, s: PillSizes, screenW: Int, screenH: Int, wanted: Int): ViewerLayout {
        val edge = s.dp(8f).roundToInt()
        val w = min(s.dp(420f).roundToInt(), max(1, screenW - 2 * edge))
        val maxH = max(1, (screenH * MAX_HEIGHT_FRACTION).toInt())
        val h = wanted.coerceIn(min(s.dp(96f).roundToInt(), maxH), maxH)
        val centre = anchor.x + anchor.w / 2
        val x = (centre - w / 2).coerceIn(min(edge, max(0, screenW - w)), max(0, screenW - w - edge))
        val y = if (anchor.y + h <= screenH) anchor.y else max(0, anchor.bottom - h)
        val sx = ceil(w * SLACK).toInt()
        val sy = ceil(h * SLACK).toInt()
        val wl = max(0, x - sx)
        val wt = max(0, y - sy)
        val wr = min(screenW, x + w + sx)
        val wb = min(screenH, y + h + sy)
        val cardL = (x - wl).toFloat()
        val cardT = (y - wt).toFloat()
        val pivotX = (anchor.x + anchor.w / 2f - x).coerceIn(0f, w.toFloat())
        val pivotY = (anchor.y + anchor.h / 2f - y).coerceIn(0f, h.toFloat())
        return ViewerLayout(
            PillRect(wl, wt, wr - wl, wb - wt),
            PillBox(cardL, cardT, cardL + w, cardT + h),
            pivotX,
            pivotY,
            (anchor.w.toFloat() / w).coerceIn(0.01f, 1f),
            (anchor.h.toFloat() / h).coerceIn(0.01f, 1f),
        )
    }

    /** The card's scale at spring [progress] (past 1 while it overshoots). */
    fun scale(start: Float, progress: Double): Float = (start + (1 - start) * progress).toFloat()

    private const val SLACK = 0.05
}

/** A picture's zoom and pan: zoom 1 fits it whole, up to [MAX]; it can't be pushed off the view. */
class ZoomState(private var viewW: Float, private var viewH: Float, private val imageW: Float, private val imageH: Float) {
    var zoom = 1f
        private set
    var tx = 0f
        private set
    var ty = 0f
        private set

    init {
        clampPan()
    }

    val fit: Float get() = if (imageW <= 0 || imageH <= 0) 1f else min(viewW / imageW, viewH / imageH)

    /** The image's scale on screen. */
    val scale: Float get() = fit * zoom

    fun resize(w: Float, h: Float) {
        viewW = w
        viewH = h
        clampPan()
    }

    /** Pinch by [factor] about ([fx], [fy]) in the view. */
    fun zoomBy(factor: Float, fx: Float, fy: Float) {
        val next = (zoom * factor).coerceIn(1f, MAX)
        val f = next / zoom
        tx = fx - (fx - tx) * f
        ty = fy - (fy - ty) * f
        zoom = next
        clampPan()
    }

    fun panBy(dx: Float, dy: Float) {
        tx += dx
        ty += dy
        clampPan()
    }

    /** Double tap: in to [DOUBLE_TAP] about the tap, or back out to fit. */
    fun toggle(fx: Float, fy: Float) = if (zoom > 1.01f) zoomBy(1f / zoom, fx, fy) else zoomBy(DOUBLE_TAP, fx, fy)

    /** Smaller than the view: centred. Bigger: its edges can't come inside the view. */
    private fun clampPan() {
        val dw = imageW * scale
        val dh = imageH * scale
        tx = if (dw <= viewW) (viewW - dw) / 2 else tx.coerceIn(viewW - dw, 0f)
        ty = if (dh <= viewH) (viewH - dh) / 2 else ty.coerceIn(viewH - dh, 0f)
    }

    companion object {
        const val MAX = 5f
        const val DOUBLE_TAP = 2.5f
    }
}

/** How far to shrink a picture when decoding it for the viewer; pure, so it is unit tested. */
object ViewerDecode {
    /** The decoded picture's largest size in memory (ARGB_8888, 4 bytes a pixel): well under the canvas's 100 MB limit. */
    const val MAX_BYTES = 48L * 1024 * 1024

    /**
     * The smallest power-of-two inSampleSize that keeps a [w] x [h] picture at
     * most twice [maxSide] on its longer side (sharp when zoomed a little)
     * and its decoded pixels under [maxBytes]. Sizes round up, as the decoder
     * may.
     */
    fun sampleSize(w: Int, h: Int, maxSide: Int, maxBytes: Long = MAX_BYTES): Int {
        if (w <= 0 || h <= 0) return 1
        val limit = max(1, maxSide) * 2L
        var sample = 1
        while (sample < (1 shl 30)) {
            val sw = (w + sample - 1L) / sample
            val sh = (h + sample - 1L) / sample
            if (max(sw, sh) <= limit && sw * sh * 4 <= maxBytes) break
            sample *= 2
        }
        return sample
    }

    /** Whether a bitmap of [bytes] may be drawn (anything bigger is skipped rather than crashing the canvas). */
    fun drawable(bytes: Long): Boolean = bytes in 1..MAX_BYTES
}

/**
 * When the over-app card takes keys. It doesn't by default, so the app under
 * it keeps its keyboard and keys; a press in a text card's text makes it
 * focusable (selection, copy, Back) until [IDLE_MS] after the last touch in it.
 */
object ViewerFocus {
    const val IDLE_MS = 10_000L

    private const val BASE = WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH

    /** The window's flags; touches outside it always reach the app below. */
    fun flags(focusable: Boolean): Int = if (focusable) BASE else BASE or WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE

    /** Whether a press takes keys: only one in a text card's text. */
    fun takesFocus(hasText: Boolean, inText: Boolean): Boolean = hasText && inText
}

/** Shows and closes the one over-app viewer. Main thread only. */
object PillViewer {
    private const val TAG = "PillViewer"
    private var current: PillViewerWindow? = null

    val showing: Boolean get() = current != null

    /**
     * Decodes an image near screen size, off the main thread (called on a
     * bridge thread), then opens the card. Null bitmap: text.
     */
    fun prepare(context: Context, content: ShowContent): Bitmap? {
        val file = content.image ?: return null
        val dm = context.resources.displayMetrics
        return decode(file, max(dm.widthPixels, dm.heightPixels))
    }

    fun show(context: Context, content: ShowContent, bitmap: Bitmap?) {
        check(Looper.myLooper() == Looper.getMainLooper())
        current?.dismissNow()
        val app = context.applicationContext
        val window = PillViewerWindow(app, content, bitmap) { closed -> if (current === closed) current = null }
        if (window.add()) current = window else bitmap?.recycle()
    }

    fun close() {
        current?.close()
    }

    /** At most twice [maxSide] on its longer side and [ViewerDecode.MAX_BYTES] in memory. */
    private fun decode(file: File, maxSide: Int): Bitmap? = try {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
            null
        } else {
            val sample = ViewerDecode.sampleSize(bounds.outWidth, bounds.outHeight, maxSide)
            val bitmap = BitmapFactory.decodeFile(file.path, BitmapFactory.Options().apply { inSampleSize = sample })
            // The decoder may round differently from the estimate: never hand over one the canvas refuses.
            if (bitmap != null && !ViewerDecode.drawable(bitmap.byteCount.toLong())) {
                bitmap.recycle()
                null
            } else {
                bitmap
            }
        }
    } catch (e: Throwable) {
        Log.w(TAG, "couldn't decode the image", e)
        null
    }
}

/** One viewer card over the app in front (`TYPE_APPLICATION_OVERLAY`, as the voice pill). */
@SuppressLint("ViewConstructor")
private class PillViewerWindow(
    private val context: Context,
    private val content: ShowContent,
    private var bitmap: Bitmap?,
    private val onGone: (PillViewerWindow) -> Unit,
) {
    private val wm = context.getSystemService(WindowManager::class.java)
    private val density = context.resources.displayMetrics.density
    private val sizes = PillSizes.of(density)
    private val colours = VoicePillState.from(emptyMap<String, Any>())
    private val accent = LauncherPrefs.overlayAccent(context)
    private val motion = BlobMotion()
    private val main = Handler(Looper.getMainLooper())
    private var added = false
    private var gone = false
    private lateinit var layout: ViewerLayout
    private var textArea: View? = null
    private val hit = android.graphics.Rect()
    private val unfocus = Runnable { setFocusable(false) }

    private fun dp(v: Float) = (v * density).roundToInt()

    private val root = object : FrameLayout(context) {
        override fun dispatchTouchEvent(e: MotionEvent): Boolean {
            // A touch anywhere but the card closes it (and still reaches the app there).
            if (e.actionMasked == MotionEvent.ACTION_OUTSIDE) {
                close()
                return true
            }
            if (e.actionMasked == MotionEvent.ACTION_DOWN && !layout.card.contains(e.x, e.y)) {
                close()
                return true
            }
            if (e.actionMasked == MotionEvent.ACTION_DOWN) {
                val inText = textArea?.let { it.getGlobalVisibleRect(hit) && hit.contains(e.x.toInt(), e.y.toInt()) } ?: false
                if (ViewerFocus.takesFocus(content.text != null, inText)) setFocusable(true)
            }
            if (params.flags == ViewerFocus.flags(true)) {
                // Still using it: keys stay here a while longer.
                main.removeCallbacks(unfocus)
                main.postDelayed(unfocus, ViewerFocus.IDLE_MS)
            }
            return super.dispatchTouchEvent(e)
        }

        override fun dispatchKeyEvent(event: KeyEvent): Boolean {
            if (event.keyCode == KeyEvent.KEYCODE_BACK) {
                if (event.action == KeyEvent.ACTION_UP) close()
                return true
            }
            return super.dispatchKeyEvent(event)
        }
    }.apply {
        clipChildren = false
        clipToPadding = false
    }

    private val body = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        background = GradientDrawable().apply {
            setColor(colours.surface)
            cornerRadius = sizes.radius.toFloat()
            setStroke(max(1, dp(1f)), (colours.subtle and 0x00ffffff) or 0x33000000)
        }
        clipToOutline = true
    }

    private val inner = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }

    private val params = WindowManager.LayoutParams(
        1,
        1,
        WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
        // Not focusable until the text is touched (ViewerFocus): the app below keeps its keys.
        ViewerFocus.flags(false),
        PixelFormat.TRANSLUCENT,
    ).apply {
        gravity = Gravity.TOP or Gravity.START
        title = "Viewer"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            fitInsetsTypes = WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout()
        }
    }

    private val frame = Choreographer.FrameCallback { onFrame() }

    init {
        buildContent()
        body.addView(inner, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        root.addView(body)
    }

    private fun buildContent() {
        val header = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(14f), dp(10f), dp(8f), dp(6f))
        }
        header.addView(
            TextView(context).apply {
                text = content.title.ifBlank { if (content.kind == ShowKind.IMAGE) "image" else "text" }
                typeface = Typeface.create(Typeface.MONOSPACE, Typeface.BOLD)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
                setTextColor(colours.subtle)
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
            },
            LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f),
        )
        val text = content.text
        if (text != null) {
            header.addView(
                TextView(context).apply {
                    this.text = "copy"
                    typeface = Typeface.MONOSPACE
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
                    setTextColor(accent)
                    setPadding(dp(10f), dp(6f), dp(10f), dp(6f))
                    setOnClickListener {
                        context.getSystemService(ClipboardManager::class.java)?.setPrimaryClip(ClipData.newPlainText("shown text", text))
                        this.text = "copied"
                    }
                },
            )
        }
        inner.addView(header)
        val bmp = bitmap
        val view: View = if (text != null) {
            ScrollView(context).also { textArea = it }.apply {
                isVerticalScrollBarEnabled = true
                addView(
                    TextView(context).apply {
                        this.text = text
                        typeface = Typeface.MONOSPACE
                        setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
                        setTextColor(colours.text)
                        setTextIsSelectable(true)
                        setPadding(dp(14f), 0, dp(14f), dp(12f))
                    },
                )
            }
        } else if (bmp != null) {
            ZoomImageView(context, bmp)
        } else {
            TextView(context).apply {
                this.text = "couldn't open the image"
                setTextColor(colours.subtle)
                setPadding(dp(14f), dp(8f), dp(14f), dp(12f))
            }
        }
        inner.addView(view, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
    }

    /** The overlay area (screen less the system bars), as the pill measures it. */
    private fun screen(): Pair<Int, Int> {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val m = wm.currentWindowMetrics
            val i = m.windowInsets.getInsetsIgnoringVisibility(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
            return (m.bounds.width() - i.left - i.right) to (m.bounds.height() - i.top - i.bottom)
        }
        val dm = context.resources.displayMetrics
        return dm.widthPixels to dm.heightPixels
    }

    fun add(): Boolean {
        val (sw, sh) = screen()
        val anchor = VoicePill.anchor() ?: PillLayout.defaultPill(sizes, sw, sh).let { (x, y) -> PillRect(x, y, sizes.pillW, sizes.pillH) }
        val maxW = min(dp(420f), max(1, sw - dp(16f)))
        val wanted = if (content.kind == ShowKind.IMAGE) Int.MAX_VALUE else {
            inner.measure(
                View.MeasureSpec.makeMeasureSpec(maxW, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED),
            )
            // The ScrollView in it measures unbounded: header plus all the text.
            inner.measuredHeight + dp(4f)
        }
        layout = PillViewerLayout.layout(anchor, sizes, sw, sh, wanted)
        val c = layout.card
        body.layoutParams = FrameLayout.LayoutParams((c.right - c.left).roundToInt(), (c.bottom - c.top).roundToInt()).apply {
            leftMargin = c.left.roundToInt()
            topMargin = c.top.roundToInt()
        }
        body.pivotX = layout.pivotX
        body.pivotY = layout.pivotY
        params.x = layout.window.x
        params.y = layout.window.y
        params.width = layout.window.w
        params.height = layout.window.h
        apply(0.0)
        return try {
            wm.addView(root, params)
            added = true
            motion.to(1.0, now())
            Choreographer.getInstance().postFrameCallback(frame)
            true
        } catch (e: Exception) {
            Log.w("PillViewer", "overlay refused", e)
            false
        }
    }

    /** Takes keys ([focusable]) or hands them back to the app below. */
    private fun setFocusable(focusable: Boolean) {
        val next = ViewerFocus.flags(focusable)
        if (!added || gone || params.flags == next) return
        params.flags = next
        try {
            wm.updateViewLayout(root, params)
        } catch (e: Exception) {
            Log.w("PillViewer", "couldn't change focus", e)
        }
    }

    /** Springs back into the pill, then goes. */
    fun close() {
        if (gone || !added) return
        main.removeCallbacks(unfocus)
        setFocusable(false)
        motion.to(0.0, now())
        Choreographer.getInstance().removeFrameCallback(frame)
        Choreographer.getInstance().postFrameCallback(frame)
    }

    /** Straight away (another show replaces it). */
    fun dismissNow() {
        if (gone) return
        gone = true
        Choreographer.getInstance().removeFrameCallback(frame)
        main.removeCallbacksAndMessages(null)
        if (added) {
            added = false
            try {
                wm.removeViewImmediate(root)
            } catch (_: Exception) {
            }
        }
        (inner.getChildAt(1) as? ZoomImageView)?.release()
        bitmap?.recycle()
        bitmap = null
        onGone(this)
    }

    private fun now() = System.nanoTime() / 1_000_000

    private fun onFrame() {
        if (gone) return
        val moving = motion.frame(now())
        apply(motion.progress)
        if (moving) {
            Choreographer.getInstance().postFrameCallback(frame)
        } else if (motion.closed) {
            dismissNow()
        }
    }

    /** Transforms and alpha only: no relayout while it moves. */
    private fun apply(progress: Double) {
        body.scaleX = PillViewerLayout.scale(layout.startScaleX, progress)
        body.scaleY = PillViewerLayout.scale(layout.startScaleY, progress)
        inner.alpha = PillLayout.contentAlpha(progress)
    }
}

/** A picture that pinches to zoom (up to 5x), pans, and double-taps in and out. */
@SuppressLint("ViewConstructor")
private class ZoomImageView(context: Context, private var bitmap: Bitmap?) : View(context) {
    private val paint = Paint(Paint.FILTER_BITMAP_FLAG)
    private val matrix = Matrix()
    private var zoom: ZoomState? = null

    private val scaler = ScaleGestureDetector(context, object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
        override fun onScale(d: ScaleGestureDetector): Boolean {
            zoom?.zoomBy(d.scaleFactor, d.focusX, d.focusY)
            invalidate()
            return true
        }
    })

    private val gestures = GestureDetector(context, object : GestureDetector.SimpleOnGestureListener() {
        override fun onDown(e: MotionEvent) = true

        override fun onScroll(e1: MotionEvent?, e2: MotionEvent, dx: Float, dy: Float): Boolean {
            zoom?.panBy(-dx, -dy)
            invalidate()
            return true
        }

        override fun onDoubleTap(e: MotionEvent): Boolean {
            zoom?.toggle(e.x, e.y)
            invalidate()
            return true
        }
    })

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        val b = bitmap ?: return
        val z = zoom
        if (z == null) zoom = ZoomState(w.toFloat(), h.toFloat(), b.width.toFloat(), b.height.toFloat()) else z.resize(w.toFloat(), h.toFloat())
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(e: MotionEvent): Boolean {
        // Zoomed in, the picture keeps the finger; at fit nothing scrolls under it anyway.
        parent?.requestDisallowInterceptTouchEvent(true)
        scaler.onTouchEvent(e)
        if (!scaler.isInProgress) gestures.onTouchEvent(e)
        return true
    }

    override fun onDraw(canvas: Canvas) {
        val b = bitmap ?: return
        val z = zoom ?: return
        // Recycled (the card closed) or too big for the canvas: draw nothing rather than throw on the main thread.
        if (b.isRecycled || !ViewerDecode.drawable(b.byteCount.toLong())) return
        matrix.setScale(z.scale, z.scale)
        matrix.postTranslate(z.tx, z.ty)
        try {
            canvas.drawBitmap(b, matrix, paint)
        } catch (e: RuntimeException) {
            Log.w("PillViewer", "couldn't draw the image", e)
            bitmap = null
        }
    }

    fun release() {
        bitmap = null
        invalidate()
    }
}
