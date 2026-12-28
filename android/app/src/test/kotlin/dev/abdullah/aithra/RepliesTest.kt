package dev.abdullah.aithra

import org.junit.Assert.assertEquals
import org.junit.Test

class RepliesTest {
    private class Host : Replies.Host {
        val log = mutableListOf<String>()
        override fun startService(replying: Boolean) { log += if (replying) "start" else "start job" }
        override fun stopService() { log += "stop" }
        override fun postReady(note: Replies.ReadyNote) { log += "ready ${note.chat}" }
        override fun presenceChanged(present: Boolean) { log += if (present) "here" else "gone" }
        override fun freeModels() { log += "free" }
        override fun replyingChanged(replying: Boolean) { log += "replying $replying" }
    }

    private val host = Host()
    private val replies = Replies(host).apply { shown() }
    private val scopeA = 1L shl 32
    private val scopeB = 2L shl 32

    private fun note(chat: String) = Replies.ReadyNote("Picnic", chat, 7)

    @Test
    fun aReplyOnScreenShowsNothing() {
        host.log.clear()
        replies.begin(scopeA or 1)
        replies.end(scopeA or 1, note("c1"), ownerShown = true)
        // The service is never started; stopping one that is not running does nothing.
        assertEquals(listOf("replying true", "stop", "replying false"), host.log)
    }

    @Test
    fun leavingMidReplyStartsTheServiceAndComingBackStopsIt() {
        replies.begin(scopeA or 1)
        host.log.clear()
        replies.hidden(forPicker = false)
        assertEquals(listOf("start", "gone"), host.log)
        host.log.clear()
        replies.shown()
        assertEquals(listOf("stop", "here"), host.log)
    }

    @Test
    fun aReplyThatEndsWhileAwayIsAnnouncedAndTheServiceStops() {
        replies.begin(scopeA or 1)
        replies.hidden(forPicker = false)
        host.log.clear()
        replies.end(scopeA or 1, note("c1"), ownerShown = false)
        assertEquals(listOf("ready c1", "stop", "replying false", "free"), host.log)
    }

    @Test
    fun aReplyWhoseScreenIsHiddenBehindAnotherAithraScreenIsAnnounced() {
        // The app's chat finishes while the Ask sheet is in front: Aithra is
        // visible, but not the chat.
        replies.begin(scopeA or 1)
        host.log.clear()
        replies.end(scopeA or 1, note("c1"), ownerShown = false)
        assertEquals(listOf("ready c1", "stop", "replying false"), host.log)
    }

    @Test
    fun aStoppedReplyEndsUnannounced() {
        replies.begin(scopeA or 1)
        replies.hidden(forPicker = false)
        host.log.clear()
        replies.end(scopeA or 1, null, ownerShown = false)
        assertEquals(listOf("stop", "replying false", "free"), host.log)
    }

    @Test
    fun theServiceStaysWhileAnotherReplyRuns() {
        replies.begin(scopeA or 1)
        replies.begin(scopeB or 1)
        replies.hidden(forPicker = false)
        host.log.clear()
        replies.end(scopeA or 1, note("c1"), ownerShown = false)
        assertEquals(listOf("ready c1"), host.log)
    }

    @Test
    fun anEngineThatGoesEndsOnlyItsOwnReplies() {
        replies.begin(scopeA or 1)
        replies.begin(scopeB or 1)
        replies.hidden(forPicker = false)
        host.log.clear()
        replies.endScope(scopeA)
        assertEquals(emptyList<String>(), host.log)
        replies.endScope(scopeB)
        assertEquals(listOf("stop", "replying false", "free"), host.log)
    }

    @Test
    fun presenceIsReportedOnlyWhenItChanges() {
        host.log.clear()
        replies.shown()
        assertEquals(emptyList<String>(), host.log)
    }

    @Test
    fun leavingFreesTheModelsAtOnce() {
        host.log.clear()
        replies.hidden(forPicker = false)
        assertEquals(listOf("gone", "free"), host.log)
        assertEquals(false, replies.attended)
    }

    @Test
    fun aReplyLeftBehindKeepsThemUntilItEnds() {
        replies.begin(scopeA or 1)
        host.log.clear()
        replies.hidden(forPicker = false)
        assertEquals(listOf("start", "gone"), host.log)
        host.log.clear()
        replies.end(scopeA or 1, null, ownerShown = false)
        assertEquals(listOf("stop", "replying false", "free"), host.log)
    }

    @Test
    fun aJobLeftBehindKeepsThemUntilItEndsAndIsNoReply() {
        replies.beginJob(scopeA or 1)
        assertEquals(false, replies.replying)
        host.log.clear()
        replies.hidden(forPicker = false)
        assertEquals(listOf("start job", "gone"), host.log)
        host.log.clear()
        replies.endJob(scopeA or 1)
        assertEquals(listOf("stop", "free"), host.log)
    }

    @Test
    fun aPickerAithraOpenedIsNotLeaving() {
        host.log.clear()
        replies.hidden(forPicker = true)
        assertEquals(emptyList<String>(), host.log)
        assertEquals(true, replies.attended)
        replies.shown()
        assertEquals(listOf("stop"), host.log)
    }

    @Test
    fun leavingFromThePickerFreesThem() {
        replies.hidden(forPicker = true)
        host.log.clear()
        replies.leftPicker()
        assertEquals(listOf("gone", "free"), host.log)
        host.log.clear()
        replies.leftPicker()
        assertEquals(emptyList<String>(), host.log)
        replies.shown()
        assertEquals(listOf("stop", "here"), host.log)
    }

    @Test
    fun aReplyBehindThePickerKeepsThemWhenTheUserLeavesFromIt() {
        replies.begin(scopeA or 1)
        host.log.clear()
        // Android refuses the service once the picker is left.
        replies.hidden(forPicker = true)
        assertEquals(listOf("start"), host.log)
        host.log.clear()
        replies.leftPicker()
        assertEquals(listOf("gone"), host.log)
        host.log.clear()
        replies.end(scopeA or 1, null, ownerShown = false)
        assertEquals(listOf("stop", "replying false", "free"), host.log)
    }

    @Test
    fun workThatEndsWithTheUserThereFreesNothing() {
        replies.beginJob(scopeA or 1)
        replies.begin(scopeA or 2)
        host.log.clear()
        replies.end(scopeA or 2, null, ownerShown = true)
        replies.endJob(scopeA or 1)
        assertEquals(listOf("replying false", "stop"), host.log)
    }
}
