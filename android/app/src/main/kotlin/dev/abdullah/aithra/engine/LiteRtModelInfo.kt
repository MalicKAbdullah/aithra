@file:OptIn(ExperimentalApi::class)

package dev.abdullah.aithra.engine

import com.google.ai.edge.litertlm.ExperimentalApi
import com.google.ai.edge.litertlm.ModelInfo
import java.io.File

/**
 * What a LiteRT-LM bundle says about itself (`ModelInfo.from`): its real
 * context size, whether that size is chosen at load, whether it can think,
 * and the sampler settings its makers recommend. Read once per file.
 */
object LiteRtModelInfo {
    private val cache = HashMap<String, Map<String, Any?>>()

    /** `maxContextTokens`, `dynamicContext`, `thinks` and `sampler`, or `problem` when the file cannot be read. */
    @Synchronized
    fun of(file: File): Map<String, Any?> = cache.getOrPut("${file.path}|${file.length()}|${file.lastModified()}") {
        try {
            ModelInfo.from(file.path).use { info ->
                val llm = info as? ModelInfo.Llm
                val sampler = llm?.defaultSamplerParams()
                mapOf(
                    "maxContextTokens" to info.maxContextTokens(),
                    "dynamicContext" to info.isDynamicContext(),
                    "thinks" to (llm?.supportsThinking() ?: false),
                    "sampler" to sampler?.let {
                        mapOf("temperature" to it.temperature.toDouble(), "topK" to it.topK, "topP" to it.topP.toDouble())
                    },
                )
            }
        } catch (e: Exception) {
            mapOf("problem" to "${file.name} could not be read as a LiteRT-LM model (${e.message}).")
        }
    }
}
