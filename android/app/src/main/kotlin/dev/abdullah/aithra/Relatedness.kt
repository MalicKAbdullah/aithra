package dev.abdullah.aithra

import kotlin.math.ceil
import kotlin.math.ln
import kotlin.math.sqrt

/**
 * Decides whether a similarity between a query and a stored text means
 * "related", from what an embedding model gives for texts that are not.
 *
 * Similarities between unrelated texts (queries against messages of other
 * chats, sampled from the user's own data) are summarised by a robust
 * centre and scale, so the odd pair that really is related does not move
 * them. A similarity counts as related when it lies beyond the point where
 * an unrelated text would be expected to reach it for at most one query in
 * N, N being the number of candidates: the more candidates, the further out
 * that point lies. No similarity or count is fixed in advance.
 */
object Relatedness {
    class NullFit(val center: Double, val scale: Double)

    /** Queries to sample for the unrelated distribution: enough pairs (queries times candidates) as the corpus grows. */
    fun sampleSize(candidates: Int): Int = ceil(sqrt(candidates.toDouble())).toInt().coerceAtLeast(1)

    /** The median and the scale (1.4826 times the median absolute deviation) of [samples]. */
    fun fit(samples: FloatArray): NullFit {
        require(samples.isNotEmpty()) { "no samples" }
        val centre = median(samples.copyOf())
        val deviations = FloatArray(samples.size) { Math.abs(samples[it] - centre.toFloat()) }
        return NullFit(centre, 1.4826 * median(deviations))
    }

    /** The similarity a query must exceed to be related to a candidate among [candidates]. */
    fun threshold(fit: NullFit, candidates: Int): Double {
        require(candidates >= 1)
        // An unrelated candidate passes with probability p; with N candidates
        // some candidate passes with probability about N * p, held to 1 / N.
        val tail = 1.0 / (candidates.toDouble() * candidates)
        return fit.center + upperTailZ(tail) * fit.scale
    }

    private fun median(a: FloatArray): Double {
        a.sort()
        return if (a.size % 2 == 1) a[a.size / 2].toDouble() else (a[a.size / 2 - 1] + a[a.size / 2]) / 2.0
    }

    /** z such that P(Z > z) = [tail] for a standard normal Z (Acklam's rational approximation). */
    fun upperTailZ(tail: Double): Double {
        require(tail > 0.0 && tail < 0.5) { "tail out of range" }
        val q = sqrt(-2.0 * ln(tail))
        val num = ((((C[0] * q + C[1]) * q + C[2]) * q + C[3]) * q + C[4]) * q + C[5]
        val den = (((D[0] * q + D[1]) * q + D[2]) * q + D[3]) * q + 1.0
        return -(num / den)
    }

    private val C = doubleArrayOf(-7.784894002430293e-03, -3.223964580411365e-01, -2.400758277161838e+00, -2.549732539343734e+00, 4.374664141464968e+00, 2.938163982698783e+00)
    private val D = doubleArrayOf(7.784695709041462e-03, 3.224671290700398e-01, 2.445134137142996e+00, 3.754408661907416e+00)
}
