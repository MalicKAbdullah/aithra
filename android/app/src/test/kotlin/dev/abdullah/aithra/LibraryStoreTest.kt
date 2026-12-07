package dev.abdullah.aithra

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.io.ByteArrayInputStream
import java.io.IOException
import java.io.InputStream

/** A folder in memory: files by document id, and how often each was opened. */
private class FakeFolder : LibraryFiles {
    class File(var bytes: ByteArray, var modified: Long, val name: String)

    val files = linkedMapOf<String, File>()
    val opened = HashMap<String, Int>()
    var unreadable = false

    /** Documents whose opening fails with this, as a file that exhausts memory does. */
    val failing = HashMap<String, Throwable>()

    fun put(id: String, text: String, modified: Long, name: String = "$id.txt") {
        files[id] = File(text.toByteArray(), modified, name)
    }

    override fun walk(folder: String, visitDirectory: (List<LibraryEntry>) -> Unit) {
        if (unreadable) throw IOException("The folder can no longer be read.")
        visitDirectory(files.map { (id, f) -> LibraryEntry(id, "content://lib/$id", f.name, "text/plain", f.modified, f.bytes.size.toLong()) })
    }

    override fun open(uri: String): InputStream {
        val id = uri.removePrefix("content://lib/")
        opened[id] = (opened[id] ?: 0) + 1
        failing[id]?.let { throw it }
        return ByteArrayInputStream(files.getValue(id).bytes)
    }
}

@RunWith(RobolectricTestRunner::class)
class LibraryStoreTest {
    private lateinit var context: Context
    private lateinit var db: ChatDb
    private val folder = FakeFolder()
    private val key = ByteArray(32) { it.toByte() }
    private var folderId = ""

    private val library get() = db.library

    @Before
    fun open() {
        context = ApplicationProvider.getApplicationContext()
        db = ChatDb(context)
        db.open(key)
        folderId = library.addFolder("content://tree/docs", "Docs", 1)
    }

    @After
    fun close() = db.close()

    private fun scan(retryFailed: Boolean = false) = library.scan(folderId, folder, 10, retryFailed)

    /** Indexes every pending file, as the Dart loop does. */
    private fun indexAll(): List<Map<String, Any?>?> = buildList {
        while (true) {
            val file = library.nextPending() ?: break
            add(library.index(context, folder, file, 20))
        }
    }

    private fun counts() = library.folders().single().let {
        listOf("files", "indexed", "pending", "failed", "skipped").map { k -> it[k] as Int }
    }

    @Test
    fun scanFindsAddedChangedAndRemovedFiles() {
        folder.put("a", "alpha harbour text", 1)
        folder.put("b", "bravo ferry text", 1)
        assertEquals(LibraryStore.Scan(2, 0, 0), scan())
        assertEquals(listOf(2, 0, 2, 0, 0), counts())
        indexAll()
        assertEquals(listOf(2, 2, 0, 0, 0), counts())

        folder.put("b", "bravo ferry timetable", 2)
        folder.put("c", "charlie text", 1)
        folder.files.remove("a")
        assertEquals(LibraryStore.Scan(1, 1, 1), scan())
        assertEquals(listOf(2, 0, 2, 0, 0), counts())
    }

    @Test
    fun aChangedFileKeepsItsOldPassagesUntilTheNewOnesReplaceThem() {
        folder.put("a", "alpha harbour", 1)
        scan()
        val first = indexAll().single()!!["id"] as String
        folder.put("a", "alpha lighthouse", 2)
        assertEquals(LibraryStore.Scan(0, 1, 0), scan())
        assertTrue(db.documents.document(first) != null)
        val second = indexAll().single()!!["id"] as String
        assertTrue(first != second)
        assertNull(db.documents.document(first))
        assertEquals(1, db.documents.searchLibrary(NoEmbedder, null, "lighthouse", 0, 10).size)
        assertEquals(0, db.documents.searchLibrary(NoEmbedder, null, "harbour", 0, 10).size)
    }

    @Test
    fun aRemovedFileTakesItsDocumentWithIt() {
        folder.put("a", "alpha harbour", 1)
        scan()
        val id = indexAll().single()!!["id"] as String
        folder.files.remove("a")
        assertEquals(LibraryStore.Scan(0, 0, 1), scan())
        assertNull(db.documents.document(id))
        assertEquals(listOf(0, 0, 0, 0, 0), counts())
    }

    @Test
    fun unchangedFilesAreNeverReadAgain() {
        folder.put("a", "alpha", 1)
        folder.put("b", "bravo", 1)
        scan()
        indexAll()
        val reads = folder.opened.toMap()
        assertEquals(LibraryStore.Scan(0, 0, 0), scan())
        assertTrue(library.nextPending() == null)
        assertEquals(reads, folder.opened)
    }

    @Test
    fun indexingResumesAfterTheAppIsKilledWhereItStopped() {
        folder.put("a", "alpha harbour", 1)
        folder.put("b", "bravo ferry", 1)
        folder.put("c", "charlie lighthouse", 1)
        scan()
        library.index(context, folder, library.nextPending()!!, 20)
        // The process dies here; the next one opens the same database.
        db.close()
        db = ChatDb(context).also { it.open(key) }
        assertEquals(listOf(3, 1, 2, 0, 0), counts())
        folder.opened.clear()
        assertEquals(2, indexAll().size)
        assertEquals(listOf(3, 3, 0, 0, 0), counts())
        assertNull(folder.opened["a"])
        assertEquals(1, db.documents.searchLibrary(NoEmbedder, null, "ferry", 0, 10).size)
    }

    @Test
    fun aFileThatCannotBeReadFailsWithTheReasonAndOnlyARescanRetriesIt() {
        folder.put("a", "alpha", 1)
        folder.put("bin", "x", 1, name = "bin.dat")
        folder.files.getValue("bin").bytes = byteArrayOf(1, 0, 2, 0)
        scan()
        indexAll()
        assertEquals(listOf(2, 1, 0, 0, 1), counts())
        val skipped = library.filesPage(folderId, LibraryStore.SKIPPED, 0, 10).single()
        assertEquals("Not a PDF, Word or text file.", skipped["error"])

        folder.put("c", "gamma", 1, name = "c.docx")
        scan()
        indexAll()
        val failed = library.filesPage(folderId, LibraryStore.FAILED, 0, 10).single()
        assertEquals("This Word file has no document text.", failed["error"])
        assertEquals(LibraryStore.Scan(0, 0, 0), scan())
        assertEquals(0, counts()[2])
        scan(retryFailed = true)
        assertEquals(1, counts()[2])
    }

    @Test
    fun aFolderThatCannotBeListedLosesNothing() {
        folder.put("a", "alpha", 1)
        scan()
        indexAll()
        folder.unreadable = true
        try {
            scan()
        } catch (_: IOException) {
        }
        assertEquals(listOf(1, 1, 0, 0, 0), counts())
        assertEquals("The folder can no longer be read.", library.folders().single()["error"])
    }

    @Test
    fun removingAFolderDeletesItsIndex() {
        folder.put("a", "alpha harbour", 1)
        scan()
        val id = indexAll().single()!!["id"] as String
        library.removeFolder(folderId)
        assertNull(db.documents.document(id))
        assertTrue(library.folders().isEmpty())
        assertEquals(0, db.documents.searchLibrary(NoEmbedder, null, "harbour", 0, 10).size)
    }

    @Test
    fun theChatRemembersWhetherItSearchesTheLibrary() {
        db.createConversation("c1", "Chat", 1, private = false, direct = false, searchLibrary = true)
        assertEquals(true, db.getConversation("c1")!!["searchLibrary"])
        db.updateConversation("c1", mapOf("searchLibrary" to false))
        assertEquals(false, db.getConversation("c1")!!["searchLibrary"])
    }

    @Test
    fun libraryDocumentsSurviveTheAbandonedDocumentSweep() {
        folder.put("a", "alpha", 1)
        scan()
        val id = indexAll().single()!!["id"] as String
        db.documents.sweepAbandoned(Long.MAX_VALUE)
        assertTrue(db.documents.document(id) != null)
    }

    @Test
    fun aFileThatFailsInAnyWayIsMarkedFailedAndTheRestAreIndexed() {
        folder.put("a", "alpha", 1)
        folder.put("b", "bravo", 1)
        folder.put("c", "charlie", 1)
        folder.failing["a"] = OutOfMemoryError("no room")
        folder.failing["b"] = IllegalStateException("provider went away")
        scan()
        val results = indexAll()
        assertEquals(listOf(null, null), results.take(2))
        assertEquals(listOf(3, 1, 0, 2, 0), counts())
        val reasons = library.filesPage(folderId, LibraryStore.FAILED, 0, 10).map { it["error"] as String }
        assertEquals(listOf("Not enough memory to read this file.", "provider went away"), reasons)
    }
}

private object NoEmbedder : dev.abdullah.aithra.engine.TextEmbedder {
    override fun embed(modelPath: String, texts: List<String>): List<FloatArray> = error("no model in this test")
}
