package dev.abdullah.aithra

import android.app.NotificationManager
import android.app.role.RoleManager
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.media.AudioManager
import android.os.BatteryManager
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.StatFs
import android.provider.CalendarContract
import android.provider.ContactsContract
import android.telephony.SmsManager
import android.view.KeyEvent
import java.text.DateFormat
import java.util.Date
import java.util.TimeZone
import java.util.concurrent.ConcurrentHashMap

/**
 * Device operations tools call with `device(op, args)`. Each is a small
 * function over a platform API; the Dart tool owns the name, schema and
 * confirmation. Runs off the main thread.
 */
class DeviceOps(private val context: Context) {
    /** Torch state by camera id, kept by the platform's callback (the only way to read it). */
    private val torch = ConcurrentHashMap<String, Boolean>()

    init {
        // Reports each camera's current state right away, then every change,
        // including ones made by other apps.
        context.getSystemService(CameraManager::class.java).registerTorchCallback(
            object : CameraManager.TorchCallback() {
                override fun onTorchModeChanged(cameraId: String, enabled: Boolean) {
                    torch[cameraId] = enabled
                }
            },
            Handler(Looper.getMainLooper()),
        )
    }

    /** Labels of the apps with a launcher icon, without Aithra, sorted. */
    fun appLabels(): List<String> = launchables().keys.sorted()

    /** Launcher apps by label: their package and launch intent. */
    private fun launchables(): Map<String, Pair<String, Intent>> {
        val pm = context.packageManager
        val main = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val out = linkedMapOf<String, Pair<String, Intent>>()
        for (info in pm.queryIntentActivities(main, 0)) {
            if (info.activityInfo.packageName == context.packageName) continue
            val launch = pm.getLaunchIntentForPackage(info.activityInfo.packageName) ?: continue
            out.putIfAbsent(info.loadLabel(pm).toString(), info.activityInfo.packageName to launch)
        }
        return out
    }

    fun run(op: String, args: Map<String, Any?>): OpResult = when (op) {
        "timezone" -> OpResult(true, TimeZone.getDefault().id)
        "flashlight" -> flashlight(args["on"] as Boolean)
        "app.open" -> openApp(args["label"] as String)
        "media.key" -> mediaKey(args["command"] as String)
        "volume.set" -> setVolume((args["percent"] as Number).toInt())
        "volume.restore" -> restoreVolume((args["index"] as Number).toInt())
        "dnd.set" -> doNotDisturb(args["on"] as Boolean)
        "dnd.restore" -> restoreDoNotDisturb((args["filter"] as Number).toInt())
        "dnd.access" -> OpResult(
            context.getSystemService(NotificationManager::class.java).isNotificationPolicyAccessGranted,
            "Whether Aithra may change Do Not Disturb.",
        )
        "device.status" -> status()
        "clipboard.copy" -> {
            val clipboard = context.getSystemService(ClipboardManager::class.java)
            clipboard.setPrimaryClip(ClipData.newPlainText("Aithra", args["text"] as String))
            OpResult(true, "Copied to the clipboard.")
        }
        "calendar.read" -> readCalendar((args["from"] as Number).toLong(), (args["to"] as Number).toLong())
        "calendar.insert" -> insertEvent(args)
        "calendar.delete" -> deleteEvent((args["eventId"] as Number).toLong())
        "sms.canSend" -> OpResult(canSendSms(), if (canSendSms()) "Aithra can send texts." else "Aithra cannot send texts directly.")
        "sms.send" -> sendSms(args["number"] as String, args["text"] as String)
        "contacts.lookup" -> lookupContact(args["name"] as String)
        else -> OpResult(false, "Unknown device operation $op.")
    }

    private fun flashlight(on: Boolean): OpResult {
        val cameras = context.getSystemService(CameraManager::class.java)
        val id = cameras.cameraIdList.firstOrNull {
            cameras.getCameraCharacteristics(it).get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
        } ?: return OpResult(false, "This phone has no flashlight.", problem = "no_flash")
        // The callback reports a camera's state shortly after it is
        // registered; until it has, the state before is unknown and the
        // card offers no undo rather than guess it.
        val was = torch[id]
        cameras.setTorchMode(id, on)
        return OpResult(
            true,
            if (on) "The flashlight is on." else "The flashlight is off.",
            if (was == null) emptyMap() else mapOf("was" to was),
        )
    }

    private fun openApp(label: String): OpResult {
        val (pkg, intent) = launchables()[label] ?: return OpResult(false, "No app named \"$label\" is installed.")
        context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        return OpResult(true, "Opened $label.", mapOf("package" to pkg))
    }

    private fun mediaKey(command: String): OpResult {
        val code = when (command) {
            "play_pause" -> KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE
            "next" -> KeyEvent.KEYCODE_MEDIA_NEXT
            "previous" -> KeyEvent.KEYCODE_MEDIA_PREVIOUS
            else -> return OpResult(false, "Unknown media command $command.")
        }
        val audio = context.getSystemService(AudioManager::class.java)
        audio.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, code))
        audio.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_UP, code))
        return OpResult(true, "Sent $command to the media player.")
    }

    private fun setVolume(percent: Int): OpResult {
        val audio = context.getSystemService(AudioManager::class.java)
        val previous = audio.getStreamVolume(AudioManager.STREAM_MUSIC)
        val max = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
        audio.setStreamVolume(AudioManager.STREAM_MUSIC, Math.round(max * percent / 100f), 0)
        return OpResult(true, "Media volume set to $percent%.", mapOf("previous" to previous))
    }

    private fun restoreVolume(index: Int): OpResult {
        context.getSystemService(AudioManager::class.java).setStreamVolume(AudioManager.STREAM_MUSIC, index, 0)
        return OpResult(true, "Media volume put back.")
    }

    private fun noDndAccess() = OpResult(
        false,
        "Do Not Disturb is not allowed for Aithra yet. The user has to allow Do Not Disturb access for Aithra in Android's settings; " +
            "the app offers them a button for it.",
        problem = "dnd_access",
    )

    // From Android 15 (target SDK 35) setInterruptionFilter manages an implicit
    // AutomaticZenRule owned by the calling app, so turning it off removes only
    // Aithra's rule: Do Not Disturb turned on by the user or another app stays on.
    // https://developer.android.com/about/versions/15/behavior-changes-15
    private fun doNotDisturb(on: Boolean): OpResult {
        val manager = context.getSystemService(NotificationManager::class.java)
        if (!manager.isNotificationPolicyAccessGranted) return noDndAccess()
        val previous = manager.currentInterruptionFilter
        manager.setInterruptionFilter(
            if (on) NotificationManager.INTERRUPTION_FILTER_NONE else NotificationManager.INTERRUPTION_FILTER_ALL,
        )
        return OpResult(
            true,
            if (on) "Do Not Disturb is on."
            else "Aithra's Do Not Disturb is off; Do Not Disturb turned on elsewhere stays on.",
            mapOf("previous" to previous),
        )
    }

    private fun restoreDoNotDisturb(filter: Int): OpResult {
        val manager = context.getSystemService(NotificationManager::class.java)
        if (!manager.isNotificationPolicyAccessGranted) return noDndAccess()
        manager.setInterruptionFilter(filter)
        return OpResult(true, "Do Not Disturb put back.")
    }

    private fun status(): OpResult {
        val battery = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))!!
        val level = battery.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) * 100 / battery.getIntExtra(BatteryManager.EXTRA_SCALE, 100)
        val charging = battery.getIntExtra(BatteryManager.EXTRA_STATUS, -1).let {
            it == BatteryManager.BATTERY_STATUS_CHARGING || it == BatteryManager.BATTERY_STATUS_FULL
        }
        val saver = context.getSystemService(PowerManager::class.java).isPowerSaveMode
        val freeGb = StatFs(Environment.getDataDirectory().path).availableBytes / 1e9
        return OpResult(
            true,
            "Battery $level%, ${if (charging) "charging" else "not charging"}, power saver ${if (saver) "on" else "off"}; " +
                "%.1f GB of storage free.".format(freeGb),
            mapOf("battery" to level, "charging" to charging, "saver" to saver, "freeGb" to freeGb),
        )
    }

    private fun readCalendar(from: Long, to: Long): OpResult {
        val format = DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT)
        val lines = mutableListOf<String>()
        CalendarContract.Instances.query(
            context.contentResolver,
            arrayOf(CalendarContract.Instances.TITLE, CalendarContract.Instances.BEGIN, CalendarContract.Instances.END, CalendarContract.Instances.EVENT_LOCATION),
            from,
            to,
        ).use { c ->
            while (c.moveToNext()) {
                val where = c.getString(3).orEmpty()
                lines += "${format.format(Date(c.getLong(1)))} to ${format.format(Date(c.getLong(2)))}: ${c.getString(0)}" +
                    if (where.isEmpty()) "" else " ($where)"
            }
        }
        return OpResult(true, if (lines.isEmpty()) "No events in that time." else lines.joinToString("\n"), mapOf("count" to lines.size))
    }

    /** The calendar an event goes to: visible and writable, the primary one first. */
    private fun writableCalendar(): Pair<Long, String>? = context.contentResolver.query(
        CalendarContract.Calendars.CONTENT_URI,
        arrayOf(CalendarContract.Calendars._ID, CalendarContract.Calendars.CALENDAR_DISPLAY_NAME),
        "${CalendarContract.Calendars.VISIBLE} = 1 AND ${CalendarContract.Calendars.CALENDAR_ACCESS_LEVEL} >= ?",
        arrayOf(CalendarContract.Calendars.CAL_ACCESS_CONTRIBUTOR.toString()),
        "${CalendarContract.Calendars.IS_PRIMARY} DESC, ${CalendarContract.Calendars._ID} ASC",
    )?.use { c -> if (c.moveToFirst()) c.getLong(0) to c.getString(1) else null }

    private fun insertEvent(args: Map<String, Any?>): OpResult {
        val (calendarId, calendarName) = writableCalendar()
            ?: return OpResult(false, "There is no calendar on this phone that can take a new event.", problem = "no_calendar")
        val reminder = args["reminder"] as Boolean
        val event = ContentValues().apply {
            put(CalendarContract.Events.CALENDAR_ID, calendarId)
            put(CalendarContract.Events.TITLE, args["title"] as String)
            put(CalendarContract.Events.DTSTART, (args["begin"] as Number).toLong())
            put(CalendarContract.Events.DTEND, (args["end"] as Number).toLong())
            put(CalendarContract.Events.EVENT_TIMEZONE, TimeZone.getDefault().id)
            (args["location"] as String?)?.let { put(CalendarContract.Events.EVENT_LOCATION, it) }
            (args["notes"] as String?)?.let { put(CalendarContract.Events.DESCRIPTION, it) }
            if (reminder) put(CalendarContract.Events.HAS_ALARM, 1)
        }
        val uri = context.contentResolver.insert(CalendarContract.Events.CONTENT_URI, event)
            ?: return OpResult(false, "The calendar did not save the event.", problem = "insert_failed")
        val eventId = ContentUris.parseId(uri)
        if (reminder) {
            context.contentResolver.insert(
                CalendarContract.Reminders.CONTENT_URI,
                ContentValues().apply {
                    put(CalendarContract.Reminders.EVENT_ID, eventId)
                    put(CalendarContract.Reminders.MINUTES, 0)
                    put(CalendarContract.Reminders.METHOD, CalendarContract.Reminders.METHOD_ALERT)
                },
            )
        }
        return OpResult(true, "Added the event to the $calendarName calendar.", mapOf("eventId" to eventId, "calendar" to calendarName))
    }

    private fun deleteEvent(eventId: Long): OpResult {
        val rows = context.contentResolver.delete(ContentUris.withAppendedId(CalendarContract.Events.CONTENT_URI, eventId), null, null)
        return OpResult(rows == 1, if (rows == 1) "Removed the event." else "That event is no longer in the calendar.")
    }

    /** Texts go out directly only from the assistant app: Android grants SEND_SMS use to that role. */
    private fun canSendSms() =
        context.getSystemService(RoleManager::class.java).isRoleHeld(RoleManager.ROLE_ASSISTANT) &&
            hasPermission(android.Manifest.permission.SEND_SMS)

    private fun sendSms(number: String, text: String): OpResult {
        if (!canSendSms()) return OpResult(false, "Aithra cannot send texts directly.", problem = "sms_unavailable")
        val sms = context.getSystemService(SmsManager::class.java)
        sms.sendMultipartTextMessage(number, null, sms.divideMessage(text), null, null)
        return OpResult(true, "The text was handed to the phone's radio to send; delivery is not confirmed.")
    }

    private fun lookupContact(name: String): OpResult {
        val matches = linkedSetOf<Pair<String, String>>()
        context.contentResolver.query(
            ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
            arrayOf(ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME, ContactsContract.CommonDataKinds.Phone.NUMBER),
            "${ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME} LIKE ?",
            arrayOf("%$name%"),
            null,
        )?.use { c ->
            while (c.moveToNext()) matches += c.getString(0) to c.getString(1)
        }
        return OpResult(
            true,
            if (matches.isEmpty()) "No contact matches \"$name\"." else matches.joinToString("\n") { "${it.first}: ${it.second}" },
            mapOf("matches" to matches.map { mapOf("name" to it.first, "number" to it.second) }),
        )
    }

    fun hasPermission(permission: String) =
        context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
}
