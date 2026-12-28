@file:OptIn(ExperimentalApi::class)

package dev.abdullah.aithra.engine

import com.google.ai.edge.litertlm.ExperimentalApi
import com.google.ai.edge.litertlm.ModelInfo
import java.io.File

/**
 * What a LiteRT-LM bundle says about itself (`ModelInfo.from`): the
 * context it loads with by default, whether that size is chosen at load,
 * its key and value cache ([LiteRtKvCache]), whether it can think and draft, and the
 * sampler settings its makers recommend. Read once per file.
 */
object LiteRtModelInfo {
    private val cache = HashMap<String, Map<String, Any?>>()

    /** `maxContextTokens`, `dynamicContext`, `kvTokens`, `kvBytesPerToken`, `thinks`, `drafts` and `sampler`, or `problem` when the file cannot be read. */
    @Synchronized
    fun of(file: File): Map<String, Any?> = cache.getOrPut("${file.path}|${file.length()}|${file.lastModified()}") {
        try {
            ModelInfo.from(file.path).use { info ->
                val llm = info as? ModelInfo.Llm
                val sampler = llm?.defaultSamplerParams()
                val cache = LiteRtKvCache.read(file)
                mapOf(
                    "maxContextTokens" to info.maxContextTokens(),
                    "dynamicContext" to info.isDynamicContext(),
                    "kvTokens" to cache?.tokens,
                    "kvBytesPerToken" to cache?.bytesPerToken,
                    "thinks" to (llm?.supportsThinking() ?: false),
                    "drafts" to (llm?.hasSpeculativeDecodingSupport() ?: false),
                    // A bundle that leaves sampling unset (or greedy) reports
                    // zeros here; only a complete top-k/top-p recommendation
                    // is passed on, so the catalog's own settings apply
                    // otherwise.
                    "sampler" to sampler
                        ?.takeIf { it.temperature > 0f && it.topK > 0 && it.topP > 0f && it.topP <= 1f }
                        ?.let {
                            mapOf("temperature" to it.temperature.toDouble(), "topK" to it.topK, "topP" to it.topP.toDouble())
                        },
                )
            }
        } catch (e: Exception) {
            mapOf("problem" to "${file.name} could not be read as a LiteRT-LM model (${e.message}).")
        }
    }
}
