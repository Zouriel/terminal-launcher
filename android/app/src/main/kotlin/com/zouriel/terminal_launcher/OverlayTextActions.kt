package com.zouriel.terminal_launcher

import android.graphics.Rect
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.util.TypedValue
import android.view.ActionMode
import android.view.Menu
import android.view.MenuInflater
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.PopupMenu
import android.widget.TextView
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Where the selection bar goes: above the selection; else below it, clear of
 * the end handle ([handle] tall: the handles are windows of their own, so a
 * bar under one can't be pressed); else (the selection fills the card, as
 * after Select all) in the middle of the card: clear of both handles, and of
 * the pill over the card's top edge (also a window of its own).
 */
object TextActionsPlace {
    fun y(selTop: Int, selBottom: Int, barH: Int, hostH: Int, gap: Int, handle: Int = 0): Int {
        val above = selTop - gap - barH
        if (above >= 0) return above
        val below = selBottom + gap + handle
        if (below + barH <= hostH) return below
        return max(0, (hostH - barH) / 2)
    }

    fun x(selLeft: Int, selRight: Int, barW: Int, hostW: Int): Int =
        min(max(0, hostW - barW), max(0, (selLeft + selRight) / 2 - barW / 2))
}

/**
 * The floating Copy / Select all bar for selected text in an overlay window.
 * Android draws that bar from an activity's DecorView; an overlay window has
 * none, so the text's long press selected a word with no bar and no way to
 * copy it. [host] (the overlay's root) asks for one from
 * startActionModeForChild; the bar is a child of [host], not a popup window,
 * so a press on it is not a touch outside the card.
 */
class OverlayTextActions(
    private val host: FrameLayout,
    private val view: View,
    private val callback: ActionMode.Callback,
    private val fill: Int,
    private val textColour: Int,
    private val border: Int,
    private val font: Typeface = Typeface.MONOSPACE,
) : ActionMode() {
    private val context = view.context
    private val density = context.resources.displayMetrics.density
    private fun dp(v: Float) = (v * density).roundToInt()
    private val menu: Menu = PopupMenu(context, view).menu
    private var finished = false
    private var title: CharSequence? = null
    private var subtitle: CharSequence? = null
    private var custom: View? = null

    init { type = TYPE_FLOATING }

    private companion object {
        /** Room for a selection handle under the text (the platform's is about 22 dp). */
        const val HANDLE_DP = 30f
    }

    val bar = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        background = GradientDrawable().apply {
            setColor(fill)
            // Home's selection chip (ViewerCopyMenu): rounded 16, the accent at 50% round it.
            cornerRadius = dp(16f).toFloat()
            setStroke(max(1, dp(1f)), border)
        }
        elevation = dp(6f).toFloat()
        setPadding(dp(2f), 0, dp(2f), 0)
    }

    /** False when the text didn't want a bar. */
    fun start(): Boolean {
        if (!callback.onCreateActionMode(this, menu)) return false
        host.addView(bar, FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        invalidate()
        return true
    }

    /** Whether ([x], [y]) in the host is on the bar. */
    fun contains(x: Float, y: Float): Boolean =
        !finished && bar.isShown && x >= bar.x && x < bar.x + bar.width && y >= bar.y && y < bar.y + bar.height

    override fun invalidate() {
        if (finished) return
        callback.onPrepareActionMode(this, menu)
        bar.removeAllViews()
        for (i in 0 until menu.size()) {
            val item = menu.getItem(i)
            if (!item.isVisible || item.title.isNullOrBlank()) continue
            bar.addView(TextView(context).apply {
                text = item.title
                // Home: the word in code 11, the accent, 14 by 8 around it.
                typeface = font
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
                includeFontPadding = false
                setTextColor(textColour)
                text = item.title.toString().lowercase()
                setPadding(dp(12f), dp(8f), dp(12f), dp(8f))
                isEnabled = item.isEnabled
                setOnClickListener { if (!finished) callback.onActionItemClicked(this@OverlayTextActions, item) }
            })
        }
        invalidateContentRect()
    }

    override fun invalidateContentRect() {
        if (finished) return
        bar.post(::place)
    }

    private fun place() {
        if (finished) return
        val rect = Rect(0, 0, view.width, view.height)
        (callback as? ActionMode.Callback2)?.onGetContentRect(this, view, rect)
        // The view's place in the host (both in the same window).
        val at = IntArray(2).also { view.getLocationInWindow(it) }
        val hostAt = IntArray(2).also { host.getLocationInWindow(it) }
        val ox = at[0] - hostAt[0]
        val oy = at[1] - hostAt[1]
        bar.measure(View.MeasureSpec.UNSPECIFIED, View.MeasureSpec.UNSPECIFIED)
        bar.x = TextActionsPlace.x(ox + rect.left, ox + rect.right, bar.measuredWidth, host.width).toFloat()
        bar.y = TextActionsPlace.y(oy + rect.top, oy + rect.bottom, bar.measuredHeight, host.height, dp(10f), handle = dp(HANDLE_DP)).toFloat()
    }

    override fun finish() {
        if (finished) return
        finished = true
        // Finish can come while the host walks its children (the text
        // losing window focus ends its selection): hide now, remove after.
        bar.visibility = View.GONE
        host.post { host.removeView(bar) }
        callback.onDestroyActionMode(this)
    }

    override fun setTitle(title: CharSequence?) { this.title = title }
    override fun setTitle(resId: Int) { title = context.getString(resId) }
    override fun setSubtitle(subtitle: CharSequence?) { this.subtitle = subtitle }
    override fun setSubtitle(resId: Int) { subtitle = context.getString(resId) }
    override fun setCustomView(view: View?) { custom = view }
    override fun getMenu(): Menu = menu
    override fun getTitle(): CharSequence? = title
    override fun getSubtitle(): CharSequence? = subtitle
    override fun getCustomView(): View? = custom
    override fun getMenuInflater(): MenuInflater = MenuInflater(context)
}
