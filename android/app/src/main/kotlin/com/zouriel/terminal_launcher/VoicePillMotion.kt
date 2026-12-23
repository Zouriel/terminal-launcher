package com.zouriel.terminal_launcher

import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

// The voice pill's geometry and touch handling, kept free of Android views
// so they are unit tested with real screen sizes and touch sequences.

/** A window's place on screen, in pixels. */
data class PillRect(val x: Int, val y: Int, val w: Int, val h: Int) {
    val right: Int get() = x + w
    val bottom: Int get() = y + h

    /** A point on screen falls in this window. */
    fun containsScreen(px: Float, py: Float): Boolean = px >= x && px < right && py >= y && py < bottom
}

/** The pill's sizes in pixels for one screen density. */
data class PillSizes(
    val density: Float,
    val pillW: Int,
    val pillH: Int,
    val pillRadius: Int,
    /** The open blob: its card's width, and its height below (or above) the pill. */
    val openW: Int,
    val bodyH: Int,
    /** Room in the open window for the spring's overshoot (about 4%). */
    val slack: Int,
    val radius: Int,
    val fillet: Int,
    /** The glow bar drawn at the screen edge while tucked. */
    val glowW: Int,
    val glowH: Int,
    /** The tucked handle's touch target (the whole tucked window). */
    val handleW: Int,
    val handleH: Int,
    /** Kept from the screen edge when the pill comes out of a tuck. */
    val margin: Int,
    /** Let go this close to a side and the pill tucks into it. */
    val edgeSlop: Int,
) {
    /** The open window's height: pill, card and overshoot room. */
    val openH: Int get() = pillH + bodyH + slack

    fun dp(v: Float): Float = v * density

    companion object {
        fun of(density: Float): PillSizes {
            fun dp(v: Float) = (v * density).roundToInt()
            return PillSizes(
                density = density,
                pillW = dp(120f),
                pillH = dp(27.5f),
                pillRadius = dp(10f),
                openW = dp(340f),
                bodyH = dp(104f),
                slack = dp(4.2f),
                radius = dp(16f),
                fillet = dp(8f),
                glowW = dp(6f),
                glowH = dp(64f),
                handleW = dp(28f),
                handleH = dp(72f),
                margin = dp(12f),
                edgeSlop = dp(24f),
            )
        }
    }
}

object PillLayout {
    /** The pill's window: [x], [y] (its top left) kept on screen, below [topInset]. */
    fun pillWindow(x: Int, y: Int, s: PillSizes, screenW: Int, screenH: Int, topInset: Int = 0): PillRect {
        val minY = topInset.coerceIn(0, max(0, screenH - s.pillH))
        return PillRect(
            x.coerceIn(0, max(0, screenW - s.pillW)),
            y.coerceIn(minY, max(minY, screenH - s.pillH)),
            s.pillW,
            s.pillH,
        )
    }

    /** Default placement: top centre of the overlay area, [PillSizes.margin] below [topInset]. */
    fun defaultPill(s: PillSizes, screenW: Int, screenH: Int, topInset: Int = 0): Pair<Int, Int> {
        val x = max(0, (screenW - s.pillW) / 2)
        val minY = topInset.coerceIn(0, max(0, screenH - s.pillH))
        val y = (topInset + s.margin).coerceIn(minY, max(minY, screenH - s.pillH))
        return x to y
    }

    /**
     * The tucked handle's window: flush with its side of the screen and wholly
     * on it, [PillSizes.handleW] x [PillSizes.handleH] so a thumb finds it (the
     * glow drawn in it is thinner), centred on the pill's [pillY].
     */
    fun tuckedWindow(mode: PillMode, pillY: Int, s: PillSizes, screenW: Int, screenH: Int, topInset: Int = 0): PillRect {
        val w = s.handleW.coerceAtMost(screenW)
        val minY = topInset.coerceIn(0, max(0, screenH - s.handleH))
        val y = (pillY + s.pillH / 2 - s.handleH / 2).coerceIn(minY, max(minY, screenH - s.handleH))
        val x = if (mode == PillMode.TUCKED_RIGHT) screenW - w else 0
        return PillRect(x, y, w, s.handleH)
    }

    /** Where the pill comes back out of a tuck: by its side, clear of the edge. */
    fun untuckedX(mode: PillMode, s: PillSizes, screenW: Int): Int =
        if (mode == PillMode.TUCKED_RIGHT) max(0, screenW - s.pillW - s.margin) else s.margin.coerceAtMost(max(0, screenW - s.pillW))

    /** The pill's top for a tucked handle at [handleY] (the inverse of [tuckedWindow]'s centring). */
    fun pillYForHandle(handleY: Int, s: PillSizes): Int = handleY + s.handleH / 2 - s.pillH / 2

    /**
     * The open blob's window for a pill at [pillX], [pillY]: the card centred
     * on the pill when it fits, else flush with the pill's side nearer the
     * screen edge (the blob's left or right side); below the pill, or above
     * it (flipped, as the rail's blob) when there is no room below. The pill
     * stays where it was whenever the screen allows.
     */
    fun openWindow(pillX: Int, pillY: Int, s: PillSizes, screenW: Int, screenH: Int, topInset: Int = 0, up: Boolean = false): OpenLayout {
        val w = s.openW.coerceAtMost(screenW)
        val pw = s.pillW.coerceAtMost(w)
        val px = pillX.coerceIn(0, max(0, screenW - pw))
        val centred = px - (w - pw) / 2
        val x = when {
            centred >= 0 && centred + w <= screenW -> centred
            centred < 0 && px <= s.radius && px + w <= screenW -> px
            centred < 0 -> 0
            screenW - (px + pw) <= s.radius && px + pw - w >= 0 -> px + pw - w
            else -> screenW - w
        }.coerceIn(0, max(0, screenW - w))
        val pillLeft = (px - x).coerceIn(0, max(0, w - pw))
        val side = when {
            pillLeft == 0 -> BlobSide.LEFT
            pillLeft == w - pw -> BlobSide.RIGHT
            else -> BlobSide.CENTER
        }
        val h = s.openH.coerceAtMost(screenH)
        val minPillY = topInset.coerceIn(0, max(0, screenH - s.pillH))
        val py = pillY.coerceIn(minPillY, max(minPillY, screenH - s.pillH))
        // [up]: always above the pill (the question pill sits at the bottom).
        val flipped = up || py + h > screenH
        val minWinY = topInset.coerceIn(0, max(0, screenH - h))
        val y = (if (flipped) py + s.pillH - h else py).coerceIn(minWinY, max(minWinY, screenH - h))
        return OpenLayout(PillRect(x, y, w, h), side, flipped, pillLeft, pw, s.pillH)
    }

    /**
     * The open card's controls in window coordinates: the left-aligned title &
     * subtitle baselines, and circular 44 dp mute / end buttons on the right
     * (touched in a 48 dp box around each).
     */
    fun controls(o: OpenLayout, s: PillSizes): PillControls {
        val card = o.card(s)
        val r = s.dp(22f)
        val buttonsY = card.top + s.dp(52f)
        val touch = s.dp(24f)
        fun box(x: Float) = PillBox(x - touch, buttonsY - touch, x + touch, buttonsY + touch)
        // 340 dp card, right to left: end (centre 38 dp from the right), mute
        // (92), camera (146) and, while the agent works, stop (200).
        val muteX = (card.right - s.dp(92f)).coerceAtLeast(card.left + touch)
        val endX = (card.right - s.dp(38f)).coerceAtLeast(muteX + touch * 2)
        val cameraX = (card.right - s.dp(146f)).coerceAtLeast(card.left + touch)
        val stopX = (card.right - s.dp(200f)).coerceAtLeast(card.left + touch)
        return PillControls(
            labelX = card.left + s.dp(16f),
            labelBaseline = card.top + s.dp(45f),
            mute = box(muteX),
            end = box(endX),
            stop = box(stopX),
            camera = box(cameraX),
            button = r,
            captionBaseline = card.top + s.dp(65f),
            cardTop = card.top,
        )
    }

    /**
     * The open card's text, left of mute and end. With an agent activity
     * (round 5): its title in the state's colour, its detail, then the voice
     * line; without one: the voice title and its caption as before. The
     * caption is "ending in 3/2/1" while end is held ([ending]).
     */
    fun cardLines(c: PillControls, s: PillSizes, state: VoicePillState, ending: Int?): List<PillLine> {
        val captionColor = if (ending != null) VoicePillRules.END_RED else state.subtle
        if (!state.hasActivity) {
            val caption = when {
                ending != null -> "ending in $ending"
                state.subtitle.isNotBlank() -> state.subtitle
                state.muted -> "mic muted"
                else -> "hold end to stop"
            }
            return listOf(
                PillLine(state.label, state.text, true, 13f, c.labelBaseline),
                PillLine(caption, captionColor, false, 10.5f, c.captionBaseline),
            )
        }
        val caption = when {
            ending != null -> "ending in $ending"
            state.muted -> "voice muted"
            else -> "voice ${state.label}"
        }
        val tone = if (state.activityTone != 0) state.activityTone else state.text
        val title = state.activityTitle.ifBlank { state.activity }
        return buildList {
            add(PillLine(title, tone, true, 13f, c.cardTop + s.dp(34f)))
            if (state.activityDetail.isNotBlank()) add(PillLine(state.activityDetail, state.text, false, 10.5f, c.cardTop + s.dp(52f)))
            add(PillLine(caption, captionColor, false, 10.5f, c.cardTop + s.dp(76f)))
        }
    }

    /**
     * The ready pill's text field (voice off, see [VoicePillState.idle]): from
     * the card's left to the mic, or to the stop button while the agent works
     * (stop takes the camera's place), as tall as the buttons, centred on them.
     */
    fun readyField(c: PillControls, s: PillSizes, canStop: Boolean): PillBox {
        val cardLeft = c.labelX - s.dp(16f)
        val right = (if (canStop) c.camera.left else c.mute.left) + s.dp(2f)
        val mid = c.mute.centerY
        return PillBox(cardLeft + s.dp(12f), mid - s.dp(20f), max(cardLeft + s.dp(12f), right), mid + s.dp(20f))
    }

    /**
     * The ready card's text: the agent's current (or last) activity in its
     * colour, or "agent ready", above the field; under it, the activity's
     * detail, or how to use it.
     */
    fun readyLines(c: PillControls, s: PillSizes, state: VoicePillState): List<PillLine> {
        val tone = if (state.activityTone != 0) state.activityTone else state.text
        val title = if (state.hasActivity) state.activityTitle.ifBlank { state.activity } else "agent ready"
        val caption = if (state.hasActivity && state.activityDetail.isNotBlank()) state.activityDetail else READY_HINT
        return listOf(
            PillLine(title, if (state.hasActivity) tone else state.text, true, 12f, c.cardTop + s.dp(22f)),
            PillLine(caption, state.subtle, false, 10.5f, c.cardTop + s.dp(92f)),
        )
    }

    private val AT_WORK = setOf("thinking", "running", "reading", "editing", "copying", "web", "subAgent")

    /**
     * The closed pill's text, baselines from its top ([pillH] px tall), the
     * same for a typed request, the summoned pill and voice. At work:
     * "working…" and the step it is at. Otherwise voice's state (its wave is
     * drawn under it), how the typed request ended ("done", "failed"), or
     * that the agent is ready.
     */
    fun stepLines(state: VoicePillState, density: Float, pillH: Float): List<PillLine> {
        val tone = if (state.activityTone != 0) state.activityTone else state.text
        val title = state.activityTitle.ifBlank { state.activity }
        fun two(first: String, colour: Int, second: String) = listOf(
            PillLine(first, colour, true, 9f, 10.5f * density),
            PillLine(second, state.text, false, 8.5f, 20.5f * density),
        ).filter { it.text.isNotBlank() }

        if (!state.atWork) {
            return when {
                state.on -> two(state.label, if (state.muted) state.subtle else state.tone, "")
                state.byItself -> listOf(PillLine(title.ifBlank { "done" }, tone, true, 11f, pillH / 2f + 4f * density))
                else -> listOf(PillLine("agent ready", state.text, true, 11f, pillH / 2f + 4f * density))
            }
        }
        // The microphone being off still has to show while the agent works.
        val working = if (state.on && state.muted) "working… muted" else "working…"
        // Voice can be at work with the last run's activity still here (a helper it started): then its own word.
        if (state.activity !in AT_WORK && !state.byItself) return two(working, state.tone, if (state.phase == "listening") "helper working" else "thinking")
        // Files and searches: the step is the title with its detail; a command's title says it all.
        val step = if (state.activity in AT_WORK - setOf("thinking", "running") && state.activityDetail.isNotBlank()) {
            "$title ${state.activityDetail}"
        } else {
            title
        }
        return two(working, tone, step)
    }

    const val READY_HINT = "type a request, or tap the mic to talk"

    /** What a touch at ([x], [y]) in the open window lands on, the blob [progress] open. */
    fun openTarget(o: OpenLayout, s: PillSizes, progress: Double, x: Float, y: Float, canStop: Boolean = false, ready: Boolean = false): PillTarget {
        if (o.pill.contains(x, y)) return PillTarget.PILL
        if (progress >= CONTROLS_FROM && ready) {
            // The ready pill: stop (while the agent works) where the camera is, the mic where mute is, close where end is.
            val c = controls(o, s)
            if (canStop && c.camera.contains(x, y)) return PillTarget.STOP
            if (c.mute.contains(x, y)) return PillTarget.MIC
            if (c.end.contains(x, y)) return PillTarget.CLOSE
        } else if (progress >= CONTROLS_FROM) {
            val c = controls(o, s)
            if (canStop && c.stop.contains(x, y)) return PillTarget.STOP
            if (c.camera.contains(x, y)) return PillTarget.CAMERA
            if (c.mute.contains(x, y)) return PillTarget.MUTE
            if (c.end.contains(x, y)) return PillTarget.END
        }
        return if (o.cardAt(s, progress).contains(x, y)) PillTarget.CARD else PillTarget.NONE
    }

    /** The controls take touches once the card has mostly grown. */
    const val CONTROLS_FROM = 0.6

    /** Content shows once the card has mostly grown, and goes first on the way down (the rail's fade). */
    fun contentAlpha(progress: Double): Float = ((progress - 0.45) / 0.4).coerceIn(0.0, 1.0).toFloat()
}

/** A box in a window's coordinates. */
data class PillBox(val left: Float, val top: Float, val right: Float, val bottom: Float) {
    val centerX: Float get() = (left + right) / 2
    val centerY: Float get() = (top + bottom) / 2
    fun contains(x: Float, y: Float): Boolean = x >= left && x < right && y >= top && y < bottom
}

data class PillControls(
    val labelX: Float,
    val labelBaseline: Float,
    val mute: PillBox,
    val end: PillBox,
    val stop: PillBox,
    /** The camera button: a photo for the voice agent (left of mute). */
    val camera: PillBox,
    /** The drawn buttons' radius. */
    val button: Float,
    val captionBaseline: Float,
    /** The fully open card's top, in window coordinates. */
    val cardTop: Float = 0f,
)

/** One line of the open card's text: [sizeDp] tall, at [baseline] in the window. */
data class PillLine(val text: String, val color: Int, val bold: Boolean, val sizeDp: Float, val baseline: Float)

/**
 * The open blob's window and how the blob sits in it: the pill [pillLeft] from
 * the window's left, at its top (or, [flipped], at its bottom with the card
 * above), the card along [side] as zouriel_ui's blob.
 */
data class OpenLayout(
    val window: PillRect,
    val side: BlobSide,
    val flipped: Boolean,
    val pillLeft: Int,
    val pillW: Int,
    val pillH: Int,
) {
    /** The pill in window coordinates. */
    val pill: PillBox
        get() {
            val top = if (flipped) (window.h - pillH).toFloat() else 0f
            return PillBox(pillLeft.toFloat(), top, (pillLeft + pillW).toFloat(), top + pillH)
        }

    /** The pill on screen (where the closed pill goes). */
    val pillOnScreen: PillRect
        get() = PillRect(window.x + pillLeft, window.y + pill.top.toInt(), pillW, pillH)

    /** The fully open card in window coordinates. */
    fun card(s: PillSizes): PillBox = cardAt(s, 1.0)

    /** The card at [progress] in window coordinates (zouriel_ui's card piece, flipped as drawn). */
    fun cardAt(s: PillSizes, progress: Double): PillBox {
        val pieces = BlobShape.pieces(window.w.toDouble(), pillW.toDouble(), pillH.toDouble(), s.bodyH.toDouble(), side, progress, s.radius.toDouble(), s.fillet.toDouble(), s.pillRadius.toDouble(), pillLeft.toDouble())
        if (pieces.size < 2) return PillBox(0f, 0f, 0f, 0f)
        val c = pieces[1]
        return if (flipped) {
            PillBox(c.left.toFloat(), (window.h - c.bottom).toFloat(), c.right.toFloat(), (window.h - c.top).toFloat())
        } else {
            PillBox(c.left.toFloat(), c.top.toFloat(), c.right.toFloat(), c.bottom.toFloat())
        }
    }
}

/** Where the blob's pill sits over its card (zouriel_ui's `UiBlobSide`). */
enum class BlobSide { LEFT, CENTER, RIGHT }

/**
 * One closed piece of the blob's outline (zouriel_ui's `UiBlobPiece`): a
 * rounded rectangle ([radius] > 0), a plain one, or (with [filletSide]) the
 * sliver rounding the inside corner at ([left], [top]), its size the radius,
 * the card running left (-1) or right (1) from it.
 */
data class BlobPiece(
    val left: Double,
    val top: Double,
    val right: Double,
    val bottom: Double,
    val radius: Double,
    val filletSide: Int = 0,
) {
    val isFillet: Boolean get() = filletSide != 0
}

/** zouriel_ui's blob outline (`uiBlobPieces`), ported line for line. */
object BlobShape {
    private fun lerp(a: Double, b: Double, t: Double) = a + (b - a) * t

    /**
     * [progress] 0 is the pill alone; 1 the pill as a tab on a [width] x
     * [bodyHeight] card with concave joins; between, the card grows out of
     * the pill's lower half; above 1 only the card's bottom edge moves. The
     * first piece is always the pill.
     */
    fun pieces(
        width: Double,
        pillWidth: Double,
        pillHeight: Double,
        bodyHeight: Double,
        side: BlobSide,
        progress: Double,
        radius: Double = 20.0,
        fillet: Double = 14.0,
        pillRadius: Double = pillHeight / 2,
        pillLeft: Double? = null,
    ): List<BlobPiece> {
        val w = width
        val ph = pillHeight
        val h = bodyHeight
        val pw = min(pillWidth, w)
        val p = max(0.0, progress)
        val pc = min(1.0, p)
        val rp = min(ph / 2, pillRadius)
        val x0 = pillLeft ?: when (side) {
            BlobSide.LEFT -> 0.0
            BlobSide.RIGHT -> w - pw
            BlobSide.CENTER -> (w - pw) / 2
        }
        val xr = x0 + pw
        val pieces = mutableListOf(BlobPiece(x0, 0.0, xr, ph, rp))
        if (p <= 0 || h <= 0) return pieces

        // The card: from the flat part of the pill's lower half out to the full box.
        val cx = (x0 + xr) / 2
        val l = lerp(min(x0 + rp, cx), 0.0, pc)
        val r = lerp(max(xr - rp, cx), w, pc)
        val t = lerp(rp, ph, pc)
        val b = ph + h * p
        val rb = max(0.0, minOf(radius, (b - t) / 2, (r - l) / 2))
        pieces.add(BlobPiece(l, t, r, b, rb))

        // The neck squares off the pill's lower half down to the card, one half per side.
        for (s in intArrayOf(-1, 1)) {
            val pillEdge = if (s < 0) x0 else xr
            val cardEdge = if (s < 0) l else r
            val flush = if (s < 0) x0 < 0.5 else w - xr < 0.5
            if (flush) {
                // The tab's side runs straight into the card's: cover the card's rounded corner too.
                pieces.add(BlobPiece(min(cx, cardEdge), rp, max(cx, cardEdge), t + rb, 0.0))
                continue
            }
            val shoulder = (cardEdge - pillEdge) * s
            // Never past the flat part of the card's top edge.
            val neckEdge = if (s < 0) max(pillEdge, cardEdge + rb) else min(pillEdge, cardEdge - rb)
            if ((neckEdge - cx) * s > 0 && t > rp) {
                pieces.add(BlobPiece(min(cx, neckEdge), rp, max(cx, neckEdge), t, 0.0))
            }
            val f = minOf(fillet, t - rp, shoulder - rb)
            if (f > 0.05) pieces.add(BlobPiece(pillEdge, t, pillEdge + f, t + f, f, s))
        }
        return pieces
    }
}

/**
 * The pill's window jumps in place when it opens or closes: its left edge
 * moves by half the card's extra width as it grows to the open blob (and back
 * when it shrinks to the pill), while the blob drawn in it stays put on
 * screen. WindowManager animates any move of a shown window's origin
 * (`WindowState.startMoveAnimation`, ~250 ms), sliding the whole drawn pill
 * from the old origin to the new one: it opened shifted right by
 * (openW - pillW) / 2 and slid left, and closed shifted left and slid right.
 * The pill draws its own motion, so its window asks for no move animation
 * (the hidden `PRIVATE_FLAG_NO_MOVE_ANIMATION`, 1 << 6 since Android 4.4).
 */
object OverlayMoves {
    const val PRIVATE_FLAG_NO_MOVE_ANIMATION = 1 shl 6

    fun withoutMoveAnimation(privateFlags: Int): Int = privateFlags or PRIVATE_FLAG_NO_MOVE_ANIMATION
}

/**
 * With the slide gone, one frame still jumps: when the window's origin moves
 * as it grows or shrinks, the compositor can show its new buffer at the old
 * origin (opening) or its old buffer at the new origin (closing) for a frame,
 * putting the pill (openW - pillW) / 2 to the right. Nothing the app sets
 * syncs the two, so the pill is drawn by a second window on top (its
 * touches handed to the first) that never changes origin when the blob opens or closes
 * ([PillPlacement.pillOnScreen]), and the blob's window draws nothing in the
 * frames around its own resize: none at the pill's size, none at progress 0,
 * and its growth starts [SETTLE_MS] after the open frame arrives, its shrink
 * [SETTLE_MS] after it closed.
 */
object PillWindowRace {
    /** Two or more display frames: the blank buffer is on screen before (closing) or after (opening) the resize. */
    const val SETTLE_MS = 40L

    /** The blob's window has had its open size for long enough to draw on it. */
    fun settled(sizedAtMs: Long, nowMs: Long): Boolean = sizedAtMs > 0L && nowMs - sizedAtMs >= SETTLE_MS

    /** Closed since [closedAtMs] (0: not yet): the window keeps its open size until its blank frame has shown. */
    fun holdShrink(closedAtMs: Long, nowMs: Long): Boolean = closedAtMs == 0L || nowMs - closedAtMs < SETTLE_MS

    /** The blob's window draws its blob only once it has grown past nothing (the pill alone is the window on top's). */
    fun drawsBlob(progress: Double): Boolean = progress > 0.0
}

/** Prevents a WindowManager resize race from stretching either visual state. */
object PillDrawGuard {
    fun keepClosedPill(mode: PillMode, width: Int, height: Int, s: PillSizes, o: OpenLayout): Boolean =
        mode == PillMode.OPEN && (width != o.window.w || height != o.window.h)

    fun keepOpenLayout(mode: PillMode, width: Int, height: Int, s: PillSizes, o: OpenLayout): Boolean =
        mode == PillMode.PILL && (width != s.pillW || height != s.pillH)
}

/**
 * The blob's spring (zouriel_ui's blob toast and the rail's `blobSpring`:
 * mass 1, stiffness 260, damping 24), solved as Flutter's SpringSimulation
 * does, from [start] to [end] with [velocity] (units per second); time in
 * seconds.
 */
class BlobSpring(
    start: Double,
    val end: Double,
    velocity: Double = 0.0,
    mass: Double = MASS,
    stiffness: Double = STIFFNESS,
    damping: Double = DAMPING,
) {
    private val kind: Int
    private val r1: Double
    private val r2: Double
    private val w: Double
    private val c1: Double
    private val c2: Double

    init {
        val distance = start - end
        val cmk = damping * damping - 4 * mass * stiffness
        when {
            cmk > 0 -> {
                kind = OVER
                r1 = (-damping - sqrt(cmk)) / (2 * mass)
                r2 = (-damping + sqrt(cmk)) / (2 * mass)
                c2 = (velocity - r1 * distance) / (r2 - r1)
                c1 = distance - c2
                w = 0.0
            }
            cmk < 0 -> {
                kind = UNDER
                w = sqrt(4 * mass * stiffness - damping * damping) / (2 * mass)
                r1 = -(damping / 2 / mass)
                r2 = 0.0
                c1 = distance
                c2 = (velocity - r1 * distance) / w
            }
            else -> {
                kind = CRITICAL
                r1 = -damping / (2 * mass)
                r2 = 0.0
                w = 0.0
                c1 = distance
                c2 = velocity - r1 * distance
            }
        }
    }

    /** Offset from [end] at [t] seconds. */
    private fun offset(t: Double): Double = when (kind) {
        OVER -> c1 * exp(r1 * t) + c2 * exp(r2 * t)
        UNDER -> exp(r1 * t) * (c1 * cos(w * t) + c2 * sin(w * t))
        else -> (c1 + c2 * t) * exp(r1 * t)
    }

    fun x(t: Double): Double = end + offset(t)

    fun dx(t: Double): Double = when (kind) {
        OVER -> c1 * r1 * exp(r1 * t) + c2 * r2 * exp(r2 * t)
        UNDER -> {
            val power = exp(r1 * t)
            val cosine = cos(w * t)
            val sine = sin(w * t)
            power * (c2 * w * cosine - c1 * w * sine) + r1 * power * (c2 * sine + c1 * cosine)
        }
        else -> {
            val power = exp(r1 * t)
            r1 * (c1 + c2 * t) * power + c2 * power
        }
    }

    /** At rest: within Flutter's default tolerance (1e-3) of [end], and as slow. */
    fun isDone(t: Double): Boolean = abs(offset(t)) < TOLERANCE && abs(dx(t)) < TOLERANCE

    companion object {
        const val MASS = 1.0
        const val STIFFNESS = 260.0
        const val DAMPING = 24.0
        const val TOLERANCE = 1e-3
        private const val OVER = 1
        private const val UNDER = 2
        private const val CRITICAL = 3
    }
}

/**
 * The blob's open amount over time, as the rail's blob runs it: a spring to
 * 1 to open, to 0 to close; a close never bounces (it stops at the pill), a
 * retarget mid-way keeps the velocity. Times in milliseconds.
 */
class BlobMotion {
    var progress = 0.0
        private set
    var target = 0.0
        private set
    private var spring: BlobSpring? = null
    private var startMs = 0L

    val animating: Boolean get() = spring != null

    /** Fully closed and still: the window can go back to the pill. */
    val closed: Boolean get() = spring == null && target == 0.0 && progress <= 0.0

    /** Spring towards [to] (1 open, 0 closed) from where it is now. */
    fun to(to: Double, nowMs: Long) {
        if (to == target && (spring != null || progress == to)) return
        val velocity = spring?.dx((nowMs - startMs) / 1000.0) ?: 0.0
        target = to
        spring = BlobSpring(progress, to, velocity)
        startMs = nowMs
    }

    /** One frame at [nowMs]; true while it is still moving. */
    fun frame(nowMs: Long): Boolean {
        val s = spring ?: return false
        val t = (nowMs - startMs).coerceAtLeast(0) / 1000.0
        val x = s.x(t)
        if (target == 0.0 && x <= 0.0) {
            // Closing stops when it reaches the pill.
            snap()
            return false
        }
        if (s.isDone(t)) {
            snap()
            return false
        }
        progress = x
        return true
    }

    /** Straight to the target, still (hidden, detached or the screen off: nothing to watch). */
    fun snap() {
        spring = null
        progress = target
    }
}

/**
 * Where the pill is and how it looks (pill, open, tucked), and the window that
 * follows from it. [PillOverlayWindow] applies [window] to its layout params.
 */
class PillPlacement(private var s: PillSizes, screenW: Int, screenH: Int, topInset: Int = 0) {
    var screenW = screenW
        private set
    var screenH = screenH
        private set
    var topInset = topInset
        private set
    var mode = PillMode.PILL
        private set

    /**
     * Pinned (the question pill at the bottom centre): it stays where [pin]
     * put it; drags and tucks do nothing.
     */
    var pinned = false
        private set

    /** The blob always opens above the pill (see [PillLayout.openWindow]). */
    var opensUp = false
        private set

    /** The pill's top left on screen (may sit past an edge mid-drag). */
    var pillX = PillLayout.defaultPill(s, screenW, screenH, topInset).first
        private set
    var pillY = PillLayout.defaultPill(s, screenW, screenH, topInset).second
        private set

    val sizes: PillSizes get() = s

    /** The window for the current look, wholly on screen. */
    fun window(): PillRect = when (mode) {
        PillMode.PILL -> PillLayout.pillWindow(pillX, pillY, s, screenW, screenH, topInset)
        PillMode.TUCKED_LEFT, PillMode.TUCKED_RIGHT -> PillLayout.tuckedWindow(mode, pillY, s, screenW, screenH, topInset)
        PillMode.OPEN -> open.window
    }

    /** The open blob's layout (valid while [mode] is OPEN). */
    var open: OpenLayout = PillLayout.openWindow(pillX, pillY, s, screenW, screenH, topInset)
        private set

    /**
     * The pill on screen, closed or open (the open blob's tab): the window
     * on top that draws it ([PillWindowRace]) sits here. Null while tucked.
     */
    fun pillOnScreen(): PillRect? = when (mode) {
        PillMode.PILL -> PillLayout.pillWindow(pillX, pillY, s, screenW, screenH, topInset)
        PillMode.OPEN -> open.pillOnScreen
        PillMode.TUCKED_LEFT, PillMode.TUCKED_RIGHT -> null
    }

    /** The screen turned or changed size: the pill stays on it. */
    fun setScreen(w: Int, h: Int, sizes: PillSizes = s, topInset: Int = this.topInset) {
        screenW = w
        screenH = h
        s = sizes
        this.topInset = topInset
        if (mode == PillMode.PILL || mode == PillMode.OPEN) {
            val r = PillLayout.pillWindow(pillX, pillY, s, w, h, topInset)
            pillX = r.x
            pillY = r.y
            if (mode == PillMode.OPEN) open = PillLayout.openWindow(pillX, pillY, s, w, h, topInset, opensUp)
        } else {
            val minY = topInset.coerceIn(0, max(0, h - s.pillH))
            pillY = pillY.coerceIn(minY, max(minY, h - s.pillH))
        }
    }

    /**
     * Puts the pill at [x], [y] and keeps it there (see [pinned]); an open
     * blob is laid out again around it.
     */
    fun pin(x: Int, y: Int, up: Boolean = false) {
        pinned = true
        opensUp = up
        if (mode == PillMode.TUCKED_LEFT || mode == PillMode.TUCKED_RIGHT) mode = PillMode.PILL
        val r = PillLayout.pillWindow(x, y, s, screenW, screenH, topInset)
        pillX = r.x
        pillY = r.y
        if (mode == PillMode.OPEN) open = PillLayout.openWindow(pillX, pillY, s, screenW, screenH, topInset, opensUp)
    }

    fun open() {
        if (mode != PillMode.PILL) return
        val r = PillLayout.pillWindow(pillX, pillY, s, screenW, screenH, topInset)
        pillX = r.x
        pillY = r.y
        open = PillLayout.openWindow(pillX, pillY, s, screenW, screenH, topInset, opensUp)
        mode = PillMode.OPEN
    }

    /** Closed (the blob is the pill again): the window is the pill's, where the open pill was. */
    fun close() {
        if (mode != PillMode.OPEN) return
        val pill = open.pillOnScreen
        pillX = pill.x
        pillY = pill.y
        mode = PillMode.PILL
    }

    fun untuck() {
        if (pinned) return
        if (mode != PillMode.TUCKED_LEFT && mode != PillMode.TUCKED_RIGHT) return
        pillX = PillLayout.untuckedX(mode, s, screenW)
        mode = PillMode.PILL
    }

    /** A drag began: a tucked pill comes out at its edge, under the finger. */
    fun dragStart() {
        if (pinned) return
        when (mode) {
            PillMode.TUCKED_LEFT -> pillX = 0
            PillMode.TUCKED_RIGHT -> pillX = max(0, screenW - s.pillW)
            else -> {}
        }
        if (mode != PillMode.OPEN) mode = PillMode.PILL
    }

    fun dragBy(dx: Int, dy: Int) {
        if (pinned) return
        val minY = topInset.coerceIn(0, max(0, screenH - s.pillH))
        pillX = (pillX + dx).coerceIn(-s.pillW / 2, screenW - s.pillW / 2)
        pillY = (pillY + dy).coerceIn(minY, max(minY, screenH - s.pillH))
    }

    fun dragEnd(from: PillMode) {
        if (pinned) return
        val (m, x) = VoicePillRules.release(from, pillX, s.pillW, screenW, s.edgeSlop, s.margin)
        mode = m
        if (m == PillMode.PILL) pillX = x
    }
}

/** What [PillInteraction] needs done on the Android side. */
interface PillEffects {
    /** The look or place changed: the window follows, and it redraws. */
    fun changed()

    /** Only the place changed (a drag). */
    fun moved()

    /** The blob is moving: call [PillInteraction.frame] on display frames until it says stop. */
    fun runFrames()
    fun emit(event: String)

    /** True only after WindowManager has delivered the requested open frame. */
    fun canStartOpen(): Boolean = true

    /**
     * Closed all the way, but the window must not shrink yet (true): asked
     * on each display frame until false (see [PillWindowRace]).
     */
    fun holdShrink(): Boolean = false

    /** Start (true) or stop the hold-to-end countdown. */
    fun hold(down: Boolean)

    /** Start (true) or cancel (false) the long-press timer to open history. */
    fun scheduleLongPress(on: Boolean)

    /** Long press on the pill body: history, in a card out of the pill over the app in front. */
    fun openHistory()
}

/**
 * What the pill does with taps, drags and holds ([PillGesture]'s host): opens
 * into the blob on the spring and closes back to the pill (its window shrinks
 * only once closed), comes out of a tuck, moves, mutes, holds to end. [now]
 * is the frame clock in milliseconds.
 */
class PillInteraction(
    val placement: PillPlacement,
    private val now: () -> Long,
    private val fx: PillEffects,
    /** The agent did something (its activity shows on the card): a tap on the card opens it in full. */
    private val hasActivity: () -> Boolean = { false },
    /** The ready pill (voice off): mic and close instead of mute and end. */
    private val ready: () -> Boolean = { false },
    /** A tap outside (or Back while typing) takes the ready pill away, not just closes it. */
    private val dismissible: () -> Boolean = { false },
    /** Pushed up off the top of the screen, the pill is put away (one that came up by itself). */
    private val swipesAway: () -> Boolean = { false },
    // Last: callers pass it as a trailing lambda.
    private val canStop: () -> Boolean = { false },
) : PillGestureHost {
    val motion = BlobMotion()
    private var pendingOpen = false

    /** How far the drag went on up once the pill was at the top. */
    private var pushedUp = 0

    override val mode: PillMode get() = placement.mode

    override fun target(x: Float, y: Float): PillTarget = when (mode) {
        PillMode.PILL -> PillTarget.PILL
        PillMode.TUCKED_LEFT, PillMode.TUCKED_RIGHT -> PillTarget.HANDLE
        // Closing: nothing on the card answers any more.
        PillMode.OPEN -> if (motion.target == 0.0) {
            if (placement.open.pill.contains(x, y)) PillTarget.PILL else PillTarget.CARD
        } else {
            PillLayout.openTarget(placement.open, placement.sizes, motion.progress, x, y, canStop(), ready())
        }
    }

    override fun open() {
        if (mode == PillMode.TUCKED_LEFT || mode == PillMode.TUCKED_RIGHT) return
        if (mode == PillMode.PILL) {
            placement.open()
            fx.changed()
        }
        pendingOpen = true
        startOpenIfReady()
    }

    fun startOpenIfReady() {
        if (pendingOpen && mode == PillMode.OPEN && fx.canStartOpen()) {
            pendingOpen = false
            motion.to(1.0, now())
            fx.runFrames()
        }
    }

    override fun close() {
        if (mode != PillMode.OPEN) return
        pendingOpen = false
        fx.hold(false)
        motion.to(0.0, now())
        fx.runFrames()
    }

    override fun toggle() = if (mode == PillMode.OPEN && motion.target == 0.0) open() else close()

    override fun untuck() {
        placement.untuck()
        fx.changed()
    }

    override fun mute() = fx.emit("voicePill:mute")

    override fun stopWork() = fx.emit("voicePill:stop")

    /** The ready pill's mic: voice mode comes on, as the voice button turns it on. */
    override fun mic() = fx.emit(VoicePillEvents.VOICE)

    /** The ready pill's close (X): it goes. */
    override fun dismiss() {
        fx.hold(false)
        fx.emit(VoicePillEvents.DISMISS)
    }

    /** A tap outside the open pill: the ready pill goes when nothing is running, else it only closes. */
    override fun outside() {
        if (mode != PillMode.OPEN) return
        if (dismissible()) dismiss() else close()
    }

    /**
     * A tap on the open card: as on home, the agent's full message (its
     * current or last answer) opens out of the pill; with nothing to show the
     * card just closes.
     */
    override fun openFull() {
        val any = hasActivity()
        close()
        if (any) fx.emit("voicePill:full")
    }

    /** The camera opens full screen over the app: the blob closes behind it. */
    override fun camera() {
        fx.emit("voicePill:camera")
        close()
    }

    override val draggable: Boolean get() = !placement.pinned

    override fun holdEnd(down: Boolean) = fx.hold(down)

    override fun scheduleLongPress(on: Boolean) = fx.scheduleLongPress(on)

    override fun openHistory() {
        pendingOpen = false
        if (mode == PillMode.OPEN) {
            fx.hold(false)
            motion.to(0.0, now())
            motion.snap()
            placement.close()
            fx.changed()
        }
        fx.openHistory()
    }

    override fun dragStart() {
        pushedUp = 0
        placement.dragStart()
        fx.changed()
    }

    override fun dragBy(dx: Int, dy: Int) {
        val y = placement.pillY
        placement.dragBy(dx, dy)
        pushedUp = if (dy > 0) 0 else pushedUp - (dy - (placement.pillY - y))
        fx.moved()
    }

    override fun dragEnd(from: PillMode) {
        placement.dragEnd(from)
        fx.changed()
        if (swipesAway() && mode == PillMode.PILL && pushedUp >= placement.sizes.dp(SWIPE_AWAY_DP)) dismiss()
    }

    companion object {
        const val SWIPE_AWAY_DP = 16f
    }

    /** One display frame; true while the blob still moves, or waits to shrink its window (ask for another). */
    fun frame(): Boolean {
        val moving = motion.frame(now())
        if (moving) return true
        if (mode == PillMode.OPEN && motion.closed && fx.holdShrink()) return true
        finishClose()
        return false
    }

    /** Nobody can watch it move (hidden, detached, screen off): it jumps to where it was going. */
    fun settleNow() {
        if (!motion.animating) return
        motion.snap()
        finishClose()
    }

    /** Closed all the way: the window goes back to the pill. */
    private fun finishClose() {
        if (mode == PillMode.OPEN && motion.closed) {
            placement.close()
            fx.changed()
        }
    }
}

/** What a touch in the pill's window landed on. */
enum class PillTarget { NONE, PILL, HANDLE, MUTE, STOP, END, CARD, CAMERA, MIC, CLOSE }

/** Events the pill sends Flutter beyond voice's own (`voicePill:mute`, `voicePill:end`, ...). */
object VoicePillEvents {
    /** The ready pill's mic: voice mode on. */
    const val VOICE = "voicePill:voice"

    /** The ready pill was put away (close, a tap outside, Back). */
    const val DISMISS = "voicePill:dismiss"

    /** A request typed into the ready pill, for the home agent: `voicePill:send:<text>`. */
    const val SEND_PREFIX = "voicePill:send:"

    /** The side button with the screen on: the ready pill over the app in front. */
    const val READY = "assistReady"

    /** The side button with the launcher in front: its home bar takes the request. */
    const val READY_HOME = "assistReady:home"

    /** The event for a typed request; null for nothing but blanks. */
    fun send(text: String): String? = text.trim().takeIf { it.isNotEmpty() }?.let { SEND_PREFIX + it }
}

/** The touch events the pill's view receives (MotionEvent actions). */
enum class PillTouch { DOWN, MOVE, UP, CANCEL, OUTSIDE }

/** What [PillGesture] asks of the pill. */
interface PillGestureHost {
    val mode: PillMode

    /** What is at ([x], [y]) in the window. */
    fun target(x: Float, y: Float): PillTarget
    fun open()
    fun close()

    /** The pill tapped while open: closes it, or re-opens it while it closes. */
    fun toggle()

    /** Out of a tuck, back to the pill. */
    fun untuck()
    fun mute()
    fun stopWork() {}

    /** The ready pill's mic. */
    fun mic() {}

    /** The ready pill's close. */
    fun dismiss() {}

    /** A tap outside the pill's window (or in it, off the drawn blob). */
    fun outside() {
        if (mode == PillMode.OPEN) close()
    }

    /** The camera button: take a photo for the agent. */
    fun camera() {}

    /** A tap on the open card's text: the full message (or just close). */
    fun openFull() = close()

    /** False for a pill pinned in place (the question pill): no drag, no tuck. */
    val draggable: Boolean get() = true

    /** A swipe down on the open card closes it, as on home (not on the question pill). */
    val swipeDownCloses: Boolean get() = draggable

    /** Opening waits for the asynchronous window frame to arrive. */
    fun canStartOpen(): Boolean = true

    /** End pressed (true) or let go (false); held long enough, voice ends. */
    fun holdEnd(down: Boolean)

    /** Long-press timer: start (true) or cancel (false). */
    fun scheduleLongPress(on: Boolean) {}

    /** Long press on the pill body: open the launcher with the history blob open. */
    fun openHistory() {}

    /** A drag began (out of a tuck: the pill comes out under the finger). */
    fun dragStart()
    fun dragBy(dx: Int, dy: Int)

    /** The drag ended (let go, or taken by the system); [from] is the mode it began in. */
    fun dragEnd(from: PillMode)
}

/**
 * Turns the pill window's touches into taps, drags and holds. Tap the pill: it
 * opens (the agent's current or last activity, mute, end); long-press the
 * pill body or tucked handle: opens the launcher with history; tap a tucked
 * handle: it comes out; drag either: it moves and settles; open, tap
 * mute or hold end (3 s ring on the end control only); a tap outside the open
 * pill closes it.
 */
class PillGesture(
    private val slop: Float,
    private val host: PillGestureHost,
    /** Pixels per dp (home's swipe-down thresholds are in dp). */
    private val dp: Float = slop / 8f,
    private val clockMs: () -> Long = { System.nanoTime() / 1_000_000 },
) {
    companion object {
        /** Home's "swipe down to close" (RailBlob): a drag down this far, or a fling this fast. */
        const val CLOSE_DRAG_DP = 48f
        const val CLOSE_FLING_DP_S = 200f
    }

    /** The open card's downward drag (dp, reset when it goes up) and the last move's speed. */
    private var dragDown = 0f
    private var lastMoveMs = 0L
    private var downSpeed = 0f

    private var downX = 0f
    private var downY = 0f
    private var lastX = 0f
    private var lastY = 0f
    private var target = PillTarget.NONE
    private var from = PillMode.PILL
    private var dragging = false
    private var holding = false
    private var longPressPending = false
    private var tracking = false

    /** A pinned pill was swiped across, not tapped: the touch does nothing. */
    private var swiped = false

    private fun cancelLongPress() {
        if (!longPressPending) return
        longPressPending = false
        host.scheduleLongPress(false)
    }

    /** Long-press timer fired: open history when still holding still on the pill body. */
    fun onLongPress(): Boolean {
        if (!tracking || dragging || holding || !longPressPending) return false
        cancelLongPress()
        tracking = false
        host.openHistory()
        return true
    }

    fun onTouch(action: PillTouch, x: Float, y: Float, rawX: Float, rawY: Float): Boolean {
        when (action) {
            PillTouch.OUTSIDE -> {
                cancelLongPress()
                host.outside()
            }
            PillTouch.DOWN -> {
                cancelLongPress()
                downX = rawX
                downY = rawY
                lastX = rawX
                lastY = rawY
                dragging = false
                holding = false
                swiped = false
                dragDown = 0f
                downSpeed = 0f
                lastMoveMs = clockMs()
                from = host.mode
                target = host.target(x, y)
                tracking = true
                when (from) {
                    PillMode.PILL -> {
                        longPressPending = true
                        host.scheduleLongPress(true)
                    }
                    PillMode.OPEN -> when (target) {
                        PillTarget.END -> {
                            holding = true
                            host.holdEnd(true)
                        }
                        PillTarget.STOP -> {}
                        // In the window but off the drawn blob: as a tap outside.
                        PillTarget.NONE -> {
                            tracking = false
                            host.outside()
                        }
                        PillTarget.PILL, PillTarget.CARD -> {
                            longPressPending = true
                            host.scheduleLongPress(true)
                        }
                        else -> {}
                    }
                    PillMode.TUCKED_LEFT, PillMode.TUCKED_RIGHT -> {
                        longPressPending = true
                        host.scheduleLongPress(true)
                    }
                }
            }
            PillTouch.MOVE -> {
                if (!tracking || holding) return true
                val movedPastSlop = abs(rawX - downX) > slop || abs(rawY - downY) > slop
                if (!dragging && from != PillMode.OPEN && movedPastSlop && !host.draggable) {
                    cancelLongPress()
                    swiped = true
                } else if (!dragging && from != PillMode.OPEN && movedPastSlop) {
                    cancelLongPress()
                    dragging = true
                    host.dragStart()
                } else if (from == PillMode.OPEN && (movedPastSlop || swiped)) {
                    // A drag on the open card isn't a tap on it; down far or fast enough, it closes.
                    cancelLongPress()
                    swiped = true
                    val dy = (rawY - lastY) / dp
                    val t = clockMs()
                    dragDown = if (dy > 0) dragDown + dy else 0f
                    downSpeed = if (t > lastMoveMs) dy * 1000f / (t - lastMoveMs) else downSpeed
                    lastMoveMs = t
                    lastY = rawY
                }
                if (dragging) {
                    val dx = (rawX - lastX).toInt()
                    val dy = (rawY - lastY).toInt()
                    if (dx != 0 || dy != 0) host.dragBy(dx, dy)
                    lastX += dx
                    lastY += dy
                }
            }
            PillTouch.UP, PillTouch.CANCEL -> {
                cancelLongPress()
                if (!tracking) return true
                tracking = false
                if (holding) {
                    // Let go before the ring closed: nothing ends.
                    holding = false
                    host.holdEnd(false)
                    return true
                }
                if (dragging) {
                    dragging = false
                    host.dragEnd(from)
                    return true
                }
                if (action == PillTouch.UP && swiped && from == PillMode.OPEN && host.swipeDownCloses &&
                    (dragDown > CLOSE_DRAG_DP || downSpeed > CLOSE_FLING_DP_S)) {
                    host.close()
                    return true
                }
                if (action == PillTouch.CANCEL || swiped) return true
                when (from) {
                    PillMode.PILL -> host.open()
                    PillMode.TUCKED_LEFT, PillMode.TUCKED_RIGHT -> host.untuck()
                    PillMode.OPEN -> when (target) {
                        PillTarget.MUTE -> host.mute()
                        PillTarget.STOP -> host.stopWork()
                        PillTarget.CAMERA -> host.camera()
                        PillTarget.MIC -> host.mic()
                        PillTarget.CLOSE -> host.dismiss()
                        PillTarget.END -> {}
                        PillTarget.PILL -> host.toggle()
                        PillTarget.CARD -> host.openFull()
                        else -> host.close()
                    }
                }
            }
        }
        return true
    }
}
