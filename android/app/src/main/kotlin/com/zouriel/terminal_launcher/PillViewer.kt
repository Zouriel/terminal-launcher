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
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.ScaleGestureDetector
import android.view.TextureView
import android.view.View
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
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.exoplayer.ExoPlayer
import androidx.recyclerview.widget.LinearLayoutManager
import androidx.recyclerview.widget.PagerSnapHelper
import androidx.recyclerview.widget.RecyclerView
import java.io.File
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

    /** Whether a press takes keys: only one in a text card's text. */
    fun takesFocus(hasText: Boolean, inText: Boolean): Boolean = hasText && inText
}

/** Shows and closes the one over-app canvas. Main thread only. */
object PillViewer {
    private const val TAG = "PillViewer"
    private var current: PillViewerWindow? = null
    private val doc = CanvasDoc()

    val showing: Boolean get() = current != null

    /** Adds [update] to the open canvas (scrolling to it), or opens a fresh one. */
    fun show(context: Context, update: CanvasUpdate) {
        check(Looper.myLooper() == Looper.getMainLooper())
        val open = current
        if (open != null && !update.fresh && open.isOpen) {
            val first = doc.apply(update, open = true)
            open.refresh(first)
            return
        }
        open?.dismissNow()
        doc.apply(update, open = false)
        val window = PillViewerWindow(context.applicationContext, doc) { closed -> if (current === closed) current = null }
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

/** The canvas card's colours and text sizes: the launcher's theme, as the question pill uses. */
private class CanvasLook(context: Context) {
    val c = AskColors(LauncherPrefs.overlayAccent(context), LauncherPrefs.overlayTheme(context))
    val accent = c.accentTone
    val error = 0xffff8e8e.toInt()
    private val density = context.resources.displayMetrics.density
    fun dp(v: Float) = (v * density).roundToInt()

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
    private val unfocus = Runnable { setFocusable(false) }
    private val videos = mutableListOf<CanvasVideoView>()
    private val blockViews = mutableMapOf<String, View>()
    private var fullscreen: CanvasFullscreen? = null

    val isOpen: Boolean get() = added && !gone && !closing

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

    private val root = object : FrameLayout(context) {
        override fun dispatchTouchEvent(e: MotionEvent): Boolean {
            // A touch anywhere but the card closes it (and still reaches the app there).
            if (e.actionMasked == MotionEvent.ACTION_OUTSIDE) {
                close()
                return true
            }
            // Events are local to this overlay window; `layout.card` is in
            // screen coordinates. Comparing them made ordinary scroll starts
            // look like taps outside the card and dismissed text canvases.
            if (e.actionMasked == MotionEvent.ACTION_DOWN &&
                (e.x < body.left || e.x >= body.right || e.y < body.top || e.y >= body.bottom)) {
                close()
                return true
            }
            if (e.actionMasked == MotionEvent.ACTION_DOWN) {
                // A selectable TextView needs a focusable overlay before its
                // long-press can open Android's Copy action mode.  Do this on
                // the down event, not after selection has already started.
                if (selectableTextAt(column, e.rawX.toInt(), e.rawY.toInt())) setFocusable(true)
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
        background = look.rounded(colours.raised, sizes.radius / density, (colours.muted and 0x00ffffff) or 0x33000000)
        clipToOutline = true
    }

    private val inner = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
    private val titleView = TextView(context)
    private val column = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(14f), 0, dp(14f), dp(14f))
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
        inner.addView(header())
        inner.addView(scroll, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        body.addView(inner, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        root.addView(body)
        syncBlocks()
    }

    private fun hasText() = doc.blocks.any { it is CanvasBlock.Text || it is CanvasBlock.Mono }

    private fun selectableTextAt(view: View, x: Int, y: Int): Boolean = when (view) {
        is TextView -> view.isTextSelectable && view.getGlobalVisibleRect(hit) && hit.contains(x, y)
        is ViewGroup -> (0 until view.childCount).any { selectableTextAt(view.getChildAt(it), x, y) }
        else -> false
    }

    private fun header(): View {
        val row = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(14f), dp(8f), dp(4f), dp(4f))
        }
        titleView.apply {
            typeface = Typeface.create(Typeface.MONOSPACE, Typeface.BOLD)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
            setTextColor(colours.muted)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        row.addView(titleView, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        row.addView(chip("copy") { v ->
            context.getSystemService(ClipboardManager::class.java)?.setPrimaryClip(ClipData.newPlainText("canvas", markdownText()))
            (v as TextView).text = "copied"
            Toast.makeText(context, "copied", Toast.LENGTH_SHORT).show()
        })
        row.addView(TextView(context).apply {
            text = "×"
            contentDescription = "close"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 20f)
            setTextColor(colours.muted)
            setPadding(dp(10f), 0, dp(10f), dp(2f))
            setOnClickListener { close() }
        })
        return row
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

    /** Builds views for blocks it hasn't shown; drops those the doc let go. */
    private fun syncBlocks() {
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
            v.layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = dp(10f) }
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
        is CanvasBlock.Mono -> TextView(context).apply {
            text = b.text
            typeface = Typeface.MONOSPACE
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            setTextColor(colours.text)
            setTextIsSelectable(true)
        }
        is CanvasBlock.Gallery -> gallery(b.images.map { GalleryPage(it, it.caption) }, MediaKind.IMAGE, null)
        is CanvasBlock.Pdf -> gallery(b.pages.map { GalleryPage(CanvasImage(path = it), b.caption) }, MediaKind.PDF, b)
        is CanvasBlock.Video -> CanvasVideoView(context, look, b.video, ::openFullscreenVideo, ::save, ::share).also { videos += it }.root
        is CanvasBlock.Notice -> TextView(context).apply {
            text = "⚠ ${b.text}"
            typeface = Typeface.MONOSPACE
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
            setTextColor(look.error)
        }
    }

    private fun markdown(nodes: List<MdNode>): View {
        val box = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        for ((i, n) in nodes.withIndex()) {
            val v: View = when (n) {
                is MdNode.Heading -> text(n.runs, when (n.level) { 1 -> 21f; 2 -> 18f; 3 -> 16f; else -> 14.5f }, bold = true)
                is MdNode.Paragraph -> text(n.runs, 14.5f)
                is MdNode.Item -> LinearLayout(context).apply {
                    orientation = LinearLayout.HORIZONTAL
                    setPadding(dp(4f + 16f * n.depth), 0, 0, 0)
                    addView(TextView(context).apply {
                        text = n.marker
                        setTextSize(TypedValue.COMPLEX_UNIT_SP, 14.5f)
                        setTextColor(look.accent)
                        minWidth = dp(20f)
                    })
                    addView(text(n.runs, 14.5f), LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
                }
                is MdNode.Quote -> LinearLayout(context).apply {
                    orientation = LinearLayout.HORIZONTAL
                    addView(View(context).apply { setBackgroundColor(look.accent) }, LinearLayout.LayoutParams(dp(3f), ViewGroup.LayoutParams.MATCH_PARENT))
                    addView(text(n.runs, 14f, colour = colours.muted).apply { setPadding(dp(10f), dp(2f), 0, dp(2f)) }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
                }
                is MdNode.Code -> HorizontalScrollView(context).apply {
                    background = look.rounded(colours.surface, 8f, colours.border)
                    addView(TextView(context).apply {
                        text = n.text
                        typeface = Typeface.MONOSPACE
                        setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
                        setTextColor(colours.text)
                        setTextIsSelectable(true)
                        setPadding(dp(10f), dp(8f), dp(10f), dp(8f))
                    })
                }
                MdNode.Rule -> View(context).apply { setBackgroundColor(colours.border) }
                is MdNode.Table -> table(n)
            }
            val h = if (n == MdNode.Rule) max(1, dp(1f)) else ViewGroup.LayoutParams.WRAP_CONTENT
            box.addView(v, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, h).apply {
                topMargin = if (i == 0) 0 else dp(if (n is MdNode.Item && nodes[i - 1] is MdNode.Item) 2f else if (n is MdNode.Heading) 12f else 8f)
            })
        }
        return box
    }

    private fun table(t: MdNode.Table): View {
        val grid = TableLayout(context).apply { background = look.rounded(colours.surface, 6f, colours.border) }
        for ((r, row) in t.rows.withIndex()) {
            val tr = TableRow(context)
            for ((c, cell) in row.withIndex()) {
                tr.addView(text(cell, 13f, bold = r == 0).apply {
                    setPadding(dp(8f), dp(5f), dp(8f), dp(5f))
                    gravity = when (t.align.getOrNull(c)) { "r" -> Gravity.END; "c" -> Gravity.CENTER_HORIZONTAL; else -> Gravity.START }
                })
            }
            if (r == 0) tr.setBackgroundColor(colours.border)
            grid.addView(tr)
        }
        return HorizontalScrollView(context).apply { addView(grid) }
    }

    /** Inline runs as one TextView: selectable, unless it has links (then they are tappable). */
    private fun text(runs: List<MdRun>, size: Float, bold: Boolean = false, colour: Int = colours.text): TextView {
        val sb = SpannableStringBuilder()
        var links = false
        for (r in runs) {
            val start = sb.length
            sb.append(r.text)
            val end = sb.length
            val style = when {
                (r.bold || bold) && r.italic -> Typeface.BOLD_ITALIC
                r.bold || bold -> Typeface.BOLD
                r.italic -> Typeface.ITALIC
                else -> Typeface.NORMAL
            }
            if (style != Typeface.NORMAL) sb.setSpan(StyleSpan(style), start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            if (r.code) {
                sb.setSpan(TypefaceSpan("monospace"), start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                sb.setSpan(BackgroundColorSpan(colours.surface), start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            }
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
        return TextView(context).apply {
            text = sb
            setTextSize(TypedValue.COMPLEX_UNIT_SP, size)
            setTextColor(colour)
            setLineSpacing(0f, 1.2f)
            // Native selection gives the usual Copy/Select all action mode.
            // Link taps remain available through the span when not selecting.
            setTextIsSelectable(true)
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

    private fun chip(label: String, onTap: (View) -> Unit) = TextView(context).apply {
        text = label
        typeface = Typeface.MONOSPACE
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
        setTextColor(look.accent)
        setPadding(dp(10f), dp(6f), dp(10f), dp(6f))
        setOnClickListener { onTap(it) }
    }

    private data class GalleryPage(val image: CanvasImage, val caption: String)

    private enum class MediaKind { IMAGE, PDF }

    /** Pictures (or a PDF's pages) side by side: swipe, a "2/5" counter, the caption, Save and Share. */
    private fun gallery(pages: List<GalleryPage>, kind: MediaKind, pdf: CanvasBlock.Pdf?): View {
        val box = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        val frame = FrameLayout(context).apply { background = look.rounded(colours.surface, 10f); clipToOutline = true }
        val maxSide = context.resources.displayMetrics.widthPixels
        val counter = TextView(context).apply {
            typeface = Typeface.MONOSPACE
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 10.5f)
            setTextColor(colours.text)
            background = look.rounded((colours.raised and 0x00ffffff) or 0xcc000000.toInt(), 10f)
            setPadding(dp(8f), dp(3f), dp(8f), dp(3f))
        }
        val caption = TextView(context).apply {
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            setTextColor(colours.muted)
            setPadding(0, dp(6f), 0, 0)
        }
        var index = 0
        fun update() {
            val total = if (pdf != null) "page ${index + 1}/${pdf.pageCount}" else "${index + 1}/${pages.size}"
            counter.text = total
            counter.visibility = if (pages.size > 1 || pdf != null) View.VISIBLE else View.GONE
            caption.text = pages.getOrNull(index)?.caption.orEmpty()
            caption.visibility = if (caption.text.isNullOrBlank()) View.GONE else View.VISIBLE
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
        frame.addView(list, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(if (kind == MediaKind.PDF) 320f else 240f)))
        frame.addView(counter, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.TOP or Gravity.END).apply { setMargins(0, dp(8f), dp(8f), 0) })
        box.addView(frame)
        box.addView(caption)
        val actions = LinearLayout(context).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.END }
        fun ref(): CanvasMediaRef = if (pdf != null) CanvasMediaRef("pdf", path = pdf.path) else pages[index].image.let { CanvasMediaRef("image", it.path, it.url) }
        actions.addView(chip("save") { save(ref()) })
        actions.addView(chip("share") { share(ref()) })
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
        val media = doc.blocks.any { it !is CanvasBlock.Text && it !is CanvasBlock.Mono && it !is CanvasBlock.Notice }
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
        closing = true
        videos.forEach { it.pause() }
        fullscreen?.dismiss()
        fullscreen = null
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
        val label = listOf(video.title, video.caption).filter { it.isNotBlank() }.distinct().joinToString("\n")
        if (label.isNotBlank()) root.addView(TextView(context).apply {
            text = label
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            setTextColor(colours.muted)
            setPadding(0, dp(6f), 0, 0)
        })
        val actions = LinearLayout(context).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.END }
        val ref = CanvasMediaRef("video", video.path, video.urls.singleOrNull(), video.page, video.headers)
        if (video.path != null || video.urls.size == 1) actions.addView(chip("save") { onSave(ref) })
        actions.addView(chip("share") { onShare(ref) })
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

    private fun chip(label: String, onTap: () -> Unit) = TextView(context).apply {
        text = label
        typeface = Typeface.MONOSPACE
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
        setTextColor(look.accent)
        setPadding(dp(10f), dp(6f), dp(10f), dp(6f))
        setOnClickListener { onTap() }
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
        typeface = Typeface.MONOSPACE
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
        val err = CanvasPlayback.error(p.playerError)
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
        typeface = Typeface.MONOSPACE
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
                typeface = Typeface.MONOSPACE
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
                text = "save"; typeface = Typeface.MONOSPACE; setTextColor(0xffffffff.toInt()); setPadding(f.dp(12f), f.dp(12f), f.dp(12f), f.dp(12f))
                setOnClickListener { f.onSave(ref(index)) }
            })
            actions.addView(TextView(context).apply {
                text = "share"; typeface = Typeface.MONOSPACE; setTextColor(0xffffffff.toInt()); setPadding(f.dp(12f), f.dp(12f), f.dp(12f), f.dp(12f))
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
