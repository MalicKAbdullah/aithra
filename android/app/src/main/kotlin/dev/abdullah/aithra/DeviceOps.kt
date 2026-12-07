package dev.abdullah.aithra

import android.app.NotificationManager
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.media.AudioManager
import android.os.BatteryManager
import android.os.Environment
import android.os.PowerManager
import android.os.StatFs
import android.provider.CalendarContract
import android.provider.ContactsContract
import android.provider.Settings
import android.view.KeyEvent
import java.text.DateFormat
import java.util.Date
import java.util.TimeZone

/**
 * Device operations tools call with `device(op, args)`. Each is a small
 * function over a platform API; the Dart tool owns the name, schema and
 * confirmation. Runs off the main thread.
 */
class DeviceOps(private val context: Context) {
    /** Labels of the apps with a launcher icon, without Aithra, sorted. */
    fun appLabels(): List<String> = launchables().keys.sorted()

    private fun launchables(): Map<String, Intent> {
        val pm = context.packageManager
        val main = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val out = linkedMapOf<String, Intent>()
        for (info in pm.queryIntentActivities(main, 0)) {
            if (info.activityInfo.packageName == context.packageName) continue
            val launch = pm.getLaunchIntentForPackage(info.activityInfo.packageName) ?: continue
            out.putIfAbsent(info.loadLabel(pm).toString(), launch)
        }
        return out
    }

    fun run(op: String, args: Map<String, Any?>): OpResult = when (op) {
        "timezone" -> OpResult(true, TimeZone.getDefault().id)
        "flashlight" -> flashlight(args["on"] as Boolean)
        "app.open" -> openApp(args["label"] as String)
        "media.key" -> mediaKey(args["command"] as String)
        "volume.set" -> setVolume((args["percent"] as Number).toInt())
        "dnd.set" -> doNotDisturb(args["on"] as Boolean)
        "device.status" -> status()
        "clipboard.copy" -> {
            val clipboard = context.getSystemService(ClipboardManager::class.java)
            clipboard.setPrimaryClip(ClipData.newPlainText("Aithra", args["text"] as String))
            OpResult(true, "Copied to the clipboard.")
        }
        "calendar.read" -> readCalendar((args["from"] as Number).toLong(), (args["to"] as Number).toLong())
        "contacts.lookup" -> lookupContact(args["name"] as String)
        else -> OpResult(false, "Unknown device operation $op.")
    }

    private fun flashlight(on: Boolean): OpResult {
        val cameras = context.getSystemService(CameraManager::class.java)
        val id = cameras.cameraIdList.firstOrNull {
            cameras.getCameraCharacteristics(it).get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
        } ?: return OpResult(false, "This phone has no flashlight.")
        cameras.setTorchMode(id, on)
        return OpResult(true, if (on) "The flashlight is on." else "The flashlight is off.")
    }

    private fun openApp(label: String): OpResult {
        val intent = launchables()[label] ?: return OpResult(false, "No app named \"$label\" is installed.")
        context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        return OpResult(true, "Opened $label.")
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
        val max = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
        audio.setStreamVolume(AudioManager.STREAM_MUSIC, Math.round(max * percent / 100f), 0)
        return OpResult(true, "Media volume set to $percent%.")
    }

    private fun doNotDisturb(on: Boolean): OpResult {
        val manager = context.getSystemService(NotificationManager::class.java)
        if (!manager.isNotificationPolicyAccessGranted) {
            context.startActivity(
                Intent(Settings.ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            return OpResult(false, "Do Not Disturb needs the user to allow Aithra in settings; that screen is open now.")
        }
        manager.setInterruptionFilter(
            if (on) NotificationManager.INTERRUPTION_FILTER_NONE else NotificationManager.INTERRUPTION_FILTER_ALL,
        )
        return OpResult(true, if (on) "Do Not Disturb is on." else "Do Not Disturb is off.")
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
        return OpResult(true, if (lines.isEmpty()) "No events in that time." else lines.joinToString("\n"))
    }

    private fun lookupContact(name: String): OpResult {
        val lines = mutableListOf<String>()
        context.contentResolver.query(
            ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
            arrayOf(ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME, ContactsContract.CommonDataKinds.Phone.NUMBER),
            "${ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME} LIKE ?",
            arrayOf("%$name%"),
            null,
        )?.use { c ->
            while (c.moveToNext()) lines += "${c.getString(0)}: ${c.getString(1)}"
        }
        return OpResult(true, if (lines.isEmpty()) "No contact matches \"$name\"." else lines.distinct().joinToString("\n"))
    }

    fun hasPermission(permission: String) =
        context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
}
