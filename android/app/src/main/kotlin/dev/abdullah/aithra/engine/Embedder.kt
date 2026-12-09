package dev.abdullah.aithra.engine

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import java.util.concurrent.Executor

/** Something that turns texts into unit vectors; the seam that lets search be tested without a model. */
interface TextEmbedder {
    fun embed(modelPath: String, texts: List<String>): List<FloatArray>

    /** The unit vector of [text] as a search query. */
    fun embedQuery(modelPath: String, text: String): FloatArray =
        embed(modelPath, listOf(Embedder.query(text))).single()
}

/**
 * Sentence embeddings from EmbeddingGemma through llama.cpp, for cross-chat
 * recall. The model loads on first use and is freed after a minute without
 * work, so it only holds memory while recall or indexing runs, or while
 * [hold] keeps it ready for a message being written. Every call, the idle
 * release included, runs on [executor], so none of them waits on another
 * thread (least of all the main thread).
 *
 * One reply looks its question up several times (recall, memories, tool
 * ranking, documents, library), so the latest query's vector is kept until
 * another query or a release replaces it: a vector depends only on the
 * model and the text.
 */
class Embedder(private val executor: Executor) : TextEmbedder {
    private var handle = 0L
    private var path: String? = null
    private val main = Handler(Looper.getMainLooper())
    private var lastUse = 0L
    private var held = false
    private var lastQuery: Pair<String, FloatArray>? = null

    // The timer can fire while an embed runs; the check on the executor
    // keeps a model that was just used or is held.
    private val freeIdle = Runnable {
        executor.execute { if (!held && SystemClock.uptimeMillis() - lastUse >= IDLE_MS) release() }
    }

    /** Unit vectors of [DIMS] floats, one per text. Call on [executor]. */
    override fun embed(modelPath: String, texts: List<String>): List<FloatArray> {
        main.removeCallbacks(freeIdle)
        load(modelPath)
        val start = System.nanoTime()
        val out = LlamaNative.nativeEmbedBatch(handle, texts.toTypedArray()).map(::truncate)
        Log.i(LOG_TAG, "embed texts=${texts.size} ms=${(System.nanoTime() - start) / 1_000_000}")
        lastUse = SystemClock.uptimeMillis()
        main.postDelayed(freeIdle, IDLE_MS)
        return out
    }

    /** The vector of search query [text], embedded once per text. Call on [executor]. */
    override fun embedQuery(modelPath: String, text: String): FloatArray {
        lastQuery?.let { (q, v) -> if (q == text && path == modelPath) return v }
        val v = embed(modelPath, listOf(query(text))).single()
        lastQuery = text to v
        return v
    }

    /**
     * Loads [modelPath] now and keeps it past the idle release until
     * [unhold], so the first lookup of a message being written does not
     * wait for the load. Call on [executor].
     */
    fun hold(modelPath: String) {
        main.removeCallbacks(freeIdle)
        held = true
        load(modelPath)
    }

    /** Lets the idle release free the model again. Any thread. */
    fun unhold() {
        executor.execute {
            held = false
            lastUse = SystemClock.uptimeMillis()
            main.postDelayed(freeIdle, IDLE_MS)
        }
    }

    /** Frees the model now, held or not, after any embedding already queued. Any thread. */
    fun releaseNow() {
        main.removeCallbacks(freeIdle)
        executor.execute {
            held = false
            release()
        }
    }

    private fun load(modelPath: String) {
        if (path == modelPath) return
        ModelFormat.require(java.io.File(modelPath), "llamacpp")
        release()
        val start = System.nanoTime()
        handle = LlamaNative.nativeEmbedLoad(modelPath, THREADS)
        path = modelPath
        Log.i(LOG_TAG, "load ms=${(System.nanoTime() - start) / 1_000_000}")
    }

    private fun release() {
        if (handle != 0L) LlamaNative.nativeEmbedFree(handle)
        handle = 0L
        path = null
        lastQuery = null
    }

    companion object {
        /**
         * EmbeddingGemma is trained with Matryoshka learning, so the first
         * 256 of its 768 dimensions, renormalised, keep most of the quality
         * at a third of the storage and scan time.
         */
        const val DIMS = 256
        private const val THREADS = 4
        private const val IDLE_MS = 60_000L
        private const val LOG_TAG = "aithra.embed"

        // EmbeddingGemma's retrieval prompts.
        fun query(text: String) = "task: search result | query: $text"
        fun document(text: String) = "title: none | text: $text"

        private fun truncate(v: FloatArray): FloatArray {
            val out = v.copyOf(minOf(DIMS, v.size))
            var norm = 0.0
            for (x in out) norm += x * x
            val n = Math.sqrt(norm).toFloat()
            if (n > 0f) for (i in out.indices) out[i] /= n
            return out
        }
    }
}
