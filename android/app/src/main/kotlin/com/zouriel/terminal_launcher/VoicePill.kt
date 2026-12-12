package com.zouriel.terminal_launcher

import android.annotation.SuppressLint
import android.app.Activity
import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.BlurMaskFilter
import android.graphics.Canvas
import android.graphics.DashPathEffect
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.Typeface
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.provider.Settings
import android.text.TextPaint
import android.text.TextUtils
import android.util.Log
import android.view.Choreographer
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.WindowInsets
import android.view.WindowManager
import kotlin.math.ceil
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * What the voice pill over other apps shows, as Flutter sends it (`voicePill`).
 * Colours are ARGB ints chosen on the Dart side (the voice phase's colour and
 * the launcher theme), so the pill matches the rail without its own palette.
 */
data class VoicePillState(
    val on: Boolean,
    /** connecting, listening, hearing (the user is speaking), thinking or speaking; any other is shown as is. */
    val phase: String,
    val muted: Boolean,
    /** The agent is running tools (the line turns amber). */
    val working: Boolean,
    val tone: Int,
    val surface: Int,
    val text: Int,
    val subtle: Int,
    val subtitle: String = "",
    /**
     * What the agent is doing now, or the last thing it did (Flutter keeps it
     * once the run ends): its state ("" before it ever ran), two lines, and
     * the state's colour as on the rail's blob.
     */
    val activity: String = "",
    val activityTitle: String = "",
    val activityDetail: String = "",
    val activityTone: Int = 0,
    val busy: Boolean = false,
) {
    /** The open pill shows the agent's activity above its voice line. */
    val hasActivity: Boolean get() = activity.isNotBlank()

    val canStop: Boolean
        get() = busy || working || activity in setOf("thinking", "running", "reading", "editing", "copying", "web", "subAgent")

    /** The word under the wave in the open pill. */
    val label: String
        get() = when {
            muted -> "muted"
            working -> "working"
            phase == "hearing" -> "you're speaking"
            else -> phase
        }

    /** Only a live, unmuted voice moves; muted is a still dotted line. */
    val animates: Boolean get() = on && !muted

    /** Theme `surface` fill for the circular mute button (derived from `raised` if not passed separately). */
    val cardSurface: Int
        get() = when (surface) {
            0xff2f231d.toInt() -> 0xff271c17.toInt() // Cocoa
            0xff1b1f27.toInt() -> 0xff14171d.toInt() // Midnight
            0xff2c2c2e.toInt() -> 0xff1c1c1e.toInt() // Graphite
            else -> scaleRgb(surface, 0.85f)
        }

    /** Theme `bg` fill for the hangup glyph inside the end button (derived from `raised` if not passed separately). */
    val bg: Int
        get() = when (surface) {
            0xff2f231d.toInt() -> 0xff1f1612.toInt() // Cocoa
            0xff1b1f27.toInt() -> 0xff101218.toInt() // Midnight
            0xff2c2c2e.toInt() -> 0xff121212.toInt() // Graphite
            else -> scaleRgb(surface, 0.68f)
        }

    companion object {
        val OFF = VoicePillState(false, "listening", false, false, 0, 0, 0, 0)

        fun from(args: Map<*, *>?): VoicePillState {
            if (args == null) return OFF
            fun int(key: String, fallback: Int) = (args[key] as? Number)?.toInt() ?: fallback
            return VoicePillState(
                on = args["on"] as? Boolean ?: false,
                phase = (args["phase"] as? String)?.takeIf { it.isNotBlank() } ?: "listening",
                muted = args["muted"] as? Boolean ?: false,
                working = args["working"] as? Boolean ?: false,
                tone = int("tone", 0xff36d6ff.toInt()),
                surface = int("surface", 0xff2f231d.toInt()),
                text = int("text", 0xffeee4d6.toInt()),
                subtle = int("subtle", 0xffbfae9e.toInt()),
                subtitle = (args["subtitle"] as? String).orEmpty(),
                activity = (args["activity"] as? String).orEmpty(),
                activityTitle = (args["activityTitle"] as? String).orEmpty(),
                activityDetail = (args["activityDetail"] as? String).orEmpty(),
                activityTone = int("activityTone", 0),
                busy = args["busy"] as? Boolean ?: false,
            )
        }

        private fun scaleRgb(color: Int, factor: Float): Int {
            val a = color ushr 24
            val r = (((color ushr 16) and 0xff) * factor).roundToInt().coerceIn(0, 255)
            val g = (((color ushr 8) and 0xff) * factor).roundToInt().coerceIn(0, 255)
            val b = ((color and 0xff) * factor).roundToInt().coerceIn(0, 255)
            return (a shl 24) or (r shl 16) or (g shl 8) or b
        }
    }
}

/** The 3 aurora strand colours and pill border colour for one voice phase. */
data class VoiceAurora(val c1: Int, val c2: Int, val c3: Int, val border: Int)

/** The three looks of the pill: a small pill, opened with mute/end, or tucked at an edge. */
enum class PillMode { PILL, OPEN, TUCKED_LEFT, TUCKED_RIGHT }

/** The rules of the pill, kept free of Android so they are unit tested. */
object VoicePillRules {
    /**
     * Shown only while voice is on, the user allowed it, the launcher isn't in
     * front and the screen is on and unlocked (no window behind the lock screen).
     */
    fun shouldShow(state: VoicePillState?, permitted: Boolean, launcherInFront: Boolean, screenOn: Boolean = true): Boolean =
        state?.on == true && permitted && !launcherInFront && screenOn

    /**
     * Where a dragged pill rests: let go within [edgeSlop] of a side and it
     * tucks into that side; otherwise it stays where it was dropped, kept on
     * screen. [x] is the pill's left edge.
     */
    fun settle(x: Int, width: Int, screenWidth: Int, edgeSlop: Int): Pair<PillMode, Int> = when {
        x <= edgeSlop -> PillMode.TUCKED_LEFT to 0
        x + width >= screenWidth - edgeSlop -> PillMode.TUCKED_RIGHT to screenWidth
        else -> PillMode.PILL to x.coerceIn(0, max(0, screenWidth - width))
    }

    /**
     * Where a drag that began in [from] rests. Pulled out of a tuck, the pill
     * comes out (by its side, [margin] from the edge) even when let go near the
     * edge it came from, or when the system took the drag (an edge swipe);
     * otherwise as [settle].
     */
    fun release(from: PillMode, x: Int, width: Int, screenWidth: Int, edgeSlop: Int, margin: Int): Pair<PillMode, Int> {
        val (mode, at) = settle(x, width, screenWidth, edgeSlop)
        val tucked = from == PillMode.TUCKED_LEFT || from == PillMode.TUCKED_RIGHT
        if (!tucked || mode != from) return mode to at
        return PillMode.PILL to x.coerceIn(min(margin, max(0, screenWidth - width)), max(0, screenWidth - width - margin))
    }

    /** Whole seconds left while end is held ("ending in 3/2/1"), null once it has ended. */
    fun endingIn(heldMs: Long, holdMs: Long = HOLD_TO_END_MS): Int? =
        if (heldMs >= holdMs) null else max(1, ceil((holdMs - heldMs) / 1000.0).toInt())

    /** 3-strand aurora colours and border colour for [state]. */
    fun aurora(state: VoicePillState): VoiceAurora = when {
        state.muted -> VoiceAurora(state.subtle, state.subtle, state.subtle, END_RED)
        state.working || state.phase == "working" ->
            VoiceAurora(0xffffb547.toInt(), 0xffff7a45.toInt(), 0xffffd36b.toInt(), 0xffffb547.toInt())
        state.phase == "connecting" ->
            VoiceAurora(0xff9fb4ff.toInt(), 0xffe2e8ff.toInt(), 0xff7d8cff.toInt(), 0xff9fb4ff.toInt())
        state.phase == "listening" ->
            VoiceAurora(0xff36d6ff.toInt(), 0xff3ef0c8.toInt(), 0xff5b7cff.toInt(), 0xff36d6ff.toInt())
        state.phase == "hearing" ->
            VoiceAurora(0xff2ee6b0.toInt(), 0xff36d6ff.toInt(), 0xff7effd4.toInt(), 0xff2ee6b0.toInt())
        state.phase == "thinking" ->
            VoiceAurora(0xff7c9cff.toInt(), 0xffb48cff.toInt(), 0xff4fd1ff.toInt(), 0xff7c9cff.toInt())
        state.phase == "speaking" ->
            VoiceAurora(0xffa86bff.toInt(), 0xffff6bd5.toInt(), 0xff6b8cff.toInt(), 0xffa86bff.toInt())
        else -> VoiceAurora(state.tone, state.tone, state.tone, state.tone)
    }

    const val HOLD_TO_END_MS = 3000L
    const val END_RED = 0xffff8e8e.toInt()
    const val MUTE_CYAN = 0xff36d6ff.toInt()
    const val WORKING_COMET = 0xfffff2d6.toInt()
}

/** One window over other apps; [VoicePillController] owns at most one at a time. */
interface PillWindow {
    /** Adds the window; false when the system refused (permission taken away). */
    fun add(): Boolean
    fun remove()
    fun render(state: VoicePillState)
    fun setScreenOn(on: Boolean)

    /** Where the window is on screen while added (`phone show` grows out of it). */
    fun anchor(): PillRect? = null
}

/**
 * Decides when the pill window exists. It is added when voice is on and the
 * launcher goes behind another app, removed when the launcher comes back,
 * when voice ends, or when the engine goes away; never two at once.
 *
 * "The launcher is in front" is any launcher screen started and not yet
 * stopped, counted per screen: Android runs more than one launcher screen at
 * times (a new Home task, the voice button starting one in a task of its
 * own), and the new one starts before the old one stops, so a single
 * started/stopped flag ended "behind" while home was showing.
 */
class VoicePillController(
    private val newWindow: () -> PillWindow,
    private val permitted: () -> Boolean,
    /** The window was added (true) or removed (false). */
    private val onShowing: (Boolean) -> Unit = {},
) {
    var state: VoicePillState? = null
        private set
    private var window: PillWindow? = null
    private var screenOn = true

    /** Launcher screens started and not stopped (their identities). */
    private val started = LinkedHashSet<Int>()

    /** A launcher screen stopped to be rebuilt (a config change): its successor is on the way. */
    private var recreating = false

    /** Before any launcher screen reported in, the launcher is taken as in front (no window). */
    private var known = false

    val launcherInFront: Boolean get() = !known || started.isNotEmpty() || recreating

    val showing: Boolean get() = window != null

    fun anchor(): PillRect? = window?.anchor()

    fun update(next: VoicePillState) {
        state = next
        sync()
    }

    /** A launcher screen ([id], its identity) started: the launcher is in front. */
    fun launcherStarted(id: Int) {
        known = true
        started.add(id)
        recreating = false
        sync()
    }

    /**
     * A launcher screen stopped. Only when no other launcher screen is
     * started is the launcher behind; [recreating] (stopped for a config
     * change) keeps it in front until the new screen starts.
     */
    fun launcherStopped(id: Int, recreating: Boolean = false) {
        known = true
        started.remove(id)
        if (recreating) this.recreating = true
        sync()
    }

    /** A launcher screen went for good without stopping first (it is forgotten). */
    fun launcherDestroyed(id: Int) {
        if (started.remove(id)) sync()
    }

    /** The rebuilt screen never started: stop waiting for it. */
    fun recreateTimedOut() {
        if (!recreating) return
        recreating = false
        sync()
    }

    /** Screen off: the window goes. On (and unlocked): it may come back. */
    fun setScreenOn(on: Boolean) {
        if (on == screenOn) return
        screenOn = on
        window?.setScreenOn(on)
        sync()
    }

    /** Voice ended or nobody is left to answer the pill: no window. */
    fun clear() {
        state = null
        sync()
    }

    fun sync() {
        val s = state
        val show = VoicePillRules.shouldShow(s, permitted(), launcherInFront, screenOn)
        if (!show) {
            val w = window ?: return
            window = null
            w.remove()
            onShowing(false)
            return
        }
        var w = window
        if (w == null) {
            w = newWindow()
            if (!w.add()) return
            window = w
            onShowing(true)
            w.setScreenOn(screenOn)
        }
        w.render(s!!)
    }
}

/**
 * The voice pill over other apps ("display over other apps",
 * `TYPE_APPLICATION_OVERLAY`). Tap: it opens with the agent's current (or
 * last) activity, mute and end (hold end for 3 s). Long press on the pill
 * body: opens the launcher with history open.
 * Drag: it moves; let go at a side and it tucks in as a glow tab.
 */
object VoicePill {
    private const val TAG = "VoicePill"
    private const val SCREEN_SETTLE_MS = 600L
    private const val RECREATE_WAIT_MS = 2000L
    const val EXTRA_OPEN_HISTORY = "voice_pill_open_history"

    /** Sends `voicePill:mute` / `voicePill:end` / `voicePill:history` to Flutter (null while no engine listens). */
    @Volatile
    var emit: ((String) -> Unit)? = null

    private var controller: VoicePillController? = null
    private var screenReceiver: BroadcastReceiver? = null

    fun canDraw(context: Context): Boolean = Settings.canDrawOverlays(context)

    /** Opens the launcher with the history blob open (long press on the pill body). */
    fun openHistory(context: Context) {
        val app = context.applicationContext
        try {
            app.startActivity(
                Intent(app, MainActivity::class.java)
                    .putExtra(EXTRA_OPEN_HISTORY, true)
                    .addFlags(
                        Intent.FLAG_ACTIVITY_NEW_TASK or
                            Intent.FLAG_ACTIVITY_SINGLE_TOP or
                            Intent.FLAG_ACTIVITY_CLEAR_TOP,
                    ),
            )
        } catch (e: Exception) {
            Log.w(TAG, "could not open launcher history", e)
            emit?.invoke("voicePill:history")
        }
    }

    /** Consumes [EXTRA_OPEN_HISTORY] from a launcher launch intent once. */
    fun consumeOpenHistory(intent: Intent?): Boolean {
        if (intent == null || !intent.getBooleanExtra(EXTRA_OPEN_HISTORY, false)) return false
        intent.removeExtra(EXTRA_OPEN_HISTORY)
        return true
    }

    /** The pill's window on screen, or null when it isn't showing. */
    fun anchor(): PillRect? = controller?.anchor()

    /** A launcher screen is started (no controller yet: none has run). */
    fun launcherInFront(): Boolean = controller?.launcherInFront ?: false

    private fun controller(context: Context): VoicePillController {
        controller?.let { return it }
        val app = context.applicationContext
        return VoicePillController(
            newWindow = { PillOverlayWindow(app, { event -> emit?.invoke(event) }, { openHistory(app) }) },
            permitted = { canDraw(app) },
        ).also { controller = it }
    }

    fun update(context: Context, state: VoicePillState) {
        val app = context.applicationContext
        if (state.on) watchScreen(app) else unwatchScreen(app)
        controller(context).update(state)
    }

    /** A launcher screen started (MainActivity.onStart): the pill steps aside. */
    fun launcherStarted(activity: Activity) {
        main.removeCallbacks(recreateTimeout)
        // The launcher is in front: an over-app `phone show` card has nothing left to sit over.
        PillViewer.close()
        controller(activity).launcherStarted(System.identityHashCode(activity))
    }

    /**
     * A launcher screen stopped. Stopped because the screen went off is not
     * "another app in front": the screen state is read first, so no window is
     * added behind the lock screen. Stopped to be rebuilt (a config change)
     * keeps the launcher in front until the new screen starts.
     */
    fun launcherStopped(activity: Activity) {
        val c = controller(activity)
        c.setScreenOn(usable(activity.applicationContext))
        val rebuilding = activity.isChangingConfigurations
        c.launcherStopped(System.identityHashCode(activity), rebuilding)
        if (rebuilding) {
            main.removeCallbacks(recreateTimeout)
            main.postDelayed(recreateTimeout, RECREATE_WAIT_MS)
        }
    }

    /** A launcher screen was destroyed (MainActivity.onDestroy). */
    fun launcherDestroyed(activity: Activity) {
        controller?.launcherDestroyed(System.identityHashCode(activity))
    }

    private val recreateTimeout = Runnable { controller?.recreateTimedOut() }

    /** Voice service stopped or the engine detached: the window goes now. */
    fun clear() {
        controller?.clear()
        watchedApp?.let { unwatchScreen(it) }
    }

    private val main = Handler(Looper.getMainLooper())
    private val screenUsable = Runnable { controller?.setScreenOn(true) }
    private var watchedApp: Context? = null

    /** The screen is on and not locked. */
    private fun usable(app: Context): Boolean =
        app.getSystemService(PowerManager::class.java)?.isInteractive != false &&
            app.getSystemService(KeyguardManager::class.java)?.isKeyguardLocked != true

    /**
     * While voice is on: off hides the pill at once; unlocked (or on without a
     * lock) brings it back a moment later, so unlocking straight into the
     * launcher (which starts meanwhile) never adds a window.
     */
    private fun watchScreen(app: Context) {
        if (screenReceiver != null) return
        val r = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                main.removeCallbacks(screenUsable)
                when (intent.action) {
                    Intent.ACTION_SCREEN_OFF -> controller?.setScreenOn(false)
                    else -> if (usable(app)) main.postDelayed(screenUsable, SCREEN_SETTLE_MS)
                }
            }
        }
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_USER_PRESENT)
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                app.registerReceiver(r, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                app.registerReceiver(r, filter)
            }
            screenReceiver = r
            watchedApp = app
            controller?.setScreenOn(usable(app))
        } catch (e: Exception) {
            Log.w(TAG, "screen state not watched", e)
        }
    }

    private fun unwatchScreen(app: Context) {
        main.removeCallbacks(screenUsable)
        val r = screenReceiver ?: return
        screenReceiver = null
        watchedApp = null
        try {
            app.unregisterReceiver(r)
        } catch (_: Exception) {
        }
    }
}

/**
 * The WindowManager side of the pill: one [PillView] in one overlay window,
 * sized to what is drawn ([PillPlacement.window]): the pill, the open pill,
 * or a tucked handle wholly on screen. Touches outside it reach the app below.
 */
private class PillOverlayWindow(
    private val context: Context,
    emit: (String) -> Unit,
    onHistory: () -> Unit,
) : PillWindow {
    private val wm = context.getSystemService(WindowManager::class.java)
    private val placement = screen().let { (w, h) -> PillPlacement(PillSizes.of(context.resources.displayMetrics.density), w, h) }
    private val view = PillView(context, placement, emit, onHistory) { relayout() }
    private val params = WindowManager.LayoutParams(
        placement.sizes.pillW,
        placement.sizes.pillH,
        WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
        WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
            WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
            WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH,
        PixelFormat.TRANSLUCENT,
    ).apply {
        gravity = Gravity.TOP or Gravity.START
        title = "Voice"
        windowAnimations = 0
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            fitInsetsTypes = WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout()
        }
    }
    private var added = false

    init {
        apply()
    }

    /**
     * The area the overlay is laid out in: the screen less the status and
     * navigation bars (an overlay window's x and y are measured from there).
     */
    private fun screen(): Pair<Int, Int> {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val m = wm.currentWindowMetrics
            val i = m.windowInsets.getInsetsIgnoringVisibility(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
            return (m.bounds.width() - i.left - i.right) to (m.bounds.height() - i.top - i.bottom)
        }
        val dm = context.resources.displayMetrics
        return dm.widthPixels to dm.heightPixels
    }

    override fun add(): Boolean {
        if (added) return true
        return try {
            apply()
            wm.addView(view, params)
            added = true
            true
        } catch (e: Exception) {
            Log.w("VoicePill", "overlay refused", e)
            false
        }
    }

    override fun remove() {
        view.stop()
        if (!added) return
        added = false
        try {
            wm.removeViewImmediate(view)
        } catch (_: Exception) {
        }
    }

    override fun render(state: VoicePillState) = view.show(state)

    override fun setScreenOn(on: Boolean) = view.setScreenOn(on)

    override fun anchor(): PillRect? = if (added) PillRect(params.x, params.y, params.width, params.height) else null

    private fun apply(): Boolean {
        val (w, h) = screen()
        if (w != placement.screenW || h != placement.screenH) placement.setScreen(w, h)
        val r = placement.window()
        if (params.x == r.x && params.y == r.y && params.width == r.w && params.height == r.h) return false
        params.x = r.x
        params.y = r.y
        params.width = r.w
        params.height = r.h
        return true
    }

    private fun relayout() {
        if (!apply() || !added) return
        try {
            wm.updateViewLayout(view, params)
        } catch (_: Exception) {
            // Force a retry on the next layout/update rather than assuming WindowManager accepted params.
            params.width = -1
        }
    }
}

/**
 * Draws the pill: one rounded box (`120 × 27.5 dp`, `r=10 dp`) and a 3-strand
 * aurora wave. Tapped, it grows into the app's blob (`300 × 135.7 dp` on the
 * rail's spring) with the voice state, mute and hold-to-end. The wave redraws
 * at most 30 times a second; the blob moves on display frames only while it is
 * opening or closing. Nothing moves while muted, tucked, detached or the
 * screen is off. Touches go through [PillGesture]; where the pill is and its
 * window follow [placement].
 */
@SuppressLint("ViewConstructor")
private class PillView(
    context: Context,
    private val placement: PillPlacement,
    private val send: (String) -> Unit,
    private val onHistory: () -> Unit,
    /** The look or place changed: the window follows. */
    private val relayout: () -> Unit,
) : View(context), PillEffects {
    private val density = context.resources.displayMetrics.density
    private fun dp(v: Float) = v * density

    private var state = VoicePillState.OFF
    private var aurora = VoicePillRules.aurora(state)
    private var screenOn = true
    private var running = false
    private val start = SystemClock.uptimeMillis()

    private val box = Paint(Paint.ANTI_ALIAS_FLAG)
    private val border = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 1.25f * density
    }
    private val line = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeWidth = 1.6f * density
    }
    private val glowLine = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        maskFilter = BlurMaskFilter(3.5f * density, BlurMaskFilter.Blur.NORMAL)
    }
    private val glowBarPaint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val glowBarHalo = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        maskFilter = BlurMaskFilter(4f * density, BlurMaskFilter.Blur.NORMAL)
    }
    private var glowShaderKey = 0L
    private val cometW = 22f * density
    private val cometH = 2f * density
    private val cometShader = LinearGradient(
        0f,
        0f,
        cometW,
        0f,
        0x00fff2d6,
        VoicePillRules.WORKING_COMET,
        Shader.TileMode.CLAMP,
    )
    private val cometPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        shader = cometShader
    }
    private val cometHalo = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = 0xe6ffb547.toInt()
        maskFilter = BlurMaskFilter(4f * density, BlurMaskFilter.Blur.NORMAL)
    }
    private val dots = DashPathEffect(floatArrayOf(2f * density, 4f * density), 0f)
    private val text = TextPaint(Paint.ANTI_ALIAS_FLAG).apply {
        typeface = Typeface.MONOSPACE
        textAlign = Paint.Align.LEFT
    }
    private val boldMono = Typeface.create(Typeface.MONOSPACE, Typeface.BOLD)
    private val regularMono = Typeface.MONOSPACE
    private val ring = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 2.4f * density
        strokeCap = Paint.Cap.ROUND
    }
    private val iconPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
        strokeWidth = 1.5f * density
    }
    private val path = Path()
    private val blob = Path()
    private val iconPath = Path()
    private val rect = RectF()

    // The blob's open/close, on display frames while it moves.
    private val ui = PillInteraction(placement, { now() }, this) { state.canStop }
    private var framing = false
    private val frame = Choreographer.FrameCallback { onFrame() }

    // Hold-to-end.
    private var endDownAt = 0L
    private val handler = Handler(Looper.getMainLooper())
    private val tick = Runnable { invalidate() }
    private val endTick = object : Runnable {
        override fun run() {
            if (endDownAt == 0L) return
            if (VoicePillRules.endingIn(SystemClock.uptimeMillis() - endDownAt) == null) {
                endDownAt = 0L
                send("voicePill:end")
                return
            }
            invalidate()
            handler.postDelayed(this, 33)
        }
    }

    private val gesture = PillGesture(ViewConfiguration.get(context).scaledTouchSlop.toFloat(), ui)
    private val longPressTimeoutMs = ViewConfiguration.getLongPressTimeout().toLong()
    private val longPressTick = Runnable { gesture.onLongPress() }

    private val mode: PillMode get() = placement.mode

    fun show(next: VoicePillState) {
        state = next
        aurora = VoicePillRules.aurora(next)
        contentDescription = if (next.hasActivity) "voice ${next.label}, agent ${next.activityTitle} ${next.activityDetail}".trim() else "voice ${next.label}"
        schedule()
        invalidate()
    }

    fun setScreenOn(on: Boolean) {
        screenOn = on
        if (!on) settleNow()
        schedule()
    }

    fun stop() {
        running = false
        endDownAt = 0L
        handler.removeCallbacksAndMessages(null)
        settleNow()
    }

    private fun now() = System.nanoTime() / 1_000_000

    /** Nobody can watch it move: the blob jumps to where it was going. */
    private fun settleNow() {
        if (framing) {
            Choreographer.getInstance().removeFrameCallback(frame)
            framing = false
        }
        ui.settleNow()
        invalidate()
    }

    private fun startFrames() {
        if (!isAttachedToWindow || !screenOn) {
            settleNow()
            return
        }
        if (framing) return
        framing = true
        Choreographer.getInstance().postFrameCallback(frame)
    }

    private fun onFrame() {
        framing = false
        if (!isAttachedToWindow || !screenOn) {
            settleNow()
            return
        }
        val moving = ui.frame()
        invalidate()
        if (moving) {
            framing = true
            Choreographer.getInstance().postFrameCallback(frame)
        }
    }

    /** The look or place changed: the window follows, then this redraws. */
    override fun changed() {
        if (mode != PillMode.OPEN) endDownAt = 0L
        relayout()
        updateExclusion()
        schedule()
        invalidate()
    }

    override fun canStartOpen(): Boolean = width == placement.open.window.w && height == placement.open.window.h

    /**
     * A tucked handle sits in the system's back-swipe strip; asking the
     * system to leave it alone lets a drag pull the pill out (Android 10+).
     */
    private fun updateExclusion() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return
        val tucked = mode == PillMode.TUCKED_LEFT || mode == PillMode.TUCKED_RIGHT
        systemGestureExclusionRects = if (tucked) listOf(Rect(0, 0, width, height)) else emptyList()
    }

    private fun schedule() {
        // The wave moves only when someone can see it (<= 30fps).
        running = state.animates && screenOn && isAttachedToWindow &&
            (mode == PillMode.PILL || mode == PillMode.OPEN)
        handler.removeCallbacks(tick)
        if (running) handler.postDelayed(tick, WAVE_TICK_MS)
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        schedule()
        if (ui.motion.animating) startFrames()
    }

    override fun onDetachedFromWindow() {
        stop()
        super.onDetachedFromWindow()
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        super.onLayout(changed, left, top, right, bottom)
        if (changed) updateExclusion()
        ui.startOpenIfReady()
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        ui.startOpenIfReady()
    }

    override fun onDraw(canvas: Canvas) {
        val w = width.toFloat()
        val h = height.toFloat()
        when (mode) {
            PillMode.TUCKED_LEFT, PillMode.TUCKED_RIGHT -> {
                drawTuckTab(canvas, w, h)
                return
            }
            PillMode.PILL -> if (PillDrawGuard.keepOpenLayout(mode, w.toInt(), h.toInt(), placement.sizes, placement.open)) drawOpen(canvas) else drawPill(canvas, 0f, 0f, w, h, fill = true, borderAlpha = 1f)
            PillMode.OPEN -> if (PillDrawGuard.keepClosedPill(mode, w.toInt(), h.toInt(), placement.sizes, placement.open)) drawPill(canvas, 0f, 0f, w, h, fill = true, borderAlpha = 1f) else drawOpen(canvas)
        }
        if (running) {
            handler.removeCallbacks(tick)
            handler.postDelayed(tick, WAVE_TICK_MS)
        }
    }

    /** 28 × 72 dp tuck tab with 6 × 64 dp (r=3 dp) vertical gradient glow bar in the active phase's colours. */
    private fun drawTuckTab(canvas: Canvas, w: Float, h: Float) {
        val s = placement.sizes
        val barW = s.glowW.toFloat()
        val barH = min(s.glowH.toFloat(), h - dp(8f)).coerceAtLeast(barW)
        val barR = barW / 2f
        val barTop = (h - barH) / 2f
        val barBottom = barTop + barH
        val edgeInset = dp(4f)
        val barLeft = if (mode == PillMode.TUCKED_LEFT) edgeInset else w - edgeInset - barW
        val barRight = barLeft + barW

        val key = (aurora.c1.toLong() shl 32) xor aurora.c2.toLong() xor (aurora.c3.toLong() shl 16) xor barH.toBits().toLong()
        if (glowBarPaint.shader == null || glowShaderKey != key) {
            glowShaderKey = key
            glowBarPaint.shader = LinearGradient(
                0f,
                barTop,
                0f,
                barBottom,
                intArrayOf(aurora.c1, aurora.c2, aurora.c3),
                floatArrayOf(0f, 0.5f, 1f),
                Shader.TileMode.CLAMP,
            )
        }
        rect.set(barLeft, barTop, barRight, barBottom)
        glowBarHalo.color = withAlpha(aurora.c1, 0.7f)
        canvas.drawRoundRect(rect, barR, barR, glowBarHalo)
        canvas.drawRoundRect(rect, barR, barR, glowBarPaint)
    }

    /** The pill: 120 × 27.5 dp (r=10 dp), raised fill, 1.25 dp phase-coloured border at 35%, and 3-strand wave. */
    private fun drawPill(canvas: Canvas, l: Float, t: Float, r: Float, b: Float, fill: Boolean, borderAlpha: Float) {
        val radius = min(placement.sizes.pillRadius.toFloat(), (b - t) / 2f)
        val bw = border.strokeWidth
        rect.set(l + bw / 2f, t + bw / 2f, r - bw / 2f, b - bw / 2f)
        if (fill) {
            box.color = state.surface
            canvas.drawRoundRect(rect, radius, radius, box)
        }
        if (borderAlpha > 0f) {
            border.color = withAlpha(aurora.border, 0.35f * borderAlpha)
            canvas.drawRoundRect(rect, radius, radius, border)
        }
        drawWave(canvas, l + dp(10f), r - dp(10f), (t + b) / 2f, (b - t) * 0.34f)
    }

    /** The blob at its current open amount, then the pill on it and the controls fading in. */
    private fun drawOpen(canvas: Canvas) {
        val s = placement.sizes
        val o = placement.open
        // The window has room for the spring's overshoot, no more.
        val p = ui.motion.progress.coerceAtMost(1.0 + s.slack.toDouble() / s.bodyH)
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
            canvas.translate(0f, height.toFloat())
            canvas.scale(1f, -1f)
        }
        box.color = state.surface
        canvas.drawPath(blob, box)
        canvas.restore()
        if (pieces.size > 1 && p > 0.6) {
            val card = o.cardAt(s, p)
            val r = min(pieces[1].radius.toFloat(), min(card.right - card.left, card.bottom - card.top) / 2)
            val bw = border.strokeWidth
            border.color = withAlpha(aurora.border, 0.35f * ((p.toFloat() - 0.6f) / 0.4f).coerceIn(0f, 1f))
            rect.set(card.left + bw / 2f, card.top + bw / 2f, card.right - bw / 2f, card.bottom - bw / 2f)
            canvas.drawRoundRect(rect, r, r, border)
        }
        val pill = o.pill
        drawPill(canvas, pill.left, pill.top, pill.right, pill.bottom, fill = false, borderAlpha = (1f - p.toFloat()).coerceIn(0f, 1f))
        val a = PillLayout.contentAlpha(p)
        if (a > 0f) drawControls(canvas, PillLayout.controls(o, s), a)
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

    private fun withAlpha(color: Int, alpha: Float): Int =
        (color and 0x00ffffff) or (((color ushr 24) * alpha.coerceIn(0f, 1f)).toInt() shl 24)

    private fun drawWave(canvas: Canvas, left: Float, right: Float, mid: Float, amp: Float) {
        if (right <= left) return
        if (state.muted || !state.on) {
            line.strokeWidth = 1.6f * density
            line.color = state.subtle
            line.pathEffect = dots
            canvas.drawLine(left, mid, right, mid, line)
            line.pathEffect = null
            return
        }
        line.pathEffect = null
        val isWorking = state.working || state.phase == "working"
        val strength = when {
            isWorking -> 0.24f
            state.phase == "speaking" -> 1f
            state.phase == "hearing" -> 0.95f
            state.phase == "thinking" -> 0.65f
            state.phase == "connecting" -> 0.22f
            state.phase == "listening" -> 0.55f
            else -> 0.5f
        }
        // Stepped <= 30 a second, even while the blob moves on every frame.
        val t = ((SystemClock.uptimeMillis() - start) / WAVE_TICK_MS) * (WAVE_TICK_MS / 1000f)
        val thinkingBulge = (t * 0.45f) % 1f
        val step = 2.5f * density
        val width = right - left

        for (strand in 0..2) {
            val strokeDp = when (strand) {
                0 -> 2.1f
                1 -> 1.575f
                else -> 1.225f
            }
            val alpha = when (strand) {
                0 -> 0.95f
                1 -> 0.75f
                else -> 0.60f
            }
            val colour = when (strand) {
                0 -> aurora.c1
                1 -> aurora.c2
                else -> aurora.c3
            }
            val cycles = 1.5f + strand * 0.5f
            val speed = when (strand) {
                0 -> 3.2f
                1 -> -3.9f
                else -> 2.6f
            }
            val shift = strand * 1.7f
            val ampScale = when (strand) {
                0 -> 1f
                1 -> 0.68f
                else -> 0.45f
            }

            path.rewind()
            var x = left
            while (x <= right) {
                val u = (x - left) / width
                // Tapers to the ends so the strands meet the pill's edges flat.
                val taper = sin(u * Math.PI).toFloat()
                val bulge = if (state.phase == "thinking" && !isWorking) {
                    val d = (u - thinkingBulge) * 4.5f
                    0.5f + 0.7f * exp((-d * d).toDouble()).toFloat()
                } else {
                    1f
                }
                val a = amp * strength * ampScale * bulge
                val y = mid + a * taper * sin(u * cycles * 2f * Math.PI + t * speed + shift).toFloat()
                if (x == left) path.moveTo(x, y) else path.lineTo(x, y)
                x += step
            }
            val endY = mid
            path.lineTo(right, endY)

            // Underlay wave glow + crisp tapered strand.
            glowLine.strokeWidth = (strokeDp + 1.4f) * density
            glowLine.color = withAlpha(colour, alpha * 0.55f)
            canvas.drawPath(path, glowLine)

            line.strokeWidth = strokeDp * density
            line.color = withAlpha(colour, alpha)
            canvas.drawPath(path, line)
        }

        if (isWorking) {
            val frac = (t * 0.65f) % 1f
            val headX = left + frac * (width + cometW)
            val tailX = headX - cometW
            val r = cometH / 2f
            canvas.save()
            canvas.clipRect(left, mid - dp(4f), right, mid + dp(4f))
            rect.set(tailX + cometW * 0.45f, mid - r, headX, mid + r)
            canvas.drawRoundRect(rect, r, r, cometHalo)
            canvas.translate(tailX, mid - r)
            rect.set(0f, 0f, cometW, cometH)
            canvas.drawRoundRect(rect, r, r, cometPaint)
            canvas.restore()
        }
    }

    /**
     * The agent's activity (title in its state's colour, detail) over the
     * voice line, or the voice title alone; the subtitle (or "ending in
     * 3/2/1"); 44 × 44 dp mute & end buttons; the 54 × 54 dp end ring.
     */
    private fun drawControls(canvas: Canvas, c: PillControls, a: Float) {
        val ending = if (endDownAt == 0L) null else VoicePillRules.endingIn(SystemClock.uptimeMillis() - endDownAt)
        val textRight = if (state.canStop) c.stop.left else c.mute.left
        val maxTextW = (textRight - dp(8f) - c.labelX).coerceAtLeast(0f)

        for (l in PillLayout.cardLines(c, placement.sizes, state, ending)) {
            text.typeface = if (l.bold) boldMono else regularMono
            text.textSize = dp(l.sizeDp)
            text.color = withAlpha(l.color, a)
            val shown = TextUtils.ellipsize(l.text, text, maxTextW, TextUtils.TruncateAt.END).toString()
            canvas.drawText(shown, c.labelX, l.baseline, text)
        }

        val mx = c.mute.centerX
        val ex = c.end.centerX
        val y = c.mute.centerY

        if (state.canStop) {
            box.color = withAlpha(state.cardSurface, a)
            canvas.drawCircle(c.stop.centerX, c.stop.centerY, c.button, box)
            iconPaint.color = withAlpha(VoicePillRules.END_RED, a * 0.55f)
            rect.set(c.stop.centerX - dp(7f), c.stop.centerY - dp(7f), c.stop.centerX + dp(7f), c.stop.centerY + dp(7f))
            canvas.drawRoundRect(rect, dp(2f), dp(2f), iconPaint)
            box.color = withAlpha(VoicePillRules.END_RED, a)
            rect.set(c.stop.centerX - dp(4f), c.stop.centerY - dp(4f), c.stop.centerX + dp(4f), c.stop.centerY + dp(4f))
            canvas.drawRoundRect(rect, dp(1f), dp(1f), box)
        }

        // 44 × 44 dp circular mute button (surface fill, #36d6ff mic or #ff8e8e slashed mic).
        box.color = withAlpha(state.cardSurface, a)
        canvas.drawCircle(mx, y, c.button, box)
        iconPaint.color = withAlpha(if (state.muted) VoicePillRules.END_RED else VoicePillRules.MUTE_CYAN, a)
        // 20 × 20 dp mic glyph centered on (mx, y).
        rect.set(mx - dp(2.5f), y - dp(7.5f), mx + dp(2.5f), y + dp(1.67f))
        canvas.drawRoundRect(rect, dp(2.5f), dp(2.5f), iconPaint)
        rect.set(mx - dp(5.83f), y - dp(6.67f), mx + dp(5.83f), y + dp(5f))
        canvas.drawArc(rect, 0f, 180f, false, iconPaint)
        canvas.drawLine(mx, y + dp(5f), mx, y + dp(7.5f), iconPaint)
        if (state.muted) {
            canvas.drawLine(mx - dp(6.67f), y - dp(6.67f), mx + dp(6.67f), y + dp(6.67f), iconPaint)
        }

        // 44 × 44 dp circular end button (#ff8e8e fill, bg hangup glyph).
        box.color = withAlpha(VoicePillRules.END_RED, a)
        canvas.drawCircle(ex, y, c.button, box)
        drawHangupGlyph(canvas, ex, y, withAlpha(state.bg, a))

        // 54 × 54 dp #ff8e8e end ring around end button during 3s hold-to-end.
        if (ending != null) {
            val held = (SystemClock.uptimeMillis() - endDownAt).toFloat() / VoicePillRules.HOLD_TO_END_MS
            val ringR = dp(25f)
            rect.set(ex - ringR, y - ringR, ex + ringR, y + ringR)
            ring.color = withAlpha(VoicePillRules.END_RED, 0.22f * a)
            canvas.drawOval(rect, ring)
            ring.color = withAlpha(VoicePillRules.END_RED, a)
            canvas.drawArc(rect, -90f, 360f * held.coerceIn(0f, 1f), false, ring)
        }
    }

    /** Phone-hangup downward handset glyph inside a 22 × 22 dp box centered at ([cx], [cy]). */
    private fun drawHangupGlyph(canvas: Canvas, cx: Float, cy: Float, color: Int) {
        iconPath.rewind()
        // Outer arch from left earpiece pad across top curve to right mouthpiece pad.
        iconPath.moveTo(cx - dp(8.5f), cy + dp(1.2f))
        iconPath.cubicTo(
            cx - dp(5.2f),
            cy - dp(3.1f),
            cx + dp(5.2f),
            cy - dp(3.1f),
            cx + dp(8.5f),
            cy + dp(1.2f),
        )
        iconPath.lineTo(cx + dp(8.0f), cy + dp(3.1f))
        iconPath.lineTo(cx + dp(4.5f), cy + dp(2.7f))
        iconPath.lineTo(cx + dp(4.1f), cy + dp(0.7f))
        iconPath.cubicTo(
            cx + dp(2.0f),
            cy - dp(0.3f),
            cx - dp(2.0f),
            cy - dp(0.3f),
            cx - dp(4.1f),
            cy + dp(0.7f),
        )
        iconPath.lineTo(cx - dp(4.5f), cy + dp(2.7f))
        iconPath.lineTo(cx - dp(8.0f), cy + dp(3.1f))
        iconPath.close()
        box.color = color
        canvas.drawPath(iconPath, box)
    }

    // PillEffects: what the pill's behaviour needs of the view.

    override fun moved() = relayout()

    override fun runFrames() = startFrames()

    override fun emit(event: String) = send(event)

    override fun hold(down: Boolean) {
        handler.removeCallbacks(endTick)
        endDownAt = if (down) SystemClock.uptimeMillis() else 0L
        if (down) handler.post(endTick)
        invalidate()
    }

    override fun scheduleLongPress(on: Boolean) {
        handler.removeCallbacks(longPressTick)
        if (on) handler.postDelayed(longPressTick, longPressTimeoutMs)
    }

    override fun openHistory() = onHistory()

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(e: MotionEvent): Boolean {
        val action = when (e.actionMasked) {
            MotionEvent.ACTION_DOWN -> PillTouch.DOWN
            MotionEvent.ACTION_MOVE -> PillTouch.MOVE
            MotionEvent.ACTION_UP -> PillTouch.UP
            MotionEvent.ACTION_CANCEL -> PillTouch.CANCEL
            MotionEvent.ACTION_OUTSIDE -> PillTouch.OUTSIDE
            else -> return super.onTouchEvent(e)
        }
        gesture.onTouch(action, e.x, e.y, e.rawX, e.rawY)
        if (action == PillTouch.UP) performClick()
        return true
    }

    override fun performClick(): Boolean {
        super.performClick()
        return true
    }

    companion object {
        private const val WAVE_TICK_MS = 34L
    }
}
