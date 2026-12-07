package dev.abdullah.aithra

import android.content.Intent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
class ToolIntentsTest {
    @Test
    fun alarmIntentCarriesTimeLabelAndDays() {
        val intent = ToolIntents.build(
            mapOf(
                "action" to "android.intent.action.SET_ALARM",
                "extras" to mapOf(
                    "android.intent.extra.alarm.HOUR" to 7,
                    "android.intent.extra.alarm.MINUTES" to 30,
                    "android.intent.extra.alarm.MESSAGE" to "Gym",
                    "android.intent.extra.alarm.DAYS" to listOf(2, 4),
                ),
            ),
        )
        assertEquals("android.intent.action.SET_ALARM", intent.action)
        assertEquals(7, intent.getIntExtra("android.intent.extra.alarm.HOUR", -1))
        assertEquals("Gym", intent.getStringExtra("android.intent.extra.alarm.MESSAGE"))
        assertEquals(arrayListOf(2, 4), intent.getIntegerArrayListExtra("android.intent.extra.alarm.DAYS"))
    }

    @Test
    fun calendarInsertCarriesLongTimesAndUri() {
        val begin = 1_800_000_000_000L
        val intent = ToolIntents.build(
            mapOf(
                "action" to Intent.ACTION_INSERT,
                "uri" to "content://com.android.calendar/events",
                "extras" to mapOf("title" to "Lunch", "beginTime" to begin, "hasAlarm" to 1),
            ),
        )
        assertEquals("content://com.android.calendar/events", intent.data.toString())
        assertEquals(begin, intent.getLongExtra("beginTime", 0))
        assertEquals(1, intent.getIntExtra("hasAlarm", 0))
    }

    @Test
    fun shareIsWrappedInAChooser() {
        val intent = ToolIntents.build(
            mapOf(
                "action" to Intent.ACTION_SEND,
                "type" to "text/plain",
                "extras" to mapOf(Intent.EXTRA_TEXT to "hi"),
                "chooser" to true,
            ),
        )
        assertEquals(Intent.ACTION_CHOOSER, intent.action)
        @Suppress("DEPRECATION")
        val wrapped = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)!!
        assertTrue(wrapped.type == "text/plain")
    }
}
