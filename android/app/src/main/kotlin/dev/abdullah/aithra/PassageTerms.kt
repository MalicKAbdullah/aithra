package dev.abdullah.aithra

import kotlin.math.ln

/**
 * Exact-term matching over document passages, which meaning-based search
 * handles poorly: an invoice number, a name or "clause 7.2" has no
 * neighbours in embedding space. Each passage is indexed by the hashes of
 * its words and adjacent word pairs (see DocumentStore); a question is
 * matched on the same terms, rarer terms counting for more.
 */
object PassageTerms {
    private val word = Regex("[\\p{L}\\p{N}]+")

    /** Distinct lower-cased words of [text] and its adjacent word pairs. */
    fun terms(text: String): Set<String> {
        val words = word.findAll(text).map { it.value.lowercase() }.toList()
        val out = LinkedHashSet<String>(words.size * 2)
        out.addAll(words)
        for (i in 0 until words.size - 1) out.add(words[i] + " " + words[i + 1])
        return out
    }

    /** Inverse document frequency of a term found in [df] of [total] passages. */
    fun idf(df: Int, total: Int): Double = ln(1.0 + (total - df + 0.5) / (df + 0.5))

    /**
     * Passages ranked by the summed [idf] of the question terms they hold,
     * best first. [matches] maps each question term to the passages that
     * contain it; passages with no match are absent.
     */
    fun rank(matches: Map<String, List<String>>, total: Int): List<String> {
        val score = HashMap<String, Double>()
        for ((_, passages) in matches) {
            val w = idf(passages.size, total)
            for (p in passages) score[p] = (score[p] ?: 0.0) + w
        }
        return score.entries.sortedWith(compareByDescending<Map.Entry<String, Double>> { it.value }.thenBy { it.key }).map { it.key }
    }

    /** Reciprocal rank fusion of ranked lists: a passage high in either list is high in the result. */
    fun fuse(lists: List<List<String>>, k: Int = 60): List<String> {
        val score = HashMap<String, Double>()
        for (list in lists) list.forEachIndexed { rank, id -> score[id] = (score[id] ?: 0.0) + 1.0 / (k + rank + 1) }
        return score.entries.sortedWith(compareByDescending<Map.Entry<String, Double>> { it.value }.thenBy { it.key }).map { it.key }
    }
}
