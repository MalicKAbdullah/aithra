package dev.abdullah.aithra

import org.junit.Assert.assertEquals
import org.junit.Test

class CalendarDurationTest {
    @Test
    fun parses() {
        assertEquals(3_600_000L, CalendarDuration.parseMillis("P3600S"))
        assertEquals(5_400_000L, CalendarDuration.parseMillis("PT1H30M"))
        assertEquals(86_400_000L, CalendarDuration.parseMillis("P1D"))
        assertEquals(604_800_000L, CalendarDuration.parseMillis("P1W"))
    }

    @Test
    fun formats() {
        assertEquals("P3600S", CalendarDuration.format(3_600_000, false))
        assertEquals("P2D", CalendarDuration.format(172_800_000, true))
    }
}
