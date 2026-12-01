package dev.abdullah.aithra

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class PassageTermsTest {
    @Test
    fun termsHoldWordsAndAdjacentPairs() {
        val t = PassageTerms.terms("Invoice 4471, total due")
        assertTrue("4471" in t)
        assertTrue("invoice 4471" in t)
        assertTrue("4471 total" in t)
    }

    @Test
    fun rarerTermsRankFirst() {
        // "ferry" is in one passage of four, "the" in all of them.
        val matches = mapOf(
            "the" to listOf("a", "b", "c", "d"),
            "ferry" to listOf("c"),
        )
        assertEquals("c", PassageTerms.rank(matches, 4).first())
    }

    @Test
    fun fusionFavoursPassagesHighInEitherList() {
        val fused = PassageTerms.fuse(listOf(listOf("a", "b", "c"), listOf("c", "d")))
        assertEquals("c", fused.first())
        assertEquals(setOf("a", "b", "c", "d"), fused.toSet())
    }

    @Test
    fun anExactTermAloneIsEnoughToFindAPassage() {
        val matches = mapOf("4471" to listOf("doc#7"))
        assertEquals(listOf("doc#7"), PassageTerms.rank(matches, 50))
    }
}
