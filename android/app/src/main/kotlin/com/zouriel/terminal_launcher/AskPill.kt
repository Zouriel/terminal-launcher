package com.zouriel.terminal_launcher

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.text.TextPaint
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.ViewGroup
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** Where the question pill sits: its top left, and the highest its open blob may reach. */
data class AskPillSpot(val pillX: Int, val pillY: Int, val topLimit: Int)

/**
 * The question pill's place, kept free of Android so it is unit tested: fixed
 * at the bottom centre of the overlay area, the voice pill's sizes, opening
 * upwards into the voice pill's blob. It never overlaps the voice pill: when
 * that one sits where the question pill would, the question pill rises above
 * it, and an open blob stops short of a voice pill above it.
 */
object AskPillLayout {
    /** The open card's width: the voice pill's blob, a little wider for photos and buttons. */
    const val OPEN_W_DP = 340f

    /** The smallest card (one line and a button). */
    const val MIN_BODY_DP = 96f

    fun spot(s: PillSizes, screenW: Int, screenH: Int, voice: PillRect? = null, gap: Int = s.margin): AskPillSpot {
        val x = max(0, (screenW - s.pillW) / 2)
        var y = max(0, screenH - s.margin - s.pillH)
        if (voice != null) {
            val clear = PillRect(voice.x - gap, voice.y - gap, voice.w + gap * 2, voice.h + gap * 2)
            if (overlaps(clear, PillRect(x, y, s.pillW, s.pillH))) y = max(0, voice.y - gap - s.pillH)
        }
        val openW = min(screenW, s.openW)
        val openX = max(0, (screenW - openW) / 2)
        val column = PillRect(openX, 0, openW, y)
        val topLimit = if (voice != null && voice.bottom <= y && overlaps(voice, column)) {
            min(y, voice.bottom + gap)
        } else {
            0
        }
        return AskPillSpot(x, y, topLimit)
    }

    /**
     * The card's height for content [contentH] tall (padding included): at
     * least [minBody], at most what fits between [spot]'s top limit and the
     * pill (with the spring's overshoot room); taller content scrolls.
     */
    fun bodyHeight(contentH: Int, spot: AskPillSpot, minBody: Int): Int {
        val room = spot.pillY - spot.topLimit
        // body + its overshoot room (rounded up) never exceeds the room.
        val most = max(1, ((room - 1) / (1 + SLACK)).toInt())
        return contentH.coerceAtLeast(minBody).coerceAtMost(most)
    }

    /** The voice pill's [base] sizes with the question card's width and [bodyH]. */
    fun sizes(base: PillSizes, screenW: Int, bodyH: Int): PillSizes = base.copy(
        openW = min(screenW, (OPEN_W_DP * base.density).roundToInt()),
        bodyH = bodyH,
        slack = ceil(bodyH * SLACK).toInt(),
    )

    /** Room for the spring's overshoot, as a share of the card (the voice pill's is 4.2 dp of 104). */
    const val SLACK = 0.045

    fun overlaps(a: PillRect, b: PillRect): Boolean = a.x < b.right && a.right > b.x && a.y < b.bottom && a.bottom > b.y
}

/**
 * The question chip drawn in its own small window over the bubble's (see
 * [PillWindowRace]): it never moves when the bubble opens or closes, so the
 * bubble's window can grow and shrink (and move its origin) while drawing
 * nothing, and no frame shows the chip anywhere else. [AskPillView] draws
 * into it; its touches are handed to the bubble's window.
 */
@SuppressLint("ViewConstructor")
class AskChipView(context: Context) : View(context) {
    var drawer: ((Canvas, Float, Float) -> Unit)? = null

    /** Its touches, handed to the bubble's window. */
    var onTouch: ((MotionEvent) -> Boolean)? = null

    init {
        importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    override fun onDraw(canvas: Canvas) {
        drawer?.invoke(canvas, width.toFloat(), height.toFloat())
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(e: MotionEvent): Boolean = onTouch?.invoke(e) ?: false
}

/** The question pill's colours, from the launcher's theme and accent (see `setOverlayTheme`). */
data class AskPillLook(val surface: Int, val text: Int, val muted: Int, val accent: Int)

/**
 * `phone ask`'s question as a pill over other apps: the voice pill's pill and
 * blob (same sizes, spring, drawing and open/close), pinned at the bottom
 * centre; it can't be dragged or tucked. Tap: it opens upwards into the blob
 * with the question and its answer UI ([content]); tap the pill or outside to
 * close it again. Open, its window covers the overlay area (so the keyboard's
 * insets can be read and the blob sits above the keyboard) and is focusable.
 */
@SuppressLint("ViewConstructor")
class AskPillView(
    context: Context,
    private var look: AskPillLook,
    /** The answer UI (a scroll view): laid out inside the open card. */
    private val content: View,
    /** The voice pill's window, if it is showing (kept clear of). */
    private val voice: () -> PillRect?,
    /** The window should follow [windowRect] and [focusable]. */
    private val relayoutWindow: () -> Unit,
    /** Any touch on the pill or its blob (stops the attention cues). */
    private val touched: () -> Unit,
    /** Opened (true) or closed back to the pill. */
    private val openChanged: (Boolean) -> Unit,
) : ViewGroup(context), PillEffects {
    private val density = context.resources.displayMetrics.density
    private fun dp(v: Float) = v * density

    private val base = PillSizes.of(density)
    private var areaW = 0
    private var areaH = 0
    private var ime = 0
    val placement = PillPlacement(base, 1, 1)
    private val painter = PillPainter(density)
    private val ui = PillInteraction(placement, { System.nanoTime() / 1_000_000 }, this)
    private val frames = PillFrames(this, ui) { true }
    private val host = object : PillGestureHost by ui {
        override fun target(x: Float, y: Float): PillTarget = targetAt(x, y)
        override fun mute() {}
        override fun stopWork() {}
        override fun camera() {}
        override fun holdEnd(down: Boolean) {}
        override fun scheduleLongPress(on: Boolean) {}
        override fun openHistory() {}
    }
    private val gesture = PillGesture(ViewConfiguration.get(context).scaledTouchSlop.toFloat(), host)

    /** 0: calm; 1: asking for attention (the border breathes); 2: ringing (faster). */
    var attention = 1
        set(value) {
            field = value
            tick()
        }
    private val handler = Handler(Looper.getMainLooper())
    private val start = SystemClock.uptimeMillis()
    private val ticker = Runnable { invalidate(); tick() }
    private var toContent = false
    private var settledOpen = false

    // The chip in its window on top (see [AskChipView]).
    private var chipView: AskChipView? = null
    /** The chip's window is up: it draws the chip, and this window only the blob around it. */
    private var topOn = false
    /** When this window got the open (full) size (0: it hasn't). */
    private var sizedAt = 0L
    /** When the blob closed all the way (0: it hasn't yet). */
    private var closedAt = 0L
    private val tryOpen = Runnable { ui.startOpenIfReady() }

    /** The chip's own window ([chip]), drawn from here; null: this window draws the chip, as before. */
    fun setChip(chip: AskChipView?) {
        chipView?.drawer = null
        chipView = chip
        chip?.drawer = { c, w, h -> drawChip(c, w, h) }
        topOn = chip != null
        invalidate()
    }

    override fun invalidate() {
        super.invalidate()
        chipView?.invalidate()
    }

    /** Where the chip is on screen (overlay coordinates), closed or as the open blob's tab: its window sits here. */
    fun chipRect(): PillRect = placement.pillOnScreen() ?: placement.window()

    /** Told once the blob has opened all the way (focus the answer field then). */
    var onOpened: (() -> Unit)? = null

    private val label = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = Typeface.create(Typeface.MONOSPACE, Typeface.BOLD)
        textAlign = Paint.Align.LEFT
        textSize = dp(11f)
    }
    private val mark = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = dp(1.5f)
        strokeCap = Paint.Cap.ROUND
    }
    private val dot = Paint(Paint.ANTI_ALIAS_FLAG)
    private val glow = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = dp(2f)
    }

    init {
        setWillNotDraw(false)
        clipChildren = true
        addView(content)
        content.visibility = GONE
        contentDescription = "Agent question"
        ViewCompat.setOnApplyWindowInsetsListener(this) { _, insets ->
            val next = insets.getInsets(WindowInsetsCompat.Type.ime()).bottom
            if (next != ime) {
                ime = next
                layoutPill()
            }
            insets
        }
    }

    val mode: PillMode get() = placement.mode

    /** Open (or opening). */
    val opened: Boolean get() = mode == PillMode.OPEN && ui.motion.target == 1.0

    /** The window for the current look: the pill, or (open) the whole overlay area. */
    fun windowRect(): PillRect = if (mode == PillMode.OPEN) PillRect(0, 0, areaW, areaH) else placement.window()

    /** Open windows take the keyboard; the closed pill never takes focus. */
    val focusable: Boolean get() = mode == PillMode.OPEN

    fun setLook(next: AskPillLook) {
        look = next
        invalidate()
    }

    /** The overlay area (the screen less the bars) is [w] × [h]. */
    fun setArea(w: Int, h: Int) {
        if (w == areaW && h == areaH) return
        areaW = w
        areaH = h
        layoutPill()
    }

    /** The voice pill appeared, moved or went: keep clear of it. */
    fun voiceMoved() = layoutPill()

    fun open() {
        if (mode == PillMode.PILL) ui.open()
    }

    fun close() = ui.close()

    /** Opened all the way, now (no one is watching the spring). */
    fun stop() {
        handler.removeCallbacksAndMessages(null)
        frames.settleNow()
    }

    /** Has the open window's size arrived (the blob may start to grow)? */
    private val fullWindow: Boolean
        get() = areaW > 0 && width >= areaW && height > base.pillH * 2

    /** Where the open layout's window sits in this view. */
    private val offsetX: Int get() = if (mode == PillMode.OPEN && fullWindow) placement.open.window.x else 0
    private val offsetY: Int get() = if (mode == PillMode.OPEN && fullWindow) placement.open.window.y else 0

    /**
     * Places the pill (bottom centre, clear of the voice pill, above the
     * keyboard) and sizes the card for the content; the window follows.
     */
    private fun layoutPill() {
        if (areaW <= 0 || areaH <= 0) return
        val visibleH = ((if (fullWindow) min(height, areaH) else areaH) - ime).coerceAtLeast(base.pillH)
        val spot = AskPillLayout.spot(base, areaW, visibleH, voice())
        val first = AskPillLayout.sizes(base, areaW, base.bodyH)
        val pad = dp(16f).roundToInt()
        content.measure(
            MeasureSpec.makeMeasureSpec((first.openW - pad * 2).coerceAtLeast(1), MeasureSpec.EXACTLY),
            MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED),
        )
        val bodyH = AskPillLayout.bodyHeight(content.measuredHeight + pad * 2, spot, dp(AskPillLayout.MIN_BODY_DP).roundToInt())
        placement.setScreen(areaW, visibleH, AskPillLayout.sizes(base, areaW, bodyH), spot.topLimit)
        placement.pin(spot.pillX, spot.pillY, up = true)
        relayoutWindow()
        requestLayout()
        invalidate()
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        setMeasuredDimension(MeasureSpec.getSize(widthMeasureSpec), MeasureSpec.getSize(heightMeasureSpec))
        val card = contentBox()
        content.measure(
            MeasureSpec.makeMeasureSpec(max(1, card.width()), MeasureSpec.EXACTLY),
            MeasureSpec.makeMeasureSpec(max(1, card.height()), MeasureSpec.EXACTLY),
        )
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        val card = contentBox()
        content.layout(card.left, card.top, card.right, card.bottom)
        syncContent()
        ui.startOpenIfReady()
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        // The open window arrived (or the system resized it for the keyboard).
        sizedAt = if (fullWindow) SystemClock.uptimeMillis() else 0L
        removeCallbacks(tryOpen)
        if (sizedAt != 0L && topOn) postDelayed(tryOpen, PillWindowRace.SETTLE_MS + 1)
        post { layoutPill() }
        ui.startOpenIfReady()
    }

    /** The answer UI's box in this view: the fully open card less its padding. */
    private fun contentBox(): android.graphics.Rect {
        val s = placement.sizes
        val c = placement.open.card(s)
        val pad = dp(16f).roundToInt()
        val left = c.left.roundToInt() + offsetX + pad
        val top = c.top.roundToInt() + offsetY + pad
        return android.graphics.Rect(left, top, max(left + 1, c.right.roundToInt() + offsetX - pad), max(top + 1, c.bottom.roundToInt() + offsetY - pad))
    }

    private fun syncContent() {
        val show = mode == PillMode.OPEN && fullWindow && ui.motion.progress > 0.0
        val visibility = if (show) VISIBLE else GONE
        if (content.visibility != visibility) content.visibility = visibility
        val a = if (show) PillLayout.contentAlpha(ui.motion.progress) else 0f
        if (content.alpha != a) content.alpha = a
    }

    private fun targetAt(x: Float, y: Float): PillTarget {
        if (mode != PillMode.OPEN) return PillTarget.PILL
        val o = placement.open
        if (o.pill.contains(x, y)) return PillTarget.PILL
        return if (o.cardAt(placement.sizes, ui.motion.progress).contains(x, y)) PillTarget.CARD else PillTarget.NONE
    }

    private fun tick() {
        handler.removeCallbacks(ticker)
        if (attention > 0 && isAttachedToWindow && mode == PillMode.PILL) handler.postDelayed(ticker, 34L)
    }

    /**
     * When this view's first frame after attaching reached its window's surface
     * (elapsedRealtime), or Long.MIN_VALUE until then. A window is only listed to
     * accessibility once that frame is up, so the "is it hidden?" check counts from
     * here, not from addView(): a busy phone can take seconds to get there.
     */
    var drawnAtMs = Long.MIN_VALUE
        private set
    private var frameGeneration = 0

    /**
     * Android 10+: the first frame's commit (registered as the view attaches, so the
     * first draw pass picks it up). Older: the first draw, in [dispatchDraw].
     */
    private fun awaitFirstFrame() {
        val generation = ++frameGeneration
        drawnAtMs = Long.MIN_VALUE
        if (android.os.Build.VERSION.SDK_INT < android.os.Build.VERSION_CODES.Q) return
        viewTreeObserver.registerFrameCommitCallback {
            if (generation == frameGeneration && isAttachedToWindow) drawnAtMs = SystemClock.elapsedRealtime()
        }
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        awaitFirstFrame()
        ViewCompat.requestApplyInsets(this)
        tick()
    }

    override fun onDetachedFromWindow() {
        drawnAtMs = Long.MIN_VALUE
        frameGeneration++
        stop()
        super.onDetachedFromWindow()
    }

    override fun dispatchDraw(canvas: Canvas) {
        if (android.os.Build.VERSION.SDK_INT < android.os.Build.VERSION_CODES.Q && drawnAtMs == Long.MIN_VALUE && isAttachedToWindow) {
            drawnAtMs = SystemClock.elapsedRealtime()
        }
        syncContent()
        val s = placement.sizes
        val open = mode == PillMode.OPEN && fullWindow
        if (open) {
            // With the chip's window up, nothing at all while closed: the frames around this window's resize.
            if (topOn && !PillWindowRace.drawsBlob(ui.motion.progress)) {
                settledOpen = false
                return
            }
            val o = placement.open
            canvas.save()
            canvas.translate(offsetX.toFloat(), offsetY.toFloat())
            val p = painter.drawBlob(canvas, o, s, ui.motion.progress, look.surface, look.accent)
            if (!topOn) {
                val pill = o.pill
                painter.drawPillBox(canvas, pill.left, pill.top, pill.right, pill.bottom, s.pillRadius.toFloat(), look.surface, look.accent, fill = false, borderAlpha = (1f - p.toFloat()).coerceIn(0f, 1f))
                drawLabel(canvas, pill.left, pill.top, pill.right, pill.bottom, 1f)
            }
            canvas.restore()
            if (content.visibility == VISIBLE) {
                // The answer UI shows only inside the card as it grows.
                val card = o.cardAt(s, p)
                canvas.save()
                canvas.clipRect(card.left + offsetX, card.top + offsetY, card.right + offsetX, card.bottom + offsetY)
                super.dispatchDraw(canvas)
                canvas.restore()
            }
            if (!ui.motion.animating && ui.motion.progress >= 1.0) {
                if (!settledOpen) {
                    settledOpen = true
                    onOpened?.let { post(it) }
                }
            } else {
                settledOpen = false
            }
            return
        }
        settledOpen = false
        // The chip's window draws the chip.
        if (topOn) return
        // The closed pill: where it is in a full window still shrinking, else the whole window.
        val x = if (fullWindow) placement.pillX.toFloat() else 0f
        val y = if (fullWindow) placement.pillY.toFloat() else 0f
        drawClosed(canvas, x, y, 1f)
    }

    /**
     * The chip's window ([w] x [h], the pill's size): the chip, closed (with
     * its attention glow) or as the open blob's tab, its border fading as the
     * blob opens.
     */
    private fun drawChip(canvas: Canvas, w: Float, h: Float) {
        if (!topOn) return
        val open = mode == PillMode.OPEN && fullWindow
        drawClosed(canvas, 0f, 0f, if (open) (1f - ui.motion.progress.toFloat()).coerceIn(0f, 1f) else 1f)
    }

    /** The closed pill at [x], [y]: filled, its border, the attention glow (closed only) and the label. */
    private fun drawClosed(canvas: Canvas, x: Float, y: Float, borderAlpha: Float) {
        val s = placement.sizes
        val w = s.pillW.toFloat()
        val h = s.pillH.toFloat()
        painter.drawPillBox(canvas, x, y, x + w, y + h, s.pillRadius.toFloat(), look.surface, look.accent, fill = true, borderAlpha = borderAlpha)
        if (attention > 0 && mode == PillMode.PILL) {
            // Asking for attention: the border breathes in the accent.
            val period = if (attention > 1) 700f else 1400f
            val phase = ((SystemClock.uptimeMillis() - start) % period.toLong()) / period
            val k = 0.5f - 0.5f * kotlin.math.cos(phase * 2 * Math.PI).toFloat()
            glow.color = PillPainter.withAlpha(look.accent, 0.25f + 0.65f * k)
            val inset = glow.strokeWidth / 2f
            val r = min(s.pillRadius.toFloat(), h / 2f)
            canvas.drawRoundRect(x + inset, y + inset, x + w - inset, y + h - inset, r, r, glow)
        }
        drawLabel(canvas, x, y, x + w, y + h, 1f)
    }

    /** A small accent question mark in a ring, then "question", centred in the pill. */
    private fun drawLabel(canvas: Canvas, l: Float, t: Float, r: Float, b: Float, a: Float) {
        val text = "question"
        val ring = dp(6f)
        val gap = dp(6f)
        val total = ring * 2 + gap + label.measureText(text)
        val cx = (l + r) / 2f
        val cy = (t + b) / 2f
        val left = cx - total / 2f
        mark.color = PillPainter.withAlpha(look.accent, a)
        canvas.drawCircle(left + ring, cy, ring, mark)
        // A question mark: a hook and a dot.
        val hx = left + ring
        canvas.drawArc(hx - dp(2.2f), cy - dp(4.2f), hx + dp(2.2f), cy + dp(0.2f), 180f, 270f, false, mark)
        canvas.drawLine(hx, cy + dp(0.2f), hx, cy + dp(1.2f), mark)
        dot.color = mark.color
        canvas.drawCircle(hx, cy + dp(3.2f), dp(0.9f), dot)
        label.color = PillPainter.withAlpha(look.text, a)
        val fm = label.fontMetrics
        canvas.drawText(text, left + ring * 2 + gap, cy - (fm.ascent + fm.descent) / 2f, label)
    }

    // PillEffects: what the pill's behaviour needs of the view.

    override fun changed() {
        relayoutWindow()
        openChanged(mode == PillMode.OPEN)
        requestLayout()
        tick()
        invalidate()
    }

    override fun moved() {}

    override fun runFrames() {
        // Opening or closing again: a later close waits its own blank frame out.
        closedAt = 0L
        frames.start()
    }

    override fun emit(event: String) {}

    override fun canStartOpen(): Boolean = fullWindow && (!topOn || PillWindowRace.settled(sizedAt, SystemClock.uptimeMillis()))

    /** Closed all the way: this window keeps its full size until its blank frame is on screen (see [PillWindowRace]). */
    override fun holdShrink(): Boolean {
        if (!topOn || !isAttachedToWindow) return false
        val now = SystemClock.uptimeMillis()
        if (closedAt == 0L) closedAt = now
        val hold = PillWindowRace.holdShrink(closedAt, now)
        if (!hold) closedAt = 0L
        return hold
    }

    override fun hold(down: Boolean) {}

    override fun scheduleLongPress(on: Boolean) {}

    override fun openHistory() {}

    /**
     * Touches on the open card go to the answer UI; the rest is the pill's:
     * tap it to open or close; a tap off the blob closes it (not while typing:
     * the keyboard's touches arrive as outside touches).
     */
    @SuppressLint("ClickableViewAccessibility")
    override fun dispatchTouchEvent(e: MotionEvent): Boolean {
        if (e.actionMasked == MotionEvent.ACTION_OUTSIDE) {
            if (ime == 0 && findFocus() == null) gesture.onTouch(PillTouch.OUTSIDE, 0f, 0f, e.rawX, e.rawY)
            return true
        }
        if (e.actionMasked == MotionEvent.ACTION_DOWN) {
            touched()
            val x = e.x - offsetX
            val y = e.y - offsetY
            toContent = mode == PillMode.OPEN && fullWindow && ui.motion.target == 1.0 &&
                ui.motion.progress >= PillLayout.CONTROLS_FROM && targetAt(x, y) == PillTarget.CARD
        }
        if (toContent) {
            super.dispatchTouchEvent(e)
            return true
        }
        val action = when (e.actionMasked) {
            MotionEvent.ACTION_DOWN -> PillTouch.DOWN
            MotionEvent.ACTION_MOVE -> PillTouch.MOVE
            MotionEvent.ACTION_UP -> PillTouch.UP
            MotionEvent.ACTION_CANCEL -> PillTouch.CANCEL
            else -> return true
        }
        gesture.onTouch(action, e.x - offsetX, e.y - offsetY, e.rawX, e.rawY)
        if (action == PillTouch.UP) performClick()
        return true
    }

    override fun performClick(): Boolean {
        super.performClick()
        return true
    }
}
