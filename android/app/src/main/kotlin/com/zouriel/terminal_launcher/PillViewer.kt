package com.zouriel.terminal_launcher

import android.annotation.SuppressLint
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.TextPaint
import android.text.TextUtils
import android.text.method.LinkMovementMethod
import android.text.style.BackgroundColorSpan
import android.text.style.ClickableSpan
import android.text.style.StrikethroughSpan
import android.text.style.StyleSpan
import android.text.style.TypefaceSpan
import android.util.Log
import android.util.TypedValue
import android.view.Choreographer
import android.view.GestureDetector
import android.view.Gravity
import android.view.ActionMode
import android.view.KeyEvent
import android.view.Menu
import android.view.MenuItem
import android.view.MotionEvent
import android.view.ScaleGestureDetector
import android.view.TextureView
import android.view.View
import android.view.ViewConfiguration
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.SeekBar
import android.widget.TableLayout
import android.widget.TableRow
import android.widget.TextView
import android.widget.Toast
import androidx.core.graphics.ColorUtils
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.exoplayer.ExoPlayer
import androidx.recyclerview.widget.LinearLayoutManager
import androidx.recyclerview.widget.PagerSnapHelper
import androidx.recyclerview.widget.RecyclerView
import java.io.File
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

// `phone show` over other apps: the canvas in a card that springs out of the
// voice pill (or where the pill would be, when voice is off) and back into it.
// It scrolls; text, galleries, videos and PDF pages stack in it, and each
// show while it is open appends to it.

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

    /** [flags] with keys taken or handed back; other flags (such as the hardware-accelerated one the window manager adds) are kept. */
    fun withKeys(flags: Int, focusable: Boolean): Int =
        if (focusable) flags and WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE.inv() else flags or WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE

    fun takesKeys(flags: Int): Boolean = flags and WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE == 0

    /** Whether a press takes keys: only one in a text card's text. */
    fun takesFocus(hasText: Boolean, inText: Boolean): Boolean = hasText && inText
}

/**
 * Swipe down closes the over-app history card, with home's rule
 * ("swipe down to close", RailBlob): off the scrolling content (the header),
 * a downward drag of [DRAG_DP] or a fling of [FLING_DP_S]; on the content,
 * only once it is at its top and pulled further down ([PULL_DP] in all, or
 * [PULL_STEP_DP] in one move), so otherwise it scrolls. A press that turned
 * into a long press (text selection) never closes. Units are dp (Flutter's
 * logical pixels); [density] turns pixels into them.
 */
class SwipeToClose(private val density: Float, private val slopPx: Float, private val longPressMs: Long) {
    companion object {
        const val DRAG_DP = 48f
        const val FLING_DP_S = 200f
        const val PULL_DP = 32f
        const val PULL_STEP_DP = 10f
        private const val VELOCITY_WINDOW_MS = 100L
    }

    private var active = false
    private var inContent = false
    private var downX = 0f
    private var downY = 0f
    private var downMs = 0L
    private var lastY = 0f
    private var dragging = false
    private var vertical = false
    private var pulled = 0f
    private var dragDown = 0f
    private var fired = false
    private val samples = ArrayDeque<Pair<Long, Float>>()

    /** The close fired in this gesture: the rest of it is taken from the views. */
    val closed: Boolean get() = fired

    fun down(x: Float, y: Float, timeMs: Long, inContent: Boolean) {
        active = true
        this.inContent = inContent
        downX = x
        downY = y
        downMs = timeMs
        lastY = y
        dragging = false
        vertical = false
        pulled = 0f
        dragDown = 0f
        fired = false
        samples.clear()
        samples.addLast(timeMs to y)
    }

    /** True when this move closes (pulled down at the content's top); [atTop]: the content can't scroll further up. */
    fun move(x: Float, y: Float, timeMs: Long, atTop: Boolean): Boolean {
        if (!active || fired) return false
        if (!dragging) {
            if (abs(x - downX) <= slopPx && abs(y - downY) <= slopPx) return false
            // Held still past a long press: it is selecting text, not swiping.
            if (timeMs - downMs >= longPressMs) {
                active = false
                return false
            }
            dragging = true
            vertical = abs(y - downY) >= abs(x - downX)
            lastY = y
            if (!vertical) active = false
            return false
        }
        val dy = (y - lastY) / density
        lastY = y
        samples.addLast(timeMs to y)
        while (samples.size > 2 && timeMs - samples.first().first > VELOCITY_WINDOW_MS) samples.removeFirst()
        if (inContent) {
            if (dy > 0 && atTop) {
                pulled += dy
                if (pulled > PULL_DP || dy > PULL_STEP_DP) {
                    fired = true
                    return true
                }
            } else if (dy < 0) {
                pulled = 0f
            }
        } else {
            dragDown = if (dy > 0) dragDown + dy else 0f
        }
        return false
    }

    /** True when letting go closes (a drag or fling down off the content). */
    fun up(y: Float, timeMs: Long): Boolean {
        if (!active || fired || !dragging || inContent) {
            active = false
            return false
        }
        active = false
        val dy = (y - lastY) / density
        if (dy > 0) dragDown += dy else if (dy < 0) dragDown = 0f
        samples.addLast(timeMs to y)
        val (t0, y0) = samples.first()
        val velocity = if (timeMs > t0) (y - y0) / density * 1000f / (timeMs - t0) else 0f
        if (velocity > FLING_DP_S || dragDown > DRAG_DP) {
            fired = true
            return true
        }
        return false
    }

    fun cancel() {
        active = false
    }
}

/**
 * One row of the launcher's history as the over-app card lists it (Flutter
 * builds the rows, as its history blob does): a command or agent turn with
 * its state, or a canvas.
 */
data class PillHistoryRow(val kind: String, val title: String, val subtitle: String, val state: String = "done") {
    val canvas: Boolean get() = kind == "canvas"

    companion object {
        fun from(m: Map<*, *>): PillHistoryRow = PillHistoryRow(
            (m["kind"] as? String).orEmpty().ifEmpty { "entry" },
            (m["title"] as? String).orEmpty(),
            (m["subtitle"] as? String).orEmpty(),
            (m["state"] as? String).orEmpty().ifEmpty { "done" },
        )
    }
}

/** Shows and closes the one over-app canvas. Main thread only. */
object PillViewer {
    private const val TAG = "PillViewer"
    private var current: PillViewerWindow? = null
    private val doc = CanvasDoc()

    private val main = Handler(Looper.getMainLooper())

    /** The card closed and nothing took its place. */
    var onClosed: (() -> Unit)? = null

    private fun gone(window: PillViewerWindow) {
        if (current !== window) return
        current = null
        // Posted: a card replaced by another one isn't closed.
        main.post { if (current == null) onClosed?.invoke() }
    }

    val showing: Boolean get() = current != null

    /** The card lists history (or shows an item opened from it). */
    val inHistory: Boolean get() = current?.let { it.isOpen && it.historyOpen } == true

    /** Adds [update] to the open canvas (scrolling to it), or opens a fresh one; true when it added. */
    fun show(context: Context, update: CanvasUpdate): Boolean {
        check(Looper.myLooper() == Looper.getMainLooper())
        val open = current
        // A canvas opened from history isn't the one the agent is writing: a new show starts afresh.
        if (open != null && !update.fresh && open.isOpen && !open.historyOpen) {
            val first = doc.apply(update, open = true)
            open.refresh(first)
            return true
        }
        open?.dismissNow()
        doc.apply(update, open = false)
        add(context, PillViewerWindow(context.applicationContext, doc, ::gone))
        return false
    }

    /**
     * The history list in the card out of the pill (long press on the pill
     * over another app, as on home): [onOpen] is told which row was tapped.
     */
    fun showHistory(context: Context, rows: List<PillHistoryRow>, onOpen: (Int) -> Unit) {
        check(Looper.myLooper() == Looper.getMainLooper())
        val open = current
        if (open != null && open.isOpen && open.historyOpen) {
            open.showList(rows, onOpen)
            return
        }
        open?.dismissNow()
        // Nothing of the last canvas is built under the list.
        doc.apply(CanvasUpdate(emptyList(), "history", fresh = true), open = false)
        val window = PillViewerWindow(context.applicationContext, doc, ::gone)
        window.showList(rows, onOpen)
        add(context, window)
    }

    /**
     * Something opened from history ([update]: a canvas, a reply, a command's
     * output) in the same card, with a way back to the list; a fresh card
     * when the list isn't open.
     */
    fun showDetail(context: Context, update: CanvasUpdate, text: Boolean = false, live: Boolean = false) {
        check(Looper.myLooper() == Looper.getMainLooper())
        val open = current
        if (open != null && open.isOpen && open.historyOpen) {
            doc.apply(update, open = false)
            open.showDetail(text, live)
            return
        }
        show(context, update.copy(fresh = true))
    }

    /**
     * A running entry opened from history grew ([update]: its whole text now;
     * [live] false: it finished): the card shows it as it grows, as home's
     * history does. False when that entry isn't open there any more.
     */
    fun updateDetail(update: CanvasUpdate, live: Boolean): Boolean {
        check(Looper.myLooper() == Looper.getMainLooper())
        val open = current ?: return false
        if (!open.isOpen || !open.liveDetail) return false
        doc.apply(update, open = false)
        open.updateDetail(live)
        return true
    }

    /**
     * Fresher history rows (an entry finished while its card was open): the
     * list shows them now, or when Back returns to it. False when no history
     * is open over the app.
     */
    fun updateHistory(rows: List<PillHistoryRow>): Boolean {
        check(Looper.myLooper() == Looper.getMainLooper())
        val open = current ?: return false
        if (!open.isOpen || !open.historyOpen) return false
        open.updateRows(rows)
        return true
    }

    private fun add(context: Context, window: PillViewerWindow) {
        if (window.add()) current = window else Log.w(TAG, "couldn't open the canvas")
    }

    fun close() {
        current?.close()
    }

    /** Writes just the card, never the app behind its overlay. Main thread only. */
    fun snapshot(output: File): Boolean {
        val viewer = current ?: return false
        return viewer.snapshot(output)
    }

    /** At most twice [maxSide] on its longer side and [ViewerDecode.MAX_BYTES] in memory. */
    fun decode(file: File, maxSide: Int): Bitmap? = try {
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

/** A finished history row's tick (the home history's colour). */
private const val HISTORY_DONE = 0xff8acb98.toInt()

/** zouriel_ui's compact density scales every UiIcon by this. */
private const val ICON_DENSITY = 0.9f

/** Home's canvas body text: 14, lines 21 high. */
private const val BODY = 14f
private const val BODY_HEIGHT = 21f / 14f

/** A running history row's spinner (home's UiSpinner): an accent arc turning once a second. */
private class HistorySpinner(context: Context, colour: Int, private val size: Float, stroke: Float) : View(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = stroke
        strokeCap = Paint.Cap.ROUND
        color = colour
    }
    private val arc = android.graphics.RectF()

    override fun onDraw(canvas: Canvas) {
        val inset = paint.strokeWidth / 2
        val left = (width - size) / 2 + inset
        val top = (height - size) / 2 + inset
        arc.set(left, top, left + size - 2 * inset, top + size - 2 * inset)
        val turn = (System.currentTimeMillis() % 1000L) / 1000f * 360f
        canvas.drawArc(arc, turn, 270f, false, paint)
        if (isAttachedToWindow && isShown) postInvalidateOnAnimation()
    }
}

/** The canvas card's colours, fonts and icons: the launcher's theme, as home draws it. */
private class CanvasLook(private val context: Context) {
    val c = AskColors(LauncherPrefs.overlayAccent(context), LauncherPrefs.overlayTheme(context))
    val accent = c.accentTone
    val error = 0xffff8e8e.toInt()

    /** The theme's warning (cocoaDark): a notice's icon. */
    val warning = 0xffefb35a.toInt()

    /** Home's `uiText.body` (the launcher font) and `uiText.code` (JetBrains Mono). */
    val body = LauncherFonts.body(context)
    val code = LauncherFonts.code(context)
    private val density = context.resources.displayMetrics.density
    fun dp(v: Float) = (v * density).roundToInt()

    /** A HugeIcons drawable as home's UiIcon draws it: [size] at compact density (0.9), tinted. */
    fun icon(id: Int, size: Float, tint: Int): ImageView = ImageView(context).apply {
        setImageDrawable(context.getDrawable(id)?.mutate()?.apply { setTint(tint) })
        scaleType = ImageView.ScaleType.FIT_CENTER
        val px = dp(size * ICON_DENSITY)
        layoutParams = LinearLayout.LayoutParams(px, px)
    }

    /** Home's `_Chip`: an accent icon (14) and a word in code 10.5, 6 around. */
    fun chip(icon: Int, label: String, onTap: (View) -> Unit): LinearLayout = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        setPadding(dp(6f), dp(6f), dp(6f), dp(6f))
        contentDescription = label
        setChip(this, icon, label)
        setOnClickListener { onTap(it) }
    }

    /** Changes a [chip]'s icon and word ("copy" to "copied"). */
    fun setChip(chip: View, icon: Int, label: String) {
        val row = chip as? LinearLayout ?: return
        row.removeAllViews()
        row.addView(icon(icon, 14f, accent))
        row.addView(label(label, code.regular, 10.5f, accent).apply { setPadding(dp(4f), 0, 0, 0) })
    }

    /** A line of [font] text at [size] sp, Flutter's `height` [height] (line box / size). */
    fun label(text: CharSequence, font: Typeface, size: Float, colour: Int, height: Float? = null): TextView = FlutterTextView(context).apply {
        this.text = text
        typeface = font
        setTextSize(TypedValue.COMPLEX_UNIT_SP, size)
        setTextColor(colour)
        includeFontPadding = false
        if (height != null) lineHeightOf(height)
    }

    fun rounded(fill: Int, radius: Float, stroke: Int? = null) = GradientDrawable().apply {
        setColor(fill)
        cornerRadius = dp(radius).toFloat()
        if (stroke != null) setStroke(max(1, dp(1f)), stroke)
    }
}

/** Loads canvas pictures off the main thread. */
private object CanvasImages {
    val pool: java.util.concurrent.ExecutorService = java.util.concurrent.Executors.newFixedThreadPool(2)
    private val main = Handler(Looper.getMainLooper())

    fun load(context: Context, image: CanvasImage, maxSide: Int, done: (Bitmap?) -> Unit) {
        pool.execute {
            val bmp = image.path?.let { PillViewer.decode(File(it), maxSide) } ?: image.url?.let { CanvasMedia.bitmapFromUrl(it, maxSide) }
            main.post { done(bmp) }
        }
    }
}

/** One canvas card over the app in front (`TYPE_APPLICATION_OVERLAY`, as the voice pill). */
@SuppressLint("ViewConstructor")
private class PillViewerWindow(
    private val context: Context,
    private val doc: CanvasDoc,
    private val onGone: (PillViewerWindow) -> Unit,
) {
    private val wm = context.getSystemService(WindowManager::class.java)
    private val density = context.resources.displayMetrics.density
    private val sizes = PillSizes.of(density)
    private val look = CanvasLook(context)
    private val colours = look.c
    private val motion = BlobMotion()
    private val main = Handler(Looper.getMainLooper())
    private var added = false
    private var gone = false
    private var closing = false
    private lateinit var layout: ViewerLayout
    private val hit = android.graphics.Rect()
    // History keeps keys while open (Back goes back to the list, then closes
    // it), and so does text being selected: its handles are windows of their
    // own, so dragging them isn't a touch in here, and losing keys mid-way
    // ended the selection before Copy could be pressed.
    private val unfocus = Runnable { if (history == null && textActions == null) takeKeys(false) }
    private val videos = mutableListOf<CanvasVideoView>()
    private val blockViews = mutableMapOf<String, View>()
    private var fullscreen: CanvasFullscreen? = null

    /** The history rows while this card came from a long press on the pill (null otherwise). */
    private var history: List<PillHistoryRow>? = null
    private var onHistoryOpen: ((Int) -> Unit)? = null

    /** The list is showing (not an item opened from it). */
    private var listing = false
    private var listScrollY = -1
    private lateinit var backChip: View
    private lateinit var copyChip: View

    val isOpen: Boolean get() = added && !gone && !closing

    /** Showing history, or something opened from it. */
    val historyOpen: Boolean get() = history != null

    private val swipe = SwipeToClose(density, ViewConfiguration.get(context).scaledTouchSlop.toFloat(), ViewConfiguration.getLongPressTimeout().toLong())

    /** The item opened from history is a message (a command's output, a reply), not a canvas. */
    private var textDetail = false

    /** That message is still being written: Flutter sends it again as it grows ([updateDetail]). */
    var liveDetail = false
        private set

    /**
     * As on home: the history list, and a message opened from it, close with
     * a swipe down; a canvas or a full message owns its vertical drags.
     */
    private fun swipeCloses() = history != null && (listing || textDetail)

    /** Feeds [e] to the swipe; true when the swipe has it (it closed the card). */
    private fun swipeDown(e: MotionEvent): Boolean {
        val t = e.eventTime
        val fired = when (e.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                // getGlobalVisibleRect is in this window's coordinates, as
                // e.x/e.y are here at its root; raw ones are the screen's
                // (offset by where the window sits, under the status bar).
                val inContent = scroll.getGlobalVisibleRect(hit) && hit.contains(e.x.toInt(), e.y.toInt())
                swipe.down(e.rawX, e.rawY, t, inContent)
                false
            }
            MotionEvent.ACTION_MOVE -> swipe.move(e.rawX, e.rawY, t, textActions == null && !scroll.canScrollVertically(-1))
            MotionEvent.ACTION_UP -> swipe.up(e.rawY, t)
            MotionEvent.ACTION_CANCEL -> {
                swipe.cancel()
                false
            }
            else -> false
        }
        if (fired) {
            // The views under the finger let go of it (no row tap, no scroll fling).
            val cancel = MotionEvent.obtain(e).apply { action = MotionEvent.ACTION_CANCEL }
            body.dispatchTouchEvent(cancel)
            cancel.recycle()
            close()
        }
        return swipe.closed
    }

    fun snapshot(output: File): Boolean = try {
        if (!isOpen || !::layout.isInitialized || layout.card.right <= layout.card.left || layout.card.bottom <= layout.card.top) return false
        val w = (layout.card.right - layout.card.left).roundToInt()
        val h = (layout.card.bottom - layout.card.top).roundToInt()
        val bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        canvas.translate(-layout.card.left, -layout.card.top)
        root.draw(canvas)
        output.outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        bitmap.recycle()
        true
    } catch (_: Throwable) { false }

    private fun dp(v: Float) = (v * density).roundToInt()

    /** The Copy / Select all bar over selected text (null when nothing is selected). */
    private var textActions: OverlayTextActions? = null

    private val root = object : FrameLayout(context) {
        override fun startActionModeForChild(originalView: View, callback: ActionMode.Callback, type: Int): ActionMode? {
            if (type != ActionMode.TYPE_FLOATING) return null
            textActions?.finish()
            val mode = OverlayTextActions(this, originalView, object : ActionMode.Callback2() {
                override fun onCreateActionMode(mode: ActionMode, menu: Menu) = callback.onCreateActionMode(mode, menu)
                override fun onPrepareActionMode(mode: ActionMode, menu: Menu) = callback.onPrepareActionMode(mode, menu)
                override fun onActionItemClicked(mode: ActionMode, item: MenuItem) = callback.onActionItemClicked(mode, item)
                override fun onDestroyActionMode(mode: ActionMode) {
                    if (textActions === mode) {
                        textActions = null
                        // Selection over: keys go back to the app after the usual idle time.
                        main.removeCallbacks(unfocus)
                        main.postDelayed(unfocus, ViewerFocus.IDLE_MS)
                    }
                    callback.onDestroyActionMode(mode)
                    if (staleDetail) main.post { rebuildDetail() }
                }
                override fun onGetContentRect(mode: ActionMode, view: View, outRect: android.graphics.Rect) {
                    if (callback is ActionMode.Callback2) callback.onGetContentRect(mode, view, outRect) else super.onGetContentRect(mode, view, outRect)
                }
            }, colours.raised, look.accent, (look.accent and 0x00ffffff) or 0x80000000.toInt(), look.code.regular)
            if (!mode.start()) return null
            textActions = mode
            return mode
        }

        override fun startActionModeForChild(originalView: View, callback: ActionMode.Callback): ActionMode? =
            startActionModeForChild(originalView, callback, ActionMode.TYPE_PRIMARY)

        override fun dispatchTouchEvent(e: MotionEvent): Boolean {
            // A touch anywhere but the card closes it (and still reaches the app there).
            if (e.actionMasked == MotionEvent.ACTION_OUTSIDE) {
                // Selection handles are windows of their own: a press on one
                // is "outside" this window but still on the card.
                if (textActions != null && e.x >= body.left && e.x < body.right && e.y >= body.top - dp(48f) && e.y < body.bottom + dp(48f)) return true
                close()
                return true
            }
            // The selection bar may sit just outside the card.
            if (textActions?.contains(e.x, e.y) == true) return super.dispatchTouchEvent(e)
            // Events are local to this overlay window; `layout.card` is in
            // screen coordinates. Comparing them made ordinary scroll starts
            // look like taps outside the card and dismissed text canvases.
            if (e.actionMasked == MotionEvent.ACTION_DOWN &&
                (e.x < body.left || e.x >= body.right || e.y < body.top || e.y >= body.bottom)) {
                close()
                return true
            }
            // Swipe down closes history (and a message opened from it), as on home.
            if (swipeCloses() && swipeDown(e)) return true
            if (e.actionMasked == MotionEvent.ACTION_DOWN) {
                // A selectable TextView needs a focusable overlay before its
                // long-press can open Android's Copy action mode.  Do this on
                // the down event, not after selection has already started.
                // (takeKeys, not setFocusable: in here that name is this
                // FrameLayout's own View.setFocusable, which left the window
                // unfocusable and selection never started.)
                if (selectableTextAt(column, e.x.toInt(), e.y.toInt())) takeKeys(true)
            }
            if (ViewerFocus.takesKeys(params.flags)) {
                // Still using it: keys stay here a while longer.
                main.removeCallbacks(unfocus)
                main.postDelayed(unfocus, ViewerFocus.IDLE_MS)
            }
            return super.dispatchTouchEvent(e)
        }

        override fun dispatchKeyEvent(event: KeyEvent): Boolean {
            if (event.keyCode == KeyEvent.KEYCODE_BACK) {
                // Back from an item opened from history goes back to the list, as on home.
                // (While history is open the card keeps keys, so Back comes here, not to the app.)
                if (event.action == KeyEvent.ACTION_UP) if (history != null && !listing) backToList() else close()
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
        // Home's blob: the raised fill, no outline (history and canvas have no tone).
        background = look.rounded(colours.raised, sizes.radius / density)
        clipToOutline = true
    }

    private val inner = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
    private val titleView = TextView(context)
    private lateinit var headerRow: LinearLayout
    private lateinit var closeButton: View
    private lateinit var hint: View
    private val column = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        // Home's canvas: 12 left; 8 + the scroll's 4 right; 10 under; 4 under the header.
        setPadding(dp(12f), dp(4f), dp(12f), dp(10f))
    }
    private val scroll = ScrollView(context).apply {
        isVerticalScrollBarEnabled = true
        isFillViewport = false
        addView(column)
        setOnScrollChangeListener { _, _, _, _, _ -> pauseHiddenVideos() }
    }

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
        inner.addView(header(), LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(40f)))
        inner.addView(scroll, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        body.addView(inner, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        root.addView(body)
        syncBlocks()
    }

    private fun hasText() = !listing && doc.blocks.any { it is CanvasBlock.Text || it is CanvasBlock.Mono }

    private fun selectableTextAt(view: View, x: Int, y: Int): Boolean = when (view) {
        is TextView -> view.isTextSelectable && view.getGlobalVisibleRect(hit) && hit.contains(x, y)
        is ViewGroup -> (0 until view.childCount).any { selectableTextAt(view.getChildAt(it), x, y) }
        else -> false
    }

    /**
     * Selectable, with the selection ready on the first long press. A TextView
     * readies selection when it is attached, before it has a layout, and in
     * this overlay nothing readies it again, so long-press said "does not
     * support text selection". Setting the text once laid out readies it.
     */
    private fun TextView.selectableText() {
        setTextIsSelectable(true)
        addOnLayoutChangeListener(object : View.OnLayoutChangeListener {
            override fun onLayoutChange(v: View, l: Int, t: Int, r: Int, b: Int, ol: Int, ot: Int, orr: Int, ob: Int) {
                removeOnLayoutChangeListener(this)
                post { setText(text, TextView.BufferType.SPANNABLE) }
            }
        })
    }

    /**
     * Home's canvas header (agent_canvas.dart): 32 tall under 8 of padding, the
     * title in code 11 bold, the copy chip (icon and word) and the close icon;
     * an item opened from history has the back arrow (agent_viewer.dart).
     */
    private fun header(): View {
        val row = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(12f), dp(8f), dp(8f), 0)
        }
        headerRow = row
        // Back to the history list from an item opened from it.
        backChip = FrameLayout(context).apply {
            contentDescription = "back to the list"
            setPadding(0, dp(6f), dp(8f), dp(6f))
            addView(look.icon(R.drawable.ic_huge_arrow_left_01, 16f, look.accent).apply {
                layoutParams = FrameLayout.LayoutParams(layoutParams.width, layoutParams.height)
            })
            visibility = View.GONE
            setOnClickListener { backToList() }
        }
        row.addView(backChip)
        titleView.apply {
            typeface = look.code.bold
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
            setTextColor(colours.muted)
            includeFontPadding = false
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        row.addView(titleView, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        // History's "swipe down to close" (blob_content.dart): code 9, muted at 70%.
        hint = look.label("swipe down to close", look.code.regular, 9f, (colours.muted and 0x00ffffff) or 0xb3000000.toInt()).apply {
            visibility = View.GONE
        }
        row.addView(hint)
        copyChip = chip(R.drawable.ic_huge_copy_01, "copy") { v ->
            context.getSystemService(ClipboardManager::class.java)?.setPrimaryClip(ClipData.newPlainText("canvas", markdownText()))
            setChip(v, R.drawable.ic_huge_tick_02, "copied")
            Toast.makeText(context, "copied", Toast.LENGTH_SHORT).show()
        }
        row.addView(copyChip)
        closeButton = FrameLayout(context).apply {
            contentDescription = "close"
            setPadding(dp(8f), dp(6f), dp(8f), dp(6f))
            addView(look.icon(R.drawable.ic_huge_cancel_01, 16f, colours.muted).apply {
                layoutParams = FrameLayout.LayoutParams(layoutParams.width, layoutParams.height)
            })
            setOnClickListener { close() }
        }
        row.addView(closeButton)
        return row
    }

    /** The header as home lays it out: the history list's (16/12 padding, the hint, no buttons) or a canvas's. */
    private fun headerFor(list: Boolean) {
        hint.visibility = if (list) View.VISIBLE else View.GONE
        closeButton.visibility = if (list) View.GONE else View.VISIBLE
        if (list) {
            titleView.setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
            headerRow.setPadding(dp(16f), dp(12f), dp(16f), 0)
            headerRow.layoutParams = (headerRow.layoutParams as LinearLayout.LayoutParams).apply { height = dp(28f) }
            column.setPadding(dp(16f), dp(8f), dp(16f), dp(10f))
        } else {
            headerRow.setPadding(dp(12f), dp(8f), dp(8f), 0)
            headerRow.layoutParams = (headerRow.layoutParams as LinearLayout.LayoutParams).apply { height = dp(40f) }
            column.setPadding(dp(12f), dp(4f), dp(12f), dp(10f))
        }
    }

    /** The canvas's words, for "copy". */
    private fun markdownText(): String = doc.blocks.joinToString("\n\n") { b ->
        when (b) {
            is CanvasBlock.Text -> b.nodes.joinToString("\n") { n ->
                when (n) {
                    is MdNode.Heading -> n.runs.joinToString("") { it.text }
                    is MdNode.Paragraph -> n.runs.joinToString("") { it.text }
                    is MdNode.Item -> "  ".repeat(n.depth) + n.marker + " " + n.runs.joinToString("") { it.text }
                    is MdNode.Quote -> "> " + n.runs.joinToString("") { it.text }
                    is MdNode.Code -> n.text
                    MdNode.Rule -> "---"
                    is MdNode.Table -> n.rows.joinToString("\n") { r -> r.joinToString(" | ") { c -> c.joinToString("") { it.text } } }
                }
            }
            is CanvasBlock.Mono -> b.text
            is CanvasBlock.Gallery -> b.images.joinToString("\n") { it.caption.ifBlank { it.url ?: "[picture]" } }
            is CanvasBlock.Video -> listOf(b.video.title, b.video.caption, b.video.page.orEmpty()).filter { it.isNotBlank() }.joinToString("\n")
            is CanvasBlock.Pdf -> b.name
            is CanvasBlock.Notice -> b.text
        }
    }

    /** The history list: oldest at the top, newest at the bottom (in view), as on home. */
    fun showList(rows: List<PillHistoryRow>, onOpen: (Int) -> Unit) {
        val again = history != null
        history = rows
        onHistoryOpen = onOpen
        listing = true
        textDetail = false
        liveDetail = false
        // Back must reach the card, not the app below, while history is open.
        if (added) takeKeys(true) else params.flags = ViewerFocus.withKeys(params.flags, true)
        clearColumn()
        titleView.text = "history"
        backChip.visibility = View.GONE
        copyChip.visibility = View.GONE
        headerFor(list = true)
        if (rows.isEmpty()) {
            column.addView(look.label("nothing yet", look.code.regular, 10f, colours.muted, 13f / 10f))
        }
        for ((i, r) in rows.withIndex()) {
            // Home's divider: 1 tall, white at 6%, from under the icon's gap.
            if (i > 0) column.addView(View(context).apply { setBackgroundColor(0x0fffffff) }, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, max(1, dp(1f))).apply {
                leftMargin = dp(24f)
                topMargin = dp(6f)
                bottomMargin = dp(6f)
            })
            column.addView(historyRow(r, i, rows.size), LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
        relayout()
        val y = listScrollY
        scroll.post { if (again && y >= 0) scroll.scrollTo(0, y) else scroll.fullScroll(View.FOCUS_DOWN) }
    }

    /**
     * An item opened from the list: the doc's blocks, with the way back.
     * [text]: a message (swipe down closes it), not a canvas; [live]: it is
     * still being written.
     */
    fun showDetail(text: Boolean = false, live: Boolean = false) {
        if (listing) listScrollY = scroll.scrollY
        listing = false
        textDetail = text
        liveDetail = live && text
        clearColumn()
        backChip.visibility = if (history != null) View.VISIBLE else View.GONE
        copyChip.visibility = View.VISIBLE
        headerFor(list = false)
        setChip(copyChip, R.drawable.ic_huge_copy_01, "copy")
        syncBlocks()
        relayout()
        scroll.post { scroll.scrollTo(0, 0) }
    }

    /**
     * The live message's new text (already in the doc): rebuilt in place,
     * following its end when it was at the end (as home follows a running
     * entry), else where it was read. [live] false: it finished.
     */
    fun updateDetail(live: Boolean) {
        if (listing || !liveDetail) return
        liveDetail = live
        // Text being selected isn't pulled from under the finger: it catches up when the selection ends.
        if (textActions != null) {
            staleDetail = true
            return
        }
        rebuildDetail()
    }

    private var staleDetail = false

    private fun rebuildDetail() {
        staleDetail = false
        if (listing || gone) return
        val atEnd = !scroll.canScrollVertically(1)
        val y = scroll.scrollY
        clearColumn()
        syncBlocks()
        relayout()
        scroll.post { scroll.scrollTo(0, if (atEnd) column.height else y) }
    }

    /** Fresher rows for the list: shown now if listing, else on the way back. */
    fun updateRows(rows: List<PillHistoryRow>) {
        if (history == null) return
        val open = onHistoryOpen
        if (listing && open != null) {
            listScrollY = scroll.scrollY
            showList(rows, open)
        } else {
            history = rows
        }
    }

    /** Back to the list at the place it was left. */
    private fun backToList() {
        val rows = history ?: return
        val open = onHistoryOpen ?: return
        showList(rows, open)
    }

    private fun clearColumn() {
        videos.forEach { it.release() }
        videos.clear()
        blockViews.clear()
        column.removeAllViews()
    }

    /**
     * One history row as home draws it (blob_content.dart): a canvas's image
     * icon, or the state's (tick, cross, spinner) at 14; 10 apart; the title
     * in code 12 bold and the first line in code 10; a tap opens it.
     */
    private fun historyRow(r: PillHistoryRow, index: Int, count: Int): View {
        // Older rows fainter, as on home.
        val ageOpacities = floatArrayOf(1f, 0.80f, 0.65f, 0.55f)
        val age = count - 1 - index
        val opacity = if (r.canvas) 1f else ageOpacities[min(age, ageOpacities.size - 1)]
        val glyph: View = when {
            r.canvas -> look.icon(R.drawable.ic_huge_image_01, 14f, colours.text)
            r.state == "failed" -> look.icon(R.drawable.ic_huge_cancel_01, 14f, look.error)
            r.state == "running" -> HistorySpinner(context, look.accent, dp(12f).toFloat(), dp(2f).toFloat())
            else -> look.icon(R.drawable.ic_huge_tick_02, 14f, HISTORY_DONE)
        }
        return LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            // Home centres a canvas row's icon; a command's sits at the top, 2 down.
            gravity = if (r.canvas) Gravity.CENTER_VERTICAL else Gravity.TOP
            alpha = opacity
            contentDescription = "history ${r.title}"
            addView(FrameLayout(context).apply {
                addView(glyph, FrameLayout.LayoutParams(dp(14f * ICON_DENSITY), dp(14f * ICON_DENSITY), Gravity.CENTER))
            }, LinearLayout.LayoutParams(dp(14f), dp(14f)).apply {
                rightMargin = dp(10f)
                if (!r.canvas) topMargin = dp(2f)
            })
            addView(LinearLayout(context).apply {
                orientation = LinearLayout.VERTICAL
                addView(look.label(r.title, look.code.bold, 12f, colours.text, 16f / 12f).apply {
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                })
                if (r.subtitle.isNotBlank()) addView(look.label(r.subtitle, look.code.regular, 10f, colours.muted, 13f / 10f).apply {
                    maxLines = 1
                    ellipsize = TextUtils.TruncateAt.END
                })
            }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            setOnClickListener { onHistoryOpen?.invoke(index) }
        }
    }

    /** Builds views for blocks it hasn't shown; drops those the doc let go. */
    private fun syncBlocks() {
        if (listing) return
        titleView.text = doc.title.ifBlank { "canvas" }
        val ids = doc.blocks.map { it.id }.toSet()
        for ((id, v) in blockViews.toMap()) if (id !in ids) {
            column.removeView(v)
            blockViews.remove(id)
            videos.removeAll { video -> (video.root === v).also { if (it) video.release() } }
        }
        for (b in doc.blocks) {
            if (b.id in blockViews) continue
            val v = blockView(b)
            // Home: 12 between blocks, none above the first.
            v.layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = if (blockViews.isEmpty()) 0 else dp(12f) }
            column.addView(v)
            blockViews[b.id] = v
        }
    }

    /** New blocks came: shows them, grows the card if it can, and scrolls to the first one. */
    fun refresh(first: Int) {
        syncBlocks()
        relayout()
        val target = doc.blocks.getOrNull(first)?.let { blockViews[it.id] } ?: return
        scroll.post { scroll.smoothScrollTo(0, max(0, target.top - dp(6f))) }
    }

    // ------------------------------------------------------------------ blocks

    private fun blockView(b: CanvasBlock): View = when (b) {
        is CanvasBlock.Text -> markdown(b.nodes)
        is CanvasBlock.Mono -> look.label(if (b.truncated) b.text else b.text.trimEnd(), look.code.regular, 12f, colours.text, 17f / 12f).apply {
            selectableText()
        }
        is CanvasBlock.Gallery -> gallery(b.images.map { GalleryPage(it, it.caption) }, MediaKind.IMAGE, null)
        is CanvasBlock.Pdf -> gallery(b.pages.map { GalleryPage(CanvasImage(path = it), b.caption) }, MediaKind.PDF, b)
        is CanvasBlock.Video -> CanvasVideoView(context, look, b.video, ::openFullscreenVideo, ::save, ::share).also { videos += it }.root
        // Home: the alert icon (14, warning) then code 11.5 between muted and warning.
        is CanvasBlock.Notice -> LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            addView(look.icon(R.drawable.ic_huge_alert_02, 14f, look.warning).apply {
                (layoutParams as LinearLayout.LayoutParams).apply { topMargin = dp(1f); rightMargin = dp(6f) }
            })
            addView(look.label(b.text, look.code.regular, 11.5f, ColorUtils.blendARGB(colours.muted, look.warning, .35f), 16f / 11.5f), LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        }
    }

    /** Home's text block (agent_canvas.dart `_TextBlock`): sizes, gaps and colours as there. */
    private fun markdown(nodes: List<MdNode>): View {
        val box = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        for ((i, n) in nodes.withIndex()) {
            val v: View = when (n) {
                is MdNode.Heading -> text(n.runs, when (n.level) { 1 -> 20f; 2 -> 17f; 3 -> 15.5f; else -> 14.5f }, bold = true, height = 1.3f)
                is MdNode.Paragraph -> text(n.runs, BODY)
                is MdNode.Item -> LinearLayout(context).apply {
                    orientation = LinearLayout.HORIZONTAL
                    setPadding(dp(14f * n.depth), 0, 0, 0)
                    addView(look.label(n.marker, look.body.regular, BODY, if (n.marker == "•") look.accent else colours.muted, BODY_HEIGHT).apply {
                        minWidth = dp(18f)
                        setPadding(0, 0, dp(6f), 0)
                    })
                    addView(text(n.runs, BODY), LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
                }
                is MdNode.Quote -> LinearLayout(context).apply {
                    orientation = LinearLayout.HORIZONTAL
                    // The accent bar at 70%, 3 wide; the words 10 past it, muted and italic.
                    addView(View(context).apply { setBackgroundColor((look.accent and 0x00ffffff) or 0xb3000000.toInt()) }, LinearLayout.LayoutParams(dp(3f), ViewGroup.LayoutParams.MATCH_PARENT))
                    addView(text(n.runs, BODY, colour = colours.muted, italic = true).apply { setPadding(dp(10f), 0, 0, 0) }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
                }
                is MdNode.Code -> HorizontalScrollView(context).apply {
                    background = look.rounded(colours.raised, 8f)
                    isHorizontalScrollBarEnabled = false
                    addView(look.label(n.text, look.code.regular, 12f, colours.text, 17f / 12f).apply {
                        selectableText()
                        setPadding(dp(10f), dp(10f), dp(10f), dp(10f))
                    })
                }
                MdNode.Rule -> View(context).apply { setBackgroundColor(colours.border) }
                is MdNode.Table -> table(n)
            }
            val h = if (n == MdNode.Rule) max(1, dp(1f)) else ViewGroup.LayoutParams.WRAP_CONTENT
            box.addView(v, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, h).apply {
                topMargin = if (i == 0) 0 else dp(if (n is MdNode.Item) 4f else 8f)
                if (n == MdNode.Rule) {
                    topMargin += dp(4f)
                    bottomMargin = dp(4f)
                }
            })
        }
        return box
    }

    /** Home's table: 1 lines in the border colour, the head row raised and bold, cells body 13 at 8/5. */
    private fun table(t: MdNode.Table): View {
        val line = max(1, dp(1f))
        val cols = t.rows.maxOfOrNull { it.size } ?: 0
        val grid = TableLayout(context).apply {
            background = look.rounded(colours.border, 6f)
            setPadding(line, line, line, line)
            clipToOutline = true
        }
        for ((r, row) in t.rows.withIndex()) {
            val tr = TableRow(context)
            for (c in 0 until cols) {
                tr.addView(text(row.getOrNull(c).orEmpty(), 13f, bold = r == 0).apply {
                    setPadding(dp(8f), dp(5f), dp(8f), dp(5f))
                    setBackgroundColor(colours.raised)
                    gravity = when (t.align.getOrNull(c)) { "r" -> Gravity.END; "c" -> Gravity.CENTER_HORIZONTAL; else -> Gravity.START }
                }, TableRow.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.MATCH_PARENT).apply {
                    if (c > 0) leftMargin = line
                    if (r > 0) topMargin = line
                })
            }
            grid.addView(tr)
        }
        return HorizontalScrollView(context).apply {
            isHorizontalScrollBarEnabled = false
            addView(grid, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
    }

    /**
     * Inline runs as one TextView in the body font (home's `_spans`): bold in
     * the bold face, code in code at 0.9 on the raised colour, links in the
     * accent. Selectable, and links stay tappable.
     */
    private fun text(runs: List<MdRun>, size: Float, bold: Boolean = false, colour: Int = colours.text, italic: Boolean = false, height: Float = BODY_HEIGHT): TextView {
        val sb = SpannableStringBuilder()
        var links = false
        for (r in runs) {
            val start = sb.length
            sb.append(r.text)
            val end = sb.length
            val heavy = r.bold || bold
            val face = if (r.code) look.code.of(heavy) else look.body.of(heavy)
            if (r.code || heavy != bold || r.italic) {
                sb.setSpan(FontSpan(face, italic = r.italic && !italic, scale = if (r.code) 0.9f else 1f), start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            }
            if (r.code) sb.setSpan(BackgroundColorSpan(colours.raised), start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            if (r.strike) sb.setSpan(StrikethroughSpan(), start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            val link = r.link
            if (link != null) {
                links = true
                sb.setSpan(object : ClickableSpan() {
                    override fun onClick(widget: View) = openLink(link)
                    override fun updateDrawState(ds: TextPaint) {
                        ds.color = look.accent
                        ds.isUnderlineText = true
                    }
                }, start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            }
        }
        return FlutterTextView(context).apply {
            text = sb
            if (italic) setTypeface(look.body.of(bold), Typeface.ITALIC) else typeface = look.body.of(bold)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, size)
            setTextColor(colour)
            lineHeightOf(height)
            // Native selection gives the usual Copy/Select all action mode.
            // Link taps remain available through the span when not selecting.
            selectableText()
            if (links) movementMethod = LinkMovementMethod.getInstance()
        }
    }

    private fun openLink(url: String) {
        try {
            context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            close()
        } catch (e: Exception) {
            Toast.makeText(context, "couldn't open the link", Toast.LENGTH_SHORT).show()
        }
    }

    private fun chip(icon: Int, label: String, onTap: (View) -> Unit): View = look.chip(icon, label, onTap)

    private fun setChip(chip: View, icon: Int, label: String) = look.setChip(chip, icon, label)

    private data class GalleryPage(val image: CanvasImage, val caption: String)

    private enum class MediaKind { IMAGE, PDF }

    /** Pictures (or a PDF's pages) side by side: swipe, a "2/5" counter, the caption, Save and Share. */
    private fun gallery(pages: List<GalleryPage>, kind: MediaKind, pdf: CanvasBlock.Pdf?): View {
        val box = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        val frame = FrameLayout(context).apply { background = look.rounded(if (pdf != null) 0xfff4f1ec.toInt() else colours.raised, 10f); clipToOutline = true }
        val maxSide = context.resources.displayMetrics.widthPixels
        // Home's counter: code 10.5 white on black at 67%, rounded 10.
        val counter = look.label("", look.code.regular, 10.5f, 0xffffffff.toInt()).apply {
            background = look.rounded(0xaa000000.toInt(), 10f)
            setPadding(dp(8f), dp(3f), dp(8f), dp(3f))
        }
        // Home's caption: body 12 (17 high), muted.
        val caption = look.label("", look.body.regular, 12f, colours.muted, 17f / 12f)
        var index = 0
        fun update() {
            val total = if (pdf != null) "page ${index + 1}/${pdf.pageCount}" else "${index + 1}/${pages.size}"
            counter.text = total
            counter.visibility = if (pages.size > 1 || pdf != null) View.VISIBLE else View.GONE
            caption.text = pages.getOrNull(index)?.caption.orEmpty()
            caption.visibility = if (caption.text.isNullOrBlank()) View.INVISIBLE else View.VISIBLE
        }
        val list = RecyclerView(context).apply {
            layoutManager = LinearLayoutManager(context, LinearLayoutManager.HORIZONTAL, false)
            overScrollMode = View.OVER_SCROLL_NEVER
            adapter = object : RecyclerView.Adapter<RecyclerView.ViewHolder>() {
                override fun getItemCount() = pages.size
                override fun onCreateViewHolder(parent: ViewGroup, viewType: Int) = object : RecyclerView.ViewHolder(ImageView(context).apply {
                    layoutParams = RecyclerView.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
                    scaleType = ImageView.ScaleType.FIT_CENTER
                }) {}

                override fun onBindViewHolder(holder: RecyclerView.ViewHolder, position: Int) {
                    val iv = holder.itemView as ImageView
                    iv.setImageDrawable(null)
                    iv.tag = position
                    iv.contentDescription = pages[position].caption.ifBlank { "picture ${position + 1}" }
                    iv.setOnClickListener { openFullscreenImages(pages, position, kind, pdf) }
                    CanvasImages.load(context, pages[position].image, maxSide) { bmp ->
                        if (iv.tag == position && !gone) {
                            if (bmp != null) iv.setImageBitmap(bmp) else iv.setImageDrawable(null)
                        }
                    }
                }
            }
        }
        val snap = PagerSnapHelper()
        snap.attachToRecyclerView(list)
        list.addOnScrollListener(object : RecyclerView.OnScrollListener() {
            override fun onScrollStateChanged(rv: RecyclerView, newState: Int) {
                if (newState != RecyclerView.SCROLL_STATE_IDLE) return
                val v = snap.findSnapView(rv.layoutManager) ?: return
                index = rv.getChildAdapterPosition(v).coerceAtLeast(0)
                update()
            }
        })
        if (pdf != null) box.addView(look.label(pdf.name, look.code.bold, 11f, colours.text).apply {
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            setPadding(0, 0, 0, dp(4f))
        })
        frame.addView(list, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(240f)))
        frame.addView(counter, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.TOP or Gravity.END).apply { setMargins(0, dp(8f), dp(8f), 0) })
        box.addView(frame)
        // Under it, as home: the caption (6 down) on the left, save and share on the right.
        val actions = LinearLayout(context).apply { orientation = LinearLayout.HORIZONTAL; setPadding(0, dp(2f), 0, 0) }
        actions.addView(caption, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { topMargin = dp(6f) })
        fun ref(): CanvasMediaRef = if (pdf != null) CanvasMediaRef("pdf", path = pdf.path) else pages[index].image.let { CanvasMediaRef("image", it.path, it.url) }
        actions.addView(chip(R.drawable.ic_huge_download_01, "save") { save(ref()) })
        actions.addView(chip(R.drawable.ic_huge_share_01, "share") { share(ref()) })
        box.addView(actions)
        update()
        return box
    }

    private fun save(ref: CanvasMediaRef) {
        Toast.makeText(context, "saving…", Toast.LENGTH_SHORT).show()
        CanvasImages.pool.execute {
            val message = try {
                CanvasMedia.save(context, ref)
            } catch (e: Exception) {
                "couldn't save: ${e.message ?: "error"}"
            }
            main.post { Toast.makeText(context, message, Toast.LENGTH_SHORT).show() }
        }
    }

    /** The share sheet opens under overlays: the card closes first. */
    private fun share(ref: CanvasMediaRef) {
        close()
        CanvasImages.pool.execute {
            try {
                CanvasMedia.share(context, ref)
            } catch (e: Exception) {
                main.post { Toast.makeText(context, "couldn't share", Toast.LENGTH_SHORT).show() }
            }
        }
    }

    private fun openFullscreenImages(pages: List<GalleryPage>, at: Int, kind: MediaKind, pdf: CanvasBlock.Pdf?) {
        fullscreen?.dismiss()
        fullscreen = CanvasFullscreen.images(context, look, pages.map { it.image to it.caption }, at, pdf?.let { "page" }) { i ->
            if (pdf != null) CanvasMediaRef("pdf", path = pdf.path) else pages[i].image.let { CanvasMediaRef("image", it.path, it.url) }
        }.also { it.onSave = ::save; it.onShare = ::share; it.show() }
    }

    private fun openFullscreenVideo(video: CanvasVideoView) {
        fullscreen?.dismiss()
        fullscreen = CanvasFullscreen.video(context, look, video).also { it.show() }
    }

    /** Videos scrolled out of sight pause. */
    private fun pauseHiddenVideos() {
        for (v in videos) if (!v.root.getLocalVisibleRect(hit) || hit.height() < v.root.height / 3) v.pause()
    }

    // ------------------------------------------------------------------ window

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

    /** As tall as it needs (text) or as tall as it may be (any media): measured afresh after each append. */
    private fun measureLayout() {
        val (sw, sh) = screen()
        val anchor = VoicePill.anchor() ?: PillLayout.defaultPill(sizes, sw, sh).let { (x, y) -> PillRect(x, y, sizes.pillW, sizes.pillH) }
        val maxW = min(dp(420f), max(1, sw - dp(16f)))
        val media = !listing && doc.blocks.any { it !is CanvasBlock.Text && it !is CanvasBlock.Mono && it !is CanvasBlock.Notice }
        val wanted = if (media) Int.MAX_VALUE else {
            inner.measure(
                View.MeasureSpec.makeMeasureSpec(maxW, View.MeasureSpec.EXACTLY),
                View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED),
            )
            // The ScrollView in it measures unbounded: header plus everything.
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
    }

    private fun relayout() {
        if (!added || gone) return
        measureLayout()
        try {
            wm.updateViewLayout(root, params)
        } catch (e: Exception) {
            Log.w("PillViewer", "couldn't resize", e)
        }
    }

    fun add(): Boolean {
        measureLayout()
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
    private fun takeKeys(focusable: Boolean) {
        val next = ViewerFocus.withKeys(params.flags, focusable)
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
        closing = true
        videos.forEach { it.pause() }
        fullscreen?.dismiss()
        fullscreen = null
        main.removeCallbacks(unfocus)
        textActions?.finish()
        takeKeys(false)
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
        fullscreen?.dismiss()
        fullscreen = null
        videos.forEach { it.release() }
        videos.clear()
        if (added) {
            added = false
            try {
                wm.removeViewImmediate(root)
            } catch (_: Exception) {
            }
        }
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

/** A video block in the card: the picture, play/pause, a seek bar, time, sound and fullscreen; Save and Share under it. */
@SuppressLint("ViewConstructor")
private class CanvasVideoView(
    private val context: Context,
    private val look: CanvasLook,
    val video: CanvasVideo,
    private val onFullscreen: (CanvasVideoView) -> Unit,
    private val onSave: (CanvasMediaRef) -> Unit,
    private val onShare: (CanvasMediaRef) -> Unit,
) {
    private val colours = look.c
    private val main = Handler(Looper.getMainLooper())
    private fun dp(v: Float) = look.dp(v)

    var player: ExoPlayer? = null
        private set
    private var aspect = 16f / 9f
    private val texture = TextureView(context)
    private val stage = object : FrameLayout(context) {
        override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            val w = MeasureSpec.getSize(widthMeasureSpec)
            val h = (w / aspect).roundToInt().coerceIn(dp(120f), dp(420f))
            super.onMeasure(MeasureSpec.makeMeasureSpec(w, MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(h, MeasureSpec.EXACTLY))
        }
    }.apply {
        background = look.rounded(0xff000000.toInt(), 10f)
        clipToOutline = true
    }
    val controls = VideoControls(context, look, { player }, onFullscreen = { onFullscreen(this) })
    val root = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }

    init {
        stage.addView(texture, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT, Gravity.CENTER))
        stage.addView(controls.view, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        root.addView(stage)
        // Under it, as home: the title (body 13 bold) and caption (body 12, muted) 6 down on the left, save and share on the right.
        val words = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        if (video.title.isNotBlank()) words.addView(look.label(video.title, look.body.bold, 13f, colours.text).apply {
            maxLines = 2
            ellipsize = TextUtils.TruncateAt.END
        })
        if (video.caption.isNotBlank() && video.caption != video.title) words.addView(look.label(video.caption, look.body.regular, 12f, colours.muted, 17f / 12f))
        val actions = LinearLayout(context).apply { orientation = LinearLayout.HORIZONTAL; setPadding(0, dp(2f), 0, 0) }
        actions.addView(words, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { topMargin = dp(6f) })
        val ref = CanvasMediaRef("video", video.path, video.urls.singleOrNull(), video.page, video.headers)
        if (video.path != null || video.urls.size == 1) actions.addView(look.chip(R.drawable.ic_huge_download_01, "save") { onSave(ref) })
        actions.addView(look.chip(R.drawable.ic_huge_share_01, "share") { onShare(ref) })
        root.addView(actions)
        controls.view.setOnClickListener { controls.toggleShown() }
        try {
            val p = CanvasPlayback.player(context, VideoSourceSpec.from(video))
            p.setVideoTextureView(texture)
            p.addListener(object : Player.Listener {
                override fun onVideoSizeChanged(videoSize: VideoSize) {
                    if (videoSize.width > 0 && videoSize.height > 0) {
                        aspect = videoSize.width * videoSize.pixelWidthHeightRatio / videoSize.height
                        stage.requestLayout()
                    }
                }
            })
            player = p
            controls.attach()
        } catch (e: Exception) {
            controls.showError("couldn't open the video")
        }
    }

    /** Back from fullscreen: the picture comes back here. */
    fun reattach() {
        player?.setVideoTextureView(texture)
        controls.refresh()
    }

    fun pause() {
        player?.pause()
    }

    fun release() {
        controls.detach()
        player?.release()
        player = null
    }
}

/** Play/pause, seek bar, time, sound and fullscreen over a video's picture. */
private class VideoControls(
    private val context: Context,
    private val look: CanvasLook,
    private val player: () -> ExoPlayer?,
    private val onFullscreen: () -> Unit,
    fullscreenLabel: String = "⛶",
) {
    private val main = Handler(Looper.getMainLooper())
    private fun dp(v: Float) = look.dp(v)
    private val white = 0xffffffff.toInt()
    private var shown = true
    private var muted = false
    private var dragging = false

    private val center = TextView(context).apply {
        text = "▶"
        contentDescription = "play"
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 26f)
        setTextColor(white)
        gravity = Gravity.CENTER
        background = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(0x88000000.toInt()) }
        setOnClickListener { toggle() }
    }
    private val status = TextView(context).apply {
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
        setTextColor(white)
        gravity = Gravity.CENTER
        visibility = View.GONE
    }
    private val time = TextView(context).apply {
        typeface = look.code.regular
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 10.5f)
        setTextColor(white)
        text = "0:00"
    }
    private val seek = SeekBar(context).apply {
        max = 1000
        progressTintList = android.content.res.ColorStateList.valueOf(look.accent)
        thumbTintList = android.content.res.ColorStateList.valueOf(look.accent)
        progressBackgroundTintList = android.content.res.ColorStateList.valueOf(0x66ffffff)
        setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
            override fun onProgressChanged(bar: SeekBar, progress: Int, fromUser: Boolean) {
                if (fromUser) player()?.let { p -> if (p.duration > 0) time.text = label(p.duration * progress / 1000, p.duration) }
            }

            override fun onStartTrackingTouch(bar: SeekBar) {
                dragging = true
                bar.parent?.requestDisallowInterceptTouchEvent(true)
            }

            override fun onStopTrackingTouch(bar: SeekBar) {
                dragging = false
                player()?.let { p -> if (p.duration > 0) p.seekTo(p.duration * bar.progress / 1000) }
            }
        })
    }
    private val playSmall = button("▶", "play") { toggle() }
    private val sound = button("🔊", "sound") {
        muted = !muted
        player()?.volume = if (muted) 0f else 1f
        refresh()
    }
    private val full = button(fullscreenLabel, "fullscreen") { onFullscreen() }

    private val bar = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER_VERTICAL
        setPadding(dp(4f), 0, dp(4f), 0)
        background = android.graphics.drawable.GradientDrawable(
            android.graphics.drawable.GradientDrawable.Orientation.BOTTOM_TOP,
            intArrayOf(0xaa000000.toInt(), 0x00000000),
        )
        addView(playSmall)
        addView(time)
        addView(seek, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        addView(sound)
        addView(full)
    }

    val view = FrameLayout(context).apply {
        addView(center, FrameLayout.LayoutParams(dp(56f), dp(56f), Gravity.CENTER))
        addView(status, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER).apply { topMargin = dp(48f) })
        addView(bar, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(40f), Gravity.BOTTOM))
    }

    private fun button(glyph: String, what: String, onTap: () -> Unit) = TextView(context).apply {
        text = glyph
        contentDescription = what
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
        setTextColor(white)
        gravity = Gravity.CENTER
        setPadding(dp(8f), dp(6f), dp(8f), dp(6f))
        setOnClickListener { onTap() }
    }

    private val tick = object : Runnable {
        override fun run() {
            refresh()
            main.postDelayed(this, 300)
        }
    }

    private val listener = object : Player.Listener {
        override fun onEvents(player: Player, events: Player.Events) = refresh()
    }

    fun attach() {
        player()?.addListener(listener)
        main.post(tick)
    }

    fun detach() {
        main.removeCallbacks(tick)
        player()?.removeListener(listener)
    }

    private fun toggle() {
        val p = player() ?: return
        if (p.isPlaying) p.pause() else {
            if (p.playbackState == Player.STATE_ENDED) p.seekTo(0)
            p.play()
        }
        refresh()
    }

    fun toggleShown() {
        shown = !shown
        refresh()
    }

    fun showError(text: String) {
        status.text = text
        status.visibility = View.VISIBLE
        center.visibility = View.GONE
    }

    private fun label(pos: Long, dur: Long) = CanvasPlayback.time(pos) + if (dur > 0) " / " + CanvasPlayback.time(dur) else ""

    fun refresh() {
        val p = player() ?: return
        val err = CanvasPlayback.error(p)
        if (err != null) {
            showError(err)
            return
        }
        val playing = p.isPlaying
        center.text = if (p.playbackState == Player.STATE_ENDED) "↺" else "▶"
        center.visibility = if (!playing && p.playbackState != Player.STATE_BUFFERING) View.VISIBLE else View.GONE
        status.visibility = if (p.playbackState == Player.STATE_BUFFERING) View.VISIBLE else View.GONE
        if (p.playbackState == Player.STATE_BUFFERING) status.text = "loading…"
        playSmall.text = if (playing) "❚❚" else "▶"
        playSmall.contentDescription = if (playing) "pause" else "play"
        sound.text = if (muted || p.volume == 0f) "🔇" else "🔊"
        bar.visibility = if (shown || !playing) View.VISIBLE else View.GONE
        val dur = p.duration.takeIf { it > 0 } ?: 0L
        if (!dragging) {
            time.text = label(p.currentPosition, dur)
            seek.progress = if (dur > 0) (p.currentPosition * 1000 / dur).toInt() else 0
            seek.secondaryProgress = if (dur > 0) (p.bufferedPosition * 1000 / dur).toInt() else 0
        }
    }
}

/** A full-screen window over everything: pictures to swipe and pinch, or a video. */
private class CanvasFullscreen private constructor(private val context: Context, private val look: CanvasLook) {
    private val wm = context.getSystemService(WindowManager::class.java)
    private fun dp(v: Float) = look.dp(v)
    private var added = false
    var onSave: (CanvasMediaRef) -> Unit = {}
    var onShare: (CanvasMediaRef) -> Unit = {}
    private var onDismiss: () -> Unit = {}

    private val root = object : FrameLayout(context) {
        override fun dispatchKeyEvent(event: KeyEvent): Boolean {
            if (event.keyCode == KeyEvent.KEYCODE_BACK) {
                if (event.action == KeyEvent.ACTION_UP) dismiss()
                return true
            }
            return super.dispatchKeyEvent(event)
        }
    }.apply { setBackgroundColor(0xff000000.toInt()) }

    private val params = WindowManager.LayoutParams(
        WindowManager.LayoutParams.MATCH_PARENT,
        WindowManager.LayoutParams.MATCH_PARENT,
        WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
        WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
        PixelFormat.OPAQUE,
    ).apply { title = "Viewer fullscreen" }

    private fun topButton(text: String, gravity: Int, onTap: () -> Unit) = TextView(context).apply {
        this.text = text
        typeface = look.code.regular
        setTextSize(TypedValue.COMPLEX_UNIT_SP, if (text == "×") 24f else 12f)
        setTextColor(0xffffffff.toInt())
        setPadding(dp(14f), dp(10f), dp(14f), dp(10f))
        setOnClickListener { onTap() }
    }.also { root.addView(it, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, gravity).apply { topMargin = dp(28f) }) }

    fun show() {
        try {
            wm.addView(root, params)
            added = true
        } catch (e: Exception) {
            Log.w("PillViewer", "fullscreen refused", e)
        }
    }

    fun dismiss() {
        if (!added) return
        added = false
        try {
            wm.removeViewImmediate(root)
        } catch (_: Exception) {
        }
        onDismiss()
    }

    companion object {
        fun images(context: Context, look: CanvasLook, pages: List<Pair<CanvasImage, String>>, at: Int, unit: String?, ref: (Int) -> CanvasMediaRef): CanvasFullscreen {
            val f = CanvasFullscreen(context, look)
            val dm = context.resources.displayMetrics
            val maxSide = max(dm.widthPixels, dm.heightPixels)
            val counter = TextView(context).apply {
                typeface = look.code.regular
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
                setTextColor(0xffffffff.toInt())
            }
            val caption = TextView(context).apply {
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                setTextColor(0xffdddddd.toInt())
                gravity = Gravity.CENTER
                setPadding(f.dp(16f), f.dp(8f), f.dp(16f), f.dp(36f))
            }
            var index = at
            fun update() {
                counter.text = if (pages.size > 1) "${if (unit != null) "$unit " else ""}${index + 1}/${pages.size}" else ""
                caption.text = pages.getOrNull(index)?.second.orEmpty()
            }
            val list = RecyclerView(context).apply {
                layoutManager = LinearLayoutManager(context, LinearLayoutManager.HORIZONTAL, false)
                adapter = object : RecyclerView.Adapter<RecyclerView.ViewHolder>() {
                    override fun getItemCount() = pages.size
                    override fun onCreateViewHolder(parent: ViewGroup, viewType: Int) = object : RecyclerView.ViewHolder(FrameLayout(context).apply {
                        layoutParams = RecyclerView.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
                    }) {}

                    override fun onBindViewHolder(holder: RecyclerView.ViewHolder, position: Int) {
                        val box = holder.itemView as FrameLayout
                        (box.getChildAt(0) as? ZoomImageView)?.release()
                        box.removeAllViews()
                        box.tag = position
                        CanvasImages.load(context, pages[position].first, maxSide) { bmp ->
                            if (box.tag == position && bmp != null) {
                                box.removeAllViews()
                                box.addView(ZoomImageView(context, bmp), FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
                            }
                        }
                    }
                }
            }
            val snap = PagerSnapHelper()
            snap.attachToRecyclerView(list)
            list.addOnScrollListener(object : RecyclerView.OnScrollListener() {
                override fun onScrollStateChanged(rv: RecyclerView, newState: Int) {
                    if (newState != RecyclerView.SCROLL_STATE_IDLE) return
                    val v = snap.findSnapView(rv.layoutManager) ?: return
                    index = rv.getChildAdapterPosition(v).coerceAtLeast(0)
                    update()
                }
            })
            f.root.addView(list, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
            f.root.addView(caption, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.BOTTOM))
            f.root.addView(counter, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.TOP or Gravity.CENTER_HORIZONTAL).apply { topMargin = f.dp(40f) })
            f.topButton("×", Gravity.TOP or Gravity.START) { f.dismiss() }
            val actions = LinearLayout(context).apply { orientation = LinearLayout.HORIZONTAL }
            actions.addView(TextView(context).apply {
                text = "save"; typeface = look.code.regular; setTextColor(0xffffffff.toInt()); setPadding(f.dp(12f), f.dp(12f), f.dp(12f), f.dp(12f))
                setOnClickListener { f.onSave(ref(index)) }
            })
            actions.addView(TextView(context).apply {
                text = "share"; typeface = look.code.regular; setTextColor(0xffffffff.toInt()); setPadding(f.dp(12f), f.dp(12f), f.dp(12f), f.dp(12f))
                setOnClickListener { f.dismiss(); f.onShare(ref(index)) }
            })
            f.root.addView(actions, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.TOP or Gravity.END).apply { topMargin = f.dp(28f) })
            list.scrollToPosition(at)
            update()
            return f
        }

        /** The video's player draws here until it is dismissed, then back in the card. A wide video on a tall screen turns sideways. */
        fun video(context: Context, look: CanvasLook, inline: CanvasVideoView): CanvasFullscreen {
            val f = CanvasFullscreen(context, look)
            val player = inline.player
            val dm = context.resources.displayMetrics
            val sw = dm.widthPixels
            val sh = dm.heightPixels
            val vs = player?.videoSize
            val wide = vs != null && vs.width > vs.height
            val turn = wide && sh > sw
            val (stageW, stageH) = if (turn) sh to sw else sw to sh
            val aspect = if (vs != null && vs.width > 0 && vs.height > 0) vs.width * vs.pixelWidthHeightRatio / vs.height else 16f / 9f
            val (tw, th) = if (stageW / stageH.toFloat() > aspect) (stageH * aspect).roundToInt() to stageH else stageW to (stageW / aspect).roundToInt()
            val stage = FrameLayout(context)
            val texture = TextureView(context)
            stage.addView(texture, FrameLayout.LayoutParams(tw, th, Gravity.CENTER))
            val controls = VideoControls(context, look, { inline.player }, onFullscreen = { f.dismiss() }, fullscreenLabel = "⤡")
            stage.addView(controls.view, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
            controls.view.setOnClickListener { controls.toggleShown() }
            f.root.addView(stage, FrameLayout.LayoutParams(stageW, stageH, Gravity.CENTER).apply {
                if (turn) {
                    // Turned about its centre to fill the tall screen sideways.
                    leftMargin = (sw - stageW) / 2
                    topMargin = (sh - stageH) / 2
                    gravity = Gravity.TOP or Gravity.START
                }
            })
            if (turn) stage.rotation = 90f
            f.topButton("×", Gravity.TOP or Gravity.START) { f.dismiss() }
            player?.setVideoTextureView(texture)
            controls.attach()
            f.onDismiss = {
                controls.detach()
                inline.reattach()
            }
            return f
        }
    }
}

/** A picture that pinches to zoom (up to 5x), pans, and double-taps in and out; at fit, swipes pass to the gallery. */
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
        // Zoomed in (or pinching), the picture keeps the finger; at fit a swipe moves the gallery.
        val zoomed = (zoom?.zoom ?: 1f) > 1.01f
        parent?.requestDisallowInterceptTouchEvent(zoomed || e.pointerCount > 1 || scaler.isInProgress)
        scaler.onTouchEvent(e)
        if (!scaler.isInProgress) gestures.onTouchEvent(e)
        return true
    }

    override fun onDraw(canvas: Canvas) {
        val b = bitmap ?: return
        val z = zoom ?: return
        // Recycled or too big for the canvas: draw nothing rather than throw on the main thread.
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
