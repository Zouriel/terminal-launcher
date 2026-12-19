package com.zouriel.terminal_launcher

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.util.Log
import androidx.core.app.NotificationCompat
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.time.Instant
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZoneId
import java.time.ZonedDateTime
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

data class ScheduleRecord(
    val id: String,
    val name: String = "",
    val taskSlug: String? = null,
    val taskValues: Map<String, String> = emptyMap(),
    val prompt: String = "",
    val date: String,
    val hour: Int,
    val minute: Int,
    val repeat: String = "once",
    val weekdays: List<Int> = emptyList(),
    val dayOfMonth: Int? = null,
    val enabled: Boolean = true,
    val nextRunAtMs: Long? = null,
    val lastRunAtMs: Long? = null,
    val lastStatus: String = "",
    val lastResult: String = "",
) {
    val displayTitle: String
        get() = when {
            name.isNotBlank() -> name.trim()
            !taskSlug.isNullOrBlank() -> taskSlug.trim()
            prompt.isNotBlank() -> prompt.trim().replace(Regex("\\s+"), " ").take(40)
            else -> "scheduled task"
        }

    fun toMap(): Map<String, Any?> = buildMap {
        put("id", id)
        if (name.isNotEmpty()) put("name", name)
        if (!taskSlug.isNullOrEmpty()) put("taskSlug", taskSlug)
        if (taskValues.isNotEmpty()) put("taskValues", taskValues)
        if (prompt.isNotEmpty()) put("prompt", prompt)
        put("date", date)
        put("hour", hour.coerceIn(0, 23))
        put("minute", minute.coerceIn(0, 59))
        put("repeat", repeat)
        val days = weekdays.filter { it in 1..7 }.distinct().sorted()
        if (days.isNotEmpty()) put("weekdays", days)
        if (repeat == "monthly") put("dayOfMonth", (dayOfMonth ?: parseDay(date)).coerceIn(1, 31))
        put("enabled", enabled)
        if (nextRunAtMs != null) put("nextRunAtMs", nextRunAtMs)
        if (lastRunAtMs != null) put("lastRunAtMs", lastRunAtMs)
        if (lastStatus.isNotEmpty()) put("lastStatus", lastStatus)
        if (lastResult.isNotEmpty()) put("lastResult", lastResult)
    }

    fun toJson(): JSONObject = JSONObject().apply {
        put("id", id)
        if (name.isNotEmpty()) put("name", name)
        if (!taskSlug.isNullOrEmpty()) put("taskSlug", taskSlug)
        if (taskValues.isNotEmpty()) {
            put("taskValues", JSONObject().apply { taskValues.forEach { (k, v) -> put(k, v) } })
        }
        if (prompt.isNotEmpty()) put("prompt", prompt)
        put("date", date)
        put("hour", hour.coerceIn(0, 23))
        put("minute", minute.coerceIn(0, 59))
        put("repeat", repeat)
        val days = weekdays.filter { it in 1..7 }.distinct().sorted()
        if (days.isNotEmpty()) put("weekdays", JSONArray(days))
        if (repeat == "monthly") put("dayOfMonth", (dayOfMonth ?: parseDay(date)).coerceIn(1, 31))
        put("enabled", enabled)
        if (nextRunAtMs != null) put("nextRunAtMs", nextRunAtMs)
        if (lastRunAtMs != null) put("lastRunAtMs", lastRunAtMs)
        if (lastStatus.isNotEmpty()) put("lastStatus", lastStatus)
        if (lastResult.isNotEmpty()) put("lastResult", lastResult)
    }

    companion object {
        fun fromJson(obj: JSONObject): ScheduleRecord? {
            val id = obj.optString("id", "").trim()
            val date = obj.optString("date", "").trim()
            if (id.isEmpty() || ScheduleLogic.parseDate(date) == null) return null
            val hour = obj.optInt("hour", -1)
            val minute = obj.optInt("minute", -1)
            if (hour !in 0..23 || minute !in 0..59) return null
            val slug = obj.optString("taskSlug", "").trim().takeIf { it.isNotEmpty() }
            val prompt = obj.optString("prompt", "")
            if (slug == null && prompt.isBlank()) return null

            var repeat = obj.optString("repeat", "once").takeIf {
                it in setOf("once", "daily", "weekdays", "weekly", "monthly", "customDays")
            } ?: "once"

            val weekdays = ArrayList<Int>()
            obj.optJSONArray("weekdays")?.let { arr ->
                for (i in 0 until arr.length()) {
                    val d = arr.optInt(i, 0)
                    if (d in 1..7) weekdays += d
                }
            }
            val normalizedDays = weekdays.distinct().sorted()
            // Older weekly records permitted several selected days. Preserve
            // their cadence under the new explicit custom-days mode.
            if (repeat == "weekly" && normalizedDays.size > 1) repeat = "customDays"
            val values = LinkedHashMap<String, String>()
            obj.optJSONObject("taskValues")?.let { vals ->
                for (k in vals.keys()) {
                    values[k] = vals.optString(k, "")
                }
            }
            return ScheduleRecord(
                id = id,
                name = obj.optString("name", "").trim(),
                taskSlug = slug,
                taskValues = values,
                prompt = prompt,
                date = date,
                hour = hour,
                minute = minute,
                repeat = repeat,
                weekdays = normalizedDays,
                dayOfMonth = if (obj.has("dayOfMonth")) obj.optInt("dayOfMonth", parseDay(date)).coerceIn(1, 31) else parseDay(date),
                enabled = obj.optBoolean("enabled", true),
                nextRunAtMs = if (obj.has("nextRunAtMs") && !obj.isNull("nextRunAtMs")) obj.optLong("nextRunAtMs") else null,
                lastRunAtMs = if (obj.has("lastRunAtMs") && !obj.isNull("lastRunAtMs")) obj.optLong("lastRunAtMs") else null,
                lastStatus = obj.optString("lastStatus", ""),
                lastResult = obj.optString("lastResult", ""),
            )
        }

        private fun parseDay(date: String): Int = ScheduleLogic.parseDate(date)?.dayOfMonth ?: 1

        fun fromMap(map: Map<*, *>): ScheduleRecord? = try {
            val obj = JSONObject()
            for ((k, v) in map) {
                if (k is String && v != null) {
                    when (v) {
                        is Map<*, *> -> obj.put(k, JSONObject(v))
                        is List<*> -> obj.put(k, JSONArray(v))
                        else -> obj.put(k, v)
                    }
                }
            }
            fromJson(obj)
        } catch (_: Throwable) {
            null
        }
    }
}

enum class ReconcileReason { SYNC, BOOT, PACKAGE_REPLACED, TIME_CHANGED }

data class AlarmRegistration(val scheduleId: String, val requestCode: Int, val triggerAtMs: Long)
data class AlarmCancellation(val scheduleId: String, val requestCode: Int)

data class ReconcilePlan(
    val records: List<ScheduleRecord>,
    val alarmsToSet: List<AlarmRegistration>,
    val alarmsToCancel: List<AlarmCancellation>,
    val runNowIds: List<String>,
)

interface AlarmScheduler {
    fun canScheduleExact(): Boolean
    fun setExact(scheduleId: String, requestCode: Int, triggerAtMs: Long)
    fun cancel(scheduleId: String, requestCode: Int)
}

/**
 * Pure, Android-free schedule calculation, DST handling, boot missed-run
 * catch-up (<1h runs once, >=1h marked missed), and alarm registration planner.
 */
object ScheduleLogic {
    const val BOOT_CATCHUP_WINDOW_MS = 60L * 60L * 1000L

    fun parseDate(iso: String): LocalDate? = try {
        LocalDate.parse(iso.trim())
    } catch (_: Throwable) {
        null
    }

    /** Stable positive AlarmManager PendingIntent request code for [scheduleId]. */
    fun requestCodeFor(scheduleId: String): Int {
        var h = 0x811c9dc5.toInt()
        for (ch in scheduleId) {
            h = h xor ch.code
            h *= 0x01000193
        }
        return (h and 0x3fffffff) + 20_000
    }

    fun matchesDay(record: ScheduleRecord, date: LocalDate, anchor: LocalDate): Boolean = when (record.repeat) {
        "once" -> date == anchor
        "daily" -> true
        "weekdays" -> date.dayOfWeek.value in 1..5
        "weekly" -> {
            val allowed = record.weekdays.filter { it in 1..7 }
            if (allowed.isEmpty()) date.dayOfWeek == anchor.dayOfWeek
            else date.dayOfWeek.value in allowed
        }
        "monthly" -> date.dayOfMonth == minOf(record.dayOfMonth ?: anchor.dayOfMonth, date.lengthOfMonth())
        "customDays" -> {
            val allowed = record.weekdays.filter { it in 1..7 }
            if (allowed.isEmpty()) date.dayOfWeek == anchor.dayOfWeek
            else date.dayOfWeek.value in allowed
        }
        else -> false
    }

    /**
     * Computes the next fire timestamp strictly after [nowMs] in [zone],
     * resolving DST spring-forward gaps and fall-back overlaps via [ZonedDateTime].
     */
    fun nextRunAtMs(record: ScheduleRecord, nowMs: Long, zone: ZoneId): Long? {
        if (!record.enabled) return null
        val anchor = parseDate(record.date) ?: return null
        val time = LocalTime.of(record.hour.coerceIn(0, 23), record.minute.coerceIn(0, 59))

        if (record.repeat == "once") {
            val target = ZonedDateTime.of(anchor, time, zone).withEarlierOffsetAtOverlap().toInstant().toEpochMilli()
            return target.takeIf { it > nowMs }
        }

        val today = Instant.ofEpochMilli(nowMs).atZone(zone).toLocalDate()
        // A recurrence has no date field.  Its old anchor remains useful as a
        // default weekday/day-of-month, but never delays its next occurrence.
        val start = today
        val baseOffset = -1L
        for (offset in baseOffset..400L) {
            val candidate = start.plusDays(offset)
            if (!matchesDay(record, candidate, anchor)) continue
            val candidateMs = ZonedDateTime.of(candidate, time, zone)
                .withEarlierOffsetAtOverlap()
                .toInstant()
                .toEpochMilli()
            if (candidateMs > nowMs) return candidateMs
        }
        return null
    }

    /**
     * Reconciles persisted [current] schedules (and optional [previousIds] to
     * cancel deleted schedules) for [reason] at [nowMs] in [zone].
     */
    fun reconcile(
        current: List<ScheduleRecord>,
        reason: ReconcileReason,
        nowMs: Long,
        zone: ZoneId,
        previousIds: Set<String> = emptySet(),
    ): ReconcilePlan {
        val updated = ArrayList<ScheduleRecord>(current.size)
        val toSet = ArrayList<AlarmRegistration>()
        val toCancel = ArrayList<AlarmCancellation>()
        val runNow = ArrayList<String>()

        val currentIds = current.map { it.id }.toSet()
        for (removedId in previousIds) {
            if (removedId !in currentIds) {
                toCancel += AlarmCancellation(removedId, requestCodeFor(removedId))
            }
        }

        for (record in current) {
            val reqCode = requestCodeFor(record.id)
            if (!record.enabled) {
                updated += record.copy(nextRunAtMs = null)
                toCancel += AlarmCancellation(record.id, reqCode)
                continue
            }

            val due = record.nextRunAtMs
            if (reason == ReconcileReason.BOOT && due != null && due <= nowMs) {
                var latestDue: Long = due
                if (record.repeat != "once") {
                    var probe = latestDue
                    repeat(400) {
                        val after = nextRunAtMs(record, probe, zone) ?: return@repeat
                        if (after > nowMs) return@repeat
                        latestDue = after
                        probe = after
                    }
                }
                val lateMs = nowMs - latestDue
                val futureNext = if (record.repeat == "once") null else nextRunAtMs(record, nowMs, zone)
                val stayEnabled = record.repeat != "once" && futureNext != null
                if (lateMs < BOOT_CATCHUP_WINDOW_MS) {
                    runNow += record.id
                    val rec = record.copy(enabled = stayEnabled, nextRunAtMs = futureNext)
                    updated += rec
                    if (stayEnabled && futureNext != null) {
                        toSet += AlarmRegistration(record.id, reqCode, futureNext)
                    } else {
                        toCancel += AlarmCancellation(record.id, reqCode)
                    }
                } else {
                    val rec = record.copy(
                        enabled = stayEnabled,
                        nextRunAtMs = futureNext,
                        lastRunAtMs = latestDue,
                        lastStatus = "missed",
                        lastResult = "missed while phone was off",
                    )
                    updated += rec
                    if (stayEnabled && futureNext != null) {
                        toSet += AlarmRegistration(record.id, reqCode, futureNext)
                    } else {
                        toCancel += AlarmCancellation(record.id, reqCode)
                    }
                }
                continue
            }

            val next = nextRunAtMs(record, nowMs, zone)
            if (next != null) {
                updated += record.copy(nextRunAtMs = next)
                toSet += AlarmRegistration(record.id, reqCode, next)
            } else {
                // Past `once` schedule with no future occurrence.
                val rec = if (record.repeat == "once") record.copy(enabled = false, nextRunAtMs = null)
                else record.copy(nextRunAtMs = null)
                updated += rec
                toCancel += AlarmCancellation(record.id, reqCode)
            }
        }

        return ReconcilePlan(updated, toSet, toCancel, runNow)
    }

    /** Advances a schedule right when its alarm fires at [nowMs]. */
    fun onAlarmFired(record: ScheduleRecord, nowMs: Long, zone: ZoneId): ScheduleRecord {
        if (record.repeat == "once") {
            return record.copy(enabled = false, nextRunAtMs = null, lastStatus = "running", lastRunAtMs = nowMs)
        }
        val next = nextRunAtMs(record, nowMs, zone)
        return record.copy(nextRunAtMs = next, lastStatus = "running", lastRunAtMs = nowMs)
    }

    fun applyPlan(plan: ReconcilePlan, scheduler: AlarmScheduler) {
        for (c in plan.alarmsToCancel) scheduler.cancel(c.scheduleId, c.requestCode)
        for (s in plan.alarmsToSet) scheduler.setExact(s.scheduleId, s.requestCode, s.triggerAtMs)
    }
}

/** Atomic JSON file storage in `filesDir/scheduled_tasks.json`. */
class ScheduledTaskStore(private val file: File) {
    @Synchronized
    fun load(): List<ScheduleRecord> {
        if (!file.isFile) return emptyList()
        return try {
            val root = JSONObject(file.readText(Charsets.UTF_8))
            val arr = root.optJSONArray("tasks") ?: return emptyList()
            val out = ArrayList<ScheduleRecord>(arr.length())
            val seen = HashSet<String>()
            for (i in 0 until arr.length()) {
                val obj = arr.optJSONObject(i) ?: continue
                val rec = ScheduleRecord.fromJson(obj) ?: continue
                if (seen.add(rec.id)) out += rec
            }
            out
        } catch (_: Throwable) {
            emptyList()
        }
    }

    @Synchronized
    fun save(records: List<ScheduleRecord>) {
        try {
            file.parentFile?.mkdirs()
            val root = JSONObject().apply {
                put("version", 1)
                put("tasks", JSONArray(records.map { it.toJson() }))
            }
            val tmp = File(file.parentFile, "${file.name}.tmp")
            tmp.writeText(root.toString(), Charsets.UTF_8)
            if (!tmp.renameTo(file)) {
                file.writeText(root.toString(), Charsets.UTF_8)
                tmp.delete()
            }
        } catch (_: Throwable) {
        }
    }
}

class AndroidAlarmScheduler(private val context: Context) : AlarmScheduler {
    private val alarmManager = context.getSystemService(AlarmManager::class.java)

    override fun canScheduleExact(): Boolean {
        val am = alarmManager ?: return false
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) am.canScheduleExactAlarms() else true
    }

    override fun setExact(scheduleId: String, requestCode: Int, triggerAtMs: Long) {
        val am = alarmManager ?: return
        val pi = pendingIntent(scheduleId, requestCode)
        try {
            if (canScheduleExact()) {
                am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAtMs, pi)
            } else {
                am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAtMs, pi)
            }
        } catch (_: SecurityException) {
            am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAtMs, pi)
        }
    }

    override fun cancel(scheduleId: String, requestCode: Int) {
        alarmManager?.cancel(pendingIntent(scheduleId, requestCode))
    }

    private fun pendingIntent(scheduleId: String, requestCode: Int): PendingIntent {
        val intent = Intent(context, ScheduledTaskReceiver::class.java).apply {
            action = ScheduledTaskManager.ACTION_ALARM
            data = Uri.parse("tl-schedule://alarm/$scheduleId")
            putExtra(ScheduledTaskManager.EXTRA_SCHEDULE_ID, scheduleId)
        }
        return PendingIntent.getBroadcast(
            context,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }
}

/**
 * Process-wide coordinator for scheduled tasks: storage, AlarmManager
 * registration, lock-screen wake/unlock notifications, and headless/foreground
 * execution via [PlatformBridge] -> Dart `HomeAgent`.
 */
object ScheduledTaskManager {
    private const val TAG = "ScheduledTasks"
    const val ACTION_ALARM = "com.zouriel.terminal_launcher.SCHEDULED_TASK_ALARM"
    const val EXTRA_SCHEDULE_ID = "schedule_id"
    const val EXTRA_CATCHUP = "boot_catchup"

    const val CHANNEL_ID = "scheduled_tasks"
    const val UNLOCK_CHANNEL_ID = "scheduled_tasks_unlock"
    private const val FGS_NOTIFICATION_ID = 7820
    private const val UNLOCK_NOTIFICATION_ID = 7821

    private val mainHandler = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor { r ->
        Thread(r, "scheduled-task-runner").apply { isDaemon = true }
    }

    /** Non-null while a scheduled task is actively executing; read by `phone unlock`. */
    @Volatile
    var activeTaskTitle: String? = null

    /** Callback set by [PlatformBridge] so Dart reloads schedules when status changes. */
    @Volatile
    var onChanged: (() -> Unit)? = null

    private fun store(context: Context) =
        ScheduledTaskStore(File(context.applicationContext.filesDir, "scheduled_tasks.json"))

    fun load(context: Context): List<ScheduleRecord> = store(context).load()

    fun canScheduleExactAlarms(context: Context): Boolean =
        AndroidAlarmScheduler(context.applicationContext).canScheduleExact()

    /** Syncs schedules edited in Flutter Settings and updates exact alarms. */
    fun syncFromDart(context: Context, rawList: List<Map<*, *>>): List<ScheduleRecord> {
        val app = context.applicationContext
        val s = store(app)
        val previous = s.load()
        val prevById = previous.associateBy { it.id }
        val incoming = rawList.mapNotNull { map ->
            val parsed = ScheduleRecord.fromMap(map) ?: return@mapNotNull null
            val old = prevById[parsed.id]
            // Preserve runtime lastRun fields if Dart had an older snapshot.
            if (old != null && parsed.lastRunAtMs == null && old.lastRunAtMs != null) {
                parsed.copy(
                    lastRunAtMs = old.lastRunAtMs,
                    lastStatus = old.lastStatus,
                    lastResult = old.lastResult,
                )
            } else parsed
        }
        val plan = ScheduleLogic.reconcile(
            current = incoming,
            reason = ReconcileReason.SYNC,
            nowMs = System.currentTimeMillis(),
            zone = ZoneId.systemDefault(),
            previousIds = prevById.keys,
        )
        s.save(plan.records)
        ScheduleLogic.applyPlan(plan, AndroidAlarmScheduler(app))
        return plan.records
    }

    /** Re-registers alarms on boot, app update, or clock/timezone change. */
    fun handleSystemEvent(context: Context, reason: ReconcileReason) {
        val app = context.applicationContext
        val s = store(app)
        val existing = s.load()
        if (existing.isEmpty()) return
        val now = System.currentTimeMillis()
        val plan = ScheduleLogic.reconcile(
            current = existing,
            reason = reason,
            nowMs = now,
            zone = ZoneId.systemDefault(),
        )
        s.save(plan.records)
        val scheduler = AndroidAlarmScheduler(app)
        ScheduleLogic.applyPlan(plan, scheduler)
        onChanged?.invoke()

        if (reason == ReconcileReason.BOOT && plan.runNowIds.isNotEmpty()) {
            // Schedule an immediate exact alarm (now + 1.5s) for <1h late boot
            // catch-up runs so execution runs under Android 12-15 exact-alarm FGS exemption.
            plan.runNowIds.forEachIndexed { idx, id ->
                val catchUpCode = ScheduleLogic.requestCodeFor("$id:boot-catchup")
                val intent = Intent(app, ScheduledTaskReceiver::class.java).apply {
                    action = ACTION_ALARM
                    data = Uri.parse("tl-schedule://catchup/$id")
                    putExtra(EXTRA_SCHEDULE_ID, id)
                    putExtra(EXTRA_CATCHUP, true)
                }
                val pi = PendingIntent.getBroadcast(
                    app,
                    catchUpCode,
                    intent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                )
                val am = app.getSystemService(AlarmManager::class.java)
                val at = now + 1500L + idx * 500L
                try {
                    if (scheduler.canScheduleExact()) {
                        am?.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pi)
                    } else {
                        am?.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pi)
                    }
                } catch (_: Throwable) {
                    enqueueRun(app, id, fromAlarm = false)
                }
            }
        }
    }

    /** Entry point when an alarm fires or the user taps "Run now" in Settings. */
    fun enqueueRun(context: Context, scheduleId: String, fromAlarm: Boolean) {
        val app = context.applicationContext
        val pm = app.getSystemService(PowerManager::class.java)
        val handoffLock = pm?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "${app.packageName}:sched-handoff")?.apply {
            setReferenceCounted(false)
            acquire(60_000L)
        }

        val s = store(app)
        val records = s.load().toMutableList()
        val idx = records.indexOfFirst { it.id == scheduleId }
        if (idx < 0) {
            handoffLock?.let { if (it.isHeld) it.release() }
            return
        }
        val current = records[idx]
        if (fromAlarm && !current.enabled) {
            handoffLock?.let { if (it.isHeld) it.release() }
            return
        }

        val now = System.currentTimeMillis()
        val zone = ZoneId.systemDefault()
        val updated = if (fromAlarm) {
            ScheduleLogic.onAlarmFired(current, now, zone)
        } else {
            current.copy(lastStatus = "running", lastRunAtMs = now)
        }
        records[idx] = updated
        s.save(records)
        if (fromAlarm) {
            val reqCode = ScheduleLogic.requestCodeFor(updated.id)
            val scheduler = AndroidAlarmScheduler(app)
            if (updated.enabled && updated.nextRunAtMs != null) {
                scheduler.setExact(updated.id, reqCode, updated.nextRunAtMs)
            } else {
                scheduler.cancel(updated.id, reqCode)
            }
        }
        onChanged?.invoke()

        // Try foreground service for maximum OS priority; fall back seamlessly to
        // wake-locked background worker if restricted by OEM/OS background rules.
        var startedService = false
        try {
            val svcIntent = Intent(app, ScheduledTaskService::class.java)
                .putExtra(EXTRA_SCHEDULE_ID, scheduleId)
            ContextCompatStart.startForeground(app, svcIntent)
            startedService = true
        } catch (e: Throwable) {
            Log.w(TAG, "FGS start restricted, running on wake-locked executor: ${e.javaClass.simpleName}")
        }
        if (!startedService) {
            worker.execute {
                try {
                    executeScheduleBlocking(app, scheduleId)
                } finally {
                    handoffLock?.let { if (it.isHeld) it.release() }
                }
            }
        } else {
            mainHandler.postDelayed({ handoffLock?.let { if (it.isHeld) it.release() } }, 5_000L)
        }
    }

    internal fun executeScheduleBlocking(context: Context, scheduleId: String) {
        val app = context.applicationContext
        val record = store(app).load().firstOrNull { it.id == scheduleId } ?: return
        val title = record.displayTitle
        val pm = app.getSystemService(PowerManager::class.java)
        val cpuLock = pm?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "${app.packageName}:sched-run")?.apply {
            setReferenceCounted(false)
            acquire(15L * 60L * 1000L)
        }

        activeTaskTitle = title
        ensureChannels(app)
        postStatusNotification(app, record.id, "Scheduled: $title", "Starting…", ongoing = true)
        wakeScreenIfOff(app)

        var ok = false
        var summary = "failed"
        try {
            val bridgeFuture = CompletableFuture<PlatformBridge>()
            mainHandler.post {
                try {
                    val (_, bridge) = MainActivity.ensureEngine(app)
                    bridgeFuture.complete(bridge)
                } catch (t: Throwable) {
                    bridgeFuture.completeExceptionally(t)
                }
            }
            val bridge = bridgeFuture.get(30, TimeUnit.SECONDS)
            val runResult = bridge.invokeScheduledTaskInDart(record.toMap(), timeoutMs = 12L * 60L * 1000L)
            ok = runResult.first
            summary = oneLineSummary(runResult.second, fallback = if (ok) "completed" else "failed")
        } catch (t: Throwable) {
            ok = false
            summary = oneLineSummary(t.message ?: t.javaClass.simpleName, fallback = "timed out")
        } finally {
            activeTaskTitle = null
            cancelUnlockNeededNotification(app)
            cpuLock?.let { if (it.isHeld) it.release() }
        }

        val finishMs = System.currentTimeMillis()
        val s = store(app)
        val latest = s.load().toMutableList()
        val pos = latest.indexOfFirst { it.id == scheduleId }
        if (pos >= 0) {
            latest[pos] = latest[pos].copy(
                lastRunAtMs = finishMs,
                lastStatus = if (ok) "done" else "failed",
                lastResult = summary,
            )
            s.save(latest)
        }
        onChanged?.invoke()

        val statusWord = if (ok) "done" else "failed"
        postStatusNotification(
            app,
            record.id,
            "Scheduled: $title ($statusWord)",
            summary,
            ongoing = false,
        )
    }

    /** Wakes the display when the screen is off so Linux/accessibility steps can run. */
    private fun wakeScreenIfOff(context: Context) {
        val pm = context.getSystemService(PowerManager::class.java)
        if (pm?.isInteractive == true) return
        try {
            @Suppress("DEPRECATION")
            val screenLock = pm?.newWakeLock(
                PowerManager.SCREEN_BRIGHT_WAKE_LOCK or PowerManager.ACQUIRE_CAUSES_WAKEUP,
                "${context.packageName}:sched-screen-wake",
            )
            screenLock?.acquire(4_000L)
        } catch (_: Throwable) {
        }
        try {
            PhoneUnlockActivity.launch(context, dismiss = false)
        } catch (_: Throwable) {
        }
    }

    /** Posted by `PhoneUnlock` when a scheduled task hits a locked keyguard. */
    fun notifyUnlockNeeded(context: Context, taskTitle: String) {
        ensureChannels(context)
        val nm = context.getSystemService(NotificationManager::class.java) ?: return
        val open = PendingIntent.getActivity(
            context,
            UNLOCK_NOTIFICATION_ID,
            Intent(context, PhoneUnlockActivity::class.java)
                .putExtra("dismiss", true)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val n = NotificationCompat.Builder(context, UNLOCK_CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_terminal)
            .setContentTitle("Scheduled: $taskTitle needs you to unlock")
            .setContentText("Unlock your phone within 10 minutes so the scheduled task can continue.")
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_ALARM)
            .setOngoing(true)
            .setContentIntent(open)
            .build()
        try {
            nm.notify(UNLOCK_NOTIFICATION_ID, n)
        } catch (_: Throwable) {
        }
    }

    fun notifyUnlockTimedOut(context: Context, taskTitle: String) {
        cancelUnlockNeededNotification(context)
        ensureChannels(context)
        val nm = context.getSystemService(NotificationManager::class.java) ?: return
        val n = NotificationCompat.Builder(context, UNLOCK_CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_terminal)
            .setContentTitle("Scheduled: $taskTitle gave up")
            .setContentText("Phone stayed locked for 10 minutes.")
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
            .setAutoCancel(true)
            .build()
        try {
            nm.notify(UNLOCK_NOTIFICATION_ID + 1, n)
        } catch (_: Throwable) {
        }
    }

    fun cancelUnlockNeededNotification(context: Context) {
        try {
            context.getSystemService(NotificationManager::class.java)?.cancel(UNLOCK_NOTIFICATION_ID)
        } catch (_: Throwable) {
        }
    }

    internal fun ensureChannels(context: Context) {
        val nm = context.getSystemService(NotificationManager::class.java) ?: return
        if (nm.getNotificationChannel(CHANNEL_ID) == null) {
            nm.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID,
                    "Scheduled tasks",
                    NotificationManager.IMPORTANCE_DEFAULT,
                ).apply {
                    description = "Start and completion notices for scheduled agent tasks"
                },
            )
        }
        if (nm.getNotificationChannel(UNLOCK_CHANNEL_ID) == null) {
            nm.createNotificationChannel(
                NotificationChannel(
                    UNLOCK_CHANNEL_ID,
                    "Scheduled task unlock prompts",
                    NotificationManager.IMPORTANCE_HIGH,
                ).apply {
                    description = "Shown when a scheduled task needs you to unlock the phone"
                },
            )
        }
    }

    internal fun buildFgsNotification(context: Context): Notification {
        ensureChannels(context)
        val open = PendingIntent.getActivity(
            context,
            0,
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val label = activeTaskTitle ?: "scheduled task"
        return Notification.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_terminal)
            .setContentTitle("Scheduled: $label")
            .setContentText("Running in the background…")
            .setOngoing(true)
            .setContentIntent(open)
            .build()
    }

    private fun postStatusNotification(
        context: Context,
        scheduleId: String,
        title: String,
        body: String,
        ongoing: Boolean,
    ) {
        val nm = context.getSystemService(NotificationManager::class.java) ?: return
        val notifId = 7900 + (ScheduleLogic.requestCodeFor(scheduleId) % 900)
        val open = PendingIntent.getActivity(
            context,
            notifId,
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val n = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_terminal)
            .setContentTitle(title)
            .setContentText(body)
            .setOngoing(ongoing)
            .setAutoCancel(!ongoing)
            .setContentIntent(open)
            .build()
        try {
            nm.notify(notifId, n)
        } catch (_: Throwable) {
        }
    }

    private fun oneLineSummary(text: String, fallback: String): String {
        val line = text.lineSequence().map { it.trim() }.lastOrNull { it.isNotEmpty() }
            ?: text.replace(Regex("\\s+"), " ").trim()
        if (line.isEmpty()) return fallback
        return if (line.length <= 120) line else "${line.take(119)}…"
    }

    private object ContextCompatStart {
        fun startForeground(context: Context, intent: Intent) {
            context.startForegroundService(intent)
        }
    }

    fun executeOnWorker(block: () -> Unit) = worker.execute(block)

    fun openExactAlarmSettings(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return true
        return try {
            context.startActivity(
                Intent(
                    Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM,
                    Uri.parse("package:${context.packageName}"),
                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            true
        } catch (_: Throwable) {
            false
        }
    }
}

class ScheduledTaskReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        when (action) {
            ScheduledTaskManager.ACTION_ALARM -> {
                val id = intent.getStringExtra(ScheduledTaskManager.EXTRA_SCHEDULE_ID).orEmpty()
                if (id.isNotEmpty()) {
                    val catchUp = intent.getBooleanExtra(ScheduledTaskManager.EXTRA_CATCHUP, false)
                    ScheduledTaskManager.enqueueRun(context, id, fromAlarm = !catchUp)
                }
            }
            Intent.ACTION_BOOT_COMPLETED -> {
                ScheduledTaskManager.handleSystemEvent(context, ReconcileReason.BOOT)
                SelfUpdate.scheduleDaily(context)
            }
            Intent.ACTION_MY_PACKAGE_REPLACED -> {
                ScheduledTaskManager.handleSystemEvent(context, ReconcileReason.PACKAGE_REPLACED)
                SelfUpdate.scheduleDaily(context)
            }
            Intent.ACTION_TIME_CHANGED,
            Intent.ACTION_TIMEZONE_CHANGED,
            AlarmManager.ACTION_SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED ->
                ScheduledTaskManager.handleSystemEvent(context, ReconcileReason.TIME_CHANGED)
        }
    }
}

class ScheduledTaskService : Service() {
    @Volatile
    private var activeRuns = 0

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val scheduleId = intent?.getStringExtra(ScheduledTaskManager.EXTRA_SCHEDULE_ID).orEmpty()
        try {
            val n = ScheduledTaskManager.buildFgsNotification(this)
            if (Build.VERSION.SDK_INT >= 34) {
                startForeground(7820, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
            } else {
                startForeground(7820, n)
            }
        } catch (_: Throwable) {
            // Even if Android denies foreground elevation, the worker holds a wake lock.
        }
        if (scheduleId.isEmpty()) {
            if (activeRuns == 0) stopSelf(startId)
            return START_NOT_STICKY
        }
        synchronized(this) { activeRuns++ }
        ScheduledTaskManager.executeOnWorker {
            try {
                ScheduledTaskManager.executeScheduleBlocking(applicationContext, scheduleId)
            } finally {
                val remaining = synchronized(this@ScheduledTaskService) { --activeRuns }
                if (remaining <= 0) stopSelf()
            }
        }
        return START_NOT_STICKY
    }
}
