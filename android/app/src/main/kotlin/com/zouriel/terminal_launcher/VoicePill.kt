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
import android.text.InputType
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.WindowInsets
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.FrameLayout
import kotlin.math.ceil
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
    /**
     * Summoned by the side button with the screen on and unlocked: the pill
     * is up with voice off, ready for a typed request or the mic. Voice on
     * wins: then it is the voice pill as ever.
     */
    val ready: Boolean = false,
    /**
     * A request typed in the home bar (voice off) is still running, or its
     * answer waits to be seen: the pill comes up by itself over the app in
     * front, closed, with what the agent is doing on it.
     */
    val auto: Boolean = false,
) {
    /** The ready card (voice off, summoned or [auto]): a text field, the mic and close instead of mute and end. */
    val idle: Boolean get() = (ready || auto) && !on

    /** Up by itself for a running home request ([auto]), not summoned. */
    val byItself: Boolean get() = auto && !ready && !on

    /** Voice, the side button or a running home request wants the pill. */
    val up: Boolean get() = on || ready || auto

    /** The open pill shows the agent's activity above its voice line. */
    val hasActivity: Boolean get() = activity.isNotBlank()

    val canStop: Boolean
        get() = busy || working || activity in setOf("thinking", "running", "reading", "editing", "copying", "web", "subAgent")

    /** The word under the wave in the open pill. */
    val label: String
        get() = when {
            idle -> if (byItself && canStop) "working" else "ready"
            muted -> "muted"
            working -> "working"
            phase == "hearing" -> "you're speaking"
            else -> phase
        }

    /**
     * The agent is at work, so the closed pill shows its step, the same for a
     * typed request, the summoned pill and voice. In voice the user speaking
     * and the answer being spoken still show as themselves. Voice and the
     * summoned pill don't go by [activity] alone: that is kept after a run.
     */
    val atWork: Boolean
        get() = when {
            on -> phase !in setOf("hearing", "speaking", "connecting") && (working || phase == "working" || phase == "thinking")
            byItself -> canStop
            else -> ready && (busy || working)
        }

    /** The closed pill shows voice's wave under its state. */
    val showsWave: Boolean get() = on && !atWork

    /** A live, unmuted voice moves (muted is a still dotted line), and the agent at work. */
    val animates: Boolean get() = (on && !muted) || atWork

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
                ready = args["ready"] as? Boolean ?: false,
                auto = args["auto"] as? Boolean ?: false,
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

/** What the side button's long press (the digital assistant) does. */
enum class AssistPress {
    /** Voice mode on, or off when it is on: the press as it always was. */
    VOICE,

    /** The ready pill over the app in front (voice off): type a request or tap the mic. */
    READY_PILL,

    /** The launcher is in front: its home bar takes the request (prompt focused, keyboard up). */
    READY_HOME,
}

/** Where a home request's answer goes when it arrives with the launcher away ([VoicePillRules.answerRoute]). */
enum class AnswerRoute(val word: String) {
    /** Opened in the card out of the pill, over the app in front. */
    CARD("shown"),

    /** Another card (a canvas, history) is open there: it opens once that closes. */
    BUSY("busy"),

    /** No right to draw over apps: a notification. */
    NOTIFY("notified"),

    /** Nobody can see it over an app now (launcher in front, screen off or locked, notifications off). */
    WAIT("waits"),
}

/** The rules of the pill, kept free of Android so they are unit tested. */
object VoicePillRules {
    /**
     * Shown only while voice is on (or the side button summoned it ready, or
     * a request typed in the home bar runs on, [VoicePillState.auto]),
     * the user allowed it, the launcher isn't in front and the screen is on
     * and unlocked (no window behind the lock screen).
     */
    fun shouldShow(state: VoicePillState?, permitted: Boolean, launcherInFront: Boolean, screenOn: Boolean = true): Boolean =
        state != null && state.up && permitted && !launcherInFront && screenOn

    /** Where a typed home request's answer goes, the launcher being away (see [AnswerRoute]). */
    fun answerRoute(launcherInFront: Boolean, screenUsable: Boolean, permitted: Boolean, cardOpen: Boolean, canNotify: Boolean): AnswerRoute = when {
        launcherInFront || !screenUsable -> AnswerRoute.WAIT
        !permitted -> if (canNotify) AnswerRoute.NOTIFY else AnswerRoute.WAIT
        cardOpen -> AnswerRoute.BUSY
        else -> AnswerRoute.CARD
    }

    /**
     * The side button's long press. Screen off or locked: voice comes on
     * directly, as always. Voice already on: the press turns it off, as
     * always (the voice pill is up already; the press is how voice ends).
     * Screen on and unlocked: no voice, the ready pill over the app in front,
     * or the home bar when the launcher is in front. With nobody to answer the
     * pill (no engine listening) or no right to draw over apps, the press
     * stays the voice button.
     */
    fun assistPress(
        voiceOn: Boolean,
        screenOn: Boolean,
        locked: Boolean,
        launcherInFront: Boolean,
        engineListening: Boolean,
        canDraw: Boolean,
    ): AssistPress = when {
        voiceOn || !screenOn || locked || !engineListening -> AssistPress.VOICE
        launcherInFront -> AssistPress.READY_HOME
        !canDraw -> AssistPress.VOICE
        else -> AssistPress.READY_PILL
    }

    /** The screen came on this recently: a long press that woke it counts as made with the screen off. */
    const val WAKE_GRACE_MS = 1500L

    /** The screen is on for the press: interactive, and not just woken by it. */
    fun screenOnForPress(interactive: Boolean, sinceScreenOnMs: Long?): Boolean =
        interactive && (sinceScreenOnMs == null || sinceScreenOnMs >= WAKE_GRACE_MS)

    /**
     * A tap outside the ready pill, or Back while typing: with the agent at
     * work (its own taps on the app land outside too) the card only folds
     * back to the pill; otherwise the ready pill goes.
     */
    fun readyDismisses(state: VoicePillState): Boolean = state.idle && !state.canStop && !state.busy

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

    /** The pill's border: the working amber whenever its step shows, else the voice phase's. */
    fun border(state: VoicePillState): Int = if (state.atWork && !state.muted) WORKING_AMBER else aurora(state).border

    const val HOLD_TO_END_MS = 3000L
    const val WORKING_AMBER = 0xffffb547.toInt()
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

    /** The ready pill was put away (its close, a tap outside, Back): it goes now, without waiting for Flutter. */
    fun dismissReady() {
        val s = state ?: return
        if (!s.ready && !s.auto) return
        state = s.copy(ready = false, auto = false)
        sync()
    }

    /** Voice ended or nobody is left to answer the pill: no window. */
    fun clear() {
        state = null
        sync()
    }

    /** Voice ended: its pill goes, but not the one of a typed request still running. */
    fun voiceEnded() {
        if (state?.byItself != true) clear()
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
 * last) activity, mute and end (hold end for 3 s); a tap on that card opens
 * the agent's full message out of the pill. Long press: history, in a card
 * out of the pill over the app (as on home), not the launcher.
 * Drag: it moves; let go at a side and it tucks in as a glow tab.
 */
/** The over-app pill's history request to Flutter (plain, so it is testable without Android). */
object PillHistoryAsk {
    const val EVENT = "voicePill:historyOverApp"

    /** Sends [EVENT] through [emit]; false when no engine listens. */
    fun ask(emit: ((String) -> Unit)?): Boolean {
        val send = emit ?: return false
        send(EVENT)
        return true
    }
}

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

    /**
     * Long press on the pill: history opens in place, in a card out of the
     * pill over the app in front, as the long press on home opens it out of
     * the rail. Flutter holds the history, so it is asked for the rows
     * ([PillViewer.showHistory] shows them). Only with no engine listening is
     * the launcher brought forward with history open.
     */
    fun openHistory(context: Context) {
        if (!askFlutterForHistory()) openLauncherHistory(context)
    }

    /** Asks Flutter for the history rows to list over the app; false when no engine listens. */
    fun askFlutterForHistory(): Boolean = PillHistoryAsk.ask(emit)

    /** Opens the launcher with the history blob open. */
    fun openLauncherHistory(context: Context) {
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

    /**
     * Told (on the main thread) whenever the pill's window appears, moves,
     * changes size or goes: the question pill keeps clear of it.
     */
    var onAnchorChanged: (() -> Unit)? = null

    internal fun anchorChanged() {
        try {
            onAnchorChanged?.invoke()
        } catch (e: Exception) {
            Log.w(TAG, "anchor listener failed", e)
        }
    }

    /** A launcher screen is started (no controller yet: none has run). */
    fun launcherInFront(): Boolean = controller?.launcherInFront ?: false

    /**
     * The side button with the screen on and unlocked ([press] is READY_PILL
     * or READY_HOME): Flutter brings up the ready pill, or focuses the home
     * bar. False when no engine listens (the press then stays the voice button).
     */
    fun summon(press: AssistPress): Boolean {
        val send = emit ?: return false
        send(if (press == AssistPress.READY_HOME) VoicePillEvents.READY_HOME else VoicePillEvents.READY)
        return true
    }

    /**
     * The pill's own events, as Flutter gets them; the ready pill's mic goes
     * the voice button's way instead ([VoiceTriggerActivity] puts the app in
     * front for a moment, so the microphone service may start), and its
     * dismissal takes the window down at once.
     */
    private fun fromPill(app: Context, event: String) {
        when (event) {
            VoicePillEvents.VOICE -> {
                VoiceTrigger.launch(app, "pill")
                return
            }
            VoicePillEvents.DISMISS -> main.post { controller?.dismissReady() }
        }
        emit?.invoke(event)
    }

    private fun controller(context: Context): VoicePillController {
        controller?.let { return it }
        val app = context.applicationContext
        return VoicePillController(
            newWindow = { PillOverlayWindow(app, { event -> fromPill(app, event) }, { openHistory(app) }) },
            permitted = { canDraw(app) },
        ).also { controller = it }
    }

    fun update(context: Context, state: VoicePillState) {
        val app = context.applicationContext
        if (state.up) watchScreen(app) else unwatchScreen(app)
        controller(context).update(state)
    }

    /** A launcher screen started (MainActivity.onStart): the pill steps aside. */
    fun launcherStarted(activity: Activity) {
        main.removeCallbacks(recreateTimeout)
        // The launcher is in front: an over-app `phone show` card has nothing left to sit over.
        PillViewer.close()
        AnswerNotice.cancel(activity)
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

    /** Voice mode went off: its pill goes now. */
    fun voiceEnded() {
        controller?.voiceEnded()
        if (controller?.state == null) watchedApp?.let { unwatchScreen(it) }
    }

    /** The engine detached: the window goes now. */
    fun clear() {
        controller?.clear()
        watchedApp?.let { unwatchScreen(it) }
    }

    private val main = Handler(Looper.getMainLooper())
    private val screenUsable = Runnable { controller?.setScreenOn(true) }
    private var watchedApp: Context? = null

    /** The screen is on and not locked. */
    fun usable(app: Context): Boolean =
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
 * The area an over-app pill window is laid out in: the screen less the status
 * and navigation bars (its x and y are measured from there, with
 * `fitInsetsTypes` set as [PillOverlayWindow] does). Shared with the question pill.
 */
fun overlayArea(context: Context, wm: WindowManager): Pair<Int, Int> {
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
        val m = wm.currentWindowMetrics
        val i = m.windowInsets.getInsetsIgnoringVisibility(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
        return (m.bounds.width() - i.left - i.right) to (m.bounds.height() - i.top - i.bottom)
    }
    val dm = context.resources.displayMetrics
    return dm.widthPixels to dm.heightPixels
}

/**
 * Asks WindowManager not to animate moves of this overlay window's origin
 * (see [OverlayMoves]); false when the field can't be reached, and the
 * window then slides as before.
 */
fun noMoveAnimation(params: WindowManager.LayoutParams): Boolean = try {
    val f = WindowManager.LayoutParams::class.java.getField("privateFlags")
    f.setInt(params, OverlayMoves.withoutMoveAnimation(f.getInt(params)))
    true
} catch (e: Throwable) {
    Log.w("VoicePill", "window move animation stays on", e)
    false
}

/**
 * The WindowManager side of the pill: one [PillView] in one overlay window,
 * sized to what is drawn ([PillPlacement.window]): the pill, the open pill,
 * or a tucked handle wholly on screen. Touches outside it reach the app below.
 * The window takes no keys, so the app keeps its own, except while the ready
 * pill's field is being typed in ([ReadyInput]).
 */
private class PillOverlayWindow(
    private val context: Context,
    emit: (String) -> Unit,
    onHistory: () -> Unit,
) : PillWindow {
    private val wm = context.getSystemService(WindowManager::class.java)
    private val placement = screen().let { (w, h) -> PillPlacement(PillSizes.of(context.resources.displayMetrics.density), w, h) }
    private val field = ReadyInput(context) { typing -> setTyping(typing) }
    private val top = PillTop(context)
    private val view = PillView(context, placement, emit, onHistory, { relayout() }, field, top)
    private val root = PillRoot(context, view, field)
    private val params = WindowManager.LayoutParams(
        placement.sizes.pillW,
        placement.sizes.pillH,
        WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
        ViewerFocus.flags(focusable = false),
        PixelFormat.TRANSLUCENT,
    ).apply {
        gravity = Gravity.TOP or Gravity.START
        title = "Voice"
        windowAnimations = 0
        // The keyboard comes up under the pill (it sits at the top); nothing moves for it.
        softInputMode = WindowManager.LayoutParams.SOFT_INPUT_ADJUST_NOTHING
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            fitInsetsTypes = WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout()
        }
        // Opening and closing move the window's origin: no system slide (see [OverlayMoves]).
        noMoveAnimation(this)
    }

    /**
     * The pill itself, in a window over [params]'s that stays put while the
     * blob opens and closes (see [PillWindowRace]). It takes the pill's
     * touches and hands them to the pill's window below, as if they had
     * landed there: Android draws an untouchable overlay at 80% at most.
     */
    private val topParams = WindowManager.LayoutParams(
        placement.sizes.pillW,
        placement.sizes.pillH,
        WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
        WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL,
        PixelFormat.TRANSLUCENT,
    ).apply {
        gravity = Gravity.TOP or Gravity.START
        title = "VoiceTop"
        windowAnimations = 0
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            fitInsetsTypes = WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout()
        }
        noMoveAnimation(this)
    }
    private var added = false
    private var topAdded = false

    init {
        // A touch on the pill on top is the pill window's, at the same spot on screen.
        top.onTouch = { e ->
            val moved = MotionEvent.obtain(e)
            moved.offsetLocation((topParams.x - params.x).toFloat(), (topParams.y - params.y).toFloat())
            try {
                root.dispatchTouchEvent(moved)
            } finally {
                moved.recycle()
            }
        }
    }

    init {
        apply()
    }

    /**
     * The area the overlay is laid out in: the screen less the status and
     * navigation bars (an overlay window's x and y are measured from there).
     */
    private fun screen(): Pair<Int, Int> = overlayArea(context, wm)

    override fun add(): Boolean {
        if (added) return true
        return try {
            apply()
            wm.addView(root, params)
            added = true
            addTop()
            VoicePill.anchorChanged()
            true
        } catch (e: Exception) {
            Log.w("VoicePill", "overlay refused", e)
            false
        }
    }

    /** The pill's window on top; without it the pill's own window draws the pill, as before. */
    private fun addTop() {
        if (topAdded) return
        try {
            wm.addView(top, topParams)
            topAdded = true
        } catch (e: Exception) {
            Log.w("VoicePill", "pill window on top refused", e)
        }
        view.setTopOn(topAdded)
    }

    override fun remove() {
        field.stopTyping()
        view.stop()
        if (topAdded) {
            topAdded = false
            view.setTopOn(false)
            try {
                wm.removeViewImmediate(top)
            } catch (_: Exception) {
            }
        }
        if (!added) return
        added = false
        try {
            wm.removeViewImmediate(root)
        } catch (_: Exception) {
        }
        VoicePill.anchorChanged()
    }

    override fun render(state: VoicePillState) = view.show(state)

    override fun setScreenOn(on: Boolean) = view.setScreenOn(on)

    override fun anchor(): PillRect? = if (added) PillRect(params.x, params.y, params.width, params.height) else null

    private fun apply(): Boolean {
        val (w, h) = screen()
        if (w != placement.screenW || h != placement.screenH) placement.setScreen(w, h)
        applyTop()
        val r = placement.window()
        if (params.x == r.x && params.y == r.y && params.width == r.w && params.height == r.h) return false
        params.x = r.x
        params.y = r.y
        params.width = r.w
        params.height = r.h
        return true
    }

    /**
     * The window on top follows the pill; while tucked it stays where it
     * was, drawing nothing, and lets touches through.
     */
    private fun applyTop() {
        val r = placement.pillOnScreen()
        val untouchable = WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE
        val flags = if (r == null) topParams.flags or untouchable else topParams.flags and untouchable.inv()
        val x = r?.x ?: topParams.x
        val y = r?.y ?: topParams.y
        val w = r?.w ?: topParams.width
        val h = r?.h ?: topParams.height
        if (topParams.x == x && topParams.y == y && topParams.width == w && topParams.height == h && topParams.flags == flags) return
        topParams.x = x
        topParams.y = y
        topParams.width = w
        topParams.height = h
        topParams.flags = flags
        if (!topAdded) return
        try {
            wm.updateViewLayout(top, topParams)
        } catch (_: Exception) {
            topParams.width = -1
        }
    }

    private fun relayout() {
        if (!apply() || !added) return
        update()
        VoicePill.anchorChanged()
    }

    /** Typing in the ready pill: the window takes keys (the keyboard), and hands them back after. */
    private fun setTyping(on: Boolean) {
        if (ViewerFocus.takesKeys(params.flags) == on) return
        params.flags = ViewerFocus.withKeys(params.flags, on)
        if (added) update()
    }

    private fun update() {
        try {
            wm.updateViewLayout(root, params)
        } catch (_: Exception) {
            // Force a retry on the next layout/update rather than assuming WindowManager accepted params.
            params.width = -1
        }
    }
}

/**
 * The pill drawn in its own window over the blob's ([PillWindowRace]):
 * [PillView] draws into it and redraws it with itself.
 */
@SuppressLint("ViewConstructor")
private class PillTop(context: Context) : View(context) {
    var drawer: ((Canvas, Float, Float) -> Unit)? = null

    /** Its touches, handed to the pill's window. */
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

/**
 * The pill window's root: the drawn [pill] and, over its open ready card,
 * the [field]. A touch outside the window goes to the pill (it closes, or
 * puts the ready pill away), but not while typing: the keyboard's touches
 * arrive as outside touches too (as on the question pill).
 */
@SuppressLint("ViewConstructor")
private class PillRoot(context: Context, private val pill: View, private val field: ReadyInput) : FrameLayout(context) {
    init {
        addView(pill, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
        addView(field, LayoutParams(0, 0))
        field.visibility = GONE
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun dispatchTouchEvent(e: MotionEvent): Boolean {
        if (e.actionMasked == MotionEvent.ACTION_OUTSIDE) {
            if (!field.typing) pill.onTouchEvent(e)
            return true
        }
        return super.dispatchTouchEvent(e)
    }

    override fun onWindowFocusChanged(hasWindowFocus: Boolean) {
        super.onWindowFocusChanged(hasWindowFocus)
        field.windowFocused(hasWindowFocus)
    }
}

/**
 * The ready pill's text field: a request for the home agent. A press in it
 * makes the window take keys and brings up the keyboard; sending, Back,
 * closing or the pill going hands the keys back to the app.
 */
@SuppressLint("ViewConstructor", "AppCompatCustomView")
private class ReadyInput(context: Context, private val onTyping: (Boolean) -> Unit) : EditText(context) {
    var typing = false
        private set

    /** Typed text is sent ([VoicePillEvents.send]). */
    var onSend: (String) -> Unit = {}

    /** Back while typing. */
    var onBack: () -> Unit = {}

    private val imm get() = context.getSystemService(InputMethodManager::class.java)

    init {
        isSingleLine = true
        imeOptions = EditorInfo.IME_ACTION_SEND or EditorInfo.IME_FLAG_NO_FULLSCREEN
        inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
        hint = "ask the agent"
        background = null
        setPadding(0, 0, 0, 0)
        gravity = Gravity.CENTER_VERTICAL or Gravity.START
        contentDescription = "Request for the agent"
        // No caret until typing: the window has no focus to give it otherwise.
        isCursorVisible = false
        setOnEditorActionListener { _, action, event ->
            val enter = event?.keyCode == KeyEvent.KEYCODE_ENTER && event.action == KeyEvent.ACTION_DOWN
            if (action == EditorInfo.IME_ACTION_SEND || action == EditorInfo.IME_ACTION_DONE || enter) {
                onSend(text?.toString().orEmpty())
                true
            } else {
                false
            }
        }
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_DOWN) startTyping()
        return super.onTouchEvent(event)
    }

    /** Take the keys; the keyboard comes up once the window has focus ([windowFocused]). */
    fun startTyping() {
        if (typing) return
        typing = true
        isCursorVisible = true
        onTyping(true)
        if (hasWindowFocus()) showKeyboard()
    }

    fun windowFocused(focused: Boolean) {
        if (focused && typing) showKeyboard()
    }

    private fun showKeyboard() {
        requestFocus()
        post { if (typing) imm?.showSoftInput(this, InputMethodManager.SHOW_IMPLICIT) }
    }

    /** Keyboard down, keys back to the app. */
    fun stopTyping() {
        if (!typing) return
        typing = false
        isCursorVisible = false
        try {
            imm?.hideSoftInputFromWindow(windowToken, 0)
        } catch (_: Exception) {
        }
        clearFocus()
        onTyping(false)
    }

    /** Back reaches the field before the keyboard takes it: the pill decides. */
    override fun onKeyPreIme(keyCode: Int, event: KeyEvent): Boolean {
        if (keyCode != KeyEvent.KEYCODE_BACK) return super.onKeyPreIme(keyCode, event)
        if (event.action == KeyEvent.ACTION_UP && !event.isCanceled) onBack()
        return true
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
    /** The ready pill's text field, laid over its open card (see [syncField]). */
    private val field: ReadyInput,
    /** The pill's own window on top (see [PillWindowRace]), drawn from here. */
    top: PillTop,
) : View(context), PillEffects {
    private val density = context.resources.displayMetrics.density
    private fun dp(v: Float) = v * density

    private var state = VoicePillState.OFF
    private var aurora = VoicePillRules.aurora(state)
    private var borderColour = VoicePillRules.border(state)
    private var screenOn = true
    private var running = false
    private val start = SystemClock.uptimeMillis()

    private val painter = PillPainter(density)
    private val box = Paint(Paint.ANTI_ALIAS_FLAG)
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
        typeface = LauncherFonts.code(context).regular
        textAlign = Paint.Align.LEFT
    }
    // Home's blob titles are uiText.code: JetBrains Mono from the app's assets.
    private val codeFont = LauncherFonts.code(context)
    private val boldMono = codeFont.bold
    private val regularMono = codeFont.regular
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
    private val iconPath = Path()
    private val rect = RectF()

    // The blob's open/close, on display frames while it moves.
    private val ui = PillInteraction(
        placement,
        { now() },
        this,
        hasActivity = { state.hasActivity },
        canStop = { state.canStop },
        ready = { state.idle },
        // Not while a card out of the pill is open over the app (a touch in it is outside this window).
        dismissible = { VoicePillRules.readyDismisses(state) && !PillViewer.showing },
        swipesAway = { state.byItself },
    )

    /** Where the field sits now (null: hidden), as last applied. */
    private var fieldAt: PillBox? = null
    private val applyFieldNow = Runnable { applyField() }

    init {
        field.onSend = { text ->
            VoicePillEvents.send(text)?.let { event ->
                field.setText("")
                field.stopTyping()
                send(event)
            }
        }
        field.onBack = {
            if (VoicePillRules.readyDismisses(state)) {
                ui.dismiss()
            } else {
                field.stopTyping()
                ui.close()
            }
        }
    }
    private val frames = PillFrames(this, ui) { screenOn }

    // The pill in its window on top (see [PillWindowRace]).
    private var topView: PillTop? = null
    /** The window on top is up: it draws the pill, and this window only the blob around it. */
    private var topOn = false
    /** When this window got the open blob's size (0: it hasn't). */
    private var sizedAt = 0L
    /** When the blob closed all the way (0: it hasn't yet). */
    private var closedAt = 0L
    private val tryOpen = Runnable { ui.startOpenIfReady() }

    init {
        topView = top
        top.drawer = { c, w, h -> drawTop(c, w, h) }
    }

    fun setTopOn(on: Boolean) {
        topOn = on
        invalidate()
    }

    override fun invalidate() {
        super.invalidate()
        topView?.invalidate()
    }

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

    private val gesture = PillGesture(ViewConfiguration.get(context).scaledTouchSlop.toFloat(), ui, context.resources.displayMetrics.density)
    private val longPressTimeoutMs = ViewConfiguration.getLongPressTimeout().toLong()
    private val longPressTick = Runnable { gesture.onLongPress() }

    private val mode: PillMode get() = placement.mode

    fun show(next: VoicePillState) {
        // Up by itself for a running request, it stays closed.
        val becameReady = next.idle && next.ready && !(state.idle && state.ready)
        state = next
        aurora = VoicePillRules.aurora(next)
        borderColour = VoicePillRules.border(next)
        if (!next.idle) field.stopTyping()
        // Summoned by the side button: it comes up open, the field and mic in reach.
        if (becameReady && mode == PillMode.PILL) post { if (state.idle && mode == PillMode.PILL) ui.open() }
        styleField()
        contentDescription = if (next.idle) {
            "agent ${next.label}, ${next.activityTitle}".trimEnd(' ', ',')
        } else if (next.hasActivity) "voice ${next.label}, agent ${next.activityTitle} ${next.activityDetail}".trim() else "voice ${next.label}"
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
        removeCallbacks(applyFieldNow)
        settleNow()
    }

    /** The field in the theme's colours and the card's code font. */
    private fun styleField() {
        field.typeface = regularMono
        field.textSize = 13f
        field.setTextColor(state.text)
        field.setHintTextColor(withAlpha(state.subtle, 0.8f))
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            field.textCursorDrawable = android.graphics.drawable.GradientDrawable().apply {
                setColor(VoicePillRules.MUTE_CYAN)
                setSize(dp(1.5f).roundToInt(), dp(16f).roundToInt())
            }
        }
    }

    /**
     * Where the field should be: over the ready card once it is all the way
     * open (and not on its way closed), else nowhere. Moved after the draw
     * that found it out of place.
     */
    private fun fieldBox(): PillBox? {
        if (!state.idle || mode != PillMode.OPEN || ui.motion.target != 1.0) return null
        if (PillLayout.contentAlpha(ui.motion.progress) < 1f) return null
        if (width != placement.open.window.w || height != placement.open.window.h) return null
        val c = PillLayout.controls(placement.open, placement.sizes)
        return PillLayout.readyField(c, placement.sizes, state.canStop)
    }

    private fun syncField() {
        if (fieldBox() != fieldAt) {
            removeCallbacks(applyFieldNow)
            post(applyFieldNow)
        }
    }

    private fun applyField() {
        val box = fieldBox()
        if (box == fieldAt) return
        fieldAt = box
        if (box == null) {
            field.stopTyping()
            field.visibility = GONE
            return
        }
        val pad = dp(14f).roundToInt()
        val lp = field.layoutParams as android.widget.FrameLayout.LayoutParams
        lp.leftMargin = box.left.roundToInt() + pad
        lp.topMargin = box.top.roundToInt()
        lp.width = (box.right - box.left).roundToInt() - pad * 2
        lp.height = (box.bottom - box.top).roundToInt()
        field.layoutParams = lp
        field.visibility = VISIBLE
    }

    private fun now() = System.nanoTime() / 1_000_000

    /** Nobody can watch it move: the blob jumps to where it was going. */
    private fun settleNow() = frames.settleNow()

    private fun startFrames() = frames.start()

    /** The look or place changed: the window follows, then this redraws. */
    override fun changed() {
        if (mode != PillMode.OPEN) endDownAt = 0L
        relayout()
        updateExclusion()
        schedule()
        invalidate()
    }

    override fun canStartOpen(): Boolean = width == placement.open.window.w && height == placement.open.window.h &&
        (!topOn || PillWindowRace.settled(sizedAt, SystemClock.uptimeMillis()))

    override fun holdShrink(): Boolean {
        if (!topOn || !isAttachedToWindow || !screenOn) return false
        val now = SystemClock.uptimeMillis()
        if (closedAt == 0L) closedAt = now
        val hold = PillWindowRace.holdShrink(closedAt, now)
        if (!hold) closedAt = 0L
        return hold
    }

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
        val open = placement.open.window
        sizedAt = if (w == open.w && h == open.h) SystemClock.uptimeMillis() else 0L
        removeCallbacks(tryOpen)
        if (sizedAt != 0L && topOn) postDelayed(tryOpen, PillWindowRace.SETTLE_MS + 1)
        ui.startOpenIfReady()
    }

    override fun onDraw(canvas: Canvas) {
        val w = width.toFloat()
        val h = height.toFloat()
        when (mode) {
            PillMode.TUCKED_LEFT, PillMode.TUCKED_RIGHT -> {
                drawTuckTab(canvas, w, h)
                syncField()
                return
            }
            // With the window on top up, the pill is its to draw.
            PillMode.PILL -> if (PillDrawGuard.keepOpenLayout(mode, w.toInt(), h.toInt(), placement.sizes, placement.open)) {
                drawOpen(canvas)
            } else if (!topOn) {
                drawPill(canvas, 0f, 0f, w, h, fill = true, borderAlpha = 1f)
            }
            PillMode.OPEN -> if (PillDrawGuard.keepClosedPill(mode, w.toInt(), h.toInt(), placement.sizes, placement.open)) {
                if (!topOn) drawPill(canvas, 0f, 0f, w, h, fill = true, borderAlpha = 1f)
            } else {
                drawOpen(canvas)
            }
        }
        syncField()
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

    /** The pill: 120 × 27.5 dp (r=10 dp), raised fill, 1.25 dp phase-coloured border at 35%, and its lines. */
    private fun drawPill(canvas: Canvas, l: Float, t: Float, r: Float, b: Float, fill: Boolean, borderAlpha: Float) {
        painter.drawPillBox(canvas, l, t, r, b, placement.sizes.pillRadius.toFloat(), state.surface, borderColour, fill, borderAlpha)
        drawStep(canvas, l + dp(9f), r - dp(9f), t, b)
    }

    /**
     * What the closed pill says, one design for a typed request, the
     * summoned pill and voice: at work, "working…" and the agent's step with
     * the comet along its foot; voice otherwise, its state over the wave.
     */
    private fun drawStep(canvas: Canvas, left: Float, right: Float, top: Float, bottom: Float) {
        for (l in PillLayout.stepLines(state, density, bottom - top)) {
            text.typeface = if (l.bold) boldMono else regularMono
            text.textSize = dp(l.sizeDp)
            text.color = l.color
            canvas.drawText(TextUtils.ellipsize(l.text, text, right - left, TextUtils.TruncateAt.END).toString(), left, top + l.baseline, text)
        }
        if (state.showsWave) drawWave(canvas, left, right, top + dp(18.5f), dp(5.5f))
        if (state.atWork) drawComet(canvas, left, right, bottom - dp(2.5f), waveTime())
    }

    /** Stepped <= 30 a second, even while the blob moves on every frame. */
    private fun waveTime(): Float = ((SystemClock.uptimeMillis() - start) / WAVE_TICK_MS) * (WAVE_TICK_MS / 1000f)

    /**
     * The blob at its current open amount, then the pill on it (unless the
     * window on top draws it) and the controls fading in. Nothing at all
     * while it is closed, with the window on top up: those are the frames
     * around this window's resize (see [PillWindowRace]).
     */
    private fun drawOpen(canvas: Canvas) {
        if (topOn && !PillWindowRace.drawsBlob(ui.motion.progress)) return
        val s = placement.sizes
        val o = placement.open
        val p = painter.drawBlob(canvas, o, s, ui.motion.progress, state.surface, borderColour)
        if (!topOn) {
            val pill = o.pill
            drawPill(canvas, pill.left, pill.top, pill.right, pill.bottom, fill = false, borderAlpha = (1f - p.toFloat()).coerceIn(0f, 1f))
        }
        val a = PillLayout.contentAlpha(p)
        if (a > 0f) drawControls(canvas, PillLayout.controls(o, s), a)
    }

    /**
     * The window on top ([w] x [h], the pill's size): the pill, closed or
     * as the open blob's tab (its border fading as the blob opens); nothing
     * while tucked.
     */
    private fun drawTop(canvas: Canvas, w: Float, h: Float) {
        if (!topOn) return
        val borderAlpha = when (mode) {
            PillMode.TUCKED_LEFT, PillMode.TUCKED_RIGHT -> return
            PillMode.PILL -> 1f
            PillMode.OPEN -> if (PillDrawGuard.keepClosedPill(mode, width, height, placement.sizes, placement.open)) 1f else (1f - ui.motion.progress.toFloat()).coerceIn(0f, 1f)
        }
        drawPill(canvas, 0f, 0f, w, h, fill = true, borderAlpha = borderAlpha)
    }

    private fun withAlpha(color: Int, alpha: Float): Int = PillPainter.withAlpha(color, alpha)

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
        val strength = when {
            state.phase == "speaking" -> 1f
            state.phase == "hearing" -> 0.95f
            state.phase == "connecting" -> 0.22f
            state.phase == "listening" -> 0.55f
            else -> 0.5f
        }
        val t = waveTime()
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
                val a = amp * strength * ampScale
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
    }

    /** The comet of work in progress, running along [mid]. */
    private fun drawComet(canvas: Canvas, left: Float, right: Float, mid: Float, t: Float) {
        val frac = (t * 0.65f) % 1f
        val headX = left + frac * (right - left + cometW)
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

    /**
     * The agent's activity (title in its state's colour, detail) over the
     * voice line, or the voice title alone; the subtitle (or "ending in
     * 3/2/1"); 44 × 44 dp mute & end buttons; the 54 × 54 dp end ring.
     */
    private fun drawControls(canvas: Canvas, c: PillControls, a: Float) {
        if (state.idle) {
            drawReadyControls(canvas, c, a)
            return
        }
        val ending = if (endDownAt == 0L) null else VoicePillRules.endingIn(SystemClock.uptimeMillis() - endDownAt)
        val textRight = if (state.canStop) c.stop.left else c.camera.left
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

        if (state.canStop) drawStop(canvas, c.stop.centerX, c.stop.centerY, c.button, a)

        // 44 × 44 dp circular camera button (surface fill, text-coloured camera glyph).
        box.color = withAlpha(state.cardSurface, a)
        canvas.drawCircle(c.camera.centerX, c.camera.centerY, c.button, box)
        drawCameraGlyph(canvas, c.camera.centerX, c.camera.centerY, withAlpha(state.text, a))

        // 44 × 44 dp circular mute button (surface fill, #36d6ff mic or #ff8e8e slashed mic).
        box.color = withAlpha(state.cardSurface, a)
        canvas.drawCircle(mx, y, c.button, box)
        drawMicGlyph(canvas, mx, y, withAlpha(if (state.muted) VoicePillRules.END_RED else VoicePillRules.MUTE_CYAN, a), slashed = state.muted)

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

    /**
     * The ready card (voice off): the agent's activity or "agent ready", the
     * field's box (the field itself is a view over it), stop while the agent
     * works, the mic (voice on) and close.
     */
    private fun drawReadyControls(canvas: Canvas, c: PillControls, a: Float) {
        val s = placement.sizes
        val maxTextW = (c.end.centerX + c.button - c.labelX).coerceAtLeast(0f)
        for (l in PillLayout.readyLines(c, s, state)) {
            text.typeface = if (l.bold) boldMono else regularMono
            text.textSize = dp(l.sizeDp)
            text.color = withAlpha(l.color, a)
            canvas.drawText(TextUtils.ellipsize(l.text, text, maxTextW, TextUtils.TruncateAt.END).toString(), c.labelX, l.baseline, text)
        }

        val f = PillLayout.readyField(c, s, state.canStop)
        rect.set(f.left, f.top, f.right, f.bottom)
        val r = (f.bottom - f.top) / 2f
        box.color = withAlpha(state.cardSurface, a)
        canvas.drawRoundRect(rect, r, r, box)
        iconPaint.color = withAlpha(VoicePillRules.MUTE_CYAN, a * if (field.typing) 0.8f else 0.3f)
        canvas.drawRoundRect(rect, r, r, iconPaint)

        if (state.canStop) drawStop(canvas, c.camera.centerX, c.camera.centerY, c.button, a)

        box.color = withAlpha(state.cardSurface, a)
        canvas.drawCircle(c.mute.centerX, c.mute.centerY, c.button, box)
        drawMicGlyph(canvas, c.mute.centerX, c.mute.centerY, withAlpha(VoicePillRules.MUTE_CYAN, a), slashed = false)

        box.color = withAlpha(state.cardSurface, a)
        canvas.drawCircle(c.end.centerX, c.end.centerY, c.button, box)
        iconPaint.color = withAlpha(state.text, a)
        val x = dp(6f)
        canvas.drawLine(c.end.centerX - x, c.end.centerY - x, c.end.centerX + x, c.end.centerY + x, iconPaint)
        canvas.drawLine(c.end.centerX - x, c.end.centerY + x, c.end.centerX + x, c.end.centerY - x, iconPaint)
    }

    /** The stop button: a red square in a square, on the card's surface. */
    private fun drawStop(canvas: Canvas, cx: Float, cy: Float, radius: Float, a: Float) {
        box.color = withAlpha(state.cardSurface, a)
        canvas.drawCircle(cx, cy, radius, box)
        iconPaint.color = withAlpha(VoicePillRules.END_RED, a * 0.55f)
        rect.set(cx - dp(7f), cy - dp(7f), cx + dp(7f), cy + dp(7f))
        canvas.drawRoundRect(rect, dp(2f), dp(2f), iconPaint)
        box.color = withAlpha(VoicePillRules.END_RED, a)
        rect.set(cx - dp(4f), cy - dp(4f), cx + dp(4f), cy + dp(4f))
        canvas.drawRoundRect(rect, dp(1f), dp(1f), box)
    }

    /** The 20 × 20 dp mic glyph centred on ([mx], [y]); [slashed] while muted. */
    private fun drawMicGlyph(canvas: Canvas, mx: Float, y: Float, color: Int, slashed: Boolean) {
        iconPaint.color = color
        rect.set(mx - dp(2.5f), y - dp(7.5f), mx + dp(2.5f), y + dp(1.67f))
        canvas.drawRoundRect(rect, dp(2.5f), dp(2.5f), iconPaint)
        rect.set(mx - dp(5.83f), y - dp(6.67f), mx + dp(5.83f), y + dp(5f))
        canvas.drawArc(rect, 0f, 180f, false, iconPaint)
        canvas.drawLine(mx, y + dp(5f), mx, y + dp(7.5f), iconPaint)
        if (slashed) canvas.drawLine(mx - dp(6.67f), y - dp(6.67f), mx + dp(6.67f), y + dp(6.67f), iconPaint)
    }

    /** A camera: rounded body with a bump on top and a round lens, 20 × 16 dp around ([cx], [cy]). */
    private fun drawCameraGlyph(canvas: Canvas, cx: Float, cy: Float, color: Int) {
        iconPaint.color = color
        rect.set(cx - dp(9f), cy - dp(5.5f), cx + dp(9f), cy + dp(7f))
        canvas.drawRoundRect(rect, dp(2.5f), dp(2.5f), iconPaint)
        iconPath.rewind()
        iconPath.moveTo(cx - dp(4.5f), cy - dp(5.5f))
        iconPath.lineTo(cx - dp(3f), cy - dp(8f))
        iconPath.lineTo(cx + dp(3f), cy - dp(8f))
        iconPath.lineTo(cx + dp(4.5f), cy - dp(5.5f))
        canvas.drawPath(iconPath, iconPaint)
        canvas.drawCircle(cx, cy + dp(0.8f), dp(3.4f), iconPaint)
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

    override fun runFrames() {
        // Opening or closing again: a later close waits its own blank frame out.
        closedAt = 0L
        startFrames()
    }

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
