package dev.abdullah.aithra

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LedgerBookTest {
    @Test
    fun idsUseKindLetterAndNeverRepeat() {
        val book = LedgerBook()
        val a = book.add("alarm", mapOf("at" to 1L))
        val r = book.add("reminder", mapOf("at" to 2L))
        book.remove("reminder", r)
        val r2 = book.add("reminder", mapOf("at" to 3L))
        assertEquals("a1", a)
        assertEquals("r2", r)
        assertEquals("r3", r2)
    }

    @Test
    fun pruneDropsOnlyExpired() {
        val book = LedgerBook()
        book.add("timer", mapOf("expires" to 10L))
        book.add("timer", mapOf("expires" to 100L))
        book.add("timer", mapOf("label" to "none"))
        assertTrue(book.prune("timer", 50))
        assertEquals(2, book.items("timer").size)
        assertTrue(!book.prune("timer", 50))
    }

    @Test
    fun replaceKeepsIdAndReturnsPrevious() {
        val book = LedgerBook()
        val id = book.add("reminder", mapOf("text" to "old"))
        val previous = book.replace("reminder", id, mapOf("text" to "new"))
        assertEquals("old", previous!!["text"])
        assertEquals(mapOf("text" to "new", "id" to id), book.items("reminder").single())
        assertNull(book.replace("reminder", "zzz", emptyMap()))
    }

    @Test
    fun plainRoundTripKeepsCounter() {
        val book = LedgerBook()
        book.add("alarm", mapOf("at" to 1L))
        val back = LedgerBook.fromPlain(book.toPlain())
        assertEquals("a2", back.add("alarm", emptyMap()))
    }
}
