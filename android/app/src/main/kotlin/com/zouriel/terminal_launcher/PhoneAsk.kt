package com.zouriel.terminal_launcher

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.res.ColorStateList
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.Rect
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.media.AudioManager
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.view.ContextThemeWrapper
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import androidx.core.graphics.ColorUtils
import androidx.recyclerview.widget.LinearLayoutManager
import androidx.recyclerview.widget.RecyclerView
import com.google.android.material.button.MaterialButton
import com.google.android.material.chip.Chip
import com.google.android.material.chip.ChipGroup
import com.google.android.material.imageview.ShapeableImageView
import com.google.android.material.progressindicator.CircularProgressIndicator
import com.google.android.material.shape.CornerFamily
import com.google.android.material.shape.ShapeAppearanceModel
import com.google.android.material.textfield.TextInputEditText
import com.google.android.material.textfield.TextInputLayout
import io.flutter.plugin.common.MethodChannel
import com.zouriel.asl.phone.PhoneCommandHandler
import com.zouriel.asl.phone.PhoneReply
import com.zouriel.asl.phone.handlers.SpeechCommands
import com.zouriel.asl.phone.phoneFail
import java.io.File
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.Executors

enum class AskKind { OPTIONS, TEXT, AUTH }
data class AskRequest(val question: String, val kind: AskKind, val options: List<String>, val timeoutSeconds: Long, val image: String? = null, val dismissAuth: Boolean = false, val images: List<String> = emptyList(), val imagesFromGallery: Int? = null, val inbox: Int? = null, val ssh: Boolean = false)
data class AskTerminalResult(val answer: String, val exitCode: Int, val message: String)

/** Android-free facts used to decide whether another window can hide the ask bubble. */
data class AskWindowBounds(val left: Int, val top: Int, val right: Int, val bottom: Int) {
    fun intersects(other: AskWindowBounds) = left < other.right && right > other.left && top < other.bottom && bottom > other.top
}
data class AskWindowDescriptor(
    val type: Int,
    val layer: Int,
    val packageName: String?,
    val bounds: AskWindowBounds,
    val ours: Boolean = false,
)

/** Kept pure so the Samsung-specific recovery decision is unit-testable. */
object PhoneAskOverlayRecovery {
    const val MAX_RE_ADDS = 3
    const val ADD_GRACE_MS = 800L
    const val TYPE_APPLICATION = 1
    const val TYPE_INPUT_METHOD = 2
    const val TYPE_SYSTEM = 3

    /**
     * An overlay reports unattached/GONE briefly after addView().  That is not
     * evidence that it is hidden, and its resulting WINDOWS_CHANGED event is
     * our own bookkeeping rather than an OEM z-order failure.
     *
     * The grace runs from whichever came last: the addView() ([lastOverlayMutationMs])
     * or the moment the window was really up, attached and first drawn ([windowUpAtMs]).
     * With a busy main thread the window attaches, draws and only then shows up in
     * the accessibility window list, seconds after addView(). Counting from addView()
     * called that late window "hidden" and re-added it, which took it down again and
     * started the same wait over: the bubble stayed off screen. A view that is
     * attached but not drawn yet should be passed as not attached.
     */
    fun shouldReAdd(
        windows: List<AskWindowDescriptor>, bubbleBounds: AskWindowBounds,
        viewAttached: Boolean = true, viewShown: Boolean, reAdds: Int,
        nowMs: Long = Long.MAX_VALUE, lastOverlayMutationMs: Long = Long.MIN_VALUE,
        isWindowsChangedEvent: Boolean = false,
        windowUpAtMs: Long = Long.MIN_VALUE,
    ): Boolean {
        if (reAdds >= MAX_RE_ADDS || !viewAttached) return false
        val settledFrom = maxOf(lastOverlayMutationMs, windowUpAtMs)
        val inGrace = nowMs - settledFrom in 0 until ADD_GRACE_MS
        if (inGrace || (isWindowsChangedEvent && settledFrom != Long.MIN_VALUE && nowMs <= settledFrom + ADD_GRACE_MS)) return false
        if (!viewShown) return true
        val ours = windows.filter { it.ours }
        // The touchable bubble must be represented at its own screen bounds. The
        // halo is also logged, but some OEMs omit non-touchable windows here.
        if (ours.none { it.bounds.intersects(bubbleBounds) }) return true
        val bubbleLayer = ours.filter { it.bounds.intersects(bubbleBounds) }.maxOfOrNull { it.layer }
            ?: return true
        return windows.any { window ->
            !window.ours && window.packageName != "com.android.systemui" &&
                window.type != TYPE_INPUT_METHOD &&
                (window.type == TYPE_APPLICATION || window.type == TYPE_SYSTEM) &&
                window.layer > bubbleLayer && window.bounds.intersects(bubbleBounds)
        }
    }
}

/** Where a live question shows: in the launcher's agent conversation, or the pill over another app. */
enum class AskSurface { INLINE, PILL }

/** Notification channel follows the question's surface: quiet inline, alerting once it needs attention. */
object AskNotificationChannels {
    const val ALERT = "agent_questions"
    const val INLINE = "agent_questions_inline"

    fun forSurface(surface: AskSurface): String = when (surface) {
        AskSurface.INLINE -> INLINE
        AskSurface.PILL -> ALERT
    }
}

/** Kept pure so the home/pill routing is unit-testable. */
object AskSurfaceRules {
    /** Leaving home waits this long before the pill comes, so a passing pause (a dialog, a rebuild) doesn't flash it. */
    const val LEAVE_HOME_GRACE_MS = 350L

    /** Home resumed and in front, with Flutter listening for it: inline. Anything else: the pill. */
    fun route(homeInFront: Boolean, flutterListening: Boolean): AskSurface =
        if (homeInFront && flutterListening) AskSurface.INLINE else AskSurface.PILL
}

/**
 * The surface of the one live question. Exactly one surface at a time: [start]
 * picks it, [update] says when it moves (null: it stays). While the photo
 * picker is open for it ([browsing]) the launcher is paused but the question
 * stays where it is.
 */
class AskSurfaceTracker {
    var current: AskSurface? = null
        private set

    fun start(homeInFront: Boolean, flutterListening: Boolean): AskSurface =
        AskSurfaceRules.route(homeInFront, flutterListening).also { current = it }

    fun update(homeInFront: Boolean, flutterListening: Boolean, browsing: Boolean = false): AskSurface? {
        val now = current ?: return null
        if (browsing) return null
        val next = AskSurfaceRules.route(homeInFront, flutterListening)
        if (next == now) return null
        current = next
        return next
    }

    /** Would [update] move the question to the pill (the move that waits [AskSurfaceRules.LEAVE_HOME_GRACE_MS])? */
    fun leavingHome(homeInFront: Boolean, flutterListening: Boolean, browsing: Boolean = false): Boolean =
        current == AskSurface.INLINE && !browsing && AskSurfaceRules.route(homeInFront, flutterListening) == AskSurface.PILL

    fun end() { current = null }
}

/** The events the launcher's Flutter side gets for an inline question, and how its answers map to results. */
object AskInlineEvents {
    const val SHOW = "phoneAsk:"
    const val END = "phoneAskEnd:"

    fun candidates(request: AskRequest): List<String> =
        if (request.kind == AskKind.AUTH) emptyList() else request.images.ifEmpty { listOfNotNull(request.image) }

    fun show(token: Long, request: AskRequest): String {
        val kind = when (request.kind) { AskKind.OPTIONS -> "options"; AskKind.TEXT -> "text"; AskKind.AUTH -> "auth" }
        val images = candidates(request)
        val json = org.json.JSONObject()
            .put("token", token.toString())
            .put("question", request.question)
            .put("kind", kind)
            .put("options", org.json.JSONArray(request.options))
            .put("images", images.size)
            // One picture asks "is it this one?"; several (or a gallery) ask which.
            .put("confirm", images.size == 1 && request.images.isEmpty())
            .put("dismissAuth", request.dismissAuth)
        return SHOW + json.toString()
    }

    fun end(token: Long) = END + token

    /**
     * Flutter's answer to the same result the pill gives: "answer" (the text
     * as typed or the option tapped), "image" (the [index]th candidate's path)
     * or "dismiss" (×: "done" for an auth that may not be dismissed). Null:
     * nothing to answer yet.
     */
    fun result(request: AskRequest, action: String, answer: String?, index: Int?): AskTerminalResult? = when (action) {
        "answer" -> answer?.let { PhoneAskText.result(it) }
        "image" -> candidates(request).getOrNull(index ?: -1)?.let { PhoneAskText.result(it) }
        "dismiss" -> if (request.kind == AskKind.AUTH && !request.dismissAuth) PhoneAskText.result("done") else PhoneAskText.dismissed()
        else -> null
    }
}

/**
 * Whether a launcher screen is resumed (the home screen in front), and the
 * launcher's Flutter side for inline questions. The live question listens
 * through [changed]. Main thread.
 */
object AskHome {
    private val resumed = LinkedHashSet<Int>()

    /** Set by [PlatformBridge] while Flutter listens for events. */
    @Volatile var emit: ((String) -> Unit)? = null

    /** The live question's: something here changed. */
    var listener: (() -> Unit)? = null

    val inFront: Boolean get() = resumed.isNotEmpty()
    val listening: Boolean get() = emit != null

    fun resumed(id: Int) { if (resumed.add(id)) changed() }
    fun paused(id: Int) { if (resumed.remove(id)) changed() }

    fun changed() {
        try { listener?.invoke() } catch (e: Exception) { android.util.Log.w("TerminalLauncher", "ask routing failed", e) }
    }
}

/** Small, rootfs-visible rolling log for diagnosing OEM window ordering. */
object PhoneAskDebug {
    private const val MAX_BYTES = 200 * 1024
    private const val RELATIVE_PATH = "root/.cache/phone-ask-debug.log"

    @Synchronized fun append(rootfs: File, line: String) {
        try {
            val file = File(rootfs, RELATIVE_PATH)
            file.parentFile?.mkdirs()
            file.appendText("${System.currentTimeMillis()} $line\n")
            if (file.length() > MAX_BYTES) {
                val bytes = file.readBytes()
                var start = (bytes.size - MAX_BYTES).coerceAtLeast(0)
                while (start < bytes.size && bytes[start] != '\n'.code.toByte()) start++
                file.writeBytes(bytes.copyOfRange((start + 1).coerceAtMost(bytes.size), bytes.size))
            }
        } catch (_: Exception) { /* Diagnostics must never break an ask. */ }
    }

    @Synchronized fun lastLines(rootfs: File, count: Int = 80): String = try {
        File(rootfs, RELATIVE_PATH).takeIf { it.isFile }?.readLines()?.takeLast(count)?.joinToString("\n").orEmpty()
    } catch (_: Exception) { "" }
}

/** Parsing and result mapping are Android-free so command behavior stays unit-testable. */
object PhoneAskText {
    const val DEFAULT_TIMEOUT_SECONDS = 600L
    const val ESCALATE_AFTER_MS = 60_000L
    const val AUTH_ESCALATE_AFTER_MS = 30_000L
    const val USAGE = "usage: phone ask <question> [--image <path> | --images <path...> | --images-from-gallery N] [--options A,B,C | --text | --auth] [--timeout seconds] [--inbox id]"

    fun parse(args: List<String>): AskRequest {
        val question = args.getOrNull(1)?.trim().takeUnless { it.isNullOrEmpty() } ?: phoneFail(USAGE)
        var kind: AskKind? = null
        var options = emptyList<String>()
        var timeout = DEFAULT_TIMEOUT_SECONDS
        var image: String? = null
        var images = emptyList<String>()
        var imagesFromGallery: Int? = null
        var inbox: Int? = null
        var ssh = false
        var i = 2
        while (i < args.size) {
            when (args[i]) {
                "--options" -> {
                    if (kind != null) phoneFail("choose only one of --options, --text, or --auth; $USAGE")
                    options = args.getOrNull(++i)?.split(',')?.map { it.trim() }?.filter { it.isNotEmpty() }.orEmpty()
                    if (options.size < 2) phoneFail("--options needs at least two comma-separated choices; $USAGE")
                    kind = AskKind.OPTIONS
                }
                "--text" -> {
                    if (kind != null) phoneFail("choose only one of --options, --text, or --auth; $USAGE")
                    kind = AskKind.TEXT
                }
                "--auth" -> {
                    if (kind != null) phoneFail("choose only one of --options, --text, or --auth; $USAGE")
                    kind = AskKind.AUTH
                }
                "--timeout" -> timeout = args.getOrNull(++i)?.toLongOrNull()?.takeIf { it > 0 }
                    ?: phoneFail("--timeout needs a positive number of seconds; $USAGE")
                "--image" -> {
                    if (image != null || images.isNotEmpty() || imagesFromGallery != null) phoneFail("choose only one image source; $USAGE")
                    image = args.getOrNull(++i)?.takeIf { it.isNotBlank() } ?: phoneFail("--image needs a Linux path or content URI; $USAGE")
                }
                "--images" -> {
                    if (image != null || images.isNotEmpty() || imagesFromGallery != null) phoneFail("choose only one image source; $USAGE")
                    val start = ++i
                    while (i < args.size && !args[i].startsWith("--")) i++
                    images = args.subList(start, i).filter { it.isNotBlank() }
                    if (images.isEmpty()) phoneFail("--images needs one or more paths; $USAGE")
                    i--
                }
                "--images-from-gallery" -> {
                    if (image != null || images.isNotEmpty() || imagesFromGallery != null) phoneFail("choose only one image source; $USAGE")
                    imagesFromGallery = args.getOrNull(++i)?.toIntOrNull()?.takeIf { it in 1..100 }
                        ?: phoneFail("--images-from-gallery needs a number from 1 to 100; $USAGE")
                }
                // The inbox message this asks about: the answer is kept for it.
                "--inbox" -> inbox = args.getOrNull(++i)?.removePrefix("#")?.toIntOrNull() ?: phoneFail("--inbox needs a message number; $USAGE")
                // Added by the phone script in an ssh session (another computer's agent).
                "--ssh" -> ssh = true
                else -> phoneFail(USAGE)
            }
            i++
        }
        return AskRequest(question, kind ?: AskKind.TEXT, options, timeout, image, images = images, imagesFromGallery = imagesFromGallery, inbox = inbox, ssh = ssh)
    }

    fun result(answer: String) = AskTerminalResult(answer.replace(Regex("[\\r\\n]+"), " "), 0, "")
    fun timedOut() = AskTerminalResult("", 2, "timed out")
    fun dismissed() = AskTerminalResult("", 3, "dismissed")

    /** Taken down by the phone (the accessibility service stopped), not by the user. */
    fun closed() = AskTerminalResult("", 3, "dismissed: the question was closed, not by the user")
    fun escalationDelayMs(kind: AskKind) = if (kind == AskKind.AUTH) AUTH_ESCALATE_AFTER_MS else ESCALATE_AFTER_MS

    /** Actions that can safely complete an ask without opening its overlay. */
    fun notificationActions(request: AskRequest): List<AskNotificationAction> = when (request.kind) {
        AskKind.OPTIONS -> request.options.take(3).map { AskNotificationAction(it, it) }
        AskKind.AUTH -> listOf(AskNotificationAction("Done", "done"))
        AskKind.TEXT -> emptyList()
    }

    /** Short wording for the voice channel; the full question remains in the card. */
    fun spokenQuestion(request: AskRequest): String = buildString {
        append(request.question)
        if (request.image != null) append(" Is it this one? It's on your screen.")
        val choices = if (request.kind == AskKind.OPTIONS) request.options else if (request.image != null) listOf("Yes", "No") else emptyList()
        if (choices.isNotEmpty()) append(" ").append(choices.joinToString(" or ")).append("?")
    }

    /** Maps a natural spoken reply to the same values that tapping returns. */
    fun spokenAnswer(request: AskRequest, heard: String): String? {
        val text = heard.trim().replace(Regex("[\\r\\n]+"), " ")
        if (text.isEmpty()) return null
        if (request.kind == AskKind.TEXT && request.image == null) return text
        if (request.kind == AskKind.AUTH) return "done"
        val choices = if (request.kind == AskKind.OPTIONS) request.options else listOf("Yes", "No")
        val normal = normalize(text)
        if (request.image != null) {
            Regex("^(?:no|nope|nah)[,.: ]*(.*)$", RegexOption.IGNORE_CASE).find(text)?.let { no ->
                val description = no.groupValues.getOrNull(1)?.trim().orEmpty()
                return if (description.isEmpty()) "no" else "no: $description"
            }
        }
        val ordinal = when {
            Regex("\\b(second|two|2)\\b").containsMatchIn(normal) -> 1
            Regex("\\b(third|three|3)\\b").containsMatchIn(normal) -> 2
            Regex("\\b(fourth|four|4)\\b").containsMatchIn(normal) -> 3
            Regex("\\b(first|1)\\b").containsMatchIn(normal) -> 0
            else -> -1
        }
        val picked = when {
            ordinal in choices.indices -> choices[ordinal]
            else -> choices.firstOrNull { normalize(it) == normal }
                ?: choices.firstOrNull { editDistance(normalize(it), normal) <= maxOf(1, normalize(it).length / 3) }
        } ?: return null
        if (request.image != null && picked.equals("No", true)) {
            return "no"
        }
        if (request.image != null && picked.equals("Yes", true)) return "yes"
        return picked
    }

    private fun normalize(text: String) = text.lowercase().replace(Regex("[^\\p{L}\\p{N}]+"), " ").trim()
    private fun editDistance(a: String, b: String): Int {
        if (a == b) return 0
        if (a.isEmpty()) return b.length
        if (b.isEmpty()) return a.length
        var previous = IntArray(b.length + 1) { it }
        for (i in a.indices) {
            val next = IntArray(b.length + 1); next[0] = i + 1
            for (j in b.indices) next[j + 1] = minOf(previous[j + 1] + 1, next[j] + 1, previous[j] + if (a[i] == b[j]) 0 else 1)
            previous = next
        }
        return previous.last()
    }
}

data class AskNotificationAction(val label: String, val answer: String)

/** Notification receiver entry points are deliberately token-scoped: an old alert cannot answer a new ask. */
class PhoneAskNotificationReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val token = intent.getLongExtra(EXTRA_TOKEN, Long.MIN_VALUE)
        val service = SnapchatAccessibilityService.instance ?: return
        if (intent.action == ACTION_ANSWER) service.answerAskNotification(token, intent.getStringExtra(EXTRA_ANSWER).orEmpty())
        else if (intent.action == ACTION_EXPAND) service.expandAskNotification(token)
    }

    companion object {
        const val ACTION_ANSWER = "com.zouriel.terminal_launcher.ASK_ANSWER"
        const val ACTION_EXPAND = "com.zouriel.terminal_launcher.ASK_EXPAND"
        const val EXTRA_TOKEN = "ask_token"
        const val EXTRA_ANSWER = "ask_answer"
    }
}

/** Coordinates an open ask card with whichever voice mode Dart says is active. */
class PhoneAskVoice(private val channel: MethodChannel, private val speech: SpeechCommands) {
    @Volatile var active = false
    @Volatile var live = false

    fun start(request: AskRequest, overlay: PhoneAskOverlay) {
        if (!active) return
        overlay.voiceAttention()
        val spoken = PhoneAskText.spokenQuestion(request)
        if (live) {
            channel.invokeMethod("phoneAsk", mapOf("spoken" to spoken), object : MethodChannel.Result {
                override fun success(result: Any?) { (result as? String)?.let(overlay::voiceAnswer) }
                override fun error(code: String, message: String?, details: Any?) = Unit
                override fun notImplemented() = Unit
            })
            return
        }
        Thread {
            overlay.voiceBusy(true)
            try {
                speech.handle(listOf("say", spoken))
                overlay.voiceAttention()
                var answered = false
                repeat(2) {
                    if (answered) return@repeat
                    val heard = try { speech.handle(listOf("listen", "15")).text } catch (_: Throwable) { "" }
                    if (heard.isNotBlank()) {
                        overlay.voiceAnswer(heard)
                        answered = true
                    }
                }
            } finally {
                overlay.voiceBusy(false)
            }
        }.start()
    }
}

/** `phone ask`: waits on a bridge worker while the accessibility service owns the overlay. */
class PhoneAskCommands(private val context: Context, private val rootfs: java.io.File, private val voice: PhoneAskVoice? = null, private val inbox: AgentInbox? = null) : PhoneCommandHandler {
    override val names = setOf("ask", "ask-debug")

    override fun handle(args: List<String>): PhoneReply {
        if (args.firstOrNull() == "ask-debug") return PhoneReply(PhoneAskDebug.lastLines(rootfs), emptyMap<String, Any?>())
        val parsed = PhoneAskText.parse(args)
        val request = parsed.imagesFromGallery?.let { parsed.copy(images = PhoneGalleryCommands(context, rootfs).previewPaths(it)) } ?: parsed
        // A question of an inbox turn: its answer is kept for the agent that wrote the message.
        val message = inbox?.askStarted(request)
        var answered: AskTerminalResult? = null
        val result: AskTerminalResult
        try {
            // Settled meanwhile (the launcher asked itself): the same answer, not the same question again.
            result = if (message?.done == true) message.answer?.let(PhoneAskText::result) ?: PhoneAskText.dismissed()
            else ask(context, request, voice) ?: phoneFail("another question is open")
            answered = result
        } finally { if (message != null) inbox?.askEnded(message, answered) }
        return if (result.exitCode == 0) PhoneReply(result.answer, mapOf("answer" to result.answer))
        else PhoneReply.exit(result.exitCode, result.message)
    }

    companion object {
        /** Shows the question and waits for its end. Null: another one is open. [shown]: it is up. */
        fun ask(context: Context, request: AskRequest, voice: PhoneAskVoice?, shown: () -> Unit = {}): AskTerminalResult? {
            val service = SnapchatAccessibilityService.instance
                ?.takeIf { SnapchatAccessibilityService.isServiceRunning(context) }
                ?: phoneFail("phone ask needs the accessibility permission; run: phone permission request accessibility (or in the ~ tab: permissions accessibility)")
            val answer = service.showAsk(request, voice) ?: return null
            shown()
            return try {
                answer.get(request.timeoutSeconds, TimeUnit.SECONDS)
            } catch (_: TimeoutException) {
                service.dismissAskTimedOut()
                PhoneAskText.timedOut()
            }
        }
    }
}

/**
 * The question pill over other apps ([AskPillView]): the voice pill's pill and
 * blob, pinned at the bottom centre. It uses the voice pill's window type
 * ("display over other apps") when the user allowed it, else the accessibility
 * service's own overlay. All its methods run on the main thread.
 */
class PhoneAskOverlay(private val service: SnapchatAccessibilityService) {
    companion object {
        private const val TAG = "TerminalLauncher"
        private const val GLOW_RESTART_AFTER_MS = 20_000L
        private const val ASK_NOTIFICATION_ID = 7010
    }

    private val context = ContextThemeWrapper(service.applicationContext, R.style.AskOverlayTheme)
    private val accent get() = LauncherPrefs.overlayAccent(service)
    private val main = Handler(Looper.getMainLooper())
    private val windowManager = service.getSystemService(WindowManager::class.java)
    private var pill: AskPillView? = null
    private var params: WindowManager.LayoutParams? = null
    /** The chip's own window over the bubble's (see [AskChipView]); null when it couldn't be added. */
    private var chip: AskChipView? = null
    private var chipParams: WindowManager.LayoutParams? = null
    private var pending: CompletableFuture<AskTerminalResult>? = null
    private var alarmPlayer: MediaPlayer? = null
    private var attentionPlayer: MediaPlayer? = null
    private var vibrating = false
    private var textInput: EditText? = null
    private var card: ScrollView? = null
    private var actionStrip: LinearLayout? = null
    private var focusTextInput = true
    @Volatile private var request: AskRequest? = null
    private var voiceBusy = false
    @Volatile private var notificationToken = Long.MIN_VALUE
    private var notificationPosted = false
    private val surfaces = AskSurfaceTracker()

    /** The photo picker is open for this question: it stays where it is meanwhile. */
    private var browsing = false
    private var reAddCount = 0
    private var foregroundReAddDone = false
    private var lastOverlayMutationMs = Long.MIN_VALUE
    private var voiceListener: (() -> Unit)? = null
    private val restartGlow = Runnable { pill?.takeIf { pending != null && it.mode == PillMode.PILL }?.attention = if (alarmPlayer != null) 2 else 1 }

    /** Runtime colours are mirrored from Flutter because this overlay outlives it. */
    private val colors get() = AskColors(accent, LauncherPrefs.overlayTheme(service))

    private val expanded: Boolean get() = pill?.mode == PillMode.OPEN

    fun show(request: AskRequest, voice: PhoneAskVoice? = null): CompletableFuture<AskTerminalResult>? {
        check(Looper.myLooper() == Looper.getMainLooper())
        if (pending != null) return null
        val future = CompletableFuture<AskTerminalResult>()
        try {
            pending = future
            this.request = request
            reAddCount = 0
            foregroundReAddDone = false
            browsing = false
            notificationToken = android.os.SystemClock.elapsedRealtimeNanos()
            notificationPosted = false
            AskHome.listener = routingListener
            enter(surfaces.start(AskHome.inFront, AskHome.listening))
            announceQuestion(request, notificationToken)
            main.postDelayed({ if (pending === future) safely { startEscalation() } }, PhoneAskText.escalationDelayMs(request.kind))
            voice?.start(request, this)
        } catch (error: Exception) {
            fail(error)
        }
        return future
    }

    /** Shows the question on [surface]; the other one goes. */
    private fun enter(surface: AskSurface) {
        val ask = request ?: return
        when (surface) {
            AskSurface.INLINE -> {
                detachPill()
                AskHome.emit?.invoke(AskInlineEvents.show(notificationToken, ask))
                    ?: run { surfaces.update(false, false); attachPill(ask) }
            }
            AskSurface.PILL -> {
                AskHome.emit?.invoke(AskInlineEvents.end(notificationToken))
                if (pill == null) attachPill(ask)
            }
        }
        if (notificationPosted) postQuestionNotification(ask, notificationToken, notificationSurface(surfaces.current ?: surface))
        PhoneAskDebug.append(ArchUserland.runtime(service).rootfs, "ask surface ${surfaces.current}")
    }

    /** Home came or went (or Flutter's listening did): the question follows. Leaving home waits a moment. */
    private val routingListener: () -> Unit = { if (Looper.myLooper() == Looper.getMainLooper()) routingChanged() else main.post { routingChanged() } }
    private val leaveHome = Runnable { safely { reroute() } }

    private fun routingChanged() {
        if (pending == null) return
        main.removeCallbacks(leaveHome)
        if (surfaces.leavingHome(AskHome.inFront, AskHome.listening, browsing)) {
            main.postDelayed(leaveHome, AskSurfaceRules.LEAVE_HOME_GRACE_MS)
        } else safely {
            // Back home while already inline (Flutter may have missed it): show it again.
            if (surfaces.current == AskSurface.INLINE && AskHome.inFront && AskHome.listening) enter(AskSurface.INLINE) else reroute()
        }
    }

    private fun reroute() {
        if (pending == null) return
        surfaces.update(AskHome.inFront, AskHome.listening, browsing)?.let(::enter)
    }

    /** The pill over other apps, built fresh for [request]. */
    private fun attachPill(request: AskRequest) {
        val future = pending ?: return
        // Only a typed answer takes the keyboard at once; a photo's "describe it" waits for a tap.
        focusTextInput = request.kind == AskKind.TEXT && request.image == null && request.images.isEmpty()
        val c = colors
        val card = buildCard(request, c)
        this.card = card
        val view = AskPillView(
            context,
            AskPillLook(c.raised, c.text, c.muted, accent),
            card,
            voice = { VoicePill.anchor() },
            relayoutWindow = { safely { applyWindow() } },
            touched = { safely { userInteracted(); stopEscalation() } },
            openChanged = { open -> safely { openChanged(open) } },
        )
        view.contentDescription = "Agent question: ${request.question}"
        view.onOpened = { safely { focusAnswer() } }
        pill = view
        val type = if (VoicePill.canDraw(service)) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY
        }
        params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT, WindowManager.LayoutParams.WRAP_CONTENT,
            type,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH,
            android.graphics.PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            title = "Question"
            windowAnimations = 0
            // Measured from the same area as the voice pill, so the two can keep apart.
            if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.R) {
                fitInsetsTypes = android.view.WindowInsets.Type.systemBars() or android.view.WindowInsets.Type.displayCutout()
            }
            softInputMode = WindowManager.LayoutParams.SOFT_INPUT_ADJUST_NOTHING
            // Opening and closing move this window's origin: no system slide (see [OverlayMoves]).
            noMoveAnimation(this)
        }
        chipParams = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT, WindowManager.LayoutParams.WRAP_CONTENT,
            type,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL,
            android.graphics.PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            title = "QuestionChip"
            windowAnimations = 0
            if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.R) {
                fitInsetsTypes = android.view.WindowInsets.Type.systemBars() or android.view.WindowInsets.Type.displayCutout()
            }
            noMoveAnimation(this)
        }
        val (w, h) = overlayArea(context, windowManager)
        view.setArea(w, h)
        applyWindow(add = false)
        windowManager.addView(view, params)
        addChip(view)
        markOverlayMutation()
        reAddCount = 0
        foregroundReAddDone = false
        val listener = { safely { pill?.voiceMoved() } }
        voiceListener = listener
        VoicePill.onAnchorChanged = listener
        if (alarmPlayer != null) view.attention = 2
        debugWindows("show")
        main.postDelayed({ if (pending === future && pill === view) safely { debugWindows("show+1s", recover = true) } }, 1_000)
        main.postDelayed({ if (pending === future && pill === view) safely { debugWindows("show+4s", recover = true) } }, 4_000)
    }

    /**
     * The chip's window, over the bubble's: the chip never moves when the
     * bubble opens or closes ([AskChipView]). A touch on it is the bubble's,
     * at the same spot on screen. If it can't be added, the bubble's window
     * draws the chip itself, as before.
     */
    private fun addChip(view: AskPillView) {
        val p = chipParams ?: return
        val top = chip ?: AskChipView(context).also { c ->
            c.onTouch = { e ->
                val from = IntArray(2).also(c::getLocationOnScreen)
                val to = IntArray(2).also(view::getLocationOnScreen)
                val moved = MotionEvent.obtain(e)
                moved.offsetLocation((from[0] - to[0]).toFloat(), (from[1] - to[1]).toFloat())
                try { view.dispatchTouchEvent(moved) } finally { moved.recycle() }
            }
        }
        try {
            applyChip(view, add = false)
            windowManager.addView(top, p)
            chip = top
            view.setChip(top)
        } catch (error: Exception) {
            chip = null
            view.setChip(null)
            PhoneAskDebug.append(ArchUserland.runtime(service).rootfs, "ask chip window refused ${error.javaClass.simpleName}:${error.message}")
        }
    }

    private fun removeChip() {
        val top = chip ?: return
        chip = null
        pill?.setChip(null)
        try { windowManager.removeViewImmediate(top) } catch (_: Exception) {}
    }

    /** The chip's window sits on the chip (it moves only when the chip's place does: keyboard, voice pill). */
    private fun applyChip(view: AskPillView, add: Boolean = true) {
        val p = chipParams ?: return
        val r = view.chipRect()
        if (p.x == r.x && p.y == r.y && p.width == r.w && p.height == r.h) return
        p.x = r.x; p.y = r.y; p.width = r.w; p.height = r.h
        val top = chip ?: return
        if (add && top.isAttachedToWindow) {
            try { windowManager.updateViewLayout(top, p) } catch (_: Exception) { p.width = -1 }
        }
    }

    /** The question moved inline: its pill goes (the question stays live). */
    private fun detachPill() {
        val view = pill ?: return
        main.removeCallbacks(restartGlow)
        if (VoicePill.onAnchorChanged === voiceListener) VoicePill.onAnchorChanged = null
        voiceListener = null
        try { hideKeyboard() } catch (_: Exception) {}
        view.stop()
        removeChip()
        try { windowManager.removeView(view) } catch (_: Exception) {}
        markOverlayMutation()
        pill = null; params = null; chipParams = null; textInput = null; card = null; actionStrip = null
    }

    /** An action from the inline question in the launcher ([token] must be this question's). */
    fun inlineAction(token: String, action: String, answer: String?, index: Int?) {
        if (Looper.myLooper() != Looper.getMainLooper()) { main.post { inlineAction(token, action, answer, index) }; return }
        val ask = request ?: return
        if (pending == null || token != notificationToken.toString()) return
        safely {
            when (action) {
                "touch" -> { userInteracted(); stopEscalation() }
                "browse" -> { stopEscalation(); browsePhoto() }
                else -> AskInlineEvents.result(ask, action, answer, index)?.let { stopEscalation(); finish(it) }
            }
        }
    }

    /** The [index]th picture of the inline question, as a JPEG thumbnail. Any thread. */
    fun inlineImage(token: String, index: Int, size: Int): ByteArray? {
        val ask = request ?: return null
        if (token != notificationToken.toString()) return null
        val path = AskInlineEvents.candidates(ask).getOrNull(index) ?: return null
        val bitmap = decodeThumbnail(context, imageSource(path), size, size) ?: return null
        return java.io.ByteArrayOutputStream().use { out ->
            bitmap.compress(Bitmap.CompressFormat.JPEG, 85, out)
            out.toByteArray()
        }
    }

    fun voiceBusy(busy: Boolean) {
        if (Looper.myLooper() != Looper.getMainLooper()) { main.post { voiceBusy(busy) }; return }
        voiceBusy = busy
        if (busy) safely { stopEscalation() }
    }

    fun voiceAttention() {
        if (Looper.myLooper() != Looper.getMainLooper()) { main.post { voiceAttention() }; return }
        safely { stopEscalation() }
    }

    fun voiceAnswer(heard: String) {
        if (Looper.myLooper() != Looper.getMainLooper()) { main.post { voiceAnswer(heard) }; return }
        val ask = request ?: return
        safely { PhoneAskText.spokenAnswer(ask, heard)?.let { finish(PhoneAskText.result(it)) } }
    }

    fun dismissTimedOut() = safely { finish(PhoneAskText.timedOut()) }
    fun closeForService() = safely { finish(PhoneAskText.closed()) }

    fun notificationAnswer(token: Long, answer: String) {
        if (Looper.myLooper() != Looper.getMainLooper()) { main.post { notificationAnswer(token, answer) }; return }
        if (token == notificationToken && answer.isNotBlank()) safely { finish(PhoneAskText.result(answer)) }
    }

    fun notificationExpand(token: Long) {
        if (Looper.myLooper() != Looper.getMainLooper()) { main.post { notificationExpand(token) }; return }
        if (token != notificationToken) return
        safely {
            userInteracted()
            if (surfaces.current == AskSurface.INLINE) AskHome.emit?.invoke(AskInlineEvents.show(token, request ?: return@safely))
            else if (!expanded) pill?.open()
        }
    }

    /** Called by the service for window-state and windows-changed events while an ask is live. */
    fun windowsChanged(eventName: String, foregroundChanged: Boolean) {
        if (Looper.myLooper() != Looper.getMainLooper()) { main.post { windowsChanged(eventName, foregroundChanged) }; return }
        if (pending == null) return
        safely {
            val hidden = debugWindows(eventName, recover = !foregroundChanged)
            if (foregroundChanged && hidden && !expanded && !foregroundReAddDone && reAddCount < PhoneAskOverlayRecovery.MAX_RE_ADDS) {
                foregroundReAddDone = true
                reAddWindows("foreground-change")
            }
        }
    }

    /** The window follows the pill: its place and size, and focusable only while open (the keyboard). */
    private fun applyWindow(add: Boolean = true) {
        val view = pill ?: return
        val p = params ?: return
        applyChip(view, add)
        val r = view.windowRect()
        val flags = WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH or
            if (view.focusable) 0 else WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
        if (p.x == r.x && p.y == r.y && p.width == r.w && p.height == r.h && p.flags == flags) return
        p.x = r.x; p.y = r.y; p.width = r.w; p.height = r.h; p.flags = flags
        if (add && view.isAttachedToWindow) {
            try { windowManager.updateViewLayout(view, p) } catch (_: Exception) { p.width = -1 }
        }
    }

    private fun openChanged(open: Boolean) {
        if (open) {
            main.removeCallbacks(restartGlow)
            pill?.attention = 0
            return
        }
        hideKeyboard()
        if (pending != null) main.postDelayed(restartGlow, GLOW_RESTART_AFTER_MS)
    }

    /** Opened all the way: a text answer gets the keyboard at once. */
    private fun focusAnswer() {
        if (!focusTextInput) return
        val input = textInput ?: return
        input.requestFocus()
        (context.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager).showSoftInput(input, InputMethodManager.SHOW_IMPLICIT)
        keepAnswerControlsVisible()
    }

    private fun hideKeyboard() {
        val view = pill ?: return
        try {
            (context.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager).hideSoftInputFromWindow(view.windowToken, 0)
        } catch (_: Exception) { }
        view.findFocus()?.clearFocus()
    }

    /** The question and its answer UI, shown inside the open blob (it scrolls when taller than the room above the pill). */
    private fun buildCard(request: AskRequest, colors: AskColors): ScrollView {
        val content = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
        }
        val scroll = object : ScrollView(context) {
            override fun dispatchTouchEvent(event: MotionEvent): Boolean {
                if (event.actionMasked == MotionEvent.ACTION_DOWN) safely { userInteracted(); stopEscalation() }
                return super.dispatchTouchEvent(event)
            }
        }.apply {
            isFillViewport = false
            isVerticalScrollBarEnabled = false
            overScrollMode = View.OVER_SCROLL_NEVER
            addView(content, FrameLayout.LayoutParams(WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.WRAP_CONTENT))
        }
        val question = LinearLayout(context).apply {
            gravity = Gravity.CENTER_VERTICAL
            addView(TextView(context).apply { text = request.question; textSize = 15f; typeface = android.graphics.Typeface.MONOSPACE; setTextColor(colors.text) }, LinearLayout.LayoutParams(0, WindowManager.LayoutParams.WRAP_CONTENT, 1f))
            addView(TextView(context).apply {
                text = "×"; textSize = 22f; typeface = android.graphics.Typeface.MONOSPACE; setTextColor(colors.muted); setPadding(dp(12), 0, 0, 0)
                contentDescription = "Dismiss the question"
                setOnClickListener { safely { finish(if (request.kind == AskKind.AUTH && !request.dismissAuth) PhoneAskText.result("done") else PhoneAskText.dismissed()) } }
            })
        }
        content.addView(question)
        val actions = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL; setPadding(0, dp(8), 0, 0) }
        actionStrip = actions
        if ((request.image != null || request.images.isNotEmpty()) && request.kind != AskKind.AUTH) {
            val candidates = request.images.ifEmpty { listOfNotNull(request.image) }
            var selected = candidates.firstOrNull()
            if (candidates.size > 1) {
                actions.addView(RecyclerView(context).apply {
                    layoutManager = LinearLayoutManager(context, RecyclerView.HORIZONTAL, false)
                    setHasFixedSize(true)
                    adapter = ImageCandidateAdapter(context, candidates, colors, ::imageSource) { safely { selected = it } }
                }, LinearLayout.LayoutParams(WindowManager.LayoutParams.MATCH_PARENT, dp(132)))
            } else selected?.let { addImage(content, it) }
            content.addView(actions)
            val input = outlinedInput("Describe it (optional)", colors)
            textInput = input.editText
            actions.addView(input, LinearLayout.LayoutParams(WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.WRAP_CONTENT))
            if (request.images.isNotEmpty()) {
                actions.addView(materialButton("Use this", true, colors) { selected?.let { finish(PhoneAskText.result(it)) } })
                actions.addView(materialButton("Browse all photos", false, colors) { browsePhoto() })
                actions.addView(materialButton("None of these", false, colors) { noAnswer(input) })
            } else {
                actions.addView(materialButton("Use this", true, colors) { finish(PhoneAskText.result("yes")) })
                actions.addView(materialButton("Not this", false, colors) { noAnswer(input) })
                actions.addView(materialButton("Browse all photos", false, colors) { browsePhoto() })
            }
            return scroll
        }
        content.addView(actions)
        when (request.kind) {
            AskKind.OPTIONS -> actions.addView(ChipGroup(context).apply {
                isSingleSelection = true
                request.options.forEach { option -> addView(Chip(context).apply {
                    text = option; isCheckable = true
                    chipBackgroundColor = ColorStateList.valueOf(colors.secondaryContainer)
                    chipStrokeColor = ColorStateList.valueOf(colors.accentTone)
                    chipStrokeWidth = dp(1).toFloat()
                    setTextColor(colors.onSecondaryContainer)
                    setOnClickListener { safely { stopEscalation(); finish(PhoneAskText.result(option)) } }
                }) }
            })
            AskKind.TEXT -> {
                val input = outlinedInput("Your answer", colors)
                textInput = input.editText
                actions.addView(input)
                actions.addView(materialButton("Send", true, colors) { finish(PhoneAskText.result(input.editText?.text?.toString().orEmpty())) })
            }
            AskKind.AUTH -> actions.addView(materialButton("Done", true, colors) { finish(PhoneAskText.result("done")) })
        }
        return scroll
    }

    private fun outlinedInput(hint: String, colors: AskColors): TextInputLayout {
        return TextInputLayout(context).apply {
            this.hint = hint
            boxBackgroundMode = TextInputLayout.BOX_BACKGROUND_OUTLINE
            setBoxCornerRadii(dp(16).toFloat(), dp(16).toFloat(), dp(16).toFloat(), dp(16).toFloat())
            setBoxStrokeColorStateList(ColorStateList(arrayOf(intArrayOf(android.R.attr.state_focused), intArrayOf()), intArrayOf(colors.accentTone, colors.outline)))
            defaultHintTextColor = ColorStateList.valueOf(colors.onSurfaceVariant)
            hintTextColor = ColorStateList.valueOf(colors.accentTone)
            addView(TextInputEditText(context).apply {
                isSingleLine = true
                setTextColor(colors.onSurface)
                setHintTextColor(colors.onSurfaceVariant)
                if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.Q) {
                    textCursorDrawable = cursorDrawable(colors.accentTone)
                }
                setOnFocusChangeListener { _, focused -> if (focused) safely { keepAnswerControlsVisible() } }
            })
        }
    }
    private fun materialButton(label: String, filled: Boolean, colors: AskColors, click: () -> Unit) = MaterialButton(context).apply {
        text = label; setOnClickListener { safely { stopEscalation(); click() } }; insetTop = dp(4); insetBottom = dp(4)
        if (filled) {
            backgroundTintList = ColorStateList.valueOf(accent)
            setTextColor(colors.onPrimary)
        } else {
            backgroundTintList = ColorStateList.valueOf(colors.secondaryContainer)
            strokeColor = ColorStateList.valueOf(colors.accentTone)
            strokeWidth = dp(1)
            setTextColor(colors.onSecondaryContainer)
        }
    }
    private fun addImage(parent: LinearLayout, image: String) = parent.addView(ShapeableImageView(context).apply {
        adjustViewBounds = true; scaleType = ImageView.ScaleType.CENTER_CROP
        shapeAppearanceModel = ShapeAppearanceModel.builder().setAllCorners(CornerFamily.ROUNDED, dp(16).toFloat()).build()
        loadImage(imageSource(image), this, dp(360), dp(180))
    }, LinearLayout.LayoutParams(WindowManager.LayoutParams.MATCH_PARENT, dp(180)).apply { topMargin = dp(10) })
    private fun noAnswer(input: TextInputLayout) { val text = input.editText?.text?.toString()?.trim().orEmpty(); finish(PhoneAskText.result(if (text.isBlank()) "no" else "no: $text")) }
    private fun browsePhoto() {
        val indicator = CircularProgressIndicator(context).apply { isIndeterminate = true }
        actionStrip?.addView(indicator, LinearLayout.LayoutParams(dp(32), dp(32)))
        val picked = PhonePhotoPickerActivity.launch(service, ArchUserland.runtime(service).rootfs) ?: return
        val future = pending
        browsing = true
        Thread {
            val path = try { picked.get(10, TimeUnit.MINUTES) } catch (_: Throwable) { null }
            main.post {
                if (pending !== future) return@post
                browsing = false
                safely { if (path != null) finish(PhoneAskText.result(path)) else { indicator.visibility = View.GONE; routingChanged() } }
            }
        }.start()
    }

    /** Scroll the input and its adjacent buttons together into view above the keyboard. */
    private fun keepAnswerControlsVisible() {
        main.postDelayed({
            val strip = actionStrip ?: return@postDelayed
            card?.smoothScrollTo(0, (strip.top - dp(6)).coerceAtLeast(0))
        }, 250)
    }

    /** Give every question an immediate, mode-resistant cue; the later escalation remains the fallback. */
    private fun announceQuestion(ask: AskRequest, token: Long) {
        vibrateAttention()
        playAttentionSound()
        notificationPosted = true
        postQuestionNotification(ask, token, notificationSurface(surfaces.current ?: AskSurface.PILL))
    }

    /** A ringing question keeps its alerting channel even if the launcher returns to the foreground. */
    private fun notificationSurface(surface: AskSurface): AskSurface =
        if (alarmPlayer != null) AskSurface.PILL else surface

    private fun vibrateAttention() {
        try {
            val vibrator = context.getSystemService(Vibrator::class.java) ?: return
            val effect = VibrationEffect.createWaveform(longArrayOf(0, 100, 80, 100), -1)
            vibrator.vibrate(effect, AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM).build())
        } catch (_: Exception) { }
    }

    /** Ringtone obeys the notification stream; skip it ourselves for silent mode or an active DND policy. */
    private fun playAttentionSound() {
        try {
            val audio = context.getSystemService(AudioManager::class.java) ?: return
            val notifications = context.getSystemService(NotificationManager::class.java)
            val dnd = notifications?.isNotificationPolicyAccessGranted == true &&
                notifications.currentInterruptionFilter != NotificationManager.INTERRUPTION_FILTER_ALL
            if (audio.ringerMode == AudioManager.RINGER_MODE_SILENT || dnd) return
            val uri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION) ?: return
            attentionPlayer?.release()
            attentionPlayer = MediaPlayer().apply {
                setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_NOTIFICATION).build())
                setDataSource(context, uri)
                setOnCompletionListener { player -> if (attentionPlayer === player) attentionPlayer = null; player.release() }
                prepare(); start()
            }
        } catch (_: Exception) { }
    }

    private fun postQuestionNotification(ask: AskRequest, token: Long, surface: AskSurface) {
        if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(context, android.Manifest.permission.POST_NOTIFICATIONS) != android.content.pm.PackageManager.PERMISSION_GRANTED) return
        try {
            val manager = context.getSystemService(NotificationManager::class.java) ?: return
            val channelId = AskNotificationChannels.forSurface(surface)
            val inline = surface == AskSurface.INLINE
            val channel = NotificationChannel(
                channelId,
                if (inline) "Agent questions (inline)" else "Agent questions",
                if (inline) NotificationManager.IMPORTANCE_LOW else NotificationManager.IMPORTANCE_HIGH,
            ).apply {
                // The single explicit notification sound above is the alert; this
                // channel stays quiet; only the alert channel qualifies for heads-up display.
                setSound(null, null); enableVibration(false)
                lockscreenVisibility = android.app.Notification.VISIBILITY_PUBLIC
            }
            manager.createNotificationChannel(channel)
            val contentIntent = askPendingIntent(PhoneAskNotificationReceiver.ACTION_EXPAND, token, null, -1)
            val builder = NotificationCompat.Builder(context, channelId)
                .setSmallIcon(R.drawable.ic_stat_terminal)
                .setContentTitle("Agent question")
                .setContentText(ask.question)
                .setStyle(NotificationCompat.BigTextStyle().bigText(ask.question))
                .setCategory(if (ask.kind == AskKind.AUTH) NotificationCompat.CATEGORY_CALL else NotificationCompat.CATEGORY_REMINDER)
                .setPriority(if (inline) NotificationCompat.PRIORITY_LOW else NotificationCompat.PRIORITY_HIGH)
                .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
                .setOnlyAlertOnce(false)
                .setAutoCancel(false)
                .setContentIntent(contentIntent)
            PhoneAskText.notificationActions(ask).forEachIndexed { index, action ->
                builder.addAction(0, action.label, askPendingIntent(PhoneAskNotificationReceiver.ACTION_ANSWER, token, action.answer, index))
            }
            manager.notify(ASK_NOTIFICATION_ID, builder.build())
        } catch (_: Exception) { /* Notifications are supplementary to the overlay. */ }
    }

    private fun askPendingIntent(action: String, token: Long, answer: String?, index: Int): PendingIntent {
        val intent = Intent(context, PhoneAskNotificationReceiver::class.java).setAction(action)
            .setData(Uri.parse("tl-ask://${token}/${index}"))
            .putExtra(PhoneAskNotificationReceiver.EXTRA_TOKEN, token)
        if (answer != null) intent.putExtra(PhoneAskNotificationReceiver.EXTRA_ANSWER, answer)
        return PendingIntent.getBroadcast(context, (token xor index.toLong()).toInt(), intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    private fun cancelQuestionNotification() {
        try { context.getSystemService(NotificationManager::class.java)?.cancel(ASK_NOTIFICATION_ID) } catch (_: Exception) { }
    }

    /** Unanswered for a minute (30 s for auth): it rings, vibrates and the pill pulses faster. */
    private fun startEscalation() {
        if (pending == null || alarmPlayer != null || voiceBusy) return
        request?.let { postQuestionNotification(it, notificationToken, AskSurface.PILL) }
        try {
            val alarm = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
            alarmPlayer = MediaPlayer().apply {
                setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM).build())
                setDataSource(context, alarm)
                isLooping = true
                prepare()
                start()
            }
            val vibrator = context.getSystemService(Vibrator::class.java)
            vibrator?.vibrate(VibrationEffect.createWaveform(longArrayOf(0, 700, 500), 0)); vibrating = vibrator != null
        } catch (_: Exception) { /* Asking still works if a device has no alarm/vibrator. */ }
        pill?.takeIf { it.mode == PillMode.PILL }?.attention = 2
    }

    private fun stopEscalation() {
        alarmPlayer?.run { try { stop() } catch (_: Exception) {}; release() }; alarmPlayer = null
        attentionPlayer?.run { try { stop() } catch (_: Exception) {}; release() }; attentionPlayer = null
        if (vibrating) context.getSystemService(Vibrator::class.java)?.cancel()
        vibrating = false
    }

    private fun debugWindows(reason: String, recover: Boolean = false): Boolean {
        val p = params ?: return false
        val view = pill ?: return false
        val at = IntArray(2).also { if (view.isAttachedToWindow) view.getLocationOnScreen(it) else { it[0] = p.x; it[1] = p.y } }
        val bubbleBounds = AskWindowBounds(at[0], at[1], at[0] + p.width.coerceAtLeast(1), at[1] + p.height.coerceAtLeast(1))
        val started = android.os.SystemClock.elapsedRealtime()
        // This runs on the main thread for every window event while a question is
        // up. AccessibilityWindowInfo.getRoot() is a blocking call into the app that
        // owns the window; a busy app in front (a camera app, an activity starting)
        // answers it seconds late, the bubble can't attach or draw meanwhile, and it
        // then looks "hidden". So our window is known by its accessibility window id
        // (no call out), and only a system window over the bubble is asked its package
        // (to tell the status bar or shade apart).
        val ownWindowId = try { view.createAccessibilityNodeInfo().windowId } catch (_: Exception) { -1 }
        // The chip's window is ours too (it sits over the bubble's).
        val chipWindowId = chip?.let { c -> try { c.createAccessibilityNodeInfo().windowId } catch (_: Exception) { -1 } } ?: -1
        val overlayTypes = setOf(
            android.view.accessibility.AccessibilityWindowInfo.TYPE_ACCESSIBILITY_OVERLAY,
            android.view.accessibility.AccessibilityWindowInfo.TYPE_SYSTEM,
        )
        fun packageOf(window: android.view.accessibility.AccessibilityWindowInfo): String? =
            try { window.root?.packageName?.toString() } catch (_: Exception) { null }
        val windowList = StringBuilder()
        val descriptors = service.windows.mapNotNull { window ->
            try {
                val bounds = Rect().also(window::getBoundsInScreen)
                val box = AskWindowBounds(bounds.left, bounds.top, bounds.right, bounds.bottom)
                val ours = if (ownWindowId != -1) window.id == ownWindowId || (chipWindowId != -1 && window.id == chipWindowId)
                    else window.type in overlayTypes && packageOf(window) == service.packageName
                val packageName = when {
                    ours -> service.packageName
                    window.type == PhoneAskOverlayRecovery.TYPE_SYSTEM && box.intersects(bubbleBounds) -> packageOf(window)
                    else -> null
                }
                if (windowList.isNotEmpty()) windowList.append(';')
                windowList.append("t${window.type}/l${window.layer}/a${if (window.isActive) 1 else 0}/f${if (window.isFocused) 1 else 0}/")
                    .append(if (ours) "OURS" else packageName?.take(45) ?: "-")
                    .append("/${bounds.left},${bounds.top},${bounds.right},${bounds.bottom}/${window.title?.toString()?.replace('\n', ' ')?.take(30) ?: "-"}")
                AskWindowDescriptor(type = window.type, layer = window.layer, packageName = packageName, bounds = box, ours = ours)
            } catch (_: Exception) { null }
        }
        val own = descriptors.filter { it.ours }
        val maxApp = descriptors.filter { it.type == PhoneAskOverlayRecovery.TYPE_APPLICATION }.maxOfOrNull { it.layer }
        // Attached but not drawn yet is not up yet: it can't be listed, so it can't be judged.
        val attached = view.isAttachedToWindow && view.drawnAtMs != Long.MIN_VALUE
        val shown = attached && view.isShown && view.windowVisibility == View.VISIBLE && view.alpha > 0f
        val now = android.os.SystemClock.elapsedRealtime()
        PhoneAskDebug.append(ArchUserland.runtime(service).rootfs,
            "ask $reason own=${own.size}[${own.joinToString(",") { it.layer.toString() }}] maxApp=${maxApp ?: "-"} shown=$shown " +
                "view=${view.isAttachedToWindow}/${view.isShown}/${view.windowVisibility}/${view.alpha} mode=${view.mode} " +
                "drawnAgo=${if (view.drawnAtMs == Long.MIN_VALUE) "-" else (now - view.drawnAtMs).toString()} took=${now - started}ms " +
                "p=${p.x},${p.y},${p.width}x${p.height},fl${p.flags},ty${p.type} windows=$windowList")
        val hidden = PhoneAskOverlayRecovery.shouldReAdd(
            descriptors, bubbleBounds, attached, shown, reAddCount,
            now, lastOverlayMutationMs,
            reason == "windows-changed",
            windowUpAtMs = view.drawnAtMs,
        )
        if (recover && hidden) reAddWindows("$reason hidden")
        return hidden
    }

    /** Re-adding forces OEM WindowManager implementations to recompute overlay z-order. */
    private fun reAddWindows(reason: String) {
        if (pending == null || reAddCount >= PhoneAskOverlayRecovery.MAX_RE_ADDS) return
        val view = pill ?: return
        val p = params ?: return
        reAddCount++
        markOverlayMutation()
        PhoneAskDebug.append(ArchUserland.runtime(service).rootfs, "ask readd #$reAddCount reason=$reason p=${p.x},${p.y}")
        removeChip()
        try { windowManager.removeView(view) } catch (_: Exception) {}
        try {
            windowManager.addView(view, p)
            addChip(view)
            markOverlayMutation()
        } catch (error: Exception) {
            PhoneAskDebug.append(ArchUserland.runtime(service).rootfs, "ask readd failed ${error.javaClass.simpleName}:${error.message}")
        }
    }

    private fun markOverlayMutation() {
        lastOverlayMutationMs = android.os.SystemClock.elapsedRealtime()
    }

    private fun userInteracted() {
        main.removeCallbacks(restartGlow)
        pill?.attention = 0
    }

    /** The question is over: the pill goes (and the voice pill's listener), the inline card too. */
    private fun removePill() {
        main.removeCallbacksAndMessages(null)
        val view = pill
        if (VoicePill.onAnchorChanged === voiceListener) VoicePill.onAnchorChanged = null
        voiceListener = null
        view?.let {
            try { hideKeyboard() } catch (_: Exception) {}
            it.stop()
            removeChip()
            try { windowManager.removeView(it) } catch (_: Exception) {}
        }
        if (pending != null) try { AskHome.emit?.invoke(AskInlineEvents.end(notificationToken)) } catch (_: Exception) {}
        if (AskHome.listener === routingListener) AskHome.listener = null
        surfaces.end()
        browsing = false
        pill = null; params = null; chipParams = null; pending = null; textInput = null; card = null; actionStrip = null; focusTextInput = true; request = null; voiceBusy = false; notificationPosted = false
    }

    private fun finish(result: AskTerminalResult) {
        if (Looper.myLooper() != Looper.getMainLooper()) { main.post { finish(result) }; return }
        try {
            val future = pending ?: return
            stopEscalation()
            cancelQuestionNotification()
            removePill()
            future.complete(result)
        } catch (error: Exception) {
            fail(error)
        }
    }

    /** No UI callback from this overlay may take down its service. */
    private fun safely(block: () -> Unit) {
        try {
            block()
        } catch (error: Exception) {
            fail(error)
        }
    }

    private fun fail(error: Exception) {
        android.util.Log.e(TAG, "Question pill failed", error)
        val reason = error.message?.takeIf { it.isNotBlank() } ?: error.javaClass.simpleName
        val future = pending
        try { stopEscalation() } catch (_: Exception) {}
        cancelQuestionNotification()
        try { removePill() } catch (_: Exception) { pill = null; params = null; pending = null; surfaces.end() }
        future?.complete(AskTerminalResult("", 1, "the question bubble failed: $reason"))
    }

    private fun dp(value: Int) = (value * context.resources.displayMetrics.density).toInt()

    private fun imageSource(path: String): ImageSource = if (path.startsWith("content://")) {
        ImageSource.UriSource(Uri.parse(path))
    } else {
        // Shell paths are rooted inside Arch; Android must use the matching real file.
        val file = if (path.startsWith('/')) File(ArchUserland.runtime(service).rootfs, path.removePrefix("/")) else File(path)
        ImageSource.FileSource(file)
    }

    private fun cursorDrawable(color: Int) = GradientDrawable().apply {
        setColor(color); setSize(dp(2), dp(24)); cornerRadius = dp(1).toFloat()
    }
}

private sealed interface ImageSource {
    data class FileSource(val file: java.io.File) : ImageSource
    data class UriSource(val uri: Uri) : ImageSource
}

private val thumbnailExecutor = Executors.newFixedThreadPool(2)

/** Accent-derived roles for this runtime-only overlay, including dark text on light accents. */
internal class AskColors(accent: Int, theme: String) {
    private val palette = when (theme) {
        "midnight" -> intArrayOf(0xff101218.toInt(), 0xff14171d.toInt(), 0xff1b1f27.toInt(), 0xff2e3442.toInt(), 0xffc9d6ff.toInt(), 0xff8d99bc.toInt())
        "graphite" -> intArrayOf(0xff121212.toInt(), 0xff1c1c1e.toInt(), 0xff2c2c2e.toInt(), 0xff3a3a3c.toInt(), 0xfff2f2f7.toInt(), 0xffaeaeb2.toInt())
        else -> intArrayOf(0xff1f1612.toInt(), 0xff271c17.toInt(), 0xff2f231d.toInt(), 0xff493e37.toInt(), 0xffeee4d6.toInt(), 0xffbfae9e.toInt())
    }
    val accentTone = accent
    val onPrimary = if (ColorUtils.calculateLuminance(accent) > 0.45) Color.rgb(20, 35, 24) else Color.WHITE
    val surface = palette[1]
    val raised = palette[2]
    val border = palette[3]
    val text = palette[4]
    val muted = palette[5]
    val onSurface = text
    val onSurfaceVariant = muted
    val outline = ColorUtils.blendARGB(accent, muted, .55f)
    val secondaryContainer = ColorUtils.blendARGB(raised, accent, .22f)
    val onSecondaryContainer = if (ColorUtils.calculateLuminance(secondaryContainer) > .35) Color.rgb(20, 35, 24) else ColorUtils.blendARGB(accent, Color.WHITE, .62f)
}

private class ImageCandidateAdapter(
    private val context: Context,
    private val paths: List<String>,
    private val colors: AskColors,
    private val source: (String) -> ImageSource,
    private val selected: (String) -> Unit,
) : RecyclerView.Adapter<ImageCandidateAdapter.Holder>() {
    private var chosen = 0
    private val loader = Executors.newFixedThreadPool(2)
    class Holder(val image: ShapeableImageView) : RecyclerView.ViewHolder(image)
    override fun onCreateViewHolder(parent: android.view.ViewGroup, type: Int): Holder = Holder(ShapeableImageView(parent.context).apply {
        layoutParams = RecyclerView.LayoutParams((120 * resources.displayMetrics.density).toInt(), (120 * resources.displayMetrics.density).toInt()).apply { marginEnd = (8 * resources.displayMetrics.density).toInt() }
        scaleType = ImageView.ScaleType.CENTER_CROP
        shapeAppearanceModel = ShapeAppearanceModel.builder().setAllCorners(CornerFamily.ROUNDED, 12 * resources.displayMetrics.density).build()
    })
    override fun getItemCount() = paths.size
    override fun onBindViewHolder(holder: Holder, position: Int) {
        val path = paths[position]
        holder.image.tag = path
        holder.image.setImageDrawable(null)
        holder.image.alpha = if (position == chosen) 1f else .62f
        holder.image.strokeWidth = if (position == chosen) (3 * context.resources.displayMetrics.density).toFloat() else 0f
        holder.image.strokeColor = ColorStateList.valueOf(colors.accentTone)
        loadImage(source(path), holder.image, (120 * context.resources.displayMetrics.density).toInt(), (120 * context.resources.displayMetrics.density).toInt(), loader, path)
        holder.image.setOnClickListener { val previous = chosen; chosen = holder.bindingAdapterPosition; selected(paths[chosen]); notifyItemChanged(previous); notifyItemChanged(chosen) }
    }
}

private fun loadImage(source: ImageSource, target: ImageView, width: Int, height: Int, executor: java.util.concurrent.Executor = thumbnailExecutor, expectedTag: String? = null) {
    executor.execute {
        val bitmap = decodeThumbnail(target.context, source, width, height)
        target.post { if (expectedTag == null || target.tag == expectedTag) target.setImageBitmap(bitmap) }
    }
}

private fun decodeThumbnail(context: Context, source: ImageSource, width: Int, height: Int): Bitmap? {
    fun decode(options: BitmapFactory.Options): Bitmap? = when (source) {
        is ImageSource.FileSource -> BitmapFactory.decodeFile(source.file.path, options)
        is ImageSource.UriSource -> context.contentResolver.openInputStream(source.uri)?.use { BitmapFactory.decodeStream(it, null, options) }
    }
    return try {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }; decode(bounds)
        var sample = 1
        while (bounds.outWidth / sample > width * 2 || bounds.outHeight / sample > height * 2) sample *= 2
        decode(BitmapFactory.Options().apply { inSampleSize = sample; inPreferredConfig = Bitmap.Config.ARGB_8888 })
    } catch (_: Exception) { null }
}
