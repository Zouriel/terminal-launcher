package com.zouriel.terminal_launcher

import android.content.Context
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.view.inputmethod.InputMethodManager
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import io.flutter.plugin.common.MethodChannel
import com.zouriel.asl.phone.PhoneCommandHandler
import com.zouriel.asl.phone.PhoneReply
import com.zouriel.asl.phone.handlers.SpeechCommands
import com.zouriel.asl.phone.phoneFail
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException

enum class AskKind { OPTIONS, TEXT, AUTH }
data class AskRequest(val question: String, val kind: AskKind, val options: List<String>, val timeoutSeconds: Long, val image: String? = null, val dismissAuth: Boolean = false)
data class AskTerminalResult(val answer: String, val exitCode: Int, val message: String)

/** Parsing and result mapping are Android-free so command behavior stays unit-testable. */
object PhoneAskText {
    const val DEFAULT_TIMEOUT_SECONDS = 600L
    const val ESCALATE_AFTER_MS = 60_000L
    const val USAGE = "usage: phone ask <question> [--image <linux-path-or-content-uri>] [--options A,B,C | --text | --auth] [--timeout seconds]"

    fun parse(args: List<String>): AskRequest {
        val question = args.getOrNull(1)?.trim().takeUnless { it.isNullOrEmpty() } ?: phoneFail(USAGE)
        var kind: AskKind? = null
        var options = emptyList<String>()
        var timeout = DEFAULT_TIMEOUT_SECONDS
        var image: String? = null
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
                    if (image != null) phoneFail("--image may only be used once; $USAGE")
                    image = args.getOrNull(++i)?.takeIf { it.isNotBlank() } ?: phoneFail("--image needs a Linux path or content URI; $USAGE")
                }
                else -> phoneFail(USAGE)
            }
            i++
        }
        return AskRequest(question, kind ?: AskKind.TEXT, options, timeout, image)
    }

    fun result(answer: String) = AskTerminalResult(answer.replace(Regex("[\\r\\n]+"), " "), 0, "")
    fun timedOut() = AskTerminalResult("", 2, "timed out")
    fun dismissed() = AskTerminalResult("", 3, "dismissed")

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
class PhoneAskCommands(private val context: Context, private val voice: PhoneAskVoice? = null) : PhoneCommandHandler {
    override val names = setOf("ask")

    override fun handle(args: List<String>): PhoneReply {
        val request = PhoneAskText.parse(args)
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
    private val context = service.applicationContext
    private val main = Handler(Looper.getMainLooper())
    private val windowManager = service.getSystemService(WindowManager::class.java)
    private var root: FrameLayout? = null
    private var params: WindowManager.LayoutParams? = null
    private var pending: CompletableFuture<AskTerminalResult>? = null
    private var alarmPlayer: MediaPlayer? = null
    private var vibrating = false
    private var expanded = false
    private var textInput: EditText? = null
    private var card: ScrollView? = null
    private var actionStrip: View? = null
    private var focusTextInput = true
    private var request: AskRequest? = null
    private var voiceBusy = false

    fun show(request: AskRequest, voice: PhoneAskVoice? = null): CompletableFuture<AskTerminalResult>? {
        check(Looper.myLooper() == Looper.getMainLooper())
        if (pending != null) return null
        val future = CompletableFuture<AskTerminalResult>()
        pending = future
        this.request = request
        focusTextInput = request.image == null
        val bubble = TextView(context).apply {
            text = "?"
            textSize = 27f
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
            // The launcher's default terminal accent (Settings.accent in Dart).
            background = circle(0xff7ce38b.toInt())
            contentDescription = "Question from agent"
        }
        val card = buildCard(request)
        this.card = card
        root = FrameLayout(context).apply {
            addView(bubble, FrameLayout.LayoutParams(dp(56), dp(56)))
            addView(card, FrameLayout.LayoutParams(dp(280), WindowManager.LayoutParams.WRAP_CONTENT).apply {
                leftMargin = dp(62)
            })
            setOnTouchListener { _, _ -> stopEscalation(); false }
        }
        ViewCompat.setOnApplyWindowInsetsListener(root!!) { _, insets ->
            // Accessibility overlays do not reliably resize themselves for the
            // IME, so explicitly use the new visible area.
            main.post { relayoutExpandedCard() }
            insets
        }
        card.visibility = View.GONE
        bubble.setOnTouchListener(dragListener(card))
        val saved = LauncherPrefs.askBubblePosition(context)
        params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT, WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL,
            android.graphics.PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            x = saved?.first ?: dp(20)
            y = saved?.second ?: dp(120)
            softInputMode = WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE
        }
        try {
            windowManager.addView(root, params)
        } catch (e: Exception) {
            pending = null
            phoneFail("could not show the question bubble; switch the launcher's accessibility service off and on again")
        }
        main.postDelayed({ if (pending === future) startEscalation() }, PhoneAskText.ESCALATE_AFTER_MS)
        voice?.start(request, this)
        return future
    }

    fun voiceBusy(busy: Boolean) {
        if (Looper.myLooper() != Looper.getMainLooper()) { main.post { voiceBusy(busy) }; return }
        voiceBusy = busy
        if (busy) stopEscalation()
    }

    fun voiceAttention() {
        if (Looper.myLooper() != Looper.getMainLooper()) { main.post { voiceAttention() }; return }
        stopEscalation()
    }

    fun voiceAnswer(heard: String) {
        if (Looper.myLooper() != Looper.getMainLooper()) { main.post { voiceAnswer(heard) }; return }
        val ask = request ?: return
        PhoneAskText.spokenAnswer(ask, heard)?.let { finish(PhoneAskText.result(it)) }
    }

    fun dismissTimedOut() = finish(PhoneAskText.timedOut())
    fun closeForService() = finish(PhoneAskText.dismissed())

    private fun buildCard(request: AskRequest): ScrollView {
        val content = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(12), dp(10), dp(10), dp(10))
        }
        val scroll = ScrollView(context).apply {
            isFillViewport = false
            background = rounded(Color.WHITE)
            elevation = dp(8).toFloat()
            addView(content, FrameLayout.LayoutParams(WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.WRAP_CONTENT))
        }
        val question = LinearLayout(context).apply {
            gravity = Gravity.CENTER_VERTICAL
            addView(TextView(context).apply { text = request.question; textSize = 16f; setTextColor(Color.DKGRAY) }, LinearLayout.LayoutParams(0, WindowManager.LayoutParams.WRAP_CONTENT, 1f))
            addView(TextView(context).apply {
                text = "×"; textSize = 24f; setPadding(dp(8), 0, 0, 0)
                setOnTouchListener { _, _ -> stopEscalation(); false }
                setOnClickListener { finish(if (request.kind == AskKind.AUTH && !request.dismissAuth) PhoneAskText.result("done") else PhoneAskText.dismissed()) }
            })
        }
        content.addView(question)
        val actions = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        actionStrip = actions
        content.addView(actions)
        if (request.image != null && request.kind != AskKind.AUTH) {
            val input = EditText(context).apply {
                hint = "Describe it (optional)"; isSingleLine = true
                setOnTouchListener { _, _ -> stopEscalation(); false }
                setOnFocusChangeListener { _, focused -> if (focused) keepAnswerControlsVisible() }
            }
            textInput = input
            actions.addView(input)
            val choices = if (request.kind == AskKind.OPTIONS) request.options else listOf("Yes", "No")
            choices.forEach { option ->
                actions.addView(Button(context).apply {
                    text = option; setOnTouchListener { _, _ -> stopEscalation(); false }
                    setOnClickListener {
                        val description = input.text.toString().trim()
                        val answer = if (option.equals("No", true)) if (description.isEmpty()) "no" else "no: $description"
                        else if (option.equals("Yes", true)) "yes" else option
                        finish(PhoneAskText.result(answer))
                    }
                })
            }
        } else when (request.kind) {
            AskKind.OPTIONS -> request.options.forEach { option ->
                actions.addView(Button(context).apply {
                    text = option
                    setOnTouchListener { _, _ -> stopEscalation(); false }
                    setOnClickListener { finish(PhoneAskText.result(option)) }
                })
            }
            AskKind.TEXT -> {
                val input = EditText(context).apply {
                    hint = "Your answer"; isSingleLine = true
                    setOnTouchListener { _, _ -> stopEscalation(); false }
                    setOnFocusChangeListener { _, focused -> if (focused) keepAnswerControlsVisible() }
                }
                textInput = input
                actions.addView(input)
                actions.addView(Button(context).apply {
                    text = "Send"; setOnTouchListener { _, _ -> stopEscalation(); false }
                    setOnClickListener { finish(PhoneAskText.result(input.text.toString())) }
                })
            }
            AskKind.AUTH -> actions.addView(Button(context).apply {
                text = "Done"; setOnTouchListener { _, _ -> stopEscalation(); false }
                setOnClickListener { finish(PhoneAskText.result("done")) }
            })
        }
        // Actions deliberately precede the image, so the answer remains the
        // first thing reachable when the viewport becomes short.
        request.image?.let { image ->
            content.addView(ImageView(context).apply {
                adjustViewBounds = true
                scaleType = ImageView.ScaleType.FIT_CENTER
                setImageURI(if (image.startsWith("content://")) Uri.parse(image) else Uri.fromFile(java.io.File(image)))
                maxHeight = (context.resources.displayMetrics.heightPixels * .3f).toInt()
            }, LinearLayout.LayoutParams(WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.WRAP_CONTENT))
        }
        return scroll
    }

    private fun dragListener(card: View) = object : View.OnTouchListener {
        var downX = 0f; var downY = 0f; var startX = 0; var startY = 0; var moved = false
        override fun onTouch(v: View, event: MotionEvent): Boolean {
            stopEscalation()
            val p = params ?: return false
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> { downX = event.rawX; downY = event.rawY; startX = p.x; startY = p.y; moved = false; return true }
                MotionEvent.ACTION_MOVE -> {
                    val dx = (event.rawX - downX).toInt(); val dy = (event.rawY - downY).toInt()
                    moved = moved || kotlin.math.abs(dx) > dp(4) || kotlin.math.abs(dy) > dp(4)
                    p.x = startX + dx; p.y = startY + dy; windowManager.updateViewLayout(root, p); return true
                }
                MotionEvent.ACTION_UP -> {
                    LauncherPrefs.setAskBubblePosition(context, p.x, p.y)
                    if (!moved) toggle(card)
                    return true
                }
            }
            return true
        }
    }

    private fun toggle(card: View) {
        expanded = !expanded
        card.visibility = if (expanded) View.VISIBLE else View.GONE
        val p = params ?: return
        p.flags = WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or if (!expanded) WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE else 0
        windowManager.updateViewLayout(root, p)
        if (!expanded) return
        // Wait for the overlay to have a measured size before clamping it.
        root?.post {
            relayoutExpandedCard()
            if (focusTextInput) textInput?.let {
                it.requestFocus()
                (context.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager).showSoftInput(it, InputMethodManager.SHOW_IMPLICIT)
                keepAnswerControlsVisible()
            }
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
        overlay.measure(
            View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED),
            View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED),
        )
        p.x = p.x.coerceIn(0, (metrics.widthPixels - overlay.measuredWidth).coerceAtLeast(0))
        p.y = p.y.coerceIn(0, (visibleBottom - overlay.measuredHeight).coerceAtLeast(0))
        try { windowManager.updateViewLayout(overlay, p) } catch (_: Exception) { }
    }

    /** Scroll the input and its adjacent buttons together above the keyboard. */
    private fun keepAnswerControlsVisible() {
        main.post {
            relayoutExpandedCard()
            val strip = actionStrip ?: return@post
            card?.smoothScrollTo(0, (strip.top - dp(6)).coerceAtLeast(0))
        }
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
    }

    private fun stopEscalation() {
        alarmPlayer?.run { try { stop() } catch (_: Exception) {}; release() }; alarmPlayer = null
        if (vibrating) context.getSystemService(Vibrator::class.java)?.cancel()
        vibrating = false
    }

    private fun finish(result: AskTerminalResult) {
        if (Looper.myLooper() != Looper.getMainLooper()) { main.post { finish(result) }; return }
        val future = pending ?: return
        main.removeCallbacksAndMessages(null)
        stopEscalation()
        root?.let { try { windowManager.removeView(it) } catch (_: Exception) {} }
        root = null; params = null; pending = null; expanded = false; textInput = null; card = null; actionStrip = null; focusTextInput = true; request = null; voiceBusy = false
        future.complete(result)
    }

    private fun dp(value: Int) = (value * context.resources.displayMetrics.density).toInt()
    private fun circle(color: Int) = GradientDrawable().apply { shape = GradientDrawable.OVAL; setColor(color) }
    private fun rounded(color: Int) = GradientDrawable().apply { setColor(color); cornerRadius = dp(16).toFloat() }
}
