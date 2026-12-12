package com.zouriel.terminal_launcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDateTime
import java.time.ZoneOffset
import java.time.ZoneId

class ScheduledTasksTest {
    private fun at(y: Int, m: Int, d: Int, h: Int, min: Int): Long =
        LocalDateTime.of(y, m, d, h, min).atZone(ZoneOffset.UTC).toInstant().toEpochMilli()

    @Test
    fun `reconcile registers future alarm and cancels disabled one`() {
        val enabled = ScheduleRecord(id = "enabled", prompt = "work", date = "2026-03-06", hour = 9, minute = 0, repeat = "daily")
        val disabled = enabled.copy(id = "disabled", enabled = false)
        val plan = ScheduleLogic.reconcile(listOf(enabled, disabled), ReconcileReason.SYNC, at(2026, 3, 6, 8, 0), ZoneOffset.UTC)
        assertEquals(listOf("enabled"), plan.alarmsToSet.map { it.scheduleId })
        assertTrue(plan.alarmsToCancel.any { it.scheduleId == "disabled" })
    }

    @Test
    fun `boot runs recent missed work once and marks older work missed`() {
        val due = at(2026, 3, 6, 9, 0)
        val rec = ScheduleRecord(id = "once", prompt = "work", date = "2026-03-06", hour = 9, minute = 0, nextRunAtMs = due)
        val recent = ScheduleLogic.reconcile(listOf(rec), ReconcileReason.BOOT, due + 30 * 60_000L, ZoneOffset.UTC)
        assertEquals(listOf("once"), recent.runNowIds)
        val old = ScheduleLogic.reconcile(listOf(rec), ReconcileReason.BOOT, due + 60 * 60_000L, ZoneOffset.UTC)
        assertEquals("missed", old.records.single().lastStatus)
    }

    @Test
    fun `monthly clamps 31st to the last day including leap February`() {
        val monthly = ScheduleRecord(id = "monthly", prompt = "work", date = "2026-01-31", hour = 9, minute = 0, repeat = "monthly", dayOfMonth = 31)
        assertEquals(at(2026, 2, 28, 9, 0), ScheduleLogic.nextRunAtMs(monthly, at(2026, 2, 27, 12, 0), ZoneOffset.UTC))
        assertEquals(at(2028, 2, 29, 9, 0), ScheduleLogic.nextRunAtMs(monthly.copy(date = "2028-01-31"), at(2028, 2, 28, 12, 0), ZoneOffset.UTC))
    }

    @Test
    fun `custom days and DST wall time are calculated in the selected zone`() {
        val custom = ScheduleRecord(id = "custom", prompt = "work", date = "2026-03-06", hour = 9, minute = 0, repeat = "customDays", weekdays = listOf(1, 3, 5))
        assertEquals(at(2026, 3, 9, 9, 0), ScheduleLogic.nextRunAtMs(custom, at(2026, 3, 6, 10, 0), ZoneOffset.UTC))
        val zone = ZoneId.of("America/New_York")
        val daily = ScheduleRecord(id = "dst", prompt = "work", date = "2026-03-07", hour = 9, minute = 0, repeat = "daily")
        val now = LocalDateTime.of(2026, 3, 7, 12, 0).atZone(zone).toInstant().toEpochMilli()
        val next = ScheduleLogic.nextRunAtMs(daily, now, zone)!!
        assertEquals(9, java.time.Instant.ofEpochMilli(next).atZone(zone).hour)
        assertEquals(8, java.time.Instant.ofEpochMilli(next).atZone(zone).dayOfMonth)
    }

    @Test
    fun `legacy multi-day weekly record migrates to custom days`() {
        val json = org.json.JSONObject("""{"id":"old","prompt":"work","date":"2026-03-06","hour":9,"minute":0,"repeat":"weekly","weekdays":[1,3,5]}""")
        val record = ScheduleRecord.fromJson(json)!!
        assertEquals("customDays", record.repeat)
        assertEquals(listOf(1, 3, 5), record.weekdays)
    }
}
