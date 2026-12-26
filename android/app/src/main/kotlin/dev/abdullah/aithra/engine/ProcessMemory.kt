package dev.abdullah.aithra.engine

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.Context
import android.os.Debug
import android.os.Process
import android.os.SystemClock
import java.io.File

/**
 * The memory this process holds that Android cannot take back without
 * killing it, and what it may still grow into: the figures a context size
 * is chosen by.
 *
 * Owned memory is anonymous and shared-memory pages (`RssAnon` and
 * `RssShmem`: the engine's allocations, CPU-side caches and activations)
 * plus graphics memory (`summary.graphics`: GPU buffers, which are not in
 * the resident set). The model's weights are mapped from its file, so the
 * kernel can drop and re-read them; they are left out on both sides of the
 * budget.
 */
object ProcessMemory {
    /** Anonymous and shared-memory pages resident now, in KB. */
    fun residentKb(): Long {
        var kb = 0L
        File("/proc/self/status").forEachLine { line ->
            if (line.startsWith("RssAnon:") || line.startsWith("RssShmem:")) {
                kb += line.split(Regex("\\s+"))[1].toLong()
            }
        }
        return kb
    }

    /** GPU and other graphics memory this process holds, in KB. */
    fun graphicsKb(): Long =
        Debug.MemoryInfo().also { Debug.getMemoryInfo(it) }.getMemoryStat("summary.graphics").toLong()

    fun ownedKb(): Long = residentKb() + graphicsKb()

    /**
     * What this process can hold before the low-memory killer acts on it:
     * - `availMem`: memory the system can hand out now, free pages and page
     *   cache it can drop;
     * - plus what this process already owns, which a larger load replaces
     *   (the model is unloaded first);
     * - minus `threshold`: at or below that much available memory the
     *   system is in low-memory state and starts killing.
     */
    fun budget(context: Context): Map<String, Any?> {
        val mem = ActivityManager.MemoryInfo().also {
            context.getSystemService(ActivityManager::class.java).getMemoryInfo(it)
        }
        val owned = ownedKb() * 1024
        return mapOf(
            "availBytes" to mem.availMem,
            "ownedBytes" to owned,
            "thresholdBytes" to mem.threshold,
            "budgetBytes" to mem.availMem + owned - mem.threshold,
        )
    }

    /**
     * When this app's process was last killed for low memory while in use
     * (on screen or running a reply's foreground service), in epoch ms;
     * null when it never was.
     */
    fun lastLowMemoryKill(context: Context): Long? =
        context.getSystemService(ActivityManager::class.java)
            .getHistoricalProcessExitReasons(context.packageName, 0, 0)
            .filter { it.reason == ApplicationExitInfo.REASON_LOW_MEMORY && inUse(it.importance) }
            .maxOfOrNull { it.timestamp }

    /**
     * Whether the app's main process, at work at [sinceMs] (epoch), was
     * closed in an ordinary way: by the user, by an update, or by Android
     * while it was not in use. False after a crash, a low-memory kill in use,
     * or an end Android has no record of, such as the phone going down.
     *
     * A process that was already up at [sinceMs] is that same process: the
     * app was swiped away and opened again, and nothing took it down.
     */
    fun closedCleanly(context: Context, sinceMs: Long): Boolean {
        val upMs = SystemClock.elapsedRealtime() - Process.getStartElapsedRealtime()
        if (wasRunning(sinceMs, System.currentTimeMillis(), upMs)) return true
        val end = context.getSystemService(ActivityManager::class.java)
            .getHistoricalProcessExitReasons(context.packageName, 0, 0)
            .filter { it.processName == context.packageName && it.timestamp >= sinceMs }
            .minByOrNull { it.timestamp }
            ?: return false
        return isCleanEnd(end.reason, end.importance)
    }

    /** Whether a process up for [upMs] at [nowMs] was already running at [sinceMs]. */
    internal fun wasRunning(sinceMs: Long, nowMs: Long, upMs: Long) = nowMs - upMs <= sinceMs

    internal fun isCleanEnd(reason: Int, importance: Int): Boolean = when (reason) {
        ApplicationExitInfo.REASON_LOW_MEMORY -> !inUse(importance)
        ApplicationExitInfo.REASON_USER_REQUESTED,
        ApplicationExitInfo.REASON_USER_STOPPED,
        ApplicationExitInfo.REASON_PACKAGE_UPDATED,
        ApplicationExitInfo.REASON_PACKAGE_STATE_CHANGE,
        ApplicationExitInfo.REASON_PERMISSION_CHANGE,
        ApplicationExitInfo.REASON_FREEZER,
        ApplicationExitInfo.REASON_EXIT_SELF,
        -> true
        else -> false
    }

    private fun inUse(importance: Int) =
        importance <= ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND_SERVICE
}
