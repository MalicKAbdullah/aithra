package dev.abdullah.aithra

import androidx.test.core.app.ApplicationProvider
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
class ChatDbBranchesTest {
    private lateinit var db: ChatDb
    private val conv = "c1"
    private var clock = 1L

    @Before
    fun open() {
        db = ChatDb(ApplicationProvider.getApplicationContext())
        db.open(ByteArray(32) { it.toByte() })
        db.createConversation(conv, "Chat", clock++, private = false, direct = false)
    }

    @After
    fun close() = db.close()

    private fun add(role: String, text: String) = db.addMessage(conv, role, text, emptyList(), null, clock++)

    private fun live() = db.messageRange(conv, 0, 1 shl 20).map { it["content"] as String }

    private fun versionsAt(seq: Int) =
        (db.messageRange(conv, seq, seq + 1).single()["versionCount"] as Int)

    /** U0 M1 U2 M3 U4 M5, the chat the reviewer edits twice. */
    private fun chat() {
        add("user", "u0"); add("model", "m1"); add("user", "u2"); add("model", "m3"); add("user", "u4"); add("model", "m5")
    }

    @Test
    fun editingThenEditingEarlierDoesNotCountTheOldBranchAsAVersionOfTheNewTail() {
        chat()
        db.branchFrom(conv, 4)
        add("user", "u4 edited"); add("model", "m5 edited")
        db.branchFrom(conv, 0)
        add("user", "u0 edited"); add("model", "m1 new"); add("user", "u2 new"); add("model", "m3 new")
        add("user", "u4 newest")
        // The branch made under the original u0 is no sibling of this message.
        assertEquals(1, versionsAt(4))
        assertEquals(2, versionsAt(0))
    }

    @Test
    fun restoringTheEarlierBranchBringsItsOwnSiblingsBack() {
        chat()
        db.branchFrom(conv, 4)
        add("user", "u4 edited"); add("model", "m5 edited")
        db.branchFrom(conv, 0)
        add("user", "u0 edited"); add("model", "m1 new")
        db.selectVersion(conv, 0, 0)
        assertEquals(listOf("u0", "m1", "u2", "m3", "u4 edited", "m5 edited"), live())
        // u4's original is a version of u4 again, and selecting it splices
        // back onto the history it came from.
        assertEquals(2, versionsAt(4))
        db.selectVersion(conv, 4, 0)
        assertEquals(listOf("u0", "m1", "u2", "m3", "u4", "m5"), live())
    }

    @Test
    fun aSingleEditStillPagesBetweenBothVersions() {
        chat()
        db.branchFrom(conv, 2)
        add("user", "u2 edited")
        assertEquals(2, versionsAt(2))
        db.selectVersion(conv, 2, 0)
        assertEquals(listOf("u0", "m1", "u2", "m3", "u4", "m5"), live())
        db.selectVersion(conv, 2, 1)
        assertEquals(listOf("u0", "m1", "u2 edited"), live())
    }

    @Test
    fun aRepliesCardsFollowTheVersionOnShow() {
        add("user", "u0")
        val first = add("model", "first")["id"] as Long
        db.putActions(first, listOf("""{"name":"a"}""", """{"name":"b"}"""))
        // Regenerate: the reply is archived, then a new one is written.
        db.truncate(conv, 1, emptySet(), emptySet(), archive = true)
        val second = add("model", "second")["id"] as Long
        db.putActions(second, listOf("""{"name":"c"}"""))
        assertEquals(listOf("""{"name":"c"}"""), cards())

        db.selectVersion(conv, 1, 0)
        assertEquals("first", live().last())
        assertEquals(listOf("""{"name":"a"}""", """{"name":"b"}"""), cards())

        db.selectVersion(conv, 1, 1)
        assertEquals("second", live().last())
        assertEquals(listOf("""{"name":"c"}"""), cards())
    }

    @Test
    fun aVersionWithoutCardsShowsNone() {
        add("user", "u0")
        val first = add("model", "first")["id"] as Long
        db.putActions(first, listOf("""{"name":"a"}"""))
        db.truncate(conv, 1, emptySet(), emptySet(), archive = true)
        add("model", "second")
        assertEquals(emptyList<String>(), cards())
        db.selectVersion(conv, 1, 0)
        assertEquals(listOf("""{"name":"a"}"""), cards())
        db.selectVersion(conv, 1, 1)
        assertEquals(emptyList<String>(), cards())
    }

    private fun cards() = db.actions(conv).map { it["data"] as String }
}

@RunWith(RobolectricTestRunner::class)
class ChatDbActionsTest {
    @Test
    fun toolCallsAreStoredPerMessageAndGoWithTheirMessage() {
        val db = ChatDb(ApplicationProvider.getApplicationContext())
        db.open(ByteArray(32) { it.toByte() })
        db.createConversation("c", "Chat", 1, private = false, direct = false)
        db.addMessage("c", "user", "set a timer", emptyList(), null, 2)
        val msg = (db.addMessage("c", "model", "", emptyList(), null, 3)["id"] as Number).toLong()
        db.putActions(msg, listOf("""{"name":"set_timer"}""", """{"name":"calculate"}"""))
        db.updateAction(msg, 1, """{"name":"calculate","state":"done"}""")
        val rows = db.actions("c")
        assertEquals(listOf(0, 1), rows.map { it["ord"] })
        assertEquals("""{"name":"calculate","state":"done"}""", rows[1]["data"])
        db.truncate("c", 1, emptySet(), emptySet(), archive = false)
        assertEquals(0, db.actions("c").size)
        db.close()
    }
}
