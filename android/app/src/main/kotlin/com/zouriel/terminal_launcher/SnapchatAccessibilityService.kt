package com.zouriel.terminal_launcher

import com.zouriel.asl.phone.PhoneEvents
import com.zouriel.asl.phone.PhoneReply
import com.zouriel.asl.phone.android.appLabel
import com.zouriel.asl.phone.phoneFail

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.AccessibilityServiceInfo
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Rect
import android.os.Environment
import android.os.SystemClock
import android.provider.Settings
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityManager
import android.view.accessibility.AccessibilityNodeInfo
import android.accessibilityservice.GestureDescription
import android.graphics.Path
import android.os.Bundle
import io.flutter.FlutterInjector
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

data class SnapchatRules(
    val packageName: String = SNAPCHAT_PACKAGE,
    val cooldownMs: Long = DEFAULT_COOLDOWN_MS,
    val selectedTabLabels: List<String> = listOf("Spotlight", "الأضواء"),
    val selectedTabViewIds: List<String> = listOf(
        "com.snapchat.android:id/ngs_spotlight_icon_container",
        "com.snapchat.android:id/spotlight_tab",
    ),
    val screenViewIds: List<String> = listOf(
        "com.snapchat.android:id/spotlight_view_pager",
        "com.snapchat.android:id/spotlight_container",
        "com.snapchat.android:id/spotlight_feed_container",
    ),
    val screenHeaderTexts: List<String> = listOf("Spotlight"),
    val chatTabViewIds: List<String> = listOf(
        "com.snapchat.android:id/ngs_chat_icon_container",
        "com.snapchat.android:id/chat_tab",
    ),
    val chatTabLabels: List<String> = listOf("Chat", "Chats", "الدردشة"),
    /** On-screen labels that only reels (public videos) carry, e.g. "Original Sound · creator". */
    val reelTextPrefixes: List<String> = listOf("Original Sound"),
) {
    companion object {
        const val SNAPCHAT_PACKAGE = "com.snapchat.android"
        const val DEFAULT_COOLDOWN_MS = 700L

        fun fromJson(jsonString: String): SnapchatRules {
            val root = JSONObject(jsonString)
            // The service is intentionally Snapchat-only; rules may tune
            // selectors but cannot redirect it to another package.
            val pkg = SNAPCHAT_PACKAGE
            val cooldown = root.optLong("cooldownMs", DEFAULT_COOLDOWN_MS).coerceAtLeast(DEFAULT_COOLDOWN_MS)
            val spotlight = root.optJSONObject("spotlight")
            val chatTab = root.optJSONObject("chatTab")

            val defaults = SnapchatRules()
            return SnapchatRules(
                packageName = pkg,
                cooldownMs = cooldown,
                selectedTabLabels = spotlight?.optJSONArray("selectedTabLabels").toStringList()
                    .ifEmpty { defaults.selectedTabLabels },
                selectedTabViewIds = spotlight?.optJSONArray("selectedTabViewIds").toStringList()
                    .ifEmpty { defaults.selectedTabViewIds },
                screenViewIds = spotlight?.optJSONArray("screenViewIds").toStringList()
                    .ifEmpty { defaults.screenViewIds },
                screenHeaderTexts = spotlight?.optJSONArray("screenHeaderTexts").toStringList()
                    .ifEmpty { defaults.screenHeaderTexts },
                chatTabViewIds = chatTab?.optJSONArray("chatTabViewIds")?.toStringList()
                    ?.takeIf { it.isNotEmpty() }
                    ?: chatTab?.optJSONArray("viewIds").toStringList()
                        .ifEmpty { defaults.chatTabViewIds },
                chatTabLabels = chatTab?.optJSONArray("chatTabLabels")?.toStringList()
                    ?.takeIf { it.isNotEmpty() }
                    ?: chatTab?.optJSONArray("labels").toStringList()
                        .ifEmpty { defaults.chatTabLabels },
                reelTextPrefixes = root.optJSONObject("reels")?.optJSONArray("textPrefixes").toStringList()
                    .ifEmpty { defaults.reelTextPrefixes },
            )
        }

        private fun JSONArray?.toStringList(): List<String> {
            if (this == null) return emptyList()
            val out = ArrayList<String>(length())
            for (i in 0 until length()) {
                val item = optString(i, "").trim()
                if (item.isNotEmpty()) out.add(item)
            }
            return out
        }
    }
}

class SnapchatAccessibilityService : AccessibilityService() {

    private var lastActionTimeMs: Long = 0L
    private var askOverlay: PhoneAskOverlay? = null

    override fun onServiceConnected() {
        super.onServiceConnected()
        isConnected = true
        instance = this
        foregroundPackage = null
        ScreenCache.refreshKeyboard(this)
        reloadRules(applicationContext, LauncherPrefs.getSnapchatRulesOverride(applicationContext))
    }

    /** Called from a phone-bridge worker; window work itself is always on the main thread. */
    fun showAsk(request: AskRequest, voice: PhoneAskVoice? = null): java.util.concurrent.CompletableFuture<AskTerminalResult>? {
        val shown = java.util.concurrent.CompletableFuture<java.util.concurrent.CompletableFuture<AskTerminalResult>?>()
        android.os.Handler(android.os.Looper.getMainLooper()).post {
            shown.complete((askOverlay ?: PhoneAskOverlay(this).also { askOverlay = it }).show(request, voice))
        }
        return try { shown.get(5, java.util.concurrent.TimeUnit.SECONDS) } catch (_: Exception) { null }
    }

    fun dismissAskTimedOut() {
        android.os.Handler(android.os.Looper.getMainLooper()).post { askOverlay?.dismissTimedOut() }
    }

    fun dismissAskUnlocked() {
        android.os.Handler(android.os.Looper.getMainLooper()).post { askOverlay?.closeForService() }
    }

    fun answerAskNotification(token: Long, answer: String) {
        android.os.Handler(android.os.Looper.getMainLooper()).post { askOverlay?.notificationAnswer(token, answer) }
    }

    /** The launcher's inline question answered, dismissed, touched or browsing ([PhoneAskOverlay.inlineAction]). */
    fun askInlineAction(token: String, action: String, answer: String?, index: Int?) {
        android.os.Handler(android.os.Looper.getMainLooper()).post { askOverlay?.inlineAction(token, action, answer, index) }
    }

    /** A picture of the inline question (a bridge thread). */
    fun askInlineImage(token: String, index: Int, size: Int): ByteArray? = askOverlay?.inlineImage(token, index, size)

    fun expandAskNotification(token: Long) {
        android.os.Handler(android.os.Looper.getMainLooper()).post { askOverlay?.notificationExpand(token) }
    }

    /** Best-effort fallback for trusted keyguards which still show a swipe-up affordance. */
    fun swipeUpForUnlock() {
        val metrics = resources.displayMetrics
        try {
            gesture(metrics.widthPixels / 2f, metrics.heightPixels * .90f, metrics.widthPixels / 2f, metrics.heightPixels * .20f, 250)
        } catch (_: Throwable) {
            // requestDismissKeyguard remains the primary path; gesture failure is not fatal.
        }
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event == null) return
        val type = event.eventType
        val pkg = event.packageName?.toString()
        // `phone screen gen`: one increment per screen change (tapon's cache).
        ScreenCache.onEvent(type, pkg, this.packageName, event.className)
        // `phone screen labels`: only a flag unless an agent is reading the screen.
        ScreenLabels.onEvent(event, pkg, this.packageName)
        var foregroundChanged = false
        // `phone events screen`: any app coming to the front.
        if (type == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED && pkg != null) {
            foregroundChanged = foregroundPackage != null && foregroundPackage != pkg
            foregroundPackage = pkg
            PhoneEvents.windowChanged(pkg) { keyboardPackage() }
        }
        if (type == AccessibilityEvent.TYPE_WINDOWS_CHANGED || type == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
            askOverlay?.windowsChanged(
                if (type == AccessibilityEvent.TYPE_WINDOWS_CHANGED) "windows-changed" else "window-state",
                foregroundChanged,
            )
        }
        if (TaskRecorder.isRecording) {
            TaskRecorder.onAccessibilityEvent(this, event, keyboardPackage())
        }
        val packageName = pkg ?: return
        // Events come from every app (for `phone screen`); reels blocking, teach
        // mode and recording only ever look at these.
        if (packageName !in TEACHABLE_APPS) return
        val currentRules = rules

        if (type != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED &&
            type != AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED
        ) {
            return
        }

        // Recording (`reels <app> record`) works for Snapchat and Instagram.
        if (packageName == LauncherPrefs.snapchatRecordPackage(this)) maybeRecordScreen(packageName)

        val now = SystemClock.elapsedRealtime()
        if (now - lastActionTimeMs < currentRules.cooldownMs) return
        // Reading the screen costs a little: at most every 400 ms per app.
        if (now - (lastLookMs[packageName] ?: 0L) < LOOK_EVERY_MS && type != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) return
        lastLookMs[packageName] = now

        val root = rootInActiveWindow ?: return
        try {
            val metrics = resources.displayMetrics
            val nodes = flatten(root)
            val screen = ScreenLearner.features(nodes, metrics.widthPixels, metrics.heightPixels)
            lastScreen = Triple(packageName, now, screen)
            val learned = learnedScreens(this)
            if (!reelsBlocked(packageName)) {
                sampleOrdinary(learned, packageName, screen, now)
                return
            }
            // Teach mode: rules the user taught ("Block this screen").
            val rule = learned.blocking(packageName, screen)
            if (rule != null) {
                // Runaway guard: a rule that keeps closing screens with no
                // ordinary screen in between is blocking the whole app.
                if (learned.noteBlocked(packageName, rule, screen)) {
                    val app = appName(packageName)
                    android.widget.Toast.makeText(
                        applicationContext,
                        "$app: a taught rule was blocking too much, so it was removed. Use the app a bit, then teach again on a reel.",
                        android.widget.Toast.LENGTH_LONG,
                    ).show()
                    return
                }
                lastActionTimeMs = now
                performGlobalAction(GLOBAL_ACTION_BACK)
                return
            }
            learned.noteOrdinary(packageName)
            if (packageName != currentRules.packageName) {
                sampleOrdinary(learned, packageName, screen, now)
                return
            }
            val verdict = SnapchatDetector.classify(nodes, currentRules, metrics.widthPixels, metrics.heightPixels)
            val legacy = verdict == SnapchatDetector.Verdict.NONE && isSpotlightScreen(root, currentRules)
            if (verdict == SnapchatDetector.Verdict.NONE && !legacy) sampleOrdinary(learned, packageName, screen, now)
            when {
                verdict == SnapchatDetector.Verdict.SPOTLIGHT_TAB || legacy -> {
                    lastActionTimeMs = now
                    if (!navigateToChatTab(root, currentRules)) performGlobalAction(GLOBAL_ACTION_BACK)
                }
                // A reel playing inside Stories/Discover: close the player.
                verdict == SnapchatDetector.Verdict.REEL_IN_VIEWER -> {
                    lastActionTimeMs = now
                    performGlobalAction(GLOBAL_ACTION_BACK)
                }
            }
        } catch (_: Throwable) {
            // Never crash the accessibility service if Snapchat mutates its node tree mid-read.
        }
    }

    /** Observed API-34 motion events are informational; returning normally does not consume them. */
    override fun onMotionEvent(event: android.view.MotionEvent) {
        super.onMotionEvent(event)
        if (TaskRecorder.isRecording) TaskRecorder.onMotionEvent(this, event)
    }

    private fun keyboardPackage(): String? =
        Settings.Secure.getString(contentResolver, Settings.Secure.DEFAULT_INPUT_METHOD)?.substringBefore('/')

    /** `phone screen ...` (args after "screen"). Called on a bridge worker thread. */
    fun phoneScreen(args: List<String>): PhoneReply {
        // A label instead of a position (`tap SD`, `type SD "text"`, `scroll SD down`).
        LabelArgs.action(args, ScreenLabels::known) { ScreenLabels.field(this, it) }?.let { return ScreenLabels.act(this, it) }
        val usage = "usage: phone screen [app | size | ids | labels | tap <LABEL|name> | long-press <LABEL|name> | type <LABEL|name> <text> | scroll <LABEL|name> up|down | tap <x> <y> | tap-id <resource-id> | tap-text [--exact|--contains] <text> [--index n] [--force] | wait-id <resource-id> [timeout_s] | wait-text <text> [timeout_s] | type <text> | " +
            "swipe <x1> <y1> <x2> <y2> [ms] | pinch <cx> <cy> <startSpan> <endSpan> [ms] | gesture <json> | scroll up|down | key back|home|recents|notifications|quick|lock|enter]"
        fun root() = rootInActiveWindow ?: phoneFail("no screen to read right now (is the phone unlocked?)")
        return when (args.firstOrNull()) {
            null -> root().let {
                val (w, h) = realScreenSize()
                ScreenText.listing(it.packageName?.toString().orEmpty(), flatten(it, 900, fresh = true), w, h)
            }
            "size" -> realScreenSize().let { (w, h) -> ScreenText.size(w, h) }
            "app" -> root().packageName?.toString().orEmpty().let {
                PhoneReply(it, mapOf("package" to it, "label" to appLabel(this, it)))
            }
            "ids" -> {
                val rows = walk(root()).filter { it.isVisibleToUser && !it.viewIdResourceName.isNullOrBlank() }
                    .joinToString("\n") { node ->
                        val r = Rect(); node.getBoundsInScreen(r)
                        "${node.viewIdResourceName}\ttext=${node.text ?: ""}\tdesc=${node.contentDescription ?: ""}\t[$r]"
                    }
                PhoneReply.done(if (rows.isBlank()) "no visible view ids" else rows)
            }
            "tap" -> {
                val x = args.getOrNull(1)?.toFloatOrNull() ?: phoneFail(usage)
                val y = args.getOrNull(2)?.toFloatOrNull() ?: phoneFail(usage)
                // The screen counter at the tap: tapon tells "nothing changed" from it.
                val gen = ScreenCache.value
                ScreenCache.action()
                gesture(x, y, x, y, 60)
                PhoneReply.done("tapped", mapOf("gen" to gen))
            }
            "tap-id" -> { ScreenCache.action(); tapId(root(), args.getOrNull(1) ?: phoneFail(usage)) }
            "wait-id" -> waitFor(args.getOrNull(1) ?: phoneFail(usage), args.getOrNull(2), byId = true)
            "wait-text" -> waitFor(args.getOrNull(1) ?: phoneFail(usage), args.getOrNull(2), byId = false)
            "tap-text" -> { ScreenCache.action(); tapTextArgs(root(), args.drop(1), usage) }
            "type" -> {
                if (args.size < 2) phoneFail(usage)
                val field = findEditable(root()) ?: phoneFail("no text field is focused; tap one first (phone screen tap-text ...)")
                val value = Bundle().apply {
                    putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, args.drop(1).joinToString(" "))
                }
                if (!field.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, value)) phoneFail("the text field refused the text")
                PhoneReply.done("typed")
            }
            "swipe" -> {
                val v = args.drop(1).map { it.toFloatOrNull() ?: phoneFail(usage) }
                if (v.size !in 4..5) phoneFail(usage)
                ScreenCache.action()
                gesture(v[0], v[1], v[2], v[3], (v.getOrNull(4) ?: 300f).toLong())
                PhoneReply.done("swiped")
            }
            "pinch" -> {
                val v = args.drop(1).map { it.toFloatOrNull() ?: phoneFail(usage) }
                if (v.size !in 4..5) phoneFail(usage)
                pinch(v[0], v[1], v[2], v[3], (v.getOrNull(4) ?: 300f).toLong())
                PhoneReply.done("pinched")
            }
            "gesture" -> {
                if (args.size != 2) phoneFail(usage)
                gesturePaths(args[1])
                PhoneReply.done("gesture replayed")
            }
            "scroll" -> {
                val down = when (args.getOrNull(1)) { "down" -> true; "up" -> false; else -> phoneFail(usage) }
                val list = find(root()) { it.isScrollable && it.isVisibleToUser } ?: return PhoneReply.done(ScreenLabels.swipeScroll(this, down))
                val action = if (down) AccessibilityNodeInfo.ACTION_SCROLL_FORWARD else AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD
                ScreenCache.action()
                if (!list.performAction(action)) phoneFail("it can't scroll further that way")
                PhoneReply.done("scrolled")
            }
            "key" -> {
                if (args.getOrNull(1) == "enter") { ScreenCache.action(); pressEnter(); return PhoneReply.done("key sent") }
                val action = when (args.getOrNull(1)) {
                    "back" -> GLOBAL_ACTION_BACK
                    "home" -> GLOBAL_ACTION_HOME
                    "recents" -> GLOBAL_ACTION_RECENTS
                    "notifications" -> GLOBAL_ACTION_NOTIFICATIONS
                    "quick" -> GLOBAL_ACTION_QUICK_SETTINGS
                    "lock" -> if (android.os.Build.VERSION.SDK_INT >= 28) GLOBAL_ACTION_LOCK_SCREEN
                        else phoneFail("locking needs Android 9 or newer")
                    else -> phoneFail(usage)
                }
                ScreenCache.action()
                if (!performGlobalAction(action)) phoneFail("Android refused that key")
                PhoneReply.done("key sent")
            }
            else -> phoneFail(usage)
        }
    }

    /** The app in front and its nodes (`phone screen watch`); null when there is no screen to read. */
    fun watchNodes(fresh: Boolean): Pair<String, List<SnapNode>>? = try {
        rootInActiveWindow?.let { it.packageName?.toString().orEmpty() to flatten(it, 900, fresh) }
    } catch (_: Exception) { null }

    /**
     * The whole display in pixels, as taps and full-size screenshots use it
     * (status and navigation bars included; follows rotation).
     */
    fun screenSize(): Pair<Int, Int> = realScreenSize()

    /** The status bar's height in pixels (0: unknown). */
    fun statusBarHeight(): Int = barHeight("status_bar_height")

    /** The navigation bar's (or gesture handle's) height in pixels. */
    fun navigationBarHeight(): Int = barHeight("navigation_bar_height")

    private fun barHeight(name: String): Int = try {
        val id = resources.getIdentifier(name, "dimen", "android")
        if (id > 0) resources.getDimensionPixelSize(id) else 0
    } catch (_: Exception) { 0 }

    private fun realScreenSize(): Pair<Int, Int> {
        val display = (getSystemService(Context.DISPLAY_SERVICE) as android.hardware.display.DisplayManager)
            .getDisplay(android.view.Display.DEFAULT_DISPLAY)
            ?: return resources.displayMetrics.let { it.widthPixels to it.heightPixels }
        val metrics = android.util.DisplayMetrics()
        @Suppress("DEPRECATION") display.getRealMetrics(metrics)
        return metrics.widthPixels to metrics.heightPixels
    }

    private fun walk(root: AccessibilityNodeInfo, max: Int = 1500): List<AccessibilityNodeInfo> {
        val out = ArrayList<AccessibilityNodeInfo>()
        val queue = ArrayDeque<AccessibilityNodeInfo>()
        queue.add(root)
        while (queue.isNotEmpty() && out.size < max) {
            val node = queue.removeFirst()
            node.refresh()
            out += node
            for (i in 0 until node.childCount) node.getChild(i)?.let(queue::add)
        }
        return out
    }

    private fun find(root: AccessibilityNodeInfo, wanted: (AccessibilityNodeInfo) -> Boolean) = walk(root).firstOrNull(wanted)

    private fun findEditable(root: AccessibilityNodeInfo): AccessibilityNodeInfo? {
        val fields = walk(root).filter { it.isEditable && it.isVisibleToUser }
        // The focused one; or the only one there is.
        return fields.firstOrNull { it.isFocused } ?: fields.singleOrNull()
    }

    /** The text field being typed into, or the only one on screen. */
    internal fun focusedField(): AccessibilityNodeInfo? = rootInActiveWindow?.let { findEditable(it) }

    /** The text field that has the focus; null when none has. */
    internal fun focusedInput(): AccessibilityNodeInfo? = rootInActiveWindow?.let { root ->
        root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)?.takeIf { it.isEditable } ?: walk(root).firstOrNull { it.isEditable && it.isFocused && it.isVisibleToUser }
    }

    private fun keyboard(): AccessibilityNodeInfo? =
        windows.firstOrNull { it.type == android.view.accessibility.AccessibilityWindowInfo.TYPE_INPUT_METHOD }?.root

    /**
     * The keyboard, opened by a tap in [field] when it is closed (some apps, this launcher's
     * prompt too, say they took text they were given with the keyboard closed, and drop it).
     * Null: none came up.
     */
    internal fun openKeyboard(field: AccessibilityNodeInfo): AccessibilityNodeInfo? {
        keyboard()?.let { return it }
        val r = Rect(); field.getBoundsInScreen(r)
        gesture(r.exactCenterX(), r.exactCenterY(), r.exactCenterX(), r.exactCenterY(), 60)
        for (i in 0 until 12) { Thread.sleep(100); if (keyboard() != null) { Thread.sleep(300); break } }
        return keyboard()
    }

    /** Enter in the focused field: its own action (Search, Go, Send), else the keyboard's key. */
    internal fun pressEnter() {
        val field = focusedField()
        if (field != null && android.os.Build.VERSION.SDK_INT >= 30 &&
            field.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id)) return
        // Focused, but the keyboard is closed: a tap in the field opens it.
        val keyboard = keyboard() ?: field?.let { openKeyboard(it) }
        if (keyboard == null) phoneFail("no keyboard is open to press Enter on")
        val key = walk(keyboard, 600).firstOrNull { n -> n.isVisibleToUser &&
            (n.viewIdResourceName?.endsWith("key_pos_ime_action") == true || n.contentDescription?.toString()?.lowercase() in ENTER_KEYS) }
            ?: phoneFail("couldn't find the keyboard's Enter key")
        // The keyboard may still be sliding in: press where the key comes to rest.
        val r = Rect(); key.getBoundsInScreen(r)
        for (i in 0 until 12) {
            val was = Rect(r)
            Thread.sleep(120)
            if (!key.refresh()) break
            key.getBoundsInScreen(r)
            if (r == was) break
        }
        gesture(r.exactCenterX(), r.exactCenterY(), r.exactCenterX(), r.exactCenterY(), 60)
    }

    private fun tapText(root: AccessibilityNodeInfo, wanted: String): PhoneReply {
        val nodes = walk(root).filter { it.isVisibleToUser }
        val found = ScreenText.matches(wanted, nodes.map { it.text?.toString() to it.contentDescription?.toString() })
        if (found.isEmpty()) phoneFail("\"$wanted\" is not on the screen; see: phone screen")
        for (index in found) {
            val target = ScreenText.clickTarget(nodes[index], { it.parent }, { it.isClickable }) ?: continue
            if (target.performAction(AccessibilityNodeInfo.ACTION_CLICK)) return PhoneReply.done("tapped")
        }
        phoneFail("\"$wanted\" is on the screen but nothing there can be pressed; try: phone screen tap <x> <y>")
    }

    private fun tapTextArgs(root: AccessibilityNodeInfo, args: List<String>, usage: String): PhoneReply {
        var exact = false
        var force = false
        var index = 0
        val words = mutableListOf<String>()
        var i = 0
        while (i < args.size) when (args[i]) {
            "--exact" -> exact = true
            "--contains" -> exact = false
            "--force" -> force = true
            "--index" -> {
                index = args.getOrNull(++i)?.toIntOrNull() ?: phoneFail(usage)
                if (index < 0) phoneFail(usage)
                Unit
            }
            else -> words += args[i]
        }.also { i++ }
        val wanted = words.joinToString(" ").ifBlank { phoneFail(usage) }
        val nodes = walk(root).filter { it.isVisibleToUser }
        val matches = nodes.filter { n -> listOf(n.text, n.contentDescription).any { v -> v?.toString()?.let { if (exact) it == wanted else it.contains(wanted, ignoreCase = true) } == true } }
        val node = matches.getOrNull(index) ?: phoneFail("\"$wanted\" is not on the screen")
        val target = ScreenText.clickTarget(node, { it.parent }, { it.isClickable })
            // The app doesn't say it can be pressed (Snapchat's chats, Spotify's tabs): touched where it is.
            ?: return ScreenLabels.tapWords(this, wanted, Rect().also { node.getBoundsInScreen(it) }, force)
        if (!target.performAction(AccessibilityNodeInfo.ACTION_CLICK)) phoneFail("Android refused the tap")
        return PhoneReply.done("tapped")
    }

    private fun tapId(root: AccessibilityNodeInfo, id: String): PhoneReply {
        val node = walk(root).firstOrNull { it.isVisibleToUser && it.viewIdResourceName == id }
            ?: phoneFail("view id $id is not visible; see: phone screen ids")
        val target = ScreenText.clickTarget(node, { it.parent }, { it.isClickable }) ?: phoneFail("view id $id is not pressable")
        if (!target.performAction(AccessibilityNodeInfo.ACTION_CLICK)) phoneFail("Android refused the tap")
        return PhoneReply.done("tapped")
    }

    private fun waitFor(wanted: String, seconds: String?, byId: Boolean): PhoneReply {
        val timeoutMs = ((seconds?.toDoubleOrNull() ?: 10.0) * 1000).toLong().coerceIn(100, 120_000)
        val end = SystemClock.elapsedRealtime() + timeoutMs
        do {
            val node = rootInActiveWindow?.let { root -> walk(root).firstOrNull { n ->
                n.isVisibleToUser && if (byId) n.viewIdResourceName == wanted else
                    listOf(n.text, n.contentDescription).any { it?.toString()?.contains(wanted, ignoreCase = true) == true }
            } }
            if (node != null) {
                val r = Rect(); node.getBoundsInScreen(r)
                return PhoneReply.done("visible $wanted [$r]")
            }
            Thread.sleep(100)
        } while (SystemClock.elapsedRealtime() < end)
        phoneFail("timed out waiting for ${if (byId) "view id" else "text"} $wanted")
    }

    internal fun gesture(x1: Float, y1: Float, x2: Float, y2: Float, ms: Long) {
        if (listOf(x1, y1, x2, y2).any { it < 0 }) phoneFail("screen positions can't be negative")
        val duration = ms.coerceIn(1, 10_000)
        val path = Path().apply { moveTo(x1, y1); lineTo(x2, y2) }
        val stroke = GestureDescription.Builder().addStroke(GestureDescription.StrokeDescription(path, 0, duration)).build()
        val done = CountDownLatch(1)
        var completed = false
        val callback = object : GestureResultCallback() {
            override fun onCompleted(gestureDescription: GestureDescription?) { completed = true; done.countDown() }
            override fun onCancelled(gestureDescription: GestureDescription?) { done.countDown() }
        }
        if (!dispatchGesture(stroke, callback, null)) {
            phoneFail("Android refused the gesture; switch the launcher's accessibility service off and on again")
        }
        done.await(duration + 3000, TimeUnit.MILLISECONDS)
        if (!completed) phoneFail("the gesture was interrupted; try again")
    }

    private fun pinch(cx: Float, cy: Float, startSpan: Float, endSpan: Float, ms: Long) {
        if (listOf(cx, cy, startSpan, endSpan).any { it < 0 }) phoneFail("screen positions and spans can't be negative")
        val duration = ms.coerceIn(1, 10_000)
        val a = Path().apply { moveTo(cx - startSpan / 2f, cy); lineTo(cx - endSpan / 2f, cy) }
        val b = Path().apply { moveTo(cx + startSpan / 2f, cy); lineTo(cx + endSpan / 2f, cy) }
        val gesture = GestureDescription.Builder()
            .addStroke(GestureDescription.StrokeDescription(a, 0, duration))
            .addStroke(GestureDescription.StrokeDescription(b, 0, duration)).build()
        val done = CountDownLatch(1); var completed = false
        val callback = object : GestureResultCallback() {
            override fun onCompleted(gestureDescription: GestureDescription?) { completed = true; done.countDown() }
            override fun onCancelled(gestureDescription: GestureDescription?) { done.countDown() }
        }
        if (!dispatchGesture(gesture, callback, null)) phoneFail("Android refused the gesture; switch the launcher's accessibility service off and on again")
        done.await(duration + 3000, TimeUnit.MILLISECONDS)
        if (!completed) phoneFail("the gesture was interrupted; try again")
    }

    /** Replays sampled multi-touch paths. JSON is {"pointers":[[{x,y,tMs}]]}
     * (the bare array form is accepted too). Android accepts gestures up to 60s;
     * recordings are capped well below that, so a single dispatch keeps pointers
     * synchronized exactly rather than approximating them as a pinch. */
    private fun gesturePaths(json: String) {
        val root = try { JSONObject(json) } catch (_: Throwable) { null }
        val paths = root?.optJSONArray("pointers") ?: try { JSONArray(json) } catch (_: Throwable) { phoneFail("gesture JSON must contain pointers") }
        if (paths.length() !in 1..10) phoneFail("gesture needs 1 to 10 pointer paths")
        val parsed = ArrayList<List<Triple<Float, Float, Long>>>()
        var duration = 1L
        for (i in 0 until paths.length()) {
            val points = paths.optJSONArray(i) ?: phoneFail("gesture pointer $i is not an array")
            if (points.length() !in 2..60) phoneFail("gesture pointer $i needs 2 to 60 points")
            val path = ArrayList<Triple<Float, Float, Long>>()
            var previous = -1L
            for (j in 0 until points.length()) {
                val p = points.optJSONObject(j) ?: phoneFail("gesture point is not an object")
                val x = p.optDouble("x", -1.0).toFloat(); val y = p.optDouble("y", -1.0).toFloat()
                val t = p.optLong("tMs", -1)
                if (x < 0 || y < 0 || t < previous) phoneFail("gesture points need non-negative x, y and ordered tMs")
                previous = t; duration = maxOf(duration, t); path += Triple(x, y, t)
            }
            parsed += path
        }
        // GestureDescription caps one dispatch at 60 seconds. Preserve a long
        // stroke by continuing every pointer into the next dispatch instead of
        // turning it into independent taps.
        fun at(points: List<Triple<Float, Float, Long>>, t: Long): Pair<Float, Float> {
            val next = points.firstOrNull { it.third >= t } ?: points.last()
            val previous = points.lastOrNull { it.third <= t } ?: points.first()
            if (next.third == previous.third) return previous.first to previous.second
            val f = (t - previous.third).toFloat() / (next.third - previous.third).toFloat()
            return (previous.first + (next.first - previous.first) * f) to (previous.second + (next.second - previous.second) * f)
        }
        var offset = 0L
        var previousStrokes: List<GestureDescription.StrokeDescription>? = null
        while (offset < duration) {
            val end = minOf(duration, offset + 60_000L)
            val continues = end < duration
            val builder = GestureDescription.Builder()
            val nextStrokes = ArrayList<GestureDescription.StrokeDescription>()
            for ((index, points) in parsed.withIndex()) {
                val path = Path().apply {
                    val begin = at(points, offset); moveTo(begin.first, begin.second)
                    for (p in points) if (p.third > offset && p.third < end) lineTo(p.first, p.second)
                    val finish = at(points, end); lineTo(finish.first, finish.second)
                }
                val stroke = previousStrokes?.get(index)?.continueStroke(path, 0, (end - offset).coerceAtLeast(1), continues)
                    ?: GestureDescription.StrokeDescription(path, 0, (end - offset).coerceAtLeast(1), continues)
                builder.addStroke(stroke); nextStrokes += stroke
            }
            val done = CountDownLatch(1); var completed = false
            val callback = object : GestureResultCallback() {
                override fun onCompleted(g: GestureDescription?) { completed = true; done.countDown() }
                override fun onCancelled(g: GestureDescription?) { done.countDown() }
            }
            if (!dispatchGesture(builder.build(), callback, null)) phoneFail("Android refused the gesture; switch the launcher's accessibility service off and on again")
            done.await((end - offset) + 3000, TimeUnit.MILLISECONDS)
            if (!completed) phoneFail("the gesture was interrupted; try again")
            previousStrokes = nextStrokes
            offset = end
        }
    }

    private val lastLookMs = HashMap<String, Long>()
    private val lastSampleMs = HashMap<String, Long>()
    private var lastSaveMs = 0L

    /** The last screen read, for the "Block/Allow this screen" tiles. */
    @Volatile private var lastScreen: Triple<String, Long, Set<String>>? = null

    private fun reelsBlocked(pkg: String) = when (pkg) {
        SnapchatRules.SNAPCHAT_PACKAGE -> LauncherPrefs.isSnapchatBlocked(this)
        INSTAGRAM_PACKAGE -> LauncherPrefs.isInstagramBlocked(this)
        // TikTok, YouTube, Facebook: what the user taught, unless switched off.
        else -> pkg in TEACHABLE_APPS && LauncherPrefs.isAppReelsBlocked(this, appName(pkg).lowercase())
    }

    /** An ordinary screen: remembered (now and then) as something not to block. */
    private fun sampleOrdinary(learned: LearnedScreens, pkg: String, screen: Set<String>, now: Long) {
        if (now - (lastSampleMs[pkg] ?: 0L) < 1500) return
        lastSampleMs[pkg] = now
        learned.sample(pkg, screen)
        if (now - lastSaveMs > 30_000) {
            lastSaveMs = now
            learned.saveIfDirty()
        }
    }

    /**
     * "Block this screen" / "Allow this screen" from the Quick Settings tiles:
     * uses the app screen seen just before the shade was pulled down.
     */
    fun teachFromLastScreen(block: Boolean): String {
        // The app actually under the pulled-down panel: never a screen from
        // an app left a minute ago.
        val under = appUnderShade()
        val last = lastScreen
        val screen: Set<String>
        val pkg: String
        when {
            under != null && under.first !in TEACHABLE_APPS ->
                return "This works in ${TEACHABLE_APPS.values.distinct().joinToString(", ")}. Open one of them on the screen first."
            under != null -> {
                pkg = under.first
                screen = under.second
            }
            last != null && SystemClock.elapsedRealtime() - last.second <= 60_000 -> {
                pkg = last.first
                screen = last.third
            }
            else -> return "Open ${TEACHABLE_APPS.values.distinct().joinToString(", ")} on the screen first, then use the tile."
        }
        if (screen.isEmpty()) return "Couldn't read that screen; try again."
        val app = appName(pkg)
        val learned = learnedScreens(this)
        val message = when (val r = if (block) learned.teach(pkg, screen) else learned.allow(pkg, screen)) {
            is LearnedScreens.Result.Learned ->
                if (r.newRule) "$app: blocking screens like this from now on. If it blocks too much, tap Allow this screen." else "$app: rule widened to this screen too."
            LearnedScreens.Result.CannotTell ->
                "$app: this screen looks like ordinary ones; use the app a little, then try again on the reel."
            is LearnedScreens.Result.NeedMoreUse ->
                "$app: use the app normally for a minute first (feed, chats, profile), so it knows what NOT to block; then teach again."
            is LearnedScreens.Result.Allowed ->
                "$app: this screen won't be blocked." + if (r.removedRules > 0) " (${r.removedRules} rule removed)" else ""
        }
        if (android.os.Build.VERSION.SDK_INT >= 31) performGlobalAction(GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE)
        return message
    }

    /**
     * The topmost app window and its screen, read straight from Android's
     * window list (the shade covers it, so it isn't the active window).
     */
    private fun appUnderShade(): Pair<String, Set<String>>? = try {
        val window = windows.firstOrNull { it.type == android.view.accessibility.AccessibilityWindowInfo.TYPE_APPLICATION }
        val root = window?.root
        val pkg = root?.packageName?.toString()
        if (root == null || pkg == null) null else {
            val metrics = resources.displayMetrics
            pkg to ScreenLearner.features(flatten(root), metrics.widthPixels, metrics.heightPixels)
        }
    } catch (_: Throwable) {
        null
    }

    /** The screen as a flat node list (bounded), for SnapchatDetector. */
    private fun flatten(root: AccessibilityNodeInfo, max: Int = 900, fresh: Boolean = false): List<SnapNode> {
        val out = ArrayList<SnapNode>()
        val queue = ArrayDeque<AccessibilityNodeInfo>()
        queue.add(root)
        val rect = Rect()
        while (queue.isNotEmpty() && out.size < max) {
            val node = queue.removeFirst()
            // Web pages can leave cached nodes behind; `phone screen` asks again.
            if (fresh) node.refresh()
            node.getBoundsInScreen(rect)
            out += SnapNode(
                node.viewIdResourceName?.substringAfter(":id/"),
                node.text?.toString(),
                node.contentDescription?.toString(),
                node.isVisibleToUser,
                rect.left, rect.top, rect.right, rect.bottom,
                node.isClickable, node.isEditable,
            )
            for (i in 0 until node.childCount) node.getChild(i)?.let { queue.add(it) }
        }
        return out
    }

    private var lastRecordMs = 0L
    private var lastRecordedShape = 0

    /**
     * Recording mode (`reels snapchat record`): writes what each distinct
     * Snapchat screen contains (view ids, texts, selected state, bounds) to a
     * text file, so the Spotlight selectors can be matched to Snapchat's
     * current layout. At most one capture a second, skipping repeats.
     */
    private fun maybeRecordScreen(pkg: String) {
        val until = LauncherPrefs.snapchatRecordUntil(this)
        if (System.currentTimeMillis() > until) return
        val now = SystemClock.elapsedRealtime()
        if (now - lastRecordMs < 1000) return
        val path = LauncherPrefs.snapchatRecordFile(this) ?: return
        val root = rootInActiveWindow ?: return
        try {
            val dump = describeTree(root)
            val shape = dump.lines().map { it.substringBefore(" [") }.hashCode()
            if (shape == lastRecordedShape) return
            lastRecordedShape = shape
            lastRecordMs = now
            val metrics = resources.displayMetrics
            val state = if (pkg == rules.packageName) {
                val verdict = SnapchatDetector.classify(flatten(root), rules, metrics.widthPixels, metrics.heightPixels)
                " (blocking ${if (LauncherPrefs.isSnapchatBlocked(this)) "on" else "OFF"}, sees: $verdict)"
            } else ""
            File(path).appendText(
                "\n===== screen at ${java.text.SimpleDateFormat("HH:mm:ss", java.util.Locale.US).format(java.util.Date())}$state =====\n$dump",
            )
        } catch (_: Throwable) {
        }
    }

    override fun onInterrupt() {
        // No-op: service emits no spoken or haptic feedback.
    }

    override fun onUnbind(intent: Intent?): Boolean {
        TaskRecorder.onServiceStopped()
        askOverlay?.closeForService()
        isConnected = false
        instance = null
        foregroundPackage = null
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        TaskRecorder.onServiceStopped()
        askOverlay?.closeForService()
        isConnected = false
        instance = null
        foregroundPackage = null
        super.onDestroy()
    }

    private fun isSpotlightScreen(root: AccessibilityNodeInfo, currentRules: SnapchatRules): Boolean {
        // 1. Check Spotlight-only container view IDs.
        for (viewId in currentRules.screenViewIds) {
            val matches = root.findAccessibilityNodeInfosByViewId(viewId)
            if (!matches.isNullOrEmpty() && matches.any { it.isVisibleToUser }) {
                return true
            }
        }

        // 2. Check selected Spotlight tab by view ID.
        for (tabId in currentRules.selectedTabViewIds) {
            val matches = root.findAccessibilityNodeInfosByViewId(tabId)
            if (!matches.isNullOrEmpty() && matches.any { isNodeOrRelativesSelected(it) }) {
                return true
            }
        }

        // 3. Walk visible tree (bounded) for selected Spotlight tab label or top screen header.
        val screenHeight = resources.displayMetrics.heightPixels.coerceAtLeast(1)
        val headerMaxTop = screenHeight / 4
        val selectedLabelsLower = currentRules.selectedTabLabels.map { it.lowercase() }.toSet()
        val headerTextsLower = currentRules.screenHeaderTexts.map { it.lowercase() }.toSet()

        val queue = ArrayDeque<AccessibilityNodeInfo>()
        queue.add(root)
        var visited = 0
        val rect = Rect()

        while (queue.isNotEmpty() && visited < MAX_VISITED_NODES) {
            val node = queue.removeFirst()
            visited++

            val className = node.className?.toString().orEmpty()
            val isEditable = node.isEditable || className.contains("EditText", ignoreCase = true)

            if (!isEditable && node.isVisibleToUser) {
                val text = node.text?.toString()?.trim()?.lowercase()
                val desc = node.contentDescription?.toString()?.trim()?.lowercase()

                if ((text != null && selectedLabelsLower.contains(text)) ||
                    (desc != null && selectedLabelsLower.contains(desc))
                ) {
                    if (isNodeOrRelativesSelected(node)) {
                        return true
                    }
                }

                if (text != null && headerTextsLower.contains(text)) {
                    node.getBoundsInScreen(rect)
                    if (rect.top in 0..headerMaxTop && !node.isClickable) {
                        return true
                    }
                }
            }

            val childCount = node.childCount
            for (i in 0 until childCount) {
                node.getChild(i)?.let { queue.add(it) }
            }
        }

        return false
    }

    private fun isNodeOrRelativesSelected(node: AccessibilityNodeInfo): Boolean {
        if (node.isSelected) return true
        val parent = node.parent
        if (parent != null && parent.isSelected) return true
        val grandParent = parent?.parent
        if (grandParent != null && grandParent.isSelected) return true
        for (i in 0 until node.childCount) {
            val child = node.getChild(i)
            if (child != null && child.isSelected) return true
        }
        return false
    }

    private fun navigateToChatTab(root: AccessibilityNodeInfo, currentRules: SnapchatRules): Boolean {
        // 1. Prefer Chat tab view IDs.
        for (viewId in currentRules.chatTabViewIds) {
            val matches = root.findAccessibilityNodeInfosByViewId(viewId)
            if (!matches.isNullOrEmpty()) {
                for (match in matches) {
                    if (clickNodeOrAncestor(match)) return true
                }
            }
        }

        // 2. Fallback to Chat tab labels in the bottom navigation area.
        val screenHeight = resources.displayMetrics.heightPixels.coerceAtLeast(1)
        val navMinTop = (screenHeight * 3) / 4
        val chatLabelsLower = currentRules.chatTabLabels.map { it.lowercase() }.toSet()
        val queue = ArrayDeque<AccessibilityNodeInfo>()
        queue.add(root)
        var visited = 0
        val rect = Rect()

        while (queue.isNotEmpty() && visited < MAX_VISITED_NODES) {
            val node = queue.removeFirst()
            visited++

            val className = node.className?.toString().orEmpty()
            val isEditable = node.isEditable || className.contains("EditText", ignoreCase = true)
            if (!isEditable && node.isVisibleToUser) {
                val text = node.text?.toString()?.trim()?.lowercase()
                val desc = node.contentDescription?.toString()?.trim()?.lowercase()
                if ((text != null && chatLabelsLower.contains(text)) ||
                    (desc != null && chatLabelsLower.contains(desc))
                ) {
                    node.getBoundsInScreen(rect)
                    if (rect.top >= navMinTop && clickNodeOrAncestor(node)) {
                        return true
                    }
                }
            }

            for (i in 0 until node.childCount) {
                node.getChild(i)?.let { queue.add(it) }
            }
        }

        return false
    }

    private fun clickNodeOrAncestor(node: AccessibilityNodeInfo): Boolean {
        var current: AccessibilityNodeInfo? = node
        var hops = 0
        while (current != null && hops < 5) {
            if (current.isClickable && current.performAction(AccessibilityNodeInfo.ACTION_CLICK)) {
                return true
            }
            current = current.parent
            hops++
        }
        return false
    }

    companion object {
        private val ENTER_KEYS = setOf("enter", "go", "search", "send", "done", "next", "return")
        const val INSTAGRAM_PACKAGE = "com.instagram.android"

        /** Apps reels blocking, teach mode and recording work in. */
        val TEACHABLE_APPS = linkedMapOf(
            SnapchatRules.SNAPCHAT_PACKAGE to "Snapchat",
            "com.instagram.android" to "Instagram",
            "com.zhiliaoapp.musically" to "TikTok",
            "com.ss.android.ugc.trill" to "TikTok",
            "com.google.android.youtube" to "YouTube",
            "com.facebook.katana" to "Facebook",
        )

        fun appName(pkg: String) = TEACHABLE_APPS[pkg] ?: pkg
        private const val LOOK_EVERY_MS = 400L

        @Volatile private var learned: LearnedScreens? = null

        /** Teach mode's rules (one file, shared by the service, tiles and launcher). */
        fun learnedScreens(context: Context): LearnedScreens =
            learned ?: synchronized(this) {
                learned ?: LearnedScreens(File(context.applicationContext.filesDir, "screen-rules.json")).also { learned = it }
            }

        /** One line per node: indent, class, id, text, description, flags, bounds. */
        fun describeTree(root: AccessibilityNodeInfo, maxNodes: Int = 900): String {
            val out = StringBuilder()
            val rect = Rect()
            var count = 0
            fun visit(node: AccessibilityNodeInfo, depth: Int) {
                if (count++ >= maxNodes) return
                node.getBoundsInScreen(rect)
                val flags = buildList {
                    if (node.isSelected) add("SELECTED")
                    if (node.isClickable) add("click")
                    if (!node.isVisibleToUser) add("hidden")
                    if (node.isScrollable) add("scroll")
                }.joinToString(",")
                out.append("  ".repeat(depth.coerceAtMost(30)))
                    .append(node.className?.toString()?.substringAfterLast('.') ?: "?")
                node.viewIdResourceName?.let { out.append(" id=").append(it.substringAfter(":id/")) }
                node.text?.takeIf { it.isNotBlank() }?.let { out.append(" text=\"").append(it.toString().take(60).replace('\n', ' ')).append('"') }
                node.contentDescription?.takeIf { it.isNotBlank() }?.let { out.append(" desc=\"").append(it.toString().take(60).replace('\n', ' ')).append('"') }
                if (flags.isNotEmpty()) out.append(" {").append(flags).append('}')
                out.append(" [").append(rect.left).append(',').append(rect.top).append(' ')
                    .append(rect.right).append(',').append(rect.bottom).append("]\n")
                for (i in 0 until node.childCount) node.getChild(i)?.let { visit(it, depth + 1) }
            }
            visit(root, 0)
            return out.toString()
        }

        private const val MAX_VISITED_NODES = 250
        private const val BUNDLED_ASSET_REL_PATH = "assets/rules/snapchat_rules.json"
        private const val FLUTTER_ASSET_PATH = "flutter_assets/$BUNDLED_ASSET_REL_PATH"

        @Volatile
        var isConnected: Boolean = false
            private set

        /** The running service, for global actions (opening the notification shade). */
        @Volatile
        var instance: SnapchatAccessibilityService? = null
            private set

        /** Last app brought to the front as reported by Accessibility. */
        @Volatile
        var foregroundPackage: String? = null
            private set

        @Volatile
        var rules: SnapchatRules = SnapchatRules()
            private set

        fun reloadRules(context: Context, overridePath: String? = null) {
            LauncherPrefs.setSnapchatRulesOverride(context, overridePath)
            val loadedJson = readOverrideJson(overridePath)
                ?: readBundledAssetJson(context)
            rules = if (loadedJson != null) {
                try {
                    SnapchatRules.fromJson(loadedJson)
                } catch (_: Throwable) {
                    SnapchatRules()
                }
            } else {
                SnapchatRules()
            }
        }

        private fun readOverrideJson(overridePath: String?): String? {
            val candidates = buildList {
                if (!overridePath.isNullOrBlank()) add(File(overridePath))
                val defaultOverride = File(
                    Environment.getExternalStorageDirectory(),
                    ".terminal-launcher/snapchat_rules.json",
                )
                add(defaultOverride)
            }
            for (file in candidates) {
                try {
                    if (file.exists() && file.isFile && file.canRead()) {
                        return file.readText(Charsets.UTF_8)
                    }
                } catch (_: Throwable) {
                    // Ignore unreadable override and fall back.
                }
            }
            return null
        }

        private fun readBundledAssetJson(context: Context): String? {
            val assetPaths = buildList {
                add(FLUTTER_ASSET_PATH)
                try {
                    val lookup = FlutterInjector.instance()
                        .flutterLoader()
                        .getLookupKeyForAsset(BUNDLED_ASSET_REL_PATH)
                    if (lookup != FLUTTER_ASSET_PATH) add(lookup)
                } catch (_: Throwable) {
                    // FlutterInjector may not be initialized if service starts before MainActivity.
                }
            }
            for (assetPath in assetPaths) {
                try {
                    return context.assets.open(assetPath).bufferedReader(Charsets.UTF_8).use { it.readText() }
                } catch (_: Throwable) {
                    // Try next candidate.
                }
            }
            return null
        }

        fun isAccessibilityEnabled(context: Context): Boolean {
            val expectedComponent = ComponentName(context, SnapchatAccessibilityService::class.java)
            val am = context.getSystemService(Context.ACCESSIBILITY_SERVICE) as? AccessibilityManager
            val enabledList = am?.getEnabledAccessibilityServiceList(AccessibilityServiceInfo.FEEDBACK_ALL_MASK)
            if (enabledList != null) {
                val found = enabledList.any { info ->
                    val si = info.resolveInfo?.serviceInfo
                    si != null && si.packageName == expectedComponent.packageName && si.name == expectedComponent.className
                }
                if (found) return true
            }

            val flatEnabled = Settings.Secure.getString(
                context.contentResolver,
                Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES,
            ).orEmpty()
            if (flatEnabled.isEmpty()) return false
            val fullName = expectedComponent.flattenToString()
            val shortName = expectedComponent.flattenToShortString()
            return flatEnabled.split(':').any { entry ->
                entry.equals(fullName, ignoreCase = true) || entry.equals(shortName, ignoreCase = true)
            }
        }

        fun isServiceRunning(context: Context): Boolean =
            isConnected && isAccessibilityEnabled(context)
    }
}
