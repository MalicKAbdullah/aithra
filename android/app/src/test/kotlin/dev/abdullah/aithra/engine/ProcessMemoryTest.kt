package dev.abdullah.aithra.engine

import android.app.ActivityManager.RunningAppProcessInfo.IMPORTANCE_CACHED
import android.app.ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND
import android.app.ApplicationExitInfo
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ProcessMemoryTest {
    private fun clean(reason: Int, importance: Int = IMPORTANCE_FOREGROUND) = ProcessMemory.isCleanEnd(reason, importance)

    @Test
    fun closingOrUpdatingTheAppIsAnOrdinaryEnd() {
        assertTrue(clean(ApplicationExitInfo.REASON_USER_REQUESTED))
        assertTrue(clean(ApplicationExitInfo.REASON_PACKAGE_UPDATED))
    }

    @Test
    fun aProcessAlreadyRunningWhenTheCheckBeganNeverEnded() {
        assertTrue(ProcessMemory.wasRunning(sinceMs = 5_000, nowMs = 9_000, upMs = 6_000))
        assertFalse(ProcessMemory.wasRunning(sinceMs = 5_000, nowMs = 9_000, upMs = 1_000))
    }

    @Test
    fun aCrashIsNot() {
        assertFalse(clean(ApplicationExitInfo.REASON_CRASH_NATIVE))
        assertFalse(clean(ApplicationExitInfo.REASON_CRASH))
        assertFalse(clean(ApplicationExitInfo.REASON_SIGNALED))
        assertFalse(clean(ApplicationExitInfo.REASON_ANR))
    }

    @Test
    fun aLowMemoryKillCountsOnlyWhileInUse() {
        assertFalse(clean(ApplicationExitInfo.REASON_LOW_MEMORY))
        assertTrue(clean(ApplicationExitInfo.REASON_LOW_MEMORY, IMPORTANCE_CACHED))
    }
}
