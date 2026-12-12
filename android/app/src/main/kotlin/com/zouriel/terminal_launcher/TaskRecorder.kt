package com.zouriel.terminal_launcher

import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.graphics.Rect
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Build
import android.os.Looper
import android.os.Parcel
import android.os.SystemClock
import android.provider.Settings
import android.text.InputType
import android.text.TextUtils
import android.view.Gravity
import android.view.MotionEvent
import android.view.Display
import android.view.InputDevice
import android.view.View
import android.view.ViewConfiguration
import android.view.WindowManager
import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.AccessibilityServiceInfo
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.LinearLayout
import android.widget.TextView
import com.zouriel.asl.phone.android.appLabel
import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.abs
import kotlin.math.hypot

const val PASSWORD_PLACEHOLDER = "<password: ask the user>"

data class RecordedBounds(val left: Int, val top: Int, val right: Int, val bottom: Int) {
    fun toList(): List<Int> = listOf(left, top, right, bottom)
}

data class RecordedAction(
    val type: String,
    val atMs: Long,
    val pkg: String = "",
    val appLabel: String = "",
    val title: String = "",
    val texts: List<String> = emptyList(),
    val text: String = "",
    val desc: String = "",
    val viewId: String = "",
    val hint: String = "",
    val isPassword: Boolean = false,
    val bounds: RecordedBounds? = null,
    val direction: String = "",
    val key: String = "",
    val waitMs: Long = 0L,
    val x: Float? = null,
    val y: Float? = null,
    val x2: Float? = null,
    val y2: Float? = null,
    val startSpan: Float? = null,
    val endSpan: Float? = null,
    /** Per-pointer sampled motion, relative to gesture start. */
    val paths: List<List<TouchSample>> = emptyList(),
    val shot: String = "",
    val touchObserved: Boolean? = null,
) {
    fun toMap(): Map<String, Any?> = buildMap {
        put("type", type)
        put("atMs", atMs)
        if (pkg.isNotEmpty()) put("package", pkg)
        if (appLabel.isNotEmpty()) put("appLabel", appLabel)
        if (title.isNotEmpty()) put("title", title)
        if (texts.isNotEmpty()) put("texts", texts)
        if (isPassword) {
            put("text", PASSWORD_PLACEHOLDER)
            put("isPassword", true)
        } else if (text.isNotEmpty()) {
            put("text", text)
        }
        if (desc.isNotEmpty()) put("desc", desc)
        if (viewId.isNotEmpty()) put("viewId", viewId)
        if (hint.isNotEmpty()) put("hint", hint)
        if (bounds != null) put("bounds", bounds.toList())
        if (direction.isNotEmpty()) put("direction", direction)
        if (key.isNotEmpty()) put("key", key)
        if (waitMs > 0L) put("waitMs", waitMs)
        if (x != null) put("x", x)
        if (y != null) put("y", y)
        if (x2 != null) put("x2", x2)
        if (y2 != null) put("y2", y2)
        if (startSpan != null) put("startSpan", startSpan)
        if (endSpan != null) put("endSpan", endSpan)
        if (paths.isNotEmpty()) put("paths", paths.map { path -> path.map { it.toMap() } })
        if (shot.isNotEmpty()) put("shot", shot)
        if (touchObserved != null) put("touchObserved", touchObserved)
    }

    fun toJson(): JSONObject = JSONObject().apply {
        put("type", type)
        put("atMs", atMs)
        if (pkg.isNotEmpty()) put("package", pkg)
        if (appLabel.isNotEmpty()) put("appLabel", appLabel)
        if (title.isNotEmpty()) put("title", title)
        if (texts.isNotEmpty()) put("texts", JSONArray(texts))
        if (isPassword) {
            put("text", PASSWORD_PLACEHOLDER)
            put("isPassword", true)
        } else if (text.isNotEmpty()) {
            put("text", text)
        }
        if (desc.isNotEmpty()) put("desc", desc)
        if (viewId.isNotEmpty()) put("viewId", viewId)
        if (hint.isNotEmpty()) put("hint", hint)
        if (bounds != null) put("bounds", JSONArray(bounds.toList()))
        if (direction.isNotEmpty()) put("direction", direction)
        if (key.isNotEmpty()) put("key", key)
        if (waitMs > 0L) put("waitMs", waitMs)
        if (x != null) put("x", x)
        if (y != null) put("y", y)
        if (x2 != null) put("x2", x2)
        if (y2 != null) put("y2", y2)
        if (startSpan != null) put("startSpan", startSpan)
        if (endSpan != null) put("endSpan", endSpan)
        if (paths.isNotEmpty()) put("paths", JSONArray(paths.map { path -> JSONArray(path.map { it.toJson() }) }))
        if (shot.isNotEmpty()) put("shot", shot)
        if (touchObserved != null) put("touchObserved", touchObserved)
    }
}

/** Android-free gesture recognizer; MotionEvents are adapted at the service boundary. */
data class TouchPoint(val x: Float, val y: Float, val id: Int = 0)
data class TouchSample(val x: Float, val y: Float, val tMs: Long) {
    fun toMap() = mapOf("x" to x, "y" to y, "tMs" to tMs)
    fun toJson() = JSONObject().put("x", x).put("y", y).put("tMs", tMs)
}
data class CapturedTouch(val type: String, val atMs: Long, val durationMs: Long, val x: Float, val y: Float, val x2: Float? = null, val y2: Float? = null, val startSpan: Float? = null, val endSpan: Float? = null, val paths: List<List<TouchSample>> = emptyList())
class TaskTouchTracker {
    private var downAt = 0L
    private var start = emptyList<TouchPoint>()
    private var latest = emptyList<TouchPoint>()
    private var maxPointers = 0
    private val samples = LinkedHashMap<Int, MutableList<TouchSample>>()
    private var lastSampleAt = 0L
    fun reset() { downAt = 0L; start = emptyList(); latest = emptyList(); maxPointers = 0; samples.clear(); lastSampleAt = 0L }
    private fun sample(atMs: Long, points: List<TouchPoint>, force: Boolean = false) {
        if (!force && atMs - lastSampleAt < 20L) return
        lastSampleAt = atMs
        for (p in points) {
            val path = samples.getOrPut(p.id) { ArrayList() }
            if (path.size < 60) path += TouchSample(p.x, p.y, (atMs - downAt).coerceAtLeast(0))
        }
    }
    fun on(action: Int, atMs: Long, points: List<TouchPoint>): CapturedTouch? {
        if (action == MotionEvent.ACTION_DOWN) { downAt = atMs; start = points; latest = points; maxPointers = points.size; sample(atMs, points, true); return null }
        if (downAt == 0L) return null
        // The first finger starts the gesture; freeze the two-finger baseline
        // when the second finger lands.
        if (action == MotionEvent.ACTION_POINTER_DOWN && start.size < 2 && points.size >= 2) start = points
        if (points.isNotEmpty()) latest = points
        maxPointers = maxOf(maxPointers, points.size)
        sample(atMs, points, action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL)
        if (action != MotionEvent.ACTION_UP && action != MotionEvent.ACTION_CANCEL) return null
        val duration = (atMs - downAt).coerceAtLeast(1)
        val first = start.firstOrNull() ?: run { reset(); return null }
        val last = latest.firstOrNull() ?: first
        val result = if (maxPointers >= 2 && start.size >= 2 && latest.size >= 2) {
            val scx = (start[0].x + start[1].x) / 2f; val scy = (start[0].y + start[1].y) / 2f
            val ecx = (latest[0].x + latest[1].x) / 2f; val ecy = (latest[0].y + latest[1].y) / 2f
            val a = hypot(start[0].x - start[1].x, start[0].y - start[1].y)
            val b = hypot(latest[0].x - latest[1].x, latest[0].y - latest[1].y)
            if (abs(b - a) >= 20f) CapturedTouch("touch_pinch", atMs, duration, (scx + ecx) / 2f, (scy + ecy) / 2f, startSpan = a, endSpan = b) else null
        } else {
            val distance = hypot(last.x - first.x, last.y - first.y)
            when { distance <= 24f && duration >= 500L -> CapturedTouch("touch_long", atMs, duration, first.x, first.y)
                distance <= 24f -> CapturedTouch("touch_tap", atMs, duration, first.x, first.y)
                else -> CapturedTouch("touch_swipe", atMs, duration, first.x, first.y, last.x, last.y) }
        }
        val withPaths = result?.copy(paths = samples.values.filter { it.isNotEmpty() }.map { it.toList() })
        reset(); return withPaths
    }
}

/**
 * Pure, Android-free state machine that coalesces typing per field, coalesces
 * bursts of scroll events, redacts passwords unconditionally, deduplicates
 * repeated screen snapshots, and turns SystemUI navigation taps into key events.
 */
class TaskRecorderSession(
    val slug: String,
    val taskName: String,
    private val ownPackage: String = "com.zouriel.terminal_launcher",
    private val startedAtMs: Long = 0L,
) {
    private fun accepting(rawAtMs: Long): Boolean = rawAtMs >= startedAtMs
    private data class PendingType(
        val fieldKey: String,
        var atMs: Long,
        val pkg: String,
        var viewId: String,
        var hint: String,
        var desc: String,
        var isPassword: Boolean,
        var value: String,
        var bounds: RecordedBounds?,
    )

    private data class PendingScroll(
        val scrollKey: String,
        var atMs: Long,
        val pkg: String,
        val viewId: String,
        var direction: String,
    )

    private val actions = ArrayList<RecordedAction>()
    private var currentPackage: String = ""
    private var visitedExternalApp = false
    private var lastScreenSignature: String = ""
    private var pendingType: PendingType? = null
    private var pendingScroll: PendingScroll? = null
    private var lastRealSwipeRawMs = Long.MIN_VALUE

    private fun relMs(rawMs: Long): Long = (rawMs - startedAtMs).coerceAtLeast(1L)

    @Synchronized
    fun onWindowChanged(
        rawAtMs: Long,
        pkg: String,
        appLabel: String,
        title: String,
        visibleTexts: List<String>,
        imePackage: String? = null,
    ) {
        if (!accepting(rawAtMs)) return
        if (pkg.isBlank()) return
        if (!imePackage.isNullOrBlank() && pkg == imePackage) return
        if (pkg == "com.android.systemui") return

        val at = relMs(rawAtMs)
        if (pkg == ownPackage) {
            // Initial launcher frame right as recording starts is ignored;
            // returning to the launcher after using another app is a Home action.
            if (visitedExternalApp && currentPackage != ownPackage) {
                flushPending()
                currentPackage = ownPackage
                actions += RecordedAction(type = "key", atMs = at, key = "home")
            }
            return
        }

        if (pkg != currentPackage) {
            flushPending()
            currentPackage = pkg
            visitedExternalApp = true
            lastScreenSignature = ""
            actions += RecordedAction(
                type = "app",
                atMs = at,
                pkg = pkg,
                appLabel = appLabel.ifBlank { pkg },
            )
        }

        recordScreenSnapshot(at, pkg, title, visibleTexts)
    }

    @Synchronized
    fun onScreenContentChanged(
        rawAtMs: Long,
        pkg: String,
        title: String,
        visibleTexts: List<String>,
        imePackage: String? = null,
    ) {
        if (!accepting(rawAtMs)) return
        if (pkg.isBlank() || pkg == ownPackage || pkg == "com.android.systemui") return
        if (!imePackage.isNullOrBlank() && pkg == imePackage) return
        // Don't interrupt active typing with screen-content chatter.
        if (pendingType != null) return
        recordScreenSnapshot(relMs(rawAtMs), pkg, title, visibleTexts)
    }

    private fun recordScreenSnapshot(at: Long, pkg: String, title: String, visibleTexts: List<String>) {
        val cleaned = visibleTexts.map { it.trim() }.filter { it.isNotEmpty() }.distinct().take(12)
        val cleanTitle = title.trim()
        if (cleanTitle.isEmpty() && cleaned.isEmpty()) return
        val sig = "$pkg|$cleanTitle|${cleaned.take(6).joinToString("|")}"
        if (sig == lastScreenSignature) return
        lastScreenSignature = sig
        actions += RecordedAction(
            type = "screen",
            atMs = at,
            pkg = pkg,
            title = cleanTitle,
            texts = cleaned,
        )
    }

    @Synchronized
    fun onClicked(
        rawAtMs: Long,
        pkg: String,
        text: String,
        desc: String,
        viewId: String,
        bounds: RecordedBounds?,
        longClick: Boolean = false,
        isPassword: Boolean = false,
        imePackage: String? = null,
    ) {
        if (!accepting(rawAtMs)) return
        if (pkg.isBlank()) return
        if (!imePackage.isNullOrBlank() && pkg == imePackage) return
        val at = relMs(rawAtMs)

        // Navigation bar buttons inside SystemUI map to semantic keys.
        if (pkg == "com.android.systemui") {
            val navKey = classifySystemNavKey(text, desc, viewId) ?: return
            flushPending()
            actions += RecordedAction(type = "key", atMs = at, key = navKey)
            if (navKey == "home") currentPackage = ownPackage
            return
        }
        if (pkg == ownPackage && !visitedExternalApp) {
            // User tapped an app icon on the launcher home screen to start;
            // the resulting window change logs the target app launch cleanly.
            return
        }

        // A raw tap arrives before or after Android's click event depending on
        // the app. Keep the touch coordinates, but use accessibility labels.
        val touchIndex = actions.indexOfLast {
            it.type == "touch_tap" && it.pkg == pkg && abs(it.atMs - at) <= 300L
        }
        if (touchIndex >= 0) {
            val touch = actions[touchIndex]
            actions[touchIndex] = touch.copy(
                text = if (isPassword) "" else text.trim(), desc = desc.trim(),
                viewId = viewId.trim(), isPassword = isPassword,
                bounds = bounds ?: touch.bounds,
            )
            return
        }
        flushPending()
        actions += RecordedAction(
            type = if (longClick) "long_click" else "click",
            atMs = at,
            pkg = pkg,
            text = if (isPassword) "" else text.trim(),
            desc = desc.trim(),
            viewId = viewId.trim(),
            isPassword = isPassword,
            bounds = bounds,
        )
    }

    @Synchronized
    fun onTextChanged(
        rawAtMs: Long,
        pkg: String,
        value: String,
        hint: String,
        desc: String,
        viewId: String,
        bounds: RecordedBounds?,
        isPassword: Boolean,
        imePackage: String? = null,
    ) {
        if (!accepting(rawAtMs)) return
        if (pkg.isBlank() || pkg == ownPackage) return
        if (!imePackage.isNullOrBlank() && pkg == imePackage) return
        flushScroll()
        val at = relMs(rawAtMs)
        val fieldKey = buildFieldKey(pkg, viewId, hint, desc, bounds)
        val safeValue = if (isPassword) PASSWORD_PLACEHOLDER else value

        val current = pendingType
        if (current != null && current.fieldKey == fieldKey) {
            current.atMs = at
            current.isPassword = current.isPassword || isPassword
            current.value = if (current.isPassword) PASSWORD_PLACEHOLDER else safeValue
            if (hint.isNotBlank()) current.hint = hint.trim()
            if (desc.isNotBlank()) current.desc = desc.trim()
            if (viewId.isNotBlank()) current.viewId = viewId.trim()
            if (bounds != null) current.bounds = bounds
            return
        }

        flushType()
        pendingType = PendingType(
            fieldKey = fieldKey,
            atMs = at,
            pkg = pkg,
            viewId = viewId.trim(),
            hint = hint.trim(),
            desc = desc.trim(),
            isPassword = isPassword,
            value = safeValue,
            bounds = bounds,
        )
    }

    @Synchronized
    fun onScrolled(
        rawAtMs: Long,
        pkg: String,
        viewId: String,
        direction: String,
        imePackage: String? = null,
    ) {
        if (!accepting(rawAtMs)) return
        if (pkg.isBlank() || pkg == ownPackage || pkg == "com.android.systemui") return
        if (!imePackage.isNullOrBlank() && pkg == imePackage) return
        // Snapchat emits scroll accessibility events for animation. Only keep
        // a scroll that follows an observed physical swipe/drag.
        if (rawAtMs - lastRealSwipeRawMs !in 0L..800L) return
        flushType()
        val at = relMs(rawAtMs)
        val dir = direction.ifBlank { "down" }
        val key = "$pkg|${viewId.trim()}|$dir"
        val prev = pendingScroll
        if (prev != null && prev.scrollKey == key && at - prev.atMs <= 700L) {
            prev.atMs = at
            return
        }
        flushScroll()
        pendingScroll = PendingScroll(
            scrollKey = key,
            atMs = at,
            pkg = pkg,
            viewId = viewId.trim(),
            direction = dir,
        )
    }

    @Synchronized
    fun onKey(rawAtMs: Long, key: String) {
        if (!accepting(rawAtMs)) return
        flushPending()
        actions += RecordedAction(type = "key", atMs = relMs(rawAtMs), key = key)
    }

    /** Records recorder capabilities which affect how the raw log is interpreted. */
    @Synchronized
    fun onMeta(rawAtMs: Long, touchObserved: Boolean) {
        actions += RecordedAction(
            type = "meta",
            atMs = relMs(rawAtMs),
            touchObserved = touchObserved,
        )
    }

    /** A visual delta in an app whose custom view did not expose a click. */
    @Synchronized
    fun onChange(
        rawAtMs: Long,
        pkg: String,
        title: String,
        visibleTexts: List<String>,
    ) {
        if (!accepting(rawAtMs) || pkg.isBlank() || pkg == ownPackage) return
        val texts = visibleTexts.map { it.trim() }.filter { it.isNotEmpty() }.distinct().take(12)
        actions += RecordedAction(
            type = "change",
            atMs = relMs(rawAtMs),
            pkg = pkg,
            title = title.trim(),
            texts = texts,
        )
    }

    @Synchronized
    fun onTouch(raw: CapturedTouch, pkg: String, text: String, desc: String, viewId: String, bounds: RecordedBounds?) {
        if (!accepting(raw.atMs) || pkg.isBlank()) return
        val at = relMs(raw.atMs)
        if (raw.type == "touch_tap") {
            val clickIndex = actions.indexOfLast {
                it.type == "click" && it.pkg == pkg && abs(it.atMs - at) <= 300L
            }
            if (clickIndex >= 0) {
                val click = actions[clickIndex]
                actions[clickIndex] = click.copy(type = "touch_tap", x = raw.x, y = raw.y, bounds = bounds ?: click.bounds)
                return
            }
        }
        if (raw.type == "touch_swipe") lastRealSwipeRawMs = raw.atMs
        flushPending()
        actions += RecordedAction(
            type = raw.type, atMs = at, pkg = pkg, text = text.trim(), desc = desc.trim(), viewId = viewId.trim(), bounds = bounds,
            x = raw.x, y = raw.y, x2 = raw.x2, y2 = raw.y2, startSpan = raw.startSpan, endSpan = raw.endSpan, paths = raw.paths, waitMs = raw.durationMs,
        )
    }

    @Synchronized
    fun attachShot(rawAtMs: Long, type: String, path: String) {
        val at = relMs(rawAtMs)
        val i = actions.indexOfLast { it.type == type && abs(it.atMs - at) <= 50L }
        if (i >= 0) actions[i] = actions[i].copy(shot = path)
    }

    @Synchronized
    fun finish(): List<RecordedAction> {
        flushPending()
        return actions.toList()
    }

    @Synchronized
    fun toJsonl(): String {
        val list = finish()
        return list.joinToString("\n") { it.toJson().toString() }
    }

    private fun flushPending() {
        flushType()
        flushScroll()
    }

    private fun flushType() {
        val p = pendingType ?: return
        pendingType = null
        if (!p.isPassword && p.value.isEmpty()) return
        actions += RecordedAction(
            type = "type",
            atMs = p.atMs,
            pkg = p.pkg,
            text = if (p.isPassword) PASSWORD_PLACEHOLDER else p.value,
            desc = p.desc,
            viewId = p.viewId,
            hint = p.hint,
            isPassword = p.isPassword,
            bounds = p.bounds,
        )
    }

    private fun flushScroll() {
        val s = pendingScroll ?: return
        pendingScroll = null
        actions += RecordedAction(
            type = "scroll",
            atMs = s.atMs,
            pkg = s.pkg,
            viewId = s.viewId,
            direction = s.direction,
        )
    }

    companion object {
        fun isPasswordInputType(inputType: Int): Boolean {
            if (inputType == 0) return false
            val cls = inputType and InputType.TYPE_MASK_CLASS
            val variation = inputType and InputType.TYPE_MASK_VARIATION
            if (cls == InputType.TYPE_CLASS_TEXT) {
                return variation == InputType.TYPE_TEXT_VARIATION_PASSWORD ||
                    variation == InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD ||
                    variation == InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD
            }
            if (cls == InputType.TYPE_CLASS_NUMBER) {
                return variation == InputType.TYPE_NUMBER_VARIATION_PASSWORD
            }
            return false
        }

        private fun buildFieldKey(
            pkg: String,
            viewId: String,
            hint: String,
            desc: String,
            bounds: RecordedBounds?,
        ): String {
            if (viewId.isNotBlank()) return "$pkg|id:${viewId.trim()}"
            if (hint.isNotBlank()) return "$pkg|hint:${hint.trim()}"
            if (desc.isNotBlank()) return "$pkg|desc:${desc.trim()}"
            if (bounds != null) return "$pkg|rect:${bounds.left},${bounds.top},${bounds.right},${bounds.bottom}"
            return "$pkg|focused"
        }

        private fun classifySystemNavKey(text: String, desc: String, viewId: String): String? {
            val combined = "${viewId.substringAfter(":id/")} $desc $text".lowercase()
            return when {
                Regex("\\bback\\b|\\bnavigate up\\b").containsMatchIn(combined) -> "back"
                Regex("\\bhome\\b").containsMatchIn(combined) -> "home"
                Regex("\\brecent|\\boverview").containsMatchIn(combined) -> "recents"
                else -> null
            }
        }
    }
}

data class TaskRecordingPayload(
    val cancelled: Boolean,
    val slug: String,
    val taskName: String,
    val jsonl: String,
    val events: List<Map<String, Any?>>,
) {
    fun toMap(): Map<String, Any?> = mapOf(
        "cancelled" to cancelled,
        "slug" to slug,
        "taskName" to taskName,
        "jsonl" to jsonl,
        "events" to events,
    )
}

/**
 * Coordinates live accessibility task recording and the floating
 * `"Recording <name>  [Stop] [Cancel]"` pill overlay.
 */
object TaskRecorder {
    private val mainHandler = Handler(Looper.getMainLooper())
    private const val SHOT_DELAY_MS = 400L
    private const val SHOT_MIN_INTERVAL_MS = 400L
    private const val MAX_SHOTS = 120
    private const val CHANGE_SHOT_MIN_INTERVAL_MS = 1200L

    private data class QueuedShot(
        val session: TaskRecorderSession,
        val rawAtMs: Long?,
        val type: String?,
    )

    @Volatile
    private var activeSession: TaskRecorderSession? = null
    private var overlay: TaskRecordOverlay? = null
    private var lastContentSampleMs = 0L
    private val touchTracker = TaskTouchTracker()
    private var previousServiceInfo: AccessibilityServiceInfo? = null
    private var lastFocusedValue = ""
    private var lastFocusedKey = ""
    private var nextShotNumber = 1
    private val queuedShots = ArrayDeque<QueuedShot>()
    private var shotInFlight = false
    private var lastShotStartedAtMs = 0L
    private var lastChangeShotRequestedAtMs = 0L
    private var reservedShots = 0
    private var touchObservationActive = false

    @Volatile
    var listener: ((TaskRecordingPayload) -> Unit)? = null

    @Volatile
    var pendingResult: TaskRecordingPayload? = null

    val isRecording: Boolean
        get() = activeSession != null

    /** Starts recording, shows the floating pill, and returns null or an error message. */
    fun start(context: Context, slug: String, taskName: String): String? {
        val app = context.applicationContext
        val service = SnapchatAccessibilityService.instance
            ?.takeIf { SnapchatAccessibilityService.isServiceRunning(app) }
        if (service == null) {
            return "accessibility service is off; enable it in Settings > Permissions > accessibility first"
        }
        val canDrawAppOverlay = Settings.canDrawOverlays(app)
        val session = TaskRecorderSession(
            slug = slug,
            taskName = taskName,
            ownPackage = app.packageName,
            // The HOME action below needs time to settle. Events before this
            // point are launcher/overview transition noise, not task steps.
            startedAtMs = SystemClock.elapsedRealtime() + 650L,
        )
        activeSession = session
        lastContentSampleMs = 0L
        lastFocusedValue = ""
        lastFocusedKey = ""
        nextShotNumber = 1
        queuedShots.clear()
        shotInFlight = false
        lastShotStartedAtMs = 0L
        lastChangeShotRequestedAtMs = 0L
        reservedShots = 0
        // A re-recording must not leave old visual state available for the
        // new task. The markdown/raw log remain until the new recording stops.
        try {
            java.io.File(ArchUserland.runtime(service).rootfs, "root/tasks/$slug").deleteRecursively()
            java.io.File(ArchUserland.runtime(service).rootfs, "root/tasks/$slug.replay.json").delete()
        } catch (_: Throwable) {}
        touchObservationActive = enableObservedTouches(service)
        session.onMeta(SystemClock.elapsedRealtime(), touchObservationActive)

        service.performGlobalAction(AccessibilityService.GLOBAL_ACTION_HOME)
        enqueueShot(service, session, rawAtMs = null, type = null)

        mainHandler.post {
            overlay?.dismiss()
            val nextOverlay = TaskRecordOverlay(
                service = service,
                useAppOverlay = false,
                taskName = taskName,
                onStop = { finishAndDeliver(app, cancel = false) },
                onCancel = { finishAndDeliver(app, cancel = true) },
            )
            val shown = nextOverlay.show() || (canDrawAppOverlay && TaskRecordOverlay(
                service = service,
                useAppOverlay = true,
                taskName = taskName,
                onStop = { finishAndDeliver(app, cancel = false) },
                onCancel = { finishAndDeliver(app, cancel = true) },
            ).also { overlay = it }.show())
            if (shown && overlay == null) {
                overlay = nextOverlay
            }
        }
        return null
    }

    fun stop(context: Context, cancel: Boolean): TaskRecordingPayload? {
        return finishInternal(context.applicationContext, cancel = cancel, bringLauncher = false)
    }

    fun onServiceStopped() {
        val session = activeSession ?: return
        activeSession = null
        restoreServiceInfo(SnapchatAccessibilityService.instance)
        mainHandler.post {
            overlay?.dismiss()
            overlay = null
        }
        deliver(
            TaskRecordingPayload(
                cancelled = true,
                slug = session.slug,
                taskName = session.taskName,
                jsonl = "",
                events = emptyList(),
            ),
        )
    }

    private fun finishAndDeliver(appContext: Context, cancel: Boolean) {
        val payload = finishInternal(appContext, cancel = cancel, bringLauncher = true) ?: return
        deliver(payload)
    }

    private fun finishInternal(
        appContext: Context,
        cancel: Boolean,
        bringLauncher: Boolean,
    ): TaskRecordingPayload? {
        val session = activeSession ?: return null
        readFocusedInput(SnapchatAccessibilityService.instance, session)
        activeSession = null
        restoreServiceInfo(SnapchatAccessibilityService.instance)
        mainHandler.post {
            overlay?.dismiss()
            overlay = null
        }
        val payload = if (cancel) {
            TaskRecordingPayload(
                cancelled = true,
                slug = session.slug,
                taskName = session.taskName,
                jsonl = "",
                events = emptyList(),
            )
        } else {
            val finished = session.finish()
            val jsonl = finished.joinToString("\n") { it.toJson().toString() }
            TaskRecordingPayload(
                cancelled = false,
                slug = session.slug,
                taskName = session.taskName,
                jsonl = jsonl,
                events = finished.map { it.toMap() },
            )
        }
        if (bringLauncher) {
            val starter: Context = SnapchatAccessibilityService.instance ?: appContext
            try {
                starter.startActivity(
                    Intent(appContext, MainActivity::class.java).addFlags(
                        Intent.FLAG_ACTIVITY_NEW_TASK or
                            Intent.FLAG_ACTIVITY_SINGLE_TOP or
                            Intent.FLAG_ACTIVITY_CLEAR_TOP,
                    ),
                )
            } catch (_: Throwable) {
            }
        }
        return payload
    }

    /**
     * Observed motion is only enabled when the platform exposes its non-consuming
     * API. Do not fall back to setMotionEventSources: Android documents that API
     * as withholding the events from apps.
     */
    private fun enableObservedTouches(service: SnapchatAccessibilityService): Boolean {
        if (Build.VERSION.SDK_INT < 34 || previousServiceInfo != null) return previousServiceInfo != null
        try {
            previousServiceInfo = copyServiceInfo(service.serviceInfo)
            val updated = copyServiceInfo(service.serviceInfo)
            val observed = AccessibilityServiceInfo::class.java.getMethod("setObservedMotionEventSources", Int::class.javaPrimitiveType)
            observed.invoke(updated, InputDevice.SOURCE_TOUCHSCREEN)
            service.serviceInfo = updated
            return true
        } catch (_: Throwable) {
            previousServiceInfo = null
            return false
        }
    }

    private fun copyServiceInfo(source: AccessibilityServiceInfo): AccessibilityServiceInfo {
        val parcel = Parcel.obtain()
        return try {
            source.writeToParcel(parcel, 0); parcel.setDataPosition(0)
            AccessibilityServiceInfo.CREATOR.createFromParcel(parcel)
        } finally { parcel.recycle() }
    }

    private fun restoreServiceInfo(service: SnapchatAccessibilityService?) {
        val previous = previousServiceInfo ?: return
        previousServiceInfo = null
        touchObservationActive = false
        try { if (service != null) service.serviceInfo = previous } catch (_: Throwable) {}
        touchTracker.reset()
    }

    fun onMotionEvent(service: SnapchatAccessibilityService, event: MotionEvent) {
        val session = activeSession ?: return
        if (Build.VERSION.SDK_INT < 34) return
        val points = (0 until event.pointerCount).map { TouchPoint(event.getX(it), event.getY(it), event.getPointerId(it)) }
        val touch = touchTracker.on(event.actionMasked, SystemClock.elapsedRealtime(), points) ?: return
        if (overlay?.contains(touch.x, touch.y) == true) return
        val root = service.rootInActiveWindow
        val node = root?.let { smallestNodeAt(it, touch.x.toInt(), touch.y.toInt()) }
        val pkg = node?.packageName?.toString().orEmpty().ifBlank { root?.packageName?.toString().orEmpty() }
        if (pkg.isBlank() || pkg == service.packageName) return
        val password = node?.isPassword == true || (node != null && TaskRecorderSession.isPasswordInputType(node.inputType))
        val text = if (password) "" else extractNodeOrChildText(node)
        val desc = extractNodeOrChildDesc(node)
        session.onTouch(touch, pkg, text, desc, node?.viewIdResourceName.orEmpty(), node?.let(::boundsOf))
        readFocusedInput(service, session)
        if (!password) enqueueShot(service, session, touch.atMs, touch.type)
    }

    private fun smallestNodeAt(root: AccessibilityNodeInfo, x: Int, y: Int): AccessibilityNodeInfo? {
        var best: AccessibilityNodeInfo? = null; var bestArea = Long.MAX_VALUE
        val queue = ArrayDeque<AccessibilityNodeInfo>(); queue.add(root)
        while (queue.isNotEmpty()) {
            val node = queue.removeFirst(); val r = Rect(); node.getBoundsInScreen(r)
            if (node.isVisibleToUser && r.contains(x, y)) {
                val area = r.width().toLong() * r.height().toLong()
                if (area < bestArea) { best = node; bestArea = area }
            }
            for (i in 0 until node.childCount) node.getChild(i)?.let(queue::add)
        }
        return best
    }

    private fun readFocusedInput(service: SnapchatAccessibilityService?, session: TaskRecorderSession) {
        val node = service?.rootInActiveWindow?.findFocus(AccessibilityNodeInfo.FOCUS_INPUT) ?: return
        if (!node.isEditable) return
        val password = node.isPassword || TaskRecorderSession.isPasswordInputType(node.inputType)
        val value = if (password) PASSWORD_PLACEHOLDER else if (node.isShowingHintText) "" else node.text?.toString().orEmpty()
        val key = "${node.packageName}|${node.viewIdResourceName}|${boundsOf(node)}"
        if (key == lastFocusedKey && value == lastFocusedValue) return
        lastFocusedKey = key; lastFocusedValue = value
        session.onTextChanged(SystemClock.elapsedRealtime(), node.packageName?.toString().orEmpty(), value, extractFieldHint(node), node.contentDescription?.toString().orEmpty(), node.viewIdResourceName.orEmpty(), boundsOf(node), password)
    }

    /**
     * Android rate-limits takeScreenshot. Keep the UI/event thread free: each
     * physical action reserves one of the bounded slots, then is captured at
     * least [SHOT_DELAY_MS] later and spaced enough for the platform limit.
     */
    private fun enqueueShot(service: SnapchatAccessibilityService, session: TaskRecorderSession, rawAtMs: Long?, type: String?): Boolean {
        if (Build.VERSION.SDK_INT < 30 || reservedShots >= MAX_SHOTS) return false
        if (isPasswordFocused(service)) return false
        reservedShots++
        queuedShots.addLast(QueuedShot(session, rawAtMs, type))
        mainHandler.postDelayed({ drainShotQueue(service) }, SHOT_DELAY_MS)
        return true
    }

    private fun maybeEnqueueChangeShot(
        service: SnapchatAccessibilityService,
        session: TaskRecorderSession,
        rawAtMs: Long,
        pkg: String,
        title: String,
        visibleTexts: List<String>,
    ) {
        if (touchObservationActive || pkg == service.packageName ||
            pkg == "com.android.systemui" || isPasswordFocused(service)) return
        if (rawAtMs - lastChangeShotRequestedAtMs < CHANGE_SHOT_MIN_INTERVAL_MS) return
        // A just-taken action screenshot already captures this visual change.
        if (rawAtMs - lastShotStartedAtMs < CHANGE_SHOT_MIN_INTERVAL_MS) return
        // Do not queue a change capture behind another capture: it would no
        // longer satisfy the 1200 ms no-recent-shot requirement when it runs.
        if (shotInFlight || queuedShots.isNotEmpty()) return
        if (enqueueShot(service, session, rawAtMs, "change")) {
            lastChangeShotRequestedAtMs = rawAtMs
            session.onChange(rawAtMs, pkg, title, visibleTexts)
        }
    }

    private fun drainShotQueue(service: SnapchatAccessibilityService) {
        if (shotInFlight || queuedShots.isEmpty()) return
        val wait = SHOT_MIN_INTERVAL_MS - (SystemClock.elapsedRealtime() - lastShotStartedAtMs)
        if (wait > 0) {
            mainHandler.postDelayed({ drainShotQueue(service) }, wait)
            return
        }
        if (isPasswordFocused(service)) {
            // Do not attempt a secure-window screenshot. Drop this request and
            // keep draining in case focus changes before the next gesture.
            queuedShots.removeFirst()
            drainShotQueue(service)
            return
        }
        val request = queuedShots.removeFirst()
        val step = nextShotNumber++
        val output = try {
            java.io.File(ArchUserland.runtime(service).rootfs, "root/tasks/${request.session.slug}/step-$step.jpg")
        } catch (_: Throwable) {
            drainShotQueue(service); return
        }
        try { output.parentFile?.mkdirs() } catch (_: Throwable) { drainShotQueue(service); return }
        shotInFlight = true
        lastShotStartedAtMs = SystemClock.elapsedRealtime()
        try {
            service.takeScreenshot(Display.DEFAULT_DISPLAY, service.mainExecutor, object : AccessibilityService.TakeScreenshotCallback {
                override fun onSuccess(result: AccessibilityService.ScreenshotResult) {
                    try {
                        val source = Bitmap.wrapHardwareBuffer(result.hardwareBuffer, result.colorSpace) ?: return
                        try {
                            val bitmap = source.copy(Bitmap.Config.ARGB_8888, false)
                            try {
                                val width = bitmap.width.coerceAtMost(540)
                                val height = (bitmap.height * width.toFloat() / bitmap.width).toInt().coerceAtLeast(1)
                                val scaled = Bitmap.createScaledBitmap(bitmap, width, height, true)
                                try {
                                    output.outputStream().use { scaled.compress(Bitmap.CompressFormat.JPEG, 70, it) }
                                } finally { if (scaled !== bitmap) scaled.recycle() }
                            } finally { bitmap.recycle() }
                        } finally {
                            source.recycle()
                            result.hardwareBuffer.close()
                        }
                        if (request.rawAtMs != null && request.type != null) {
                            request.session.attachShot(request.rawAtMs, request.type, "~/tasks/${request.session.slug}/${output.name}")
                        }
                    } catch (_: Throwable) { output.delete() }
                    finally { shotInFlight = false; drainShotQueue(service) }
                }
                override fun onFailure(errorCode: Int) {
                    output.delete()
                    shotInFlight = false
                    drainShotQueue(service)
                }
            })
        } catch (_: Throwable) {
            output.delete()
            shotInFlight = false
            drainShotQueue(service)
        }
    }

    private fun isPasswordFocused(service: SnapchatAccessibilityService): Boolean {
        val focused = try { service.rootInActiveWindow?.findFocus(AccessibilityNodeInfo.FOCUS_INPUT) } catch (_: Throwable) { null }
        return focused?.isPassword == true || (focused != null && TaskRecorderSession.isPasswordInputType(focused.inputType))
    }

    private fun deliver(payload: TaskRecordingPayload) {
        val l = listener
        if (l != null) {
            mainHandler.post { l(payload) }
        } else {
            pendingResult = payload
        }
    }

    fun onAccessibilityEvent(
        service: SnapchatAccessibilityService,
        event: AccessibilityEvent,
        imePackage: String?,
    ) {
        val session = activeSession ?: return
        val pkg = event.packageName?.toString().orEmpty()
        if (pkg.isEmpty()) return
        // Never log taps on our own recording indicator window.
        if (pkg == service.packageName && event.className?.toString()?.contains("TaskRecord") == true) return
        if (overlay?.isOwnEvent(event) == true) return

        val now = SystemClock.elapsedRealtime()
        try {
            when (event.eventType) {
                AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED -> {
                    val root = service.rootInActiveWindow
                    val title = event.text.firstOrNull()?.toString()?.trim().orEmpty()
                        .ifEmpty { root?.window?.title?.toString()?.trim().orEmpty() }
                    val visible = if (root != null && root.packageName?.toString() == pkg) {
                        collectKeyTexts(root)
                    } else emptyList()
                    val label = if (pkg == service.packageName) "" else appLabel(service, pkg)
                    session.onWindowChanged(now, pkg, label, title, visible, imePackage)
                    maybeEnqueueChangeShot(service, session, now, pkg, title, visible)
                }

                AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED -> {
                    if (now - lastContentSampleMs < 900L) return
                    lastContentSampleMs = now
                    val root = service.rootInActiveWindow ?: return
                    if (root.packageName?.toString() != pkg) return
                    val title = root.window?.title?.toString()?.trim().orEmpty()
                    val visible = collectKeyTexts(root)
                    session.onScreenContentChanged(now, pkg, title, visible, imePackage)
                    maybeEnqueueChangeShot(service, session, now, pkg, title, visible)
                }

                AccessibilityEvent.TYPE_VIEW_CLICKED,
                AccessibilityEvent.TYPE_VIEW_LONG_CLICKED -> {
                    val src = event.source
                    val isPwd = event.isPassword || src?.isPassword == true ||
                        (src != null && TaskRecorderSession.isPasswordInputType(src.inputType))
                    val text = if (isPwd) "" else extractNodeOrChildText(src)
                        .ifEmpty { event.text.joinToString(" ") { it.toString().trim() }.trim() }
                    val desc = extractNodeOrChildDesc(src)
                        .ifEmpty { event.contentDescription?.toString()?.trim().orEmpty() }
                    val viewId = src?.viewIdResourceName.orEmpty()
                    val bounds = src?.let(::boundsOf)
                    session.onClicked(
                        rawAtMs = now,
                        pkg = pkg,
                        text = text,
                        desc = desc,
                        viewId = viewId,
                        bounds = bounds,
                        longClick = event.eventType == AccessibilityEvent.TYPE_VIEW_LONG_CLICKED,
                        isPassword = isPwd,
                        imePackage = imePackage,
                    )
                    if (!isPwd) enqueueShot(service, session, now, if (event.eventType == AccessibilityEvent.TYPE_VIEW_LONG_CLICKED) "long_click" else "click")
                }

                AccessibilityEvent.TYPE_VIEW_TEXT_CHANGED -> {
                    val src = event.source
                    // Some IMEs report themselves as the event package even
                    // though the editable source belongs to the target app.
                    // Do not discard that real text change.
                    val sourcePkg = src?.packageName?.toString().orEmpty()
                    val effectivePkg = sourcePkg.ifBlank { pkg }
                    val isPwd = event.isPassword || src?.isPassword == true ||
                        (src != null && TaskRecorderSession.isPasswordInputType(src.inputType))
                    val hint = extractFieldHint(src)
                    val desc = src?.contentDescription?.toString()?.trim().orEmpty()
                        .ifEmpty { event.contentDescription?.toString()?.trim().orEmpty() }
                    val viewId = src?.viewIdResourceName.orEmpty()
                    val bounds = src?.let(::boundsOf)
                    val value = if (isPwd) {
                        PASSWORD_PLACEHOLDER
                    } else if (src != null) {
                        if (src.isShowingHintText) "" else src.text?.toString().orEmpty()
                    } else {
                        event.text.joinToString("") { it.toString() }
                    }
                    session.onTextChanged(
                        rawAtMs = now,
                        pkg = effectivePkg,
                        value = value,
                        hint = hint,
                        desc = desc,
                        viewId = viewId,
                        bounds = bounds,
                        isPassword = isPwd,
                        imePackage = if (sourcePkg.isBlank()) imePackage else null,
                    )
                }

                AccessibilityEvent.TYPE_VIEW_SCROLLED -> {
                    val src = event.source
                    val dir = inferScrollDirection(event)
                    session.onScrolled(
                        rawAtMs = now,
                        pkg = pkg,
                        viewId = src?.viewIdResourceName.orEmpty(),
                        direction = dir,
                        imePackage = imePackage,
                    )
                }
            }
        } catch (_: Throwable) {
            // Accessibility trees can mutate mid-read; never disrupt the user's app.
        }
    }

    private fun boundsOf(node: AccessibilityNodeInfo): RecordedBounds {
        val r = Rect()
        node.getBoundsInScreen(r)
        return RecordedBounds(r.left, r.top, r.right, r.bottom)
    }

    private fun extractNodeOrChildText(node: AccessibilityNodeInfo?): String {
        if (node == null || node.isPassword) return ""
        if (!node.isShowingHintText) {
            node.text?.toString()?.trim()?.takeIf { it.isNotEmpty() }?.let { return it }
        }
        val parts = ArrayList<String>(4)
        val queue = ArrayDeque<Pair<AccessibilityNodeInfo, Int>>()
        for (i in 0 until node.childCount) node.getChild(i)?.let { queue.add(it to 1) }
        while (queue.isNotEmpty() && parts.size < 4) {
            val (child, depth) = queue.removeFirst()
            if (child.isPassword) continue
            if (child.isVisibleToUser && !child.isShowingHintText) {
                child.text?.toString()?.trim()?.takeIf { it.isNotEmpty() }?.let { parts += it }
            }
            if (depth < 3) {
                for (i in 0 until child.childCount) child.getChild(i)?.let { queue.add(it to (depth + 1)) }
            }
        }
        return parts.joinToString(" ").trim()
    }

    private fun extractNodeOrChildDesc(node: AccessibilityNodeInfo?): String {
        if (node == null) return ""
        node.contentDescription?.toString()?.trim()?.takeIf { it.isNotEmpty() }?.let { return it }
        for (i in 0 until node.childCount.coerceAtMost(6)) {
            val d = node.getChild(i)?.contentDescription?.toString()?.trim()
            if (!d.isNullOrEmpty()) return d
        }
        return ""
    }

    private fun extractFieldHint(node: AccessibilityNodeInfo?): String {
        if (node == null) return ""
        node.hintText?.toString()?.trim()?.takeIf { it.isNotEmpty() }?.let { return it }
        node.labeledBy?.let { label ->
            if (!label.isPassword) {
                label.text?.toString()?.trim()?.takeIf { it.isNotEmpty() }?.let { return it }
            }
        }
        // Check immediate parent container (e.g. Material TextInputLayout).
        var p = node.parent
        var hops = 0
        while (p != null && hops < 3) {
            p.hintText?.toString()?.trim()?.takeIf { it.isNotEmpty() }?.let { return it }
            p.contentDescription?.toString()?.trim()?.takeIf { it.isNotEmpty() }?.let { return it }
            p = p.parent
            hops++
        }
        return ""
    }

    private fun collectKeyTexts(root: AccessibilityNodeInfo, maxTexts: Int = 12): List<String> {
        val out = ArrayList<String>(maxTexts)
        val queue = ArrayDeque<AccessibilityNodeInfo>()
        queue.add(root)
        var visited = 0
        while (queue.isNotEmpty() && visited < 220 && out.size < maxTexts) {
            val node = queue.removeFirst()
            visited++
            if (node.isVisibleToUser && !node.isPassword && !TaskRecorderSession.isPasswordInputType(node.inputType)) {
                val t = if (node.isShowingHintText) null else node.text?.toString()?.trim()
                if (!t.isNullOrEmpty() && t.length <= 80 && t !in out) {
                    out += t.replace('\n', ' ')
                }
            }
            for (i in 0 until node.childCount) node.getChild(i)?.let(queue::add)
        }
        return out
    }

    private fun inferScrollDirection(event: AccessibilityEvent): String {
        if (android.os.Build.VERSION.SDK_INT >= 28) {
            val dy = event.scrollDeltaY
            val dx = event.scrollDeltaX
            if (abs(dy) >= abs(dx) && dy != 0) return if (dy > 0) "down" else "up"
            if (dx != 0) return if (dx > 0) "right" else "left"
        }
        return "down"
    }
}

/**
 * Small floating pill overlay (`Recording <name>  [Stop] [Cancel]`) matching
 * the `VoicePill` dark-surface + accent-border aesthetic. Draggable anywhere on
 * screen so it never blocks a button the user needs to press.
 */
private class TaskRecordOverlay(
    private val service: SnapchatAccessibilityService,
    private val useAppOverlay: Boolean,
    private val taskName: String,
    private val onStop: () -> Unit,
    private val onCancel: () -> Unit,
) {
    companion object {
        private const val OVERLAY_TAG = "tl_task_record_overlay"
    }

    private val context = service.applicationContext
    private val wm = service.getSystemService(WindowManager::class.java)
    private val density = context.resources.displayMetrics.density
    private fun dp(v: Int): Int = (v * density).toInt()

    private var rootView: View? = null
    private var added = false
    private val overlayRect = Rect()

    fun isOwnEvent(event: AccessibilityEvent): Boolean {
        if (!added) return false
        if (event.contentDescription?.toString()?.startsWith(OVERLAY_TAG) == true) return true
        val src = event.source ?: return false
        val r = Rect()
        src.getBoundsInScreen(r)
        rootView?.getGlobalVisibleRect(overlayRect)
        return src.packageName?.toString() == context.packageName &&
            src.contentDescription?.toString()?.startsWith(OVERLAY_TAG) == true
    }

    fun contains(x: Float, y: Float): Boolean {
        if (!added) return false
        return rootView?.getGlobalVisibleRect(overlayRect) == true && overlayRect.contains(x.toInt(), y.toInt())
    }

    fun show(): Boolean {
        if (added) return true
        val accent = LauncherPrefs.overlayAccent(context)
        val surface = 0xff2f231d.toInt()
        val textCol = 0xffeee4d6.toInt()
        val mutedCol = 0xffbfae9e.toInt()
        val recRed = 0xffff6b6b.toInt()

        val container = LinearLayout(service).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            contentDescription = "$OVERLAY_TAG:container"
            setPadding(dp(12), dp(7), dp(10), dp(7))
            background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                cornerRadius = dp(18).toFloat()
                setColor(surface)
                setStroke((1.25f * density).toInt().coerceAtLeast(1), Color.argb(170, Color.red(accent), Color.green(accent), Color.blue(accent)))
            }
            elevation = dp(8).toFloat()
        }

        val dot = View(service).apply {
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(recRed)
            }
        }
        container.addView(dot, LinearLayout.LayoutParams(dp(8), dp(8)).apply { rightMargin = dp(8) })

        val titleView = TextView(service).apply {
            text = "Recording $taskName"
            typeface = Typeface.MONOSPACE
            textSize = 12f
            setTextColor(textCol)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            maxWidth = dp(170)
            contentDescription = "$OVERLAY_TAG:title"
        }
        container.addView(titleView, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply {
            rightMargin = dp(10)
        })

        val stopBtn = TextView(service).apply {
            text = "Stop"
            typeface = Typeface.create(Typeface.MONOSPACE, Typeface.BOLD)
            textSize = 11.5f
            setTextColor(0xff1f1612.toInt())
            setPadding(dp(10), dp(4), dp(10), dp(4))
            contentDescription = "$OVERLAY_TAG:stop"
            background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                cornerRadius = dp(12).toFloat()
                setColor(accent)
            }
            setOnClickListener { onStop() }
        }
        container.addView(stopBtn, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT).apply {
            rightMargin = dp(6)
        })

        val cancelBtn = TextView(service).apply {
            text = "Cancel"
            typeface = Typeface.MONOSPACE
            textSize = 11f
            setTextColor(mutedCol)
            setPadding(dp(8), dp(4), dp(8), dp(4))
            contentDescription = "$OVERLAY_TAG:cancel"
            background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                cornerRadius = dp(12).toFloat()
                setColor(0x00000000)
                setStroke(dp(1).coerceAtLeast(1), 0x66bfae9e)
            }
            setOnClickListener { onCancel() }
        }
        container.addView(cancelBtn)

        val type = if (useAppOverlay) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY
        }
        val dm = context.resources.displayMetrics
        val params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.WRAP_CONTENT,
            type,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
            x = 0
            y = dp(44).coerceAtMost((dm.heightPixels / 4).coerceAtLeast(dp(24)))
            title = "Recording task"
            windowAnimations = 0
        }

        val slop = ViewConfiguration.get(context).scaledTouchSlop
        container.setOnTouchListener(object : View.OnTouchListener {
            var downRawX = 0f
            var downRawY = 0f
            var startX = 0
            var startY = 0
            var dragging = false
            override fun onTouch(v: View, e: MotionEvent): Boolean {
                when (e.actionMasked) {
                    MotionEvent.ACTION_DOWN -> {
                        downRawX = e.rawX
                        downRawY = e.rawY
                        startX = params.x
                        startY = params.y
                        dragging = false
                        return true
                    }
                    MotionEvent.ACTION_MOVE -> {
                        val dx = (e.rawX - downRawX).toInt()
                        val dy = (e.rawY - downRawY).toInt()
                        if (!dragging && (abs(dx) > slop || abs(dy) > slop)) dragging = true
                        if (dragging) {
                            params.x = startX + dx
                            params.y = (startY + dy).coerceIn(0, (dm.heightPixels - dp(60)).coerceAtLeast(0))
                            try { wm.updateViewLayout(container, params) } catch (_: Throwable) {}
                        }
                        return true
                    }
                }
                return dragging
            }
        })

        return try {
            wm.addView(container, params)
            rootView = container
            added = true
            true
        } catch (_: Throwable) {
            false
        }
    }

    fun dismiss() {
        val v = rootView ?: return
        rootView = null
        if (!added) return
        added = false
        try {
            wm.removeViewImmediate(v)
        } catch (_: Throwable) {
        }
    }
}
