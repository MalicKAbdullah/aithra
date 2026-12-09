package dev.abdullah.aithra

import android.app.AlarmManager
import android.app.NotificationManager
import android.app.role.RoleManager
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentUris
import android.content.ComponentName
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.database.Cursor
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.session.MediaController
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.net.Uri
import android.os.BatteryManager
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.os.StatFs
import android.provider.CalendarContract
import android.provider.CalendarContract.Calendars as CalCalendars
import android.provider.CalendarContract.Events as CalEvents
import android.provider.CalendarContract.Instances as CalInstances
import android.provider.ContactsContract
import android.provider.ContactsContract.CommonDataKinds.Email as EmailKind
import android.provider.ContactsContract.CommonDataKinds.Phone as PhoneKind
import android.provider.Settings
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
        "app.info" -> appInfo(args["label"] as String)
        "media.key" -> mediaKey(args["command"] as String)
        "media.seek" -> mediaSeek((args["ms"] as Number).toLong())
        "media.now" -> mediaNow()
        "volume.set" -> setVolume(args["stream"] as String, (args["percent"] as Number).toInt())
        "volume.restore" -> restoreVolume(args["stream"] as String?, (args["index"] as Number).toInt())
        "ringer.set" -> setRinger(args["mode"] as String)
        "ringer.restore" -> restoreRinger(args["mode"] as String)
        "brightness.set" -> setBrightness((args["percent"] as Number).toInt())
        "brightness.restore" -> restoreBrightness((args["value"] as Number).toInt(), args["auto"] as Boolean)
        "access" -> access(args["what"] as String)
        "clock.next" -> nextAlarmClock()
        "dnd.set" -> doNotDisturb(args["on"] as Boolean)
        "dnd.restore" -> restoreDoNotDisturb((args["filter"] as Number).toInt())
        "dnd.access" -> OpResult(
            context.getSystemService(NotificationManager::class.java).isNotificationPolicyAccessGranted,
            "Whether Aithra may change Do Not Disturb.",
        )
        "ledger.add" -> {
            @Suppress("UNCHECKED_CAST")
            val id = ActionLedger.of(context).add(args["kind"] as String, args["item"] as Map<String, Any?>)
            OpResult(true, "Kept.", mapOf("id" to id))
        }
        "ledger.list" -> {
            val items = ActionLedger.of(context).list(args["kind"] as String, System.currentTimeMillis())
            OpResult(true, if (items.isEmpty()) "Nothing kept." else "${items.size} kept.", mapOf("items" to items))
        }
        "ledger.remove" -> {
            val removed = ActionLedger.of(context).remove(args["kind"] as String, args["id"] as String)
            OpResult(true, if (removed == null) "It was not kept." else "Removed.", mapOf("removed" to removed))
        }
        "reminder.access" -> Reminders.denial(context) ?: OpResult(true, "Aithra can set reminders.")
        "reminder.set" -> Reminders.set(context, args["id"] as String?, (args["at"] as Number).toLong(), args["text"] as String)
        "reminder.cancel" -> Reminders.cancel(context, args["id"] as String)
        "reminder.list" -> Reminders.list(context)
        "device.status" -> status()
        "clipboard.copy" -> {
            val clipboard = context.getSystemService(ClipboardManager::class.java)
            clipboard.setPrimaryClip(ClipData.newPlainText("Aithra", args["text"] as String))
            OpResult(true, "Copied to the clipboard.")
        }
        "calendar.calendars" -> listCalendars()
        "calendar.read" -> readCalendar((args["from"] as Number).toLong(), (args["to"] as Number?)?.toLong(), args["query"] as String?)
        "calendar.get" -> getEvent((args["eventId"] as Number).toLong())
        "calendar.insert" -> insertEvent(args)
        "calendar.update" -> updateEvent(args)
        "calendar.delete" -> deleteEvent((args["eventId"] as Number).toLong())
        "calendar.restore" -> restoreEvent(args["values"] as Map<*, *>)
        "sms.canSend" -> OpResult(canSendSms(), if (canSendSms()) "Aithra can send texts." else "Aithra cannot send texts directly.")
        "sms.send" -> sendSms(args["number"] as String, args["text"] as String)
        "contacts.lookup" -> lookupContact(args["name"] as String)
        "contacts.find" -> findContacts(args["name"] as String)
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

    /** Opens the app's page in Android's settings (permissions, storage, notifications). */
    private fun appInfo(label: String): OpResult {
        val (pkg, _) = launchables()[label] ?: return OpResult(false, "No app named \"$label\" is installed.")
        // https://developer.android.com/reference/android/provider/Settings#ACTION_APPLICATION_DETAILS_SETTINGS
        context.startActivity(
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$pkg")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        )
        return OpResult(true, "Opened the settings page of $label.", mapOf("package" to pkg))
    }

    private val listener get() = ComponentName(context, MediaAccessService::class.java)

    // https://developer.android.com/reference/android/app/NotificationManager#isNotificationListenerAccessGranted(android.content.ComponentName)
    private fun hasListenerAccess() =
        context.getSystemService(NotificationManager::class.java).isNotificationListenerAccessGranted(listener)

    /**
     * The first active media session, which Android lists only for an app with
     * an enabled notification listener (see [MediaAccessService]); null when
     * nothing has a session. Callers check [hasListenerAccess] first.
     * https://developer.android.com/reference/android/media/session/MediaSessionManager#getActiveSessions(android.content.ComponentName)
     */
    private fun activeSession(): MediaController? =
        context.getSystemService(MediaSessionManager::class.java).getActiveSessions(listener).firstOrNull()

    /** The label of an installed app, or null when Android hides the package from Aithra. */
    private fun appLabel(pkg: String): String? = try {
        context.packageManager.getApplicationInfo(pkg, 0).loadLabel(context.packageManager).toString()
    } catch (_: PackageManager.NameNotFoundException) {
        null
    }

    private fun mediaKey(command: String): OpResult {
        val code = when (command) {
            "play" -> KeyEvent.KEYCODE_MEDIA_PLAY
            "pause" -> KeyEvent.KEYCODE_MEDIA_PAUSE
            "play_pause" -> KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE
            "next" -> KeyEvent.KEYCODE_MEDIA_NEXT
            "previous" -> KeyEvent.KEYCODE_MEDIA_PREVIOUS
            else -> return OpResult(false, "Unknown media command $command.", problem = "bad_args")
        }
        val session = if (hasListenerAccess()) activeSession() else null
        if (session != null) {
            // https://developer.android.com/reference/android/media/session/MediaController.TransportControls
            val controls = session.transportControls
            when (command) {
                "play" -> controls.play()
                "pause" -> controls.pause()
                "play_pause" -> if (session.playbackState?.state == PlaybackState.STATE_PLAYING) controls.pause() else controls.play()
                "next" -> controls.skipToNext()
                "previous" -> controls.skipToPrevious()
            }
            return OpResult(true, "Sent $command to the media player.", mapOf("app" to appLabel(session.packageName)))
        }
        val audio = context.getSystemService(AudioManager::class.java)
        audio.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, code))
        audio.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_UP, code))
        return OpResult(true, "Sent $command to the media player.", mapOf("app" to null))
    }

    private fun noListener() = OpResult(
        false,
        "Aithra is not allowed to see what is playing. The user has to allow notification access for Aithra in Android's settings.",
        problem = "listener",
    )

    private fun mediaSeek(ms: Long): OpResult {
        if (!hasListenerAccess()) return noListener()
        val session = activeSession() ?: return OpResult(false, "Nothing is playing.", problem = "nothing")
        session.transportControls.seekTo(ms)
        return OpResult(true, "Moved to ${clock(ms)}.", mapOf("app" to appLabel(session.packageName)))
    }

    private fun clock(ms: Long): String {
        val total = ms / 1000
        return if (total >= 3600) "%d:%02d:%02d".format(total / 3600, total / 60 % 60, total % 60)
        else "%d:%02d".format(total / 60, total % 60)
    }

    private fun mediaNow(): OpResult {
        if (!hasListenerAccess()) return noListener()
        val session = activeSession() ?: return OpResult(true, "Nothing is playing.", mapOf("playing" to false))
        val meta = session.metadata
        val state = session.playbackState
        val app = appLabel(session.packageName) ?: session.packageName
        val title = meta?.getString(MediaMetadata.METADATA_KEY_TITLE)
        val artist = meta?.getString(MediaMetadata.METADATA_KEY_ARTIST)
        val album = meta?.getString(MediaMetadata.METADATA_KEY_ALBUM)
        val playing = state?.state == PlaybackState.STATE_PLAYING
        // The state's position is as of its last update; a playing session has moved on since.
        // https://developer.android.com/reference/android/media/session/PlaybackState#getLastPositionUpdateTime()
        val position = state?.takeIf { it.position != PlaybackState.PLAYBACK_POSITION_UNKNOWN }?.let {
            if (playing) it.position + ((SystemClock.elapsedRealtime() - it.lastPositionUpdateTime) * it.playbackSpeed).toLong() else it.position
        }
        val duration = meta?.getLong(MediaMetadata.METADATA_KEY_DURATION)?.takeIf { it > 0 }
        val text = buildString {
            append("$app is ${if (playing) "playing" else "paused"}")
            if (title != null) append(" \"$title\"")
            if (artist != null) append(" by $artist")
            if (position != null) append(", ${clock(position)}${if (duration != null) " of ${clock(duration)}" else ""}")
            append(".")
        }
        return OpResult(
            true,
            text,
            mapOf(
                "app" to app, "title" to title, "artist" to artist, "album" to album,
                "playing" to playing, "positionMs" to position, "durationMs" to duration,
            ),
        )
    }

    // https://developer.android.com/reference/android/media/AudioManager#setStreamVolume(int,%20int,%20int)
    private fun volumeStream(name: String): Int? = when (name) {
        "media" -> AudioManager.STREAM_MUSIC
        "ring" -> AudioManager.STREAM_RING
        "alarm" -> AudioManager.STREAM_ALARM
        "notification" -> AudioManager.STREAM_NOTIFICATION
        else -> null
    }

    private fun setVolume(stream: String, percent: Int): OpResult {
        val type = volumeStream(stream) ?: return OpResult(false, "Unknown volume stream $stream.", problem = "bad_args")
        val audio = context.getSystemService(AudioManager::class.java)
        val previous = audio.getStreamVolume(type)
        val max = audio.getStreamMaxVolume(type)
        // https://developer.android.com/reference/android/media/AudioManager#getStreamMinVolume(int)
        val index = Math.round(max * percent / 100f).coerceIn(audio.getStreamMinVolume(type), max)
        return try {
            audio.setStreamVolume(type, index, 0)
            OpResult(true, "${stream.replaceFirstChar { it.uppercase() }} volume set to $percent%.", mapOf("previous" to previous, "stream" to stream))
        } catch (_: SecurityException) {
            // Moving ring or notification volume to or from zero changes Do Not Disturb, which needs policy access.
            noDndAccess()
        }
    }

    /** Undo actions stored before volume had streams name none; they were all media. */
    private fun restoreVolume(stream: String?, index: Int): OpResult {
        val name = stream ?: "media"
        val type = volumeStream(name) ?: return OpResult(false, "Unknown volume stream $name.", problem = "bad_args")
        return try {
            context.getSystemService(AudioManager::class.java).setStreamVolume(type, index, 0)
            OpResult(true, "${name.replaceFirstChar { it.uppercase() }} volume put back.")
        } catch (_: SecurityException) {
            noDndAccess()
        }
    }

    private fun ringerName(mode: Int) = when (mode) {
        AudioManager.RINGER_MODE_SILENT -> "silent"
        AudioManager.RINGER_MODE_VIBRATE -> "vibrate"
        else -> "normal"
    }

    private fun setRinger(mode: String): OpResult {
        val target = when (mode) {
            "normal" -> AudioManager.RINGER_MODE_NORMAL
            "vibrate" -> AudioManager.RINGER_MODE_VIBRATE
            "silent" -> AudioManager.RINGER_MODE_SILENT
            else -> return OpResult(false, "Unknown ringer mode $mode.", problem = "bad_args")
        }
        val audio = context.getSystemService(AudioManager::class.java)
        val previous = audio.ringerMode
        // Entering or leaving silent changes Do Not Disturb, which needs policy access.
        // https://developer.android.com/reference/android/media/AudioManager#setRingerMode(int)
        val involvesSilent = target == AudioManager.RINGER_MODE_SILENT || previous == AudioManager.RINGER_MODE_SILENT
        if (involvesSilent && !context.getSystemService(NotificationManager::class.java).isNotificationPolicyAccessGranted) return noDndAccess()
        return try {
            audio.ringerMode = target
            OpResult(true, "Ringer set to $mode.", mapOf("previous" to ringerName(previous)))
        } catch (_: SecurityException) {
            noDndAccess()
        }
    }

    private fun restoreRinger(mode: String): OpResult {
        val result = setRinger(mode)
        return if (result.ok) OpResult(true, "Ringer put back to $mode.") else result
    }

    private fun setBrightness(percent: Int): OpResult {
        // https://developer.android.com/reference/android/provider/Settings.System#canWrite(android.content.Context)
        if (!Settings.System.canWrite(context)) return noWriteSettings()
        val resolver = context.contentResolver
        val previous = Settings.System.getInt(resolver, Settings.System.SCREEN_BRIGHTNESS)
        val auto = Settings.System.getInt(resolver, Settings.System.SCREEN_BRIGHTNESS_MODE) == Settings.System.SCREEN_BRIGHTNESS_MODE_AUTOMATIC
        Settings.System.putInt(resolver, Settings.System.SCREEN_BRIGHTNESS_MODE, Settings.System.SCREEN_BRIGHTNESS_MODE_MANUAL)
        Settings.System.putInt(resolver, Settings.System.SCREEN_BRIGHTNESS, Math.round(255 * percent / 100f))
        return OpResult(true, "Brightness set to $percent%.", mapOf("previous" to previous, "previousAuto" to auto))
    }

    private fun restoreBrightness(value: Int, auto: Boolean): OpResult {
        if (!Settings.System.canWrite(context)) return noWriteSettings()
        val resolver = context.contentResolver
        Settings.System.putInt(resolver, Settings.System.SCREEN_BRIGHTNESS, value)
        Settings.System.putInt(
            resolver,
            Settings.System.SCREEN_BRIGHTNESS_MODE,
            if (auto) Settings.System.SCREEN_BRIGHTNESS_MODE_AUTOMATIC else Settings.System.SCREEN_BRIGHTNESS_MODE_MANUAL,
        )
        return OpResult(true, "Brightness put back.")
    }

    private fun noWriteSettings() = OpResult(
        false,
        "Aithra is not allowed to change system settings. The user has to allow Modify system settings for Aithra in Android's settings.",
        problem = "write_settings",
    )

    /** Whether Aithra holds a special access right now; these are granted by the user in Settings, not by a permission prompt. */
    private fun access(what: String): OpResult {
        val notifications = context.getSystemService(NotificationManager::class.java)
        val held = when (what) {
            "write_settings" -> Settings.System.canWrite(context)
            "notification_listener" -> hasListenerAccess()
            "exact_alarm" -> context.getSystemService(AlarmManager::class.java).canScheduleExactAlarms()
            "dnd" -> notifications.isNotificationPolicyAccessGranted
            "notifications" -> notifications.areNotificationsEnabled()
            else -> return OpResult(false, "Unknown access $what.", problem = "bad_args")
        }
        return OpResult(held, if (held) "Aithra holds $what access." else "Aithra does not hold $what access.")
    }

    /** The one alarm Android shows other apps: the next alarm clock any app has set. */
    // https://developer.android.com/reference/android/app/AlarmManager#getNextAlarmClock()
    private fun nextAlarmClock(): OpResult {
        val next = context.getSystemService(AlarmManager::class.java).nextAlarmClock
            ?: return OpResult(true, "No alarm is set.", mapOf("at" to null, "package" to null))
        val format = DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT)
        return OpResult(
            true,
            "The next alarm is ${format.format(Date(next.triggerTime))}.",
            mapOf("at" to next.triggerTime, "package" to next.showIntent?.creatorPackage),
        )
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
        val storage = StatFs(Environment.getDataDirectory().path)
        val freeGb = storage.availableBytes / 1e9
        val totalGb = storage.totalBytes / 1e9
        return OpResult(
            true,
            "Battery $level%, ${if (charging) "charging" else "not charging"}, power saver ${if (saver) "on" else "off"}; " +
                "%.1f of %.1f GB of storage free.".format(freeGb, totalGb),
            mapOf("battery" to level, "charging" to charging, "saver" to saver, "freeGb" to freeGb, "totalGb" to totalGb),
        )
    }

    private val dateFormat: DateFormat get() = DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT)

    private fun eventLine(event: Map<String, Any?>): String {
        val where = (event["location"] as String?).orEmpty()
        return "id ${event["id"]}: ${dateFormat.format(Date(event["begin"] as Long))}–${dateFormat.format(Date(event["end"] as Long))} " +
            "${event["title"]}" + if (where.isEmpty()) "" else " ($where)"
    }

    /**
     * Occurrences between [from] and [to] (Instances expands recurrence), or
     * with no end, the events whose text contains [query] and that start
     * after [from] or repeat. Each row carries the id of its event.
     */
    private fun readCalendar(from: Long, to: Long?, query: String?): OpResult {
        if (to == null && query == null) {
            return OpResult(false, "Reading without an end needs a search text.", problem = "bad_args")
        }
        val events = if (to != null) instances(from, to, query) else searchEvents(from, query!!)
        return OpResult(
            true,
            if (events.isEmpty()) "No events in that time." else events.joinToString("\n") { eventLine(it) },
            mapOf("count" to events.size, "events" to events),
        )
    }

    private fun instances(from: Long, to: Long, query: String?): List<Map<String, Any?>> {
        val projection = arrayOf(CalInstances.EVENT_ID, CalInstances.TITLE, CalInstances.BEGIN, CalInstances.END, CalInstances.EVENT_LOCATION, CalInstances.CALENDAR_DISPLAY_NAME, CalInstances.ALL_DAY, CalInstances.RRULE)
        // The searchQuery overload matches each word against title, location, description and attendees, ignoring case.
        // https://developer.android.com/reference/android/provider/CalendarContract.Instances#query(android.content.ContentResolver,%20java.lang.String[],%20long,%20long,%20java.lang.String)
        val cursor = if (query == null) CalInstances.query(context.contentResolver, projection, from, to)
        else CalInstances.query(context.contentResolver, projection, from, to, query)
        return cursor.use { c ->
            buildList {
                while (c.moveToNext()) {
                    add(
                        mapOf(
                            "id" to c.getLong(0), "title" to c.getString(1), "begin" to c.getLong(2), "end" to c.getLong(3),
                            "location" to c.getString(4), "calendar" to c.getString(5),
                            "allDay" to (c.getInt(6) == 1), "recurring" to !c.getString(7).isNullOrEmpty(),
                        ),
                    )
                }
            }
        }.sortedBy { it["begin"] as Long }
    }

    /** A search has no end, so recurring events qualify whatever their first start. */
    private fun searchEvents(from: Long, query: String): List<Map<String, Any?>> {
        // LIKE ignores case for ASCII; the user's own %, _ and \ are matched literally.
        val like = "%" + query.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%"
        return context.contentResolver.query(
            CalEvents.CONTENT_URI,
            EVENT_COLUMNS,
            "${CalEvents.DELETED} = 0 AND (${CalEvents.TITLE} LIKE ? ESCAPE '\\' OR ${CalEvents.EVENT_LOCATION} LIKE ? ESCAPE '\\' OR ${CalEvents.DESCRIPTION} LIKE ? ESCAPE '\\') " +
                "AND (${CalEvents.DTSTART} >= ? OR ${CalEvents.RRULE} IS NOT NULL)",
            arrayOf(like, like, like, from.toString()),
            "${CalEvents.DTSTART} ASC",
        )!!.use { c -> buildList { while (c.moveToNext()) add(eventFrom(c)) } }
    }

    private val EVENT_COLUMNS = arrayOf(
        CalendarContract.Events._ID, CalendarContract.Events.TITLE, CalendarContract.Events.DTSTART, CalendarContract.Events.DTEND,
        CalendarContract.Events.DURATION, CalendarContract.Events.EVENT_LOCATION, CalendarContract.Events.DESCRIPTION,
        CalendarContract.Events.CALENDAR_ID, CalendarContract.Events.CALENDAR_DISPLAY_NAME, CalendarContract.Events.ALL_DAY,
        CalendarContract.Events.RRULE,
    )

    /** One row of [EVENT_COLUMNS]. A recurring event has a DURATION and no DTEND. */
    private fun eventFrom(c: Cursor): Map<String, Any?> {
        val begin = c.getLong(2)
        val end = if (c.isNull(3)) begin + CalendarDuration.parseMillis(c.getString(4)) else c.getLong(3)
        return mapOf(
            "id" to c.getLong(0), "title" to c.getString(1), "begin" to begin, "end" to end,
            "location" to c.getString(5), "notes" to c.getString(6),
            "calendarId" to c.getLong(7), "calendar" to c.getString(8),
            "allDay" to (c.getInt(9) == 1), "recurring" to !c.getString(10).isNullOrEmpty(),
        )
    }

    private fun eventUri(eventId: Long) = ContentUris.withAppendedId(CalendarContract.Events.CONTENT_URI, eventId)

    private fun findEvent(eventId: Long): Map<String, Any?>? = context.contentResolver.query(
        eventUri(eventId), EVENT_COLUMNS, "${CalendarContract.Events.DELETED} = 0", null, null,
    )!!.use { c -> if (c.moveToFirst()) eventFrom(c) else null }

    private fun noEvent() = OpResult(false, "That event is not in the calendar.", problem = "missing")

    private fun getEvent(eventId: Long): OpResult {
        val event = findEvent(eventId) ?: return noEvent()
        return OpResult(true, eventLine(event), mapOf("event" to event))
    }

    /** Visible calendars that can take events, the primary one first. */
    private fun listCalendars(): OpResult {
        val calendars = context.contentResolver.query(
            CalCalendars.CONTENT_URI,
            arrayOf(CalCalendars._ID, CalCalendars.CALENDAR_DISPLAY_NAME, CalCalendars.ACCOUNT_NAME, CalCalendars.IS_PRIMARY),
            "${CalCalendars.VISIBLE} = 1 AND ${CalCalendars.CALENDAR_ACCESS_LEVEL} >= ?",
            arrayOf(CalCalendars.CAL_ACCESS_CONTRIBUTOR.toString()),
            "${CalCalendars.IS_PRIMARY} DESC, ${CalCalendars._ID} ASC",
        )!!.use { cur ->
            buildList {
                while (cur.moveToNext()) {
                    add(mapOf("id" to cur.getLong(0), "name" to cur.getString(1), "account" to cur.getString(2), "primary" to (cur.getInt(3) == 1)))
                }
            }
        }
        return OpResult(
            true,
            if (calendars.isEmpty()) "No calendar can take events." else calendars.joinToString("\n") { "${it["name"]} (${it["account"]})" },
            mapOf("calendars" to calendars),
        )
    }

    /** The calendar an event goes to: [calendarId] if it is visible and writable, else the primary such calendar. */
    private fun writableCalendar(calendarId: Long?): Pair<Long, String>? = context.contentResolver.query(
        CalendarContract.Calendars.CONTENT_URI,
        arrayOf(CalendarContract.Calendars._ID, CalendarContract.Calendars.CALENDAR_DISPLAY_NAME),
        "${CalendarContract.Calendars.VISIBLE} = 1 AND ${CalendarContract.Calendars.CALENDAR_ACCESS_LEVEL} >= ?" +
            if (calendarId == null) "" else " AND ${CalendarContract.Calendars._ID} = ?",
        listOfNotNull(CalendarContract.Calendars.CAL_ACCESS_CONTRIBUTOR.toString(), calendarId?.toString()).toTypedArray(),
        "${CalendarContract.Calendars.IS_PRIMARY} DESC, ${CalendarContract.Calendars._ID} ASC",
    )?.use { c -> if (c.moveToFirst()) c.getLong(0) to c.getString(1) else null }

    private fun insertEvent(args: Map<String, Any?>): OpResult {
        val (calendarId, calendarName) = writableCalendar((args["calendarId"] as Number?)?.toLong())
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
        if (reminder) addAlert(eventId)
        return OpResult(
            true,
            "Added the event to the $calendarName calendar.",
            mapOf("eventId" to eventId, "calendar" to calendarName, "calendarId" to calendarId),
        )
    }

    private fun addAlert(eventId: Long) {
        context.contentResolver.insert(
            CalendarContract.Reminders.CONTENT_URI,
            ContentValues().apply {
                put(CalendarContract.Reminders.EVENT_ID, eventId)
                put(CalendarContract.Reminders.MINUTES, 0)
                put(CalendarContract.Reminders.METHOD, CalendarContract.Reminders.METHOD_ALERT)
            },
        )
    }

    /**
     * Changes only the given keys. On a recurring event the Events row is every
     * occurrence, so all of them change. A recurring event states its length
     * in DURATION and must have no DTEND.
     * https://developer.android.com/reference/android/provider/CalendarContract.Events
     */
    private fun updateEvent(args: Map<String, Any?>): OpResult {
        val eventId = (args["eventId"] as Number).toLong()
        val current = findEvent(eventId) ?: return noEvent()
        val recurring = current["recurring"] as Boolean
        val given = listOf("title", "begin", "end", "location", "notes").filter { args[it] != null }
        val values = ContentValues()
        (args["title"] as String?)?.let { values.put(CalEvents.TITLE, it) }
        (args["location"] as String?)?.let { values.put(CalEvents.EVENT_LOCATION, it) }
        (args["notes"] as String?)?.let { values.put(CalEvents.DESCRIPTION, it) }
        if ("begin" in given || "end" in given) {
            val begin = (args["begin"] as Number?)?.toLong() ?: current["begin"] as Long
            val end = (args["end"] as Number?)?.toLong() ?: current["end"] as Long
            values.put(CalEvents.DTSTART, begin)
            if (recurring) {
                values.putNull(CalEvents.DTEND)
                values.put(CalEvents.DURATION, CalendarDuration.format(end - begin, current["allDay"] as Boolean))
            } else {
                values.put(CalEvents.DTEND, end)
            }
        }
        context.contentResolver.update(eventUri(eventId), values, null, null)
        return OpResult(
            true,
            "Updated the event.",
            mapOf("previous" to given.associateWith { current[it] }, "recurring" to recurring),
        )
    }

    private val DELETE_COLUMNS = arrayOf(
        CalendarContract.Events.CALENDAR_ID, CalendarContract.Events.TITLE, CalendarContract.Events.DTSTART, CalendarContract.Events.DTEND,
        CalendarContract.Events.DURATION, CalendarContract.Events.RRULE, CalendarContract.Events.ALL_DAY, CalendarContract.Events.EVENT_TIMEZONE,
        CalendarContract.Events.EVENT_LOCATION, CalendarContract.Events.DESCRIPTION, CalendarContract.Events.HAS_ALARM,
    )

    /** Removes the event and hands back its whole row, which [restoreEvent] takes. */
    private fun deleteEvent(eventId: Long): OpResult {
        val row = context.contentResolver.query(eventUri(eventId), DELETE_COLUMNS, "${CalendarContract.Events.DELETED} = 0", null, null)!!
            .use { c ->
                if (!c.moveToFirst()) null
                else DELETE_COLUMNS.indices.associate { i ->
                    DELETE_COLUMNS[i] to when (c.getType(i)) {
                        Cursor.FIELD_TYPE_NULL -> null
                        Cursor.FIELD_TYPE_INTEGER -> c.getLong(i)
                        else -> c.getString(i)
                    }
                }
            } ?: return noEvent()
        val rows = context.contentResolver.delete(eventUri(eventId), null, null)
        if (rows != 1) return noEvent()
        return OpResult(true, "Removed the event.", mapOf("removed" to row))
    }

    private fun restoreEvent(values: Map<*, *>): OpResult {
        val event = ContentValues()
        for (column in DELETE_COLUMNS) {
            when (val value = values[column]) {
                null -> {}
                is Number -> event.put(column, value.toLong())
                else -> event.put(column, value as String)
            }
        }
        val uri = context.contentResolver.insert(CalendarContract.Events.CONTENT_URI, event)
            ?: return OpResult(false, "The calendar did not save the event.", problem = "insert_failed")
        val eventId = ContentUris.parseId(uri)
        if ((values[CalendarContract.Events.HAS_ALARM] as Number?)?.toInt() == 1) addAlert(eventId)
        return OpResult(true, "Put the event back.", mapOf("eventId" to eventId))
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

    /**
     * Contacts whose name the provider's own matching accepts, each with all
     * its numbers and addresses.
     * https://developer.android.com/reference/android/provider/ContactsContract.Contacts#CONTENT_FILTER_URI
     */
    private fun findContacts(name: String): OpResult {
        val resolver = context.contentResolver
        val matches = resolver.query(
            Uri.withAppendedPath(ContactsContract.Contacts.CONTENT_FILTER_URI, Uri.encode(name)),
            arrayOf(ContactsContract.Contacts._ID, ContactsContract.Contacts.DISPLAY_NAME_PRIMARY),
            null, null, null,
        )!!.use { c ->
            buildList { while (c.moveToNext()) add(c.getLong(0) to c.getString(1)) }
        }.map { (id, display) ->
            val phones = resolver.query(
                PhoneKind.CONTENT_URI, arrayOf(PhoneKind.NUMBER, PhoneKind.TYPE, PhoneKind.LABEL), "${PhoneKind.CONTACT_ID} = ?", arrayOf(id.toString()), null,
            )!!.use { c ->
                buildList {
                    while (c.moveToNext()) {
                        add(mapOf("number" to c.getString(0), "label" to PhoneKind.getTypeLabel(context.resources, c.getInt(1), c.getString(2)).toString()))
                    }
                }
            }
            val emails = resolver.query(
                EmailKind.CONTENT_URI, arrayOf(EmailKind.ADDRESS, EmailKind.TYPE, EmailKind.LABEL), "${EmailKind.CONTACT_ID} = ?", arrayOf(id.toString()), null,
            )!!.use { c ->
                buildList {
                    while (c.moveToNext()) {
                        add(mapOf("address" to c.getString(0), "label" to EmailKind.getTypeLabel(context.resources, c.getInt(1), c.getString(2)).toString()))
                    }
                }
            }
            mapOf("id" to id, "name" to display, "phones" to phones, "emails" to emails)
        }
        @Suppress("UNCHECKED_CAST")
        val text = matches.joinToString("\n") { m ->
            val parts = (m["phones"] as List<Map<String, String>>).map { "${it["number"]} (${it["label"]})" } +
                (m["emails"] as List<Map<String, String>>).map { "${it["address"]} (${it["label"]})" }
            "${m["name"]}: ${parts.joinToString(", ")}"
        }
        return OpResult(true, matches.ifEmpty { null }?.let { text } ?: "No contact matches \"$name\".", mapOf("matches" to matches))
    }

    fun hasPermission(permission: String) =
        context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
}
