package com.zouriel.terminal_launcher

import java.time.Instant
import java.time.LocalDate
import java.time.YearMonth
import java.time.ZoneId
import java.time.ZoneOffset

/**
 * Which days of a month an event instance covers, for the home calendar's
 * dots. Pure (no Android), so it is unit tested on the JVM.
 *
 * Timed instances cover every local day from their start to just before their
 * end (an event ending exactly at midnight doesn't mark the next day; a
 * zero-length one marks its start day). All-day instances are stored as UTC
 * midnights with an exclusive end, so their days are read in UTC, whatever
 * [zone] is: a 1 Dec all-day event is 1 Dec in UTC+5 and in UTC-8 alike.
 */
object CalendarDays {
    private const val DAY_MS = 24L * 60 * 60 * 1000

    fun daysInMonth(
        beginMillis: Long,
        endMillis: Long,
        allDay: Boolean,
        zone: ZoneId,
        year: Int,
        month: Int,
    ): Set<Int> {
        val dateZone: ZoneId = if (allDay) ZoneOffset.UTC else zone
        val first = date(beginMillis, dateZone)
        val lastMillis = when {
            allDay -> maxOf(beginMillis, endMillis - DAY_MS)
            endMillis > beginMillis -> endMillis - 1
            else -> beginMillis
        }
        val last = date(lastMillis, dateZone)
        val ym = YearMonth.of(year, month)
        val from = maxOf(first, ym.atDay(1))
        val to = minOf(last, ym.atEndOfMonth())
        if (from.isAfter(to)) return emptySet()
        return (from.dayOfMonth..to.dayOfMonth).toSet()
    }

    /** The union of [daysInMonth] over many instances, sorted. */
    fun daysWithEvents(
        instances: Iterable<Triple<Long, Long, Boolean>>,
        zone: ZoneId,
        year: Int,
        month: Int,
    ): List<Int> {
        val days = sortedSetOf<Int>()
        for ((begin, end, allDay) in instances) days += daysInMonth(begin, end, allDay, zone, year, month)
        return days.toList()
    }

    /**
     * The window to ask the provider for: the month in [zone], widened by a
     * day each side so all-day instances (UTC) near the edges are included.
     */
    fun queryWindow(zone: ZoneId, year: Int, month: Int): Pair<Long, Long> {
        val ym = YearMonth.of(year, month)
        val start = ym.atDay(1).atStartOfDay(zone).toInstant().toEpochMilli() - DAY_MS
        val end = ym.plusMonths(1).atDay(1).atStartOfDay(zone).toInstant().toEpochMilli() + DAY_MS
        return start to end
    }

    private fun date(millis: Long, zone: ZoneId): LocalDate = Instant.ofEpochMilli(millis).atZone(zone).toLocalDate()
}
