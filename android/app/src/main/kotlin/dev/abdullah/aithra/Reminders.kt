package dev.abdullah.aithra

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * Reminders Aithra owns: kept in the [ActionLedger] under kind "reminder" and
 * fired by exact alarms. Android alarms are cleared at reboot, so
 * [ReminderRescheduler] sets them again from the ledger.
 * https://developer.android.com/develop/background-work/services/alarms/schedule
 */
object Reminders {
    const val KIND = "reminder"
    const val EXTRA_ID = "id"
    const val EXTRA_TEXT = "text"
    const val ACTION_FIRE = "dev.abdullah.aithra.action.REMINDER_FIRE"
    const val ACTION_SNOOZE = "dev.abdullah.aithra.action.REMINDER_SNOOZE"
    const val ACTION_DONE = "dev.abdullah.aithra.action.REMINDER_DONE"
    private const val CHANNEL = "reminders"

    // Android documents 10 minutes as a reasonable snooze default.
    // https://developer.android.com/reference/android/provider/AlarmClock#ACTION_SNOOZE_ALARM
    private const val SNOOZE_MS = 10 * 60 * 1000L

    /** Why a reminder cannot be set right now, or null when it can. */
    fun denial(context: Context): OpResult? {
        // https://developer.android.com/reference/android/app/AlarmManager#canScheduleExactAlarms()
        if (!context.getSystemService(AlarmManager::class.java).canScheduleExactAlarms()) {
            return OpResult(
                false,
                "Aithra is not allowed to set exact alarms. The user has to allow Alarms & reminders for Aithra in Android's settings.",
                problem = "exact_alarm",
            )
        }
        // https://developer.android.com/reference/android/app/NotificationManager#areNotificationsEnabled()
        if (!context.getSystemService(NotificationManager::class.java).areNotificationsEnabled()) {
            return OpResult(
                false,
                "Aithra's notifications are off, so a reminder could not be shown. The user has to allow notifications for Aithra.",
                problem = "notifications",
            )
        }
        return null
    }

    fun set(context: Context, id: String?, at: Long, text: String): OpResult {
        denial(context)?.let { return it }
        val ledger = ActionLedger.of(context)
        val item = mapOf("at" to at, "text" to text)
        val previous = id?.let { ledger.replace(KIND, it, item) }
        val kept = if (previous != null) id else ledger.add(KIND, item)
        schedule(context, kept, at)
        return OpResult(true, "Reminder set.", mapOf("id" to kept, "previous" to previous))
    }

    fun cancel(context: Context, id: String): OpResult {
        val removed = ActionLedger.of(context).remove(KIND, id)
            ?: return OpResult(false, "No reminder with that id.", problem = "missing")
        unschedule(context, id)
        context.getSystemService(NotificationManager::class.java).cancel(notificationId(id))
        return OpResult(true, "Reminder cancelled.", mapOf("removed" to removed))
    }

    fun list(context: Context): OpResult {
        val items = ActionLedger.of(context).list(KIND, System.currentTimeMillis())
            .map { mapOf("id" to it["id"], "at" to it["at"], "text" to it["text"]) }
            .sortedBy { (it["at"] as Number).toLong() }
        return OpResult(true, if (items.isEmpty()) "No reminders." else "${items.size} reminders.", mapOf("items" to items))
    }

    /** Sets (or moves) the alarm of reminder [id]; the same id always names the same PendingIntent. */
    fun schedule(context: Context, id: String, at: Long) {
        // https://developer.android.com/reference/android/app/AlarmManager#setExactAndAllowWhileIdle(int,%20long,%20android.app.PendingIntent)
        context.getSystemService(AlarmManager::class.java)
            .setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, alarmIntent(context, id))
    }

    private fun unschedule(context: Context, id: String) {
        val intent = alarmIntent(context, id)
        context.getSystemService(AlarmManager::class.java).cancel(intent)
        intent.cancel()
    }

    private fun alarmIntent(context: Context, id: String): PendingIntent = PendingIntent.getBroadcast(
        context,
        id.hashCode(),
        Intent(context, ReminderReceiver::class.java).setAction(ACTION_FIRE).putExtra(EXTRA_ID, id),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    fun notificationId(id: String) = id.hashCode()

    /** A reminder's time has come: it leaves the ledger and shows once. */
    fun fire(context: Context, id: String) {
        val item = ActionLedger.of(context).remove(KIND, id) ?: return
        post(context, id, (item["at"] as Number).toLong(), item["text"] as String)
    }

    /** Puts a fired reminder back for [SNOOZE_MS] later under its own id. */
    fun snooze(context: Context, id: String, text: String) {
        val at = System.currentTimeMillis() + SNOOZE_MS
        ActionLedger.of(context).insert(KIND, mapOf("id" to id, "at" to at, "text" to text))
        schedule(context, id, at)
        context.getSystemService(NotificationManager::class.java).cancel(notificationId(id))
    }

    private fun post(context: Context, id: String, at: Long, text: String) {
        val manager = context.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel(CHANNEL, "Reminders", NotificationManager.IMPORTANCE_HIGH))
        fun action(name: String, label: String): Notification.Action {
            val intent = PendingIntent.getBroadcast(
                context,
                id.hashCode(),
                Intent(context, ReminderReceiver::class.java).setAction(name).putExtra(EXTRA_ID, id).putExtra(EXTRA_TEXT, text),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            return Notification.Action.Builder(null, label, intent).build()
        }
        val notification = Notification.Builder(context, CHANNEL)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("Reminder")
            .setContentText(text)
            .setWhen(at)
            .setCategory(Notification.CATEGORY_REMINDER)
            .setContentIntent(ReplyNotifications.openApp(context))
            .setAutoCancel(true)
            .addAction(action(ACTION_SNOOZE, "Snooze 10 min"))
            .addAction(action(ACTION_DONE, "Done"))
            .build()
        manager.notify(notificationId(id), notification)
    }
}

/** The alarm of a reminder, and the Snooze and Done buttons of its notification. */
class ReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val id = intent.getStringExtra(Reminders.EXTRA_ID)!!
        when (intent.action) {
            Reminders.ACTION_FIRE -> Reminders.fire(context, id)
            Reminders.ACTION_SNOOZE -> Reminders.snooze(context, id, intent.getStringExtra(Reminders.EXTRA_TEXT)!!)
            Reminders.ACTION_DONE -> context.getSystemService(NotificationManager::class.java).cancel(Reminders.notificationId(id))
            else -> error("Unexpected action ${intent.action}")
        }
    }
}

/**
 * Sets every ledger reminder's alarm again after the system cleared or
 * invalidated them: reboot, clock or zone change, or exact-alarm access
 * granted again. One whose time has passed fires now.
 * https://developer.android.com/develop/background-work/services/alarms/schedule
 */
class ReminderRescheduler : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val now = System.currentTimeMillis()
        // Without access Android refuses exact alarms; the grant broadcast brings us back here.
        val exact = context.getSystemService(AlarmManager::class.java).canScheduleExactAlarms()
        for (item in ActionLedger.of(context).list(Reminders.KIND, now)) {
            val id = item["id"] as String
            val at = (item["at"] as Number).toLong()
            if (at <= now) Reminders.fire(context, id) else if (exact) Reminders.schedule(context, id, at)
        }
    }
}
