package com.zouriel.terminal_launcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.ZoneOffset

class CalendarDaysTest {
    private val plus5: ZoneId = ZoneOffset.ofHours(5)
    private val minus8: ZoneId = ZoneOffset.ofHours(-8)

    private fun at(zone: ZoneId, y: Int, m: Int, d: Int, h: Int = 0, min: Int = 0): Long =
        LocalDateTime.of(y, m, d, h, min).atZone(zone).toInstant().toEpochMilli()

    private fun utcMidnight(y: Int, m: Int, d: Int) = at(ZoneOffset.UTC, y, m, d)

    @Test
    fun `a timed event marks its local day`() {
        val days = CalendarDays.daysInMonth(at(plus5, 2026, 12, 10, 9), at(plus5, 2026, 12, 10, 10), false, plus5, 2026, 12)
        assertEquals(setOf(10), days)
    }

    @Test
    fun `a timed event is read in the device zone, not UTC`() {
        // 23:30 on the 9th in UTC-8 is already the 10th in UTC.
        val days = CalendarDays.daysInMonth(at(minus8, 2026, 12, 9, 23, 30), at(minus8, 2026, 12, 9, 23, 45), false, minus8, 2026, 12)
        assertEquals(setOf(9), days)
    }

    @Test
    fun `a multi-day event marks every day it covers`() {
        val days = CalendarDays.daysInMonth(at(plus5, 2026, 12, 3, 18), at(plus5, 2026, 12, 6, 9), false, plus5, 2026, 12)
        assertEquals(setOf(3, 4, 5, 6), days)
    }

    @Test
    fun `an event ending at midnight does not mark the next day`() {
        val days = CalendarDays.daysInMonth(at(plus5, 2026, 12, 3, 20), at(plus5, 2026, 12, 4, 0), false, plus5, 2026, 12)
        assertEquals(setOf(3), days)
    }

    @Test
    fun `a zero-length event marks its day`() {
        val t = at(plus5, 2026, 12, 15, 12)
        assertEquals(setOf(15), CalendarDays.daysInMonth(t, t, false, plus5, 2026, 12))
    }

    @Test
    fun `an event crossing into the next month marks only this month's part`() {
        val begin = at(plus5, 2026, 11, 29, 10)
        val end = at(plus5, 2026, 12, 2, 10)
        assertEquals(setOf(29, 30), CalendarDays.daysInMonth(begin, end, false, plus5, 2026, 11))
        assertEquals(setOf(1, 2), CalendarDays.daysInMonth(begin, end, false, plus5, 2026, 12))
    }

    @Test
    fun `an event spanning a whole month marks every day of it`() {
        val days = CalendarDays.daysInMonth(at(plus5, 2027, 1, 20), at(plus5, 2027, 3, 5), false, plus5, 2027, 2)
        assertEquals((1..28).toSet(), days)
    }

    @Test
    fun `an event in another month marks nothing`() {
        val days = CalendarDays.daysInMonth(at(plus5, 2026, 10, 3, 9), at(plus5, 2026, 10, 3, 10), false, plus5, 2026, 12)
        assertTrue(days.isEmpty())
    }

    @Test
    fun `an all-day event in UTC+5 stays on its own day`() {
        // Stored as UTC midnights; read locally it would spill into the 2nd.
        val days = CalendarDays.daysInMonth(utcMidnight(2026, 12, 1), utcMidnight(2026, 12, 2), true, plus5, 2026, 12)
        assertEquals(setOf(1), days)
    }

    @Test
    fun `an all-day event in UTC-8 stays on its own day`() {
        // Read locally it would start on 30 November.
        val begin = utcMidnight(2026, 12, 1)
        val end = utcMidnight(2026, 12, 2)
        assertEquals(setOf(1), CalendarDays.daysInMonth(begin, end, true, minus8, 2026, 12))
        assertTrue(CalendarDays.daysInMonth(begin, end, true, minus8, 2026, 11).isEmpty())
    }

    @Test
    fun `a multi-day all-day event across a month edge in UTC-8`() {
        val begin = utcMidnight(2026, 11, 30)
        val end = utcMidnight(2026, 12, 3) // exclusive: 30 Nov, 1 and 2 Dec
        assertEquals(setOf(30), CalendarDays.daysInMonth(begin, end, true, minus8, 2026, 11))
        assertEquals(setOf(1, 2), CalendarDays.daysInMonth(begin, end, true, minus8, 2026, 12))
    }

    @Test
    fun `the union of instances is sorted and unique`() {
        val days = CalendarDays.daysWithEvents(
            listOf(
                Triple(at(plus5, 2026, 12, 20, 9), at(plus5, 2026, 12, 20, 10), false),
                Triple(utcMidnight(2026, 12, 5), utcMidnight(2026, 12, 6), true),
                Triple(at(plus5, 2026, 12, 20, 14), at(plus5, 2026, 12, 21, 1), false),
            ),
            plus5, 2026, 12,
        )
        assertEquals(listOf(5, 20, 21), days)
    }

    @Test
    fun `the query window covers the month plus a day each side`() {
        val (start, end) = CalendarDays.queryWindow(minus8, 2026, 12)
        assertTrue(start <= utcMidnight(2026, 12, 1))
        assertTrue(end >= at(minus8, 2027, 1, 1))
        assertTrue(start < at(minus8, 2026, 12, 1))
    }
}
