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
import android.provider.Settings
import android.os.VibrationEffect
import android.os.Vibrator
import android.view.Gravity
import android.view.Choreographer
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
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import androidx.core.graphics.ColorUtils
import androidx.recyclerview.widget.LinearLayoutManager
import androidx.recyclerview.widget.RecyclerView
import com.google.android.material.button.MaterialButton
import com.google.android.material.card.MaterialCardView
import com.google.android.material.chip.Chip
import com.google.android.material.chip.ChipGroup
import com.google.android.material.imageview.ShapeableImageView
import com.google.android.material.progressindicator.CircularProgressIndicator
import com.google.android.material.shape.CornerFamily
import com.google.android.material.shape.RelativeCornerSize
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
data class AskRequest(val question: String, val kind: AskKind, val options: List<String>, val timeoutSeconds: Long, val image: String? = null, val dismissAuth: Boolean = false, val images: List<String> = emptyList(), val imagesFromGallery: Int? = null)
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
     */
    fun shouldReAdd(
        windows: List<AskWindowDescriptor>, bubbleBounds: AskWindowBounds,
        viewAttached: Boolean = true, viewShown: Boolean, reAdds: Int,
        nowMs: Long = Long.MAX_VALUE, lastOverlayMutationMs: Long = Long.MIN_VALUE,
        isWindowsChangedEvent: Boolean = false,
        screenshotInProgress: Boolean = false,
    ): Boolean {
        // Screenshot capture intentionally makes both overlay windows invisible.
        // That is never an OEM z-order failure and must not trigger remove/add.
        if (screenshotInProgress) return false
        if (reAdds >= MAX_RE_ADDS || !viewAttached) return false
        val inGrace = nowMs - lastOverlayMutationMs in 0 until ADD_GRACE_MS
        if (inGrace || (isWindowsChangedEvent && nowMs <= lastOverlayMutationMs + ADD_GRACE_MS)) return false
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

enum class AskCardSide { LEFT, RIGHT }
data class AskExpandedLayout(val side: AskCardSide, val windowX: Int, val windowY: Int, val bubbleLeft: Int, val cardLeft: Int)

/** Android-free placement for an expanded card, keeping its whole window onscreen. */
object PhoneAskCardLayout {
    fun expanded(
        bubbleX: Int, bubbleY: Int, bubbleWindowSize: Int, bubblePadding: Int,
        cardWidth: Int, cardHeight: Int, screenWidth: Int, screenHeight: Int, gap: Int,
    ): AskExpandedLayout {
        val side = if (bubbleX + bubbleWindowSize / 2 >= screenWidth / 2) AskCardSide.LEFT else AskCardSide.RIGHT
        val bubbleLeft = if (side == AskCardSide.LEFT) cardWidth + gap else 0
        val cardLeft = if (side == AskCardSide.LEFT) 0 else bubbleWindowSize + gap
        val width = bubbleWindowSize + gap + cardWidth
        val height = maxOf(bubbleWindowSize, cardHeight)
        val rawX = bubbleX - bubblePadding - bubbleLeft
        val rawY = bubbleY - bubblePadding
        return AskExpandedLayout(
            side,
            rawX.coerceIn(0, (screenWidth - width).coerceAtLeast(0)),
            rawY.coerceIn(0, (screenHeight - height).coerceAtLeast(0)),
            bubbleLeft, cardLeft,
        )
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
    const val USAGE = "usage: phone ask <question> [--image <path> | --images <path...> | --images-from-gallery N] [--options A,B,C | --text | --auth] [--timeout seconds]"

    fun parse(args: List<String>): AskRequest {
        val question = args.getOrNull(1)?.trim().takeUnless { it.isNullOrEmpty() } ?: phoneFail(USAGE)
        var kind: AskKind? = null
        var options = emptyList<String>()
        var timeout = DEFAULT_TIMEOUT_SECONDS
        var image: String? = null
        var images = emptyList<String>()
        var imagesFromGallery: Int? = null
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
                else -> phoneFail(USAGE)
            }
            i++
        }
        return AskRequest(question, kind ?: AskKind.TEXT, options, timeout, image, images = images, imagesFromGallery = imagesFromGallery)
    }

    fun result(answer: String) = AskTerminalResult(answer.replace(Regex("[\\r\\n]+"), " "), 0, "")
    fun timedOut() = AskTerminalResult("", 2, "timed out")
    fun dismissed() = AskTerminalResult("", 3, "dismissed")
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
class PhoneAskCommands(private val context: Context, private val rootfs: java.io.File, private val voice: PhoneAskVoice? = null) : PhoneCommandHandler {
    override val names = setOf("ask", "ask-debug")

    override fun handle(args: List<String>): PhoneReply {
        if (args.firstOrNull() == "ask-debug") return PhoneReply(PhoneAskDebug.lastLines(rootfs), emptyMap<String, Any?>())
        val parsed = PhoneAskText.parse(args)
        val request = parsed.imagesFromGallery?.let { parsed.copy(images = PhoneGalleryCommands(context, rootfs).previewPaths(it)) } ?: parsed
        val service = SnapchatAccessibilityService.instance
            ?.takeIf { SnapchatAccessibilityService.isServiceRunning(context) }
            ?: phoneFail("phone ask needs the running accessibility service; in the ~ tab run: permissions accessibility")
        val answer = service.showAsk(request, voice) ?: phoneFail("another question is open")
        val result = try {
            answer.get(request.timeoutSeconds, TimeUnit.SECONDS)
        } catch (_: TimeoutException) {
            service.dismissAskTimedOut()
            PhoneAskText.timedOut()
        }
        return if (result.exitCode == 0) PhoneReply(result.answer, mapOf("answer" to result.answer))
        else PhoneReply.exit(result.exitCode, result.message)
    }
}

/** A small accessibility overlay. All its methods run on the main thread. */
class PhoneAskOverlay(private val service: SnapchatAccessibilityService) {
    companion object {
        private const val TAG = "TerminalLauncher"
        private const val HALO_SIZE_DP = 150
        private const val BUBBLE_SIZE_DP = 56
        // The pulse grows the visible 56dp circle to 59.36dp.  Keep enough
        // transparent window space around it that WindowManager never clips it.
        private const val BUBBLE_PULSE_PADDING_DP = 4
        private const val BUBBLE_EDGE_MARGIN_DP = 8
        private const val GLOW_DURATION_MS = 1_400L
        private const val FAST_GLOW_DURATION_MS = 700L
        private const val GLOW_RESTART_AFTER_MS = 20_000L
        private const val STATIC_GLOW_ALPHA = .6f
        private const val ASK_CHANNEL = "agent_questions"
        private const val ASK_NOTIFICATION_ID = 7010
    }

    private val context = ContextThemeWrapper(service.applicationContext, R.style.AskOverlayTheme)
    private val accent get() = LauncherPrefs.overlayAccent(service)
    private val main = Handler(Looper.getMainLooper())
    private val windowManager = service.getSystemService(WindowManager::class.java)
    private var root: FrameLayout? = null
    private var params: WindowManager.LayoutParams? = null
    private var pending: CompletableFuture<AskTerminalResult>? = null
    private var alarmPlayer: MediaPlayer? = null
    private var attentionPlayer: MediaPlayer? = null
    private var vibrating = false
    private var expanded = false
    private var textInput: EditText? = null
    private var card: ScrollView? = null
    private var actionStrip: LinearLayout? = null
    private var focusTextInput = true
    private var request: AskRequest? = null
    private var voiceBusy = false
    private var bubble: View? = null
    private var bubbleHost: View? = null
    private var glowRoot: View? = null
    private var glowHalo: View? = null
    private var glowParams: WindowManager.LayoutParams? = null
    private var glowAnimator: android.animation.ValueAnimator? = null
    private var bubblePulseAnimator: android.animation.ObjectAnimator? = null
    private var glowRunning = false
    private var notificationToken = Long.MIN_VALUE
    private var reAddCount = 0
    private var foregroundReAddDone = false
    private var lastOverlayMutationMs = Long.MIN_VALUE
    private var screenshotInProgress = false
    private var collapsedBubbleX: Int? = null
    private var collapsedBubbleY: Int? = null
    private val restartGlow = Runnable { if (pending != null && !expanded) startGlow(faster = alarmPlayer != null) }

    /** Runtime colours are needed because the launcher accent lives in preferences, not resources. */
    private val colors get() = AskColors(accent)

    fun show(request: AskRequest, voice: PhoneAskVoice? = null): CompletableFuture<AskTerminalResult>? {
        check(Looper.myLooper() == Looper.getMainLooper())
        if (pending != null) return null
        val future = CompletableFuture<AskTerminalResult>()
        try {
            pending = future
            this.request = request
            reAddCount = 0
            foregroundReAddDone = false
            notificationToken = android.os.SystemClock.elapsedRealtimeNanos()
            focusTextInput = request.image == null
            val bubble = MaterialCardView(context).apply {
            radius = dp(28).toFloat()
            cardElevation = dp(6).toFloat()
            setCardBackgroundColor(accent)
            shapeAppearanceModel = ShapeAppearanceModel.builder()
                .setAllCornerSizes(RelativeCornerSize(0.5f)).build()
            contentDescription = "Question from agent"
            addView(ImageView(context).apply {
                setImageResource(R.drawable.ic_auto_awesome)
                imageTintList = ColorStateList.valueOf(colors.onPrimary)
                contentDescription = null
            }, FrameLayout.LayoutParams(dp(28), dp(28), Gravity.CENTER))
            }
            val card = buildCard(request)
            this.card = card
            val bubbleHost = FrameLayout(context).apply {
            clipChildren = false
            clipToPadding = false
            addView(bubble, FrameLayout.LayoutParams(dp(BUBBLE_SIZE_DP), dp(BUBBLE_SIZE_DP), Gravity.CENTER))
            }
            this.bubbleHost = bubbleHost
            root = FrameLayout(context).apply {
            clipChildren = false
            clipToPadding = false
            addView(bubbleHost, FrameLayout.LayoutParams(bubbleWindowSize(), bubbleWindowSize()))
            addView(card, FrameLayout.LayoutParams(dp(280), WindowManager.LayoutParams.WRAP_CONTENT).apply {
                leftMargin = bubblePadding() + dp(BUBBLE_SIZE_DP + 6)
            })
            setOnTouchListener { _, _ -> safely { userInteracted(); stopEscalation() }; false }
            }
            ViewCompat.setOnApplyWindowInsetsListener(root!!) { _, insets ->
            // Accessibility overlays do not reliably resize themselves for the
            // IME, so explicitly use the new visible area.
                main.post { safely { relayoutExpandedCard() } }
                insets
            }
            card.visibility = View.GONE
            bubble.setOnTouchListener(dragListener(card))
            this.bubble = bubble
            val saved = LauncherPrefs.askBubblePosition(context)
            params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT, WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL,
            android.graphics.PixelFormat.TRANSLUCENT,
            ).apply {
            gravity = Gravity.TOP or Gravity.START
            // Persisted coordinates describe the visible circle, not this
            // padded overlay window.  This also preserves existing positions.
            // Authentication prompts are system windows that commonly occupy the
            // middle/bottom of the screen. Keep this affordance in the clear.
            x = if (request.kind == AskKind.AUTH) context.resources.displayMetrics.widthPixels - dp(BUBBLE_SIZE_DP + BUBBLE_EDGE_MARGIN_DP) - bubblePadding() else (saved?.first ?: dp(20)) - bubblePadding()
            y = if (request.kind == AskKind.AUTH) dp(36) - bubblePadding() else (saved?.second ?: dp(120)) - bubblePadding()
            clampBubblePosition(this)
            softInputMode = WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE
            }
            addGlowOverlay()
            windowManager.addView(root, params)
            markOverlayMutation()
            announceQuestion(request, notificationToken)
            // Establish the usable final state first: Samsung can cancel this animator,
            // and users may have disabled animator duration globally.
            bubble.apply { alpha = 1f; scaleX = 1f; scaleY = 1f; translationX = 0f; visibility = View.VISIBLE }
            if (animationsRemoved()) {
                startGlow()
            } else {
                bubble.apply { alpha = 0f; scaleX = .55f; scaleY = .55f; translationX = if ((params?.x ?: 0) < context.resources.displayMetrics.widthPixels / 2) -dp(32).toFloat() else dp(32).toFloat() }
                bubble.animate().alpha(1f).scaleX(1f).scaleY(1f).translationX(0f).setDuration(260)
                    .setListener(object : android.animation.AnimatorListenerAdapter() {
                        override fun onAnimationCancel(animation: android.animation.Animator) = finishBubbleEntrance()
                        override fun onAnimationEnd(animation: android.animation.Animator) { finishBubbleEntrance(); safely { startGlow() } }
                    }).start()
            }
            debugWindows("show")
            main.postDelayed({ if (pending === future) safely { debugWindows("show+1s", recover = true) } }, 1_000)
            main.postDelayed({ if (pending === future) safely { debugWindows("show+4s", recover = true) } }, 4_000)
            main.postDelayed({ if (pending === future) safely { startEscalation() } }, PhoneAskText.escalationDelayMs(request.kind))
            voice?.start(request, this)
        } catch (error: Exception) {
            fail(error)
        }
        return future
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
    fun closeForService() = safely { finish(PhoneAskText.dismissed()) }

    fun notificationAnswer(token: Long, answer: String) {
        if (Looper.myLooper() != Looper.getMainLooper()) { main.post { notificationAnswer(token, answer) }; return }
        if (token == notificationToken && answer.isNotBlank()) safely { finish(PhoneAskText.result(answer)) }
    }

    fun notificationExpand(token: Long) {
        if (Looper.myLooper() != Looper.getMainLooper()) { main.post { notificationExpand(token) }; return }
        if (token == notificationToken && !expanded) safely { card?.let(::toggle) }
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

    private fun finishBubbleEntrance() {
        bubble?.apply { alpha = 1f; scaleX = 1f; scaleY = 1f; translationX = 0f; visibility = View.VISIBLE }
    }

    private fun buildCard(request: AskRequest): ScrollView {
        val content = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(18), dp(20), dp(18))
        }
        val scroll = object : ScrollView(context) {
            override fun dispatchTouchEvent(event: MotionEvent): Boolean {
                if (event.actionMasked == MotionEvent.ACTION_DOWN) safely { userInteracted() }
                return super.dispatchTouchEvent(event)
            }
        }.apply {
            isFillViewport = false
            addView(MaterialCardView(context).apply {
                radius = dp(24).toFloat(); cardElevation = dp(12).toFloat()
                setCardBackgroundColor(0xff202124.toInt())
                addView(content)
            }, FrameLayout.LayoutParams(WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.WRAP_CONTENT))
        }
        val question = LinearLayout(context).apply {
            gravity = Gravity.CENTER_VERTICAL
            addView(TextView(context).apply { text = request.question; textSize = 18f; setTextColor(Color.WHITE) }, LinearLayout.LayoutParams(0, WindowManager.LayoutParams.WRAP_CONTENT, 1f))
            addView(TextView(context).apply {
                text = "×"; textSize = 26f; setTextColor(0xffe8eaed.toInt()); setPadding(dp(12), 0, 0, 0)
                setOnTouchListener { _, _ -> safely { stopEscalation() }; false }
                setOnClickListener { safely { finish(if (request.kind == AskKind.AUTH && !request.dismissAuth) PhoneAskText.result("done") else PhoneAskText.dismissed()) } }
            })
        }
        content.addView(question)
        val actions = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        actionStrip = actions
        content.addView(actions)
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
            val input = outlinedInput("Describe it (optional)")
            textInput = input.editText
            actions.addView(input, LinearLayout.LayoutParams(WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.WRAP_CONTENT))
            if (request.images.isNotEmpty()) {
                actions.addView(materialButton("Use this", true) { selected?.let { finish(PhoneAskText.result(it)) } })
                actions.addView(materialButton("Browse all photos", false) { browsePhoto() })
                actions.addView(materialButton("None of these", false) { noAnswer(input) })
            } else {
                actions.addView(materialButton("Use this", true) { finish(PhoneAskText.result("yes")) })
                actions.addView(materialButton("Not this", false) { noAnswer(input) })
                actions.addView(materialButton("Browse all photos", false) { browsePhoto() })
            }
        } else when (request.kind) {
            AskKind.OPTIONS -> actions.addView(ChipGroup(context).apply {
                isSingleSelection = true
                request.options.forEach { option -> addView(Chip(context).apply {
                    text = option; isCheckable = true
                    chipBackgroundColor = ColorStateList.valueOf(colors.secondaryContainer)
                    chipStrokeColor = ColorStateList.valueOf(colors.accentTone)
                    chipStrokeWidth = dp(1).toFloat()
                    setTextColor(colors.onSecondaryContainer)
                    setOnClickListener { safely { finish(PhoneAskText.result(option)) }
                    }
                }) }
            })
            AskKind.TEXT -> {
                val input = outlinedInput("Your answer")
                textInput = input.editText
                actions.addView(input)
                actions.addView(materialButton("Send", true) { finish(PhoneAskText.result(input.editText?.text?.toString().orEmpty())) })
            }
            AskKind.AUTH -> actions.addView(materialButton("Done", true) { finish(PhoneAskText.result("done")) })
        }
        return scroll
    }

    private fun outlinedInput(hint: String): TextInputLayout {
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
    private fun materialButton(label: String, filled: Boolean, click: () -> Unit) = MaterialButton(context).apply {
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
    }, LinearLayout.LayoutParams(WindowManager.LayoutParams.MATCH_PARENT, dp(180)))
    private fun noAnswer(input: TextInputLayout) { val text = input.editText?.text?.toString()?.trim().orEmpty(); finish(PhoneAskText.result(if (text.isBlank()) "no" else "no: $text")) }
    private fun browsePhoto() {
        val indicator = CircularProgressIndicator(context).apply { isIndeterminate = true }
        actionStrip?.addView(indicator, LinearLayout.LayoutParams(dp(32), dp(32)))
        val picked = PhonePhotoPickerActivity.launch(service, ArchUserland.runtime(service).rootfs) ?: return
        Thread { val path = try { picked.get(10, TimeUnit.MINUTES) } catch (_: Throwable) { null }; main.post { safely { if (path != null) finish(PhoneAskText.result(path)) else indicator.visibility = View.GONE } } }.start()
    }

    private fun dragListener(card: View) = object : View.OnTouchListener {
        var downX = 0f; var downY = 0f; var startX = 0; var startY = 0; var moved = false
        override fun onTouch(v: View, event: MotionEvent): Boolean {
            return try {
                userInteracted()
                stopEscalation()
                val p = params ?: return false
                when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> { downX = event.rawX; downY = event.rawY; startX = p.x; startY = p.y; moved = false; return true }
                MotionEvent.ACTION_MOVE -> {
                    val dx = (event.rawX - downX).toInt(); val dy = (event.rawY - downY).toInt()
                    moved = moved || kotlin.math.abs(dx) > dp(4) || kotlin.math.abs(dy) > dp(4)
                    p.x = startX + dx; p.y = startY + dy
                    clampBubblePosition(p)
                    windowManager.updateViewLayout(root, p); updateGlowPosition(); return true
                }
                MotionEvent.ACTION_UP -> {
                    if (moved) snapToEdge(p) else toggle(card)
                    return true
                }
                }
                true
            } catch (error: Exception) {
                fail(error)
                true
            }
        }
    }

    private fun toggle(card: View) {
        expanded = !expanded
        val p = params ?: return
        p.flags = WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or if (!expanded) WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE else 0
        if (!expanded) {
            restoreCollapsedBubbleLayout(p)
            windowManager.updateViewLayout(root, p)
            card.animate().alpha(0f).scaleX(.7f).scaleY(.7f).setDuration(160).withEndAction { card.visibility = View.GONE }.start()
            if (pending != null) main.postDelayed(restartGlow, GLOW_RESTART_AFTER_MS)
            return
        }
        collapsedBubbleX = p.x
        collapsedBubbleY = p.y
        windowManager.updateViewLayout(root, p)
        main.removeCallbacks(restartGlow)
        card.visibility = View.VISIBLE; card.alpha = 0f; card.scaleX = .7f; card.scaleY = .7f
        relayoutExpandedCard()
        card.animate().alpha(1f).scaleX(1f).scaleY(1f).setDuration(220).start()
        // Wait for the overlay to have a measured size before clamping it.
        root?.post {
            safely {
                relayoutExpandedCard()
            if (focusTextInput) textInput?.let {
                it.requestFocus()
                (context.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager).showSoftInput(it, InputMethodManager.SHOW_IMPLICIT)
                keepAnswerControlsVisible()
            }
            }
        }
    }

    private fun snapToEdge(p: WindowManager.LayoutParams) {
        val metrics = context.resources.displayMetrics
        val margin = dp(BUBBLE_EDGE_MARGIN_DP)
        val bubbleSize = dp(BUBBLE_SIZE_DP)
        val visualX = bubbleVisualX(p)
        val target = if (visualX + bubbleSize / 2 < metrics.widthPixels / 2) margin else (metrics.widthPixels - bubbleSize - margin).coerceAtLeast(margin)
        val start = p.x
        clampBubblePosition(p)
        android.animation.ValueAnimator.ofInt(start, target - bubblePadding()).apply {
            duration = 220
            addUpdateListener { p.x = it.animatedValue as Int; try { windowManager.updateViewLayout(root, p); updateGlowPosition() } catch (_: Exception) {} }
            addListener(object : android.animation.AnimatorListenerAdapter() {
                override fun onAnimationEnd(animation: android.animation.Animator) {
                    safely { LauncherPrefs.setAskBubblePosition(context, bubbleVisualX(p), bubbleVisualY(p)) }
                }
            })
            start()
        }
    }

    /** Size the scroll viewport and keep the whole overlay inside the area not covered by the IME. */
    private fun relayoutExpandedCard() {
        if (!expanded) return
        val overlay = root ?: return
        val askCard = card ?: return
        val p = params ?: return
        val metrics = context.resources.displayMetrics
        val insets = ViewCompat.getRootWindowInsets(overlay)
        val coveredBottom = insets?.getInsets(
            WindowInsetsCompat.Type.ime() or WindowInsetsCompat.Type.systemBars(),
        )?.bottom ?: 0
        val visibleBottom = (metrics.heightPixels - coveredBottom).coerceAtLeast(dp(1))
        val cardWidth = dp(280)
        // Measure the natural ScrollView content first, then give it only the
        // available viewport. Its child remains scrollable when clipped.
        askCard.measure(
            View.MeasureSpec.makeMeasureSpec(cardWidth, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED),
        )
        val maxCardHeight = (visibleBottom - dp(16)).coerceAtLeast(dp(1))
        val cardHeight = askCard.measuredHeight.coerceAtMost(maxCardHeight)
        (askCard.layoutParams as FrameLayout.LayoutParams).also {
            it.width = cardWidth
            it.height = cardHeight
            askCard.layoutParams = it
        }
        val collapsed = WindowManager.LayoutParams().apply {
            x = collapsedBubbleX ?: p.x; y = collapsedBubbleY ?: p.y
        }
        val placement = PhoneAskCardLayout.expanded(
            bubbleVisualX(collapsed), bubbleVisualY(collapsed), bubbleWindowSize(), bubblePadding(),
            cardWidth, cardHeight, metrics.widthPixels, visibleBottom, dp(6),
        )
        (bubbleHost?.layoutParams as? FrameLayout.LayoutParams)?.also {
            it.leftMargin = placement.bubbleLeft
            bubbleHost?.layoutParams = it
        }
        (askCard.layoutParams as FrameLayout.LayoutParams).also {
            it.leftMargin = placement.cardLeft
            it.topMargin = 0
            askCard.layoutParams = it
        }
        p.x = placement.windowX
        p.y = placement.windowY
        try { windowManager.updateViewLayout(overlay, p) } catch (_: Exception) { }
    }

    /** Collapse returns the touch target to exactly the position it had before expanding. */
    private fun restoreCollapsedBubbleLayout(p: WindowManager.LayoutParams) {
        (bubbleHost?.layoutParams as? FrameLayout.LayoutParams)?.also {
            it.leftMargin = 0; it.topMargin = 0; bubbleHost?.layoutParams = it
        }
        (card?.layoutParams as? FrameLayout.LayoutParams)?.also {
            it.leftMargin = bubbleWindowSize() + dp(6); it.topMargin = 0; card?.layoutParams = it
        }
        p.x = collapsedBubbleX ?: p.x
        p.y = collapsedBubbleY ?: p.y
        collapsedBubbleX = null; collapsedBubbleY = null
        clampBubblePosition(p)
        updateGlowPosition()
    }

    /** Scroll the input and its adjacent buttons together above the keyboard. */
    private fun keepAnswerControlsVisible() {
        main.post {
            relayoutExpandedCard()
            val strip = actionStrip ?: return@post
            card?.smoothScrollTo(0, (strip.top - dp(6)).coerceAtLeast(0))
        }
    }

    /** Give every question an immediate, mode-resistant cue; the later escalation remains the fallback. */
    private fun announceQuestion(ask: AskRequest, token: Long) {
        vibrateAttention()
        playAttentionSound()
        postQuestionNotification(ask, token)
    }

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

    private fun postQuestionNotification(ask: AskRequest, token: Long) {
        if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(context, android.Manifest.permission.POST_NOTIFICATIONS) != android.content.pm.PackageManager.PERMISSION_GRANTED) return
        try {
            val manager = context.getSystemService(NotificationManager::class.java) ?: return
            val channel = NotificationChannel(ASK_CHANNEL, "Agent questions", NotificationManager.IMPORTANCE_HIGH).apply {
                // The single explicit notification sound above is the alert; this
                // channel stays quiet while still qualifying for heads-up display.
                setSound(null, null); enableVibration(false)
                lockscreenVisibility = android.app.Notification.VISIBILITY_PUBLIC
            }
            manager.createNotificationChannel(channel)
            val contentIntent = askPendingIntent(PhoneAskNotificationReceiver.ACTION_EXPAND, token, null, -1)
            val builder = NotificationCompat.Builder(context, ASK_CHANNEL)
                .setSmallIcon(R.drawable.ic_stat_terminal)
                .setContentTitle("Agent question")
                .setContentText(ask.question)
                .setStyle(NotificationCompat.BigTextStyle().bigText(ask.question))
                .setCategory(if (ask.kind == AskKind.AUTH) NotificationCompat.CATEGORY_CALL else NotificationCompat.CATEGORY_REMINDER)
                .setPriority(NotificationCompat.PRIORITY_HIGH)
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

    private fun startEscalation() {
        if (pending == null || alarmPlayer != null || voiceBusy) return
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
        if (glowRunning) startGlow(faster = true)
    }

    private fun stopEscalation() {
        alarmPlayer?.run { try { stop() } catch (_: Exception) {}; release() }; alarmPlayer = null
        attentionPlayer?.run { try { stop() } catch (_: Exception) {}; release() }; attentionPlayer = null
        if (vibrating) context.getSystemService(Vibrator::class.java)?.cancel()
        vibrating = false
    }

    /** The halo has its own non-touchable window, preserving a 56dp touch target for the bubble. */
    private fun addGlowOverlay() {
        val haloSize = dp(HALO_SIZE_DP)
        val halo = View(context).apply { background = radialHalo(accent, haloSize) }
        glowHalo = halo
        glowRoot = FrameLayout(context).apply {
            // Keep this window completely transparent outside the oval.  A radial drawable
            // avoids the rectangular translucent surface that a solid halo can reveal.
            clipChildren = false
            clipToPadding = false
            addView(halo, FrameLayout.LayoutParams(haloSize, haloSize))
            visibility = View.INVISIBLE
        }
        glowParams = WindowManager.LayoutParams(
            haloSize, haloSize, WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            android.graphics.PixelFormat.TRANSLUCENT,
        ).apply { gravity = Gravity.TOP or Gravity.START }
        updateGlowPosition()
        windowManager.addView(glowRoot, glowParams)
        markOverlayMutation()
    }

    private fun debugWindows(reason: String, recover: Boolean = false): Boolean {
        val p = params ?: return false
        val bubbleBounds = AskWindowBounds(
            bubbleVisualX(p), bubbleVisualY(p),
            bubbleVisualX(p) + dp(BUBBLE_SIZE_DP), bubbleVisualY(p) + dp(BUBBLE_SIZE_DP),
        )
        val descriptors = service.windows.mapNotNull { window ->
            try {
                val bounds = Rect().also(window::getBoundsInScreen)
                val packageName = window.root?.packageName?.toString()
                AskWindowDescriptor(
                    type = window.type, layer = window.layer, packageName = packageName,
                    bounds = AskWindowBounds(bounds.left, bounds.top, bounds.right, bounds.bottom),
                    ours = window.type == android.view.accessibility.AccessibilityWindowInfo.TYPE_ACCESSIBILITY_OVERLAY && packageName == service.packageName,
                )
            } catch (_: Exception) { null }
        }
        val own = descriptors.filter { it.ours }
        val maxApp = descriptors.filter { it.type == PhoneAskOverlayRecovery.TYPE_APPLICATION }.maxOfOrNull { it.layer }
        val rootView = root
        val bubbleView = bubble
        val attached = rootView?.isAttachedToWindow == true && bubbleView?.isAttachedToWindow == true
        val shown = attached && rootView?.isShown == true && rootView.windowVisibility == View.VISIBLE && rootView.alpha > 0f &&
            bubbleView?.isShown == true && bubbleView.windowVisibility == View.VISIBLE && bubbleView.alpha > 0f
        val windowList = service.windows.joinToString(";") { window ->
            try {
                val b = Rect().also(window::getBoundsInScreen)
                val pkg = window.root?.packageName?.toString()?.take(45) ?: "-"
                "t${window.type}/l${window.layer}/a${if (window.isActive) 1 else 0}/f${if (window.isFocused) 1 else 0}/$pkg/${b.left},${b.top},${b.right},${b.bottom}/${window.title?.toString()?.replace('\n', ' ')?.take(30) ?: "-"}"
            } catch (_: Exception) { "unreadable" }
        }
        PhoneAskDebug.append(ArchUserland.runtime(service).rootfs,
            "ask $reason own=${own.size}[${own.joinToString(",") { it.layer.toString() }}] maxApp=${maxApp ?: "-"} shown=$shown " +
                "view=${rootView?.isAttachedToWindow}/${rootView?.isShown}/${rootView?.windowVisibility}/${rootView?.alpha} bubble=${bubbleView?.isAttachedToWindow}/${bubbleView?.isShown}/${bubbleView?.windowVisibility}/${bubbleView?.alpha} " +
                "p=${p.x},${p.y},${p.width}x${p.height},fl${p.flags},ty${p.type} windows=$windowList")
        val hidden = PhoneAskOverlayRecovery.shouldReAdd(
            descriptors, bubbleBounds, attached, shown, reAddCount,
            android.os.SystemClock.elapsedRealtime(), lastOverlayMutationMs,
            reason == "windows-changed",
            screenshotInProgress,
        )
        if (recover && hidden) reAddWindows("$reason hidden")
        return hidden
    }

    /** Re-adding forces OEM WindowManager implementations to recompute accessibility-overlay z-order. */
    private fun reAddWindows(reason: String) {
        if (pending == null || reAddCount >= PhoneAskOverlayRecovery.MAX_RE_ADDS) return
        val overlay = root ?: return
        val p = params ?: return
        val halo = glowRoot
        val haloParams = glowParams
        reAddCount++
        markOverlayMutation()
        PhoneAskDebug.append(ArchUserland.runtime(service).rootfs, "ask readd #$reAddCount reason=$reason p=${p.x},${p.y}")
        try { halo?.let { windowManager.removeView(it) } } catch (_: Exception) {}
        try { windowManager.removeView(overlay) } catch (_: Exception) {}
        try {
            updateGlowPosition()
            if (halo != null && haloParams != null) windowManager.addView(halo, haloParams)
            windowManager.addView(overlay, p)
            markOverlayMutation()
            finishBubbleEntrance()
        } catch (error: Exception) {
            PhoneAskDebug.append(ArchUserland.runtime(service).rootfs, "ask readd failed ${error.javaClass.simpleName}:${error.message}")
        }
    }

    private fun updateGlowPosition() {
        val p = params ?: return
        val gp = glowParams ?: return
        val inset = dp((HALO_SIZE_DP - BUBBLE_SIZE_DP) / 2)
        gp.x = bubbleVisualX(p) - inset; gp.y = bubbleVisualY(p) - inset
        glowRoot?.let { try { windowManager.updateViewLayout(it, gp) } catch (_: Exception) {} }
    }

    private fun markOverlayMutation() {
        lastOverlayMutationMs = android.os.SystemClock.elapsedRealtime()
    }

    private fun clampBubblePosition(p: WindowManager.LayoutParams) {
        val metrics = context.resources.displayMetrics
        val margin = dp(BUBBLE_EDGE_MARGIN_DP)
        val bubbleSize = dp(BUBBLE_SIZE_DP)
        val min = margin - bubblePadding()
        p.x = p.x.coerceIn(min, (metrics.widthPixels - bubbleSize - margin - bubblePadding()).coerceAtLeast(min))
        p.y = p.y.coerceIn(min, (metrics.heightPixels - bubbleSize - margin - bubblePadding()).coerceAtLeast(min))
    }

    /** Window coordinates include the transparent overscan; bubble coordinates do not. */
    private fun bubblePadding() = dp(BUBBLE_PULSE_PADDING_DP)
    private fun bubbleWindowSize() = dp(BUBBLE_SIZE_DP) + bubblePadding() * 2
    private fun bubbleVisualX(p: WindowManager.LayoutParams) = p.x + bubblePadding()
    private fun bubbleVisualY(p: WindowManager.LayoutParams) = p.y + bubblePadding()

    private fun animationsRemoved() = Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f

    private fun startGlow(faster: Boolean = false) {
        if (pending == null || expanded) return
        val root = glowRoot ?: return
        val halo = glowHalo ?: return
        stopGlow(resetVisibility = false)
        root.visibility = View.VISIBLE
        if (animationsRemoved()) {
            halo.alpha = STATIC_GLOW_ALPHA; halo.scaleX = .9f; halo.scaleY = .9f
            return
        }
        val duration = if (faster) FAST_GLOW_DURATION_MS else GLOW_DURATION_MS
        glowAnimator = android.animation.ValueAnimator.ofFloat(.35f, 1f, .35f).apply {
            this.duration = duration; repeatCount = android.animation.ValueAnimator.INFINITE
            addUpdateListener { animation ->
                val phase = animation.animatedFraction
                halo.alpha = animation.animatedValue as Float
                val scale = .75f + .25f * if (phase <= .5f) phase * 2f else (1f - phase) * 2f
                halo.scaleX = scale; halo.scaleY = scale
            }
            start()
        }
        bubble?.let { target ->
            bubblePulseAnimator = android.animation.ObjectAnimator.ofPropertyValuesHolder(
                target,
                android.animation.PropertyValuesHolder.ofFloat(View.SCALE_X, 1f, 1.06f, 1f),
                android.animation.PropertyValuesHolder.ofFloat(View.SCALE_Y, 1f, 1.06f, 1f),
            ).apply { this.duration = duration; repeatCount = android.animation.ValueAnimator.INFINITE; start() }
        }
        glowRunning = true
    }

    private fun stopGlow(resetVisibility: Boolean = true) {
        glowAnimator?.cancel(); glowAnimator = null
        bubblePulseAnimator?.cancel(); bubblePulseAnimator = null
        bubble?.apply { scaleX = 1f; scaleY = 1f }
        glowRunning = false
        glowRoot?.let { root ->
            if (resetVisibility) root.visibility = View.INVISIBLE
            root.alpha = 1f; root.scaleX = 1f; root.scaleY = 1f
        }
        glowHalo?.apply { alpha = 0f; scaleX = 1f; scaleY = 1f }
    }

    private fun userInteracted() {
        main.removeCallbacks(restartGlow)
        stopGlow()
    }

    private fun removeGlowOverlay() {
        main.removeCallbacks(restartGlow)
        stopGlow()
        glowRoot?.let { try { windowManager.removeView(it) } catch (_: Exception) {} }
        glowRoot = null; glowHalo = null; glowParams = null; bubble = null
    }

    data class ScreenshotState(
        val rootVisibility: Int?, val glowVisibility: Int?, val cardVisibility: Int?,
        val glowWasRunning: Boolean,
    )

    /**
     * Makes every ask surface invisible, then calls [ready] after two frames.  The
     * second frame is important: a visibility mutation posted in the first frame
     * is not necessarily in the buffer that AccessibilityService captures yet.
     */
    fun hideForScreenshot(ready: () -> Unit): ScreenshotState {
        check(Looper.myLooper() == Looper.getMainLooper())
        val state = ScreenshotState(root?.visibility, glowRoot?.visibility, card?.visibility, glowRunning)
        screenshotInProgress = true
        stopGlow(resetVisibility = false)
        root?.visibility = View.INVISIBLE
        glowRoot?.visibility = View.INVISIBLE
        card?.visibility = View.INVISIBLE
        Choreographer.getInstance().postFrameCallback(object : Choreographer.FrameCallback {
            override fun doFrame(frameTimeNanos: Long) {
                Choreographer.getInstance().postFrameCallback { ready() }
            }
        })
        return state
    }

    fun restoreAfterScreenshot(state: ScreenshotState) {
        check(Looper.myLooper() == Looper.getMainLooper())
        state.rootVisibility?.let { root?.visibility = it }
        state.glowVisibility?.let { glowRoot?.visibility = it }
        state.cardVisibility?.let { card?.visibility = it }
        screenshotInProgress = false
        if (state.glowWasRunning && pending != null && !expanded) startGlow(faster = alarmPlayer != null)
    }

    private fun finish(result: AskTerminalResult) {
        if (Looper.myLooper() != Looper.getMainLooper()) { main.post { finish(result) }; return }
        try {
            val future = pending ?: return
            main.removeCallbacksAndMessages(null)
            stopEscalation()
            cancelQuestionNotification()
            removeGlowOverlay()
            root?.let { try { windowManager.removeView(it) } catch (_: Exception) {} }
            root = null; params = null; pending = null; expanded = false; textInput = null; card = null; actionStrip = null; focusTextInput = true; request = null; voiceBusy = false
            future.complete(result)
        } catch (error: Exception) {
            fail(error)
        }
    }

    /** No UI callback from an accessibility overlay may take down its service. */
    private fun safely(block: () -> Unit) {
        try {
            block()
        } catch (error: Exception) {
            fail(error)
        }
    }

    private fun fail(error: Exception) {
        android.util.Log.e(TAG, "Question bubble failed", error)
        val reason = error.message?.takeIf { it.isNotBlank() } ?: error.javaClass.simpleName
        val future = pending
        main.removeCallbacksAndMessages(null)
        try { stopEscalation() } catch (_: Exception) {}
        cancelQuestionNotification()
        removeGlowOverlay()
        root?.let { try { windowManager.removeView(it) } catch (_: Exception) {} }
        root = null; params = null; pending = null; expanded = false; textInput = null; card = null; actionStrip = null; focusTextInput = true; request = null; voiceBusy = false
        future?.complete(AskTerminalResult("", 1, "the question bubble failed: $reason"))
    }

    private fun dp(value: Int) = (value * context.resources.displayMetrics.density).toInt()
    private fun radialHalo(color: Int, size: Int) = GradientDrawable().apply {
        shape = GradientDrawable.OVAL
        gradientType = GradientDrawable.RADIAL_GRADIENT
        gradientRadius = size / 2f
        colors = intArrayOf(
            ColorUtils.setAlphaComponent(color, 200),
            ColorUtils.setAlphaComponent(color, 150),
            ColorUtils.setAlphaComponent(color, 0),
        )
        setGradientCenter(.5f, .5f)
    }
    private fun rounded(color: Int) = GradientDrawable().apply { setColor(color); cornerRadius = dp(16).toFloat() }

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
private class AskColors(accent: Int) {
    val accentTone = accent
    val onPrimary = if (ColorUtils.calculateLuminance(accent) > 0.45) Color.rgb(20, 35, 24) else Color.WHITE
    val onSurface = Color.rgb(232, 234, 237)
    val onSurfaceVariant = Color.rgb(198, 202, 196)
    val outline = ColorUtils.blendARGB(accent, Color.rgb(198, 202, 196), .55f)
    val secondaryContainer = ColorUtils.blendARGB(Color.rgb(32, 33, 36), accent, .22f)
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
