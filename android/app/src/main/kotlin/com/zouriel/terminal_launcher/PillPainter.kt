package com.zouriel.terminal_launcher

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.view.Choreographer
import android.view.View
import kotlin.math.min

/**
 * Draws what every over-app pill shares (the voice pill and the question
 * pill): the closed pill's rounded box and the open blob growing out of it,
 * at the open amount its [BlobMotion] has reached. The pill's own content
 * (the voice wave, the question label) is drawn by its view on top.
 */
class PillPainter(private val density: Float) {
    val box = Paint(Paint.ANTI_ALIAS_FLAG)
    val border = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 1.25f * density
    }
    private val blob = Path()
    private val rect = RectF()

    /** The pill: [radius] corners, [surface] fill (when [fill]), and a 1.25 dp [borderColor] border at 35% × [borderAlpha]. */
    fun drawPillBox(
        canvas: Canvas,
        l: Float,
        t: Float,
        r: Float,
        b: Float,
        radius: Float,
        surface: Int,
        borderColor: Int,
        fill: Boolean,
        borderAlpha: Float,
    ) {
        val rr = min(radius, (b - t) / 2f)
        val bw = border.strokeWidth
        rect.set(l + bw / 2f, t + bw / 2f, r - bw / 2f, b - bw / 2f)
        if (fill) {
            box.color = surface
            canvas.drawRoundRect(rect, rr, rr, box)
        }
        if (borderAlpha > 0f) {
            border.color = withAlpha(borderColor, 0.35f * borderAlpha)
            canvas.drawRoundRect(rect, rr, rr, border)
        }
    }

    /**
     * The blob of [o] at [progress] open (clamped to the overshoot room the
     * window has), in the open window's coordinates: filled with [surface],
     * flipped (card above the pill) as [o] says, and the card's border fading
     * in once it has mostly grown. Returns the progress drawn.
     */
    fun drawBlob(canvas: Canvas, o: OpenLayout, s: PillSizes, progress: Double, surface: Int, borderColor: Int): Double {
        val p = progress.coerceAtMost(1.0 + s.slack.toDouble() / s.bodyH)
        val pieces = BlobShape.pieces(
            o.window.w.toDouble(),
            o.pillW.toDouble(),
            o.pillH.toDouble(),
            s.bodyH.toDouble(),
            o.side,
            p,
            s.radius.toDouble(),
            s.fillet.toDouble(),
            s.pillRadius.toDouble(),
            o.pillLeft.toDouble(),
        )
        blob.rewind()
        for (piece in pieces) addPiece(blob, piece)
        canvas.save()
        if (o.flipped) {
            // The card rises above the pill, as the rail's blob does.
            canvas.translate(0f, o.window.h.toFloat())
            canvas.scale(1f, -1f)
        }
        box.color = surface
        canvas.drawPath(blob, box)
        canvas.restore()
        if (pieces.size > 1 && p > 0.6) {
            val card = o.cardAt(s, p)
            val r = min(pieces[1].radius.toFloat(), min(card.right - card.left, card.bottom - card.top) / 2)
            val bw = border.strokeWidth
            border.color = withAlpha(borderColor, 0.35f * ((p.toFloat() - 0.6f) / 0.4f).coerceIn(0f, 1f))
            rect.set(card.left + bw / 2f, card.top + bw / 2f, card.right - bw / 2f, card.bottom - bw / 2f)
            canvas.drawRoundRect(rect, r, r, border)
        }
        return p
    }

    /** One blob piece, drawn clockwise so the pieces add up (zouriel_ui's `uiBlobPath`). */
    private fun addPiece(into: Path, piece: BlobPiece) {
        val l = piece.left.toFloat()
        val t = piece.top.toFloat()
        val r = piece.radius.toFloat()
        if (piece.isFillet) {
            // The inside corner at (l, t): a sliver whose curve is a circle of radius r.
            if (piece.filletSide < 0) {
                into.moveTo(l, t - r)
                into.lineTo(l, t)
                into.lineTo(l - r, t)
                into.arcTo(l - 2 * r, t - 2 * r, l, t, 90f, -90f, false)
            } else {
                into.moveTo(l + r, t)
                into.lineTo(l, t)
                into.lineTo(l, t - r)
                into.arcTo(l, t - 2 * r, l + 2 * r, t, 180f, -90f, false)
            }
            into.close()
        } else if (r > 0f) {
            into.addRoundRect(l, t, piece.right.toFloat(), piece.bottom.toFloat(), r, r, Path.Direction.CW)
        } else {
            into.addRect(l, t, piece.right.toFloat(), piece.bottom.toFloat(), Path.Direction.CW)
        }
    }

    companion object {
        fun withAlpha(color: Int, alpha: Float): Int =
            (color and 0x00ffffff) or (((color ushr 24) * alpha.coerceIn(0f, 1f)).toInt() shl 24)
    }
}

/**
 * Runs a pill's blob on display frames while it opens or closes, and makes it
 * jump to where it was going when nobody can watch ([visible] false, or the
 * view is detached). Shared by the voice pill and the question pill.
 */
class PillFrames(
    private val view: View,
    private val ui: PillInteraction,
    private val visible: () -> Boolean,
) {
    private var framing = false
    private val frame = Choreographer.FrameCallback { onFrame() }

    /** Nobody can watch it move: the blob jumps to where it was going. */
    fun settleNow() {
        if (framing) {
            Choreographer.getInstance().removeFrameCallback(frame)
            framing = false
        }
        ui.settleNow()
        view.invalidate()
    }

    fun start() {
        if (!view.isAttachedToWindow || !visible()) {
            settleNow()
            return
        }
        if (framing) return
        framing = true
        Choreographer.getInstance().postFrameCallback(frame)
    }

    private fun onFrame() {
        framing = false
        if (!view.isAttachedToWindow || !visible()) {
            settleNow()
            return
        }
        val moving = ui.frame()
        view.invalidate()
        if (moving) {
            framing = true
            Choreographer.getInstance().postFrameCallback(frame)
        }
    }
}
