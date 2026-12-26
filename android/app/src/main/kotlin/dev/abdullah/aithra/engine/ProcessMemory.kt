package dev.abdullah.aithra.engine

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.Context
import android.os.Debug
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
        lastExitInUse(context, ApplicationExitInfo.REASON_LOW_MEMORY)

    /**
     * The same for a kill for low memory or a crash, native ones included:
     * the app ended by itself, not by the user, an update or a permission
     * change.
     */
    fun lastDeath(context: Context): Long? = lastExitInUse(
        context,
        ApplicationExitInfo.REASON_LOW_MEMORY,
        ApplicationExitInfo.REASON_CRASH,
        ApplicationExitInfo.REASON_CRASH_NATIVE,
    )

    private fun lastExitInUse(context: Context, vararg reasons: Int): Long? =
        context.getSystemService(ActivityManager::class.java)
            .getHistoricalProcessExitReasons(context.packageName, 0, 0)
            .filter {
                it.reason in reasons &&
                    it.importance <= ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND_SERVICE
            }
            .maxOfOrNull { it.timestamp }
}
