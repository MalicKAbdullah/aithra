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

    @Test
    fun theUnrelatedThresholdRisesWithTheNumberOfCandidates() {
        val fit = Relatedness.NullFit(0.2, 0.1)
        assertTrue(Relatedness.threshold(fit, 20_000) > Relatedness.threshold(fit, 1_000))
        // About 4.75 sigma for a thousand candidates (tail 1e-6).
        assertEquals(0.2 + 4.7534 * 0.1, Relatedness.threshold(fit, 1_000), 0.001)
    }

    @Test
    fun aRelatedPairDoesNotMoveTheUnrelatedFit() {
        val samples = FloatArray(1001) { 0.2f + (it % 21 - 10) * 0.01f }
        samples[0] = 0.95f
        val fit = Relatedness.fit(samples)
        assertEquals(0.2, fit.center, 0.01)
        assertTrue(fit.scale < 0.15)
    }
}
