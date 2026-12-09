package dev.abdullah.aithra

/**
 * The calendar provider stores a recurring event's length as an RFC 5545
 * duration in `DURATION` and leaves `DTEND` empty.
 * https://developer.android.com/reference/android/provider/CalendarContract.Events#DURATION
 */
object CalendarDuration {
    // The T is optional because the provider itself writes seconds as "P3600S".
    private val shape = Regex("""^([+-])?P(?:(\d+)W)?(?:(\d+)D)?(?:T?(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?$""")

    fun parseMillis(text: String): Long {
        val m = requireNotNull(shape.matchEntire(text)) { "Not an RFC 5545 duration: $text" }
        fun part(i: Int) = m.groupValues[i].ifEmpty { "0" }.toLong()
        val seconds = part(2) * 604800 + part(3) * 86400 + part(4) * 3600 + part(5) * 60 + part(6)
        return (if (m.groupValues[1] == "-") -seconds else seconds) * 1000
    }

    /** All-day events must give their length in whole days; others in seconds. */
    fun format(millis: Long, allDay: Boolean): String {
        val seconds = millis / 1000
        return if (allDay) {
            require(seconds % 86400 == 0L) { "An all-day event lasts whole days." }
            "P${seconds / 86400}D"
        } else {
            "P${seconds}S"
        }
    }
}
