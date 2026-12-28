package dev.abdullah.aithra.engine

import android.content.Context
import android.util.Log
import dev.abdullah.aithra.Events
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong

/**
 * Owns the one loaded model. Every engine call runs on a single background
 * thread, so loads and generations are serialized and never touch the UI
 * thread; the engine stays loaded between calls until [unload] or another
 * [load].
 *
 * Generations are cancelled by request id, so a Stop that arrives while
 * the request still waits in the queue, or during its prefill, is not lost.
 * Request ids are Longs scoped per Flutter engine (see NativeChannels), as
 * the app and the Ask sheet each number their own requests.
 */
class EngineHost(private val context: Context) {
    private val worker = Executors.newSingleThreadExecutor { r -> Thread(r, "aithra-engine") }
    @Volatile private var engine: LlmEngine? = null

    private val lock = Any()
    private val queued = HashSet<Long>()
    private val cancelled = HashSet<Long>()
    private val background = HashSet<Long>()
    private var running: Long? = null

    /** What the loaded [engine] was loaded with, and what that load measured. */
    private var loadedArgs: Map<String, Any?>? = null
    private var loadedResult: Map<String, Any?>? = null

    fun <T> submit(block: () -> T, onResult: (Result<T>) -> Unit) {
        worker.execute { onResult(runCatching(block)) }
    }

    /**
     * Marks [requestId] as waiting for the engine; call when it is
     * submitted. A foreground request cancels every background one, queued
     * or running, whichever Flutter engine sent it: the user never waits on
     * housekeeping, even housekeeping the other engine started.
     */
    fun enqueue(requestId: Long, isBackground: Boolean) = synchronized(lock) {
        queued += requestId
        if (isBackground) {
            background += requestId
        } else {
            cancelBackground()
        }
    }

    /** Cancels [requestId] whether it is waiting or running. Any thread. */
    fun cancel(requestId: Long) = synchronized(lock) {
        if (requestId !in queued) return@synchronized
        cancelled += requestId
        if (running == requestId) engine?.cancel()
    }

    /**
     * Stops whatever runs and frees the model, for Android's memory
     * pressure; the reply that was cut short reports `cancelled`.
     */
    fun release() {
        synchronized(lock) {
            running?.let { cancelled += it }
            engine?.cancel()
        }
        submit({ unload() }) {
            Events.send(mapOf("type" to "engine", "kind" to "released"))
        }
    }

    /**
     * Returns load time and peak RSS while loading. Loading what is already
     * loaded returns that load's figures without loading again, so the app
     * and the Ask sheet can each make sure of the model they share.
     */
    fun load(args: Map<String, Any?>): Map<String, Any?> {
        if (engine != null && args == loadedArgs) return loadedResult!!
        unload()
        val path = args["path"] as String
        val runtime = args["runtime"] as String
        ModelFormat.require(File(path), runtime)
        val cacheBefore = EngineCache.snapshot(context)
        val sampler = RssSampler().also { it.start() }
        val start = System.nanoTime()
        val loaded = try {
            when (runtime) {
                "litertlm" -> LiteRtEngine(
                    path = path,
                    backend = args["backend"] as String,
                    vision = args["vision"] as Boolean,
                    maxTokens = args["maxTokens"] as Int?,
                    contextSize = args["contextSize"] as Int,
                    drafts = args["drafts"] as Boolean,
                    cacheDir = EngineCache.dir(context).path,
                    nativeLibraryDir = context.applicationInfo.nativeLibraryDir,
                )
                "llamacpp" -> LlamaEngine(path, args["threads"] as Int, args["contextSize"] as Int)
                else -> throw IllegalArgumentException("Unknown runtime $runtime")
            }
        } finally {
            sampler.stop()
        }
        engine = loaded
        loadedArgs = args
        val loadMs = (System.nanoTime() - start) / 1e6
        val cacheWrittenMb = EngineCache.written(cacheBefore, EngineCache.snapshot(context)) / (1024.0 * 1024.0)
        Log.i("aithra.engine", "loaded $runtime/${args["backend"]} in ${loadMs.toLong()} ms, wrote ${cacheWrittenMb.toLong()} MB of cache")
        val result = mapOf(
            "loadMs" to loadMs,
            "peakRssMb" to sampler.peakMb,
            "peakOwnedMb" to sampler.peakOwnedMb,
            "contextSize" to loaded.contextSize,
            "cacheWrittenMb" to cacheWrittenMb,
        )
        loadedResult = result
        // Every Flutter engine caches what it believes is loaded.
        Events.send(mapOf("type" to "engine", "kind" to "loaded"))
        return result
    }

    fun generate(
        requestId: Long,
        request: GenerateRequest,
        onText: (String) -> Boolean,
        onThought: (String) -> Unit,
    ): Map<String, Any?> {
        try {
            val current = engine ?: throw IllegalStateException("No model is loaded")
            synchronized(lock) {
                running = requestId
                current.resetCancel()
                if (requestId in cancelled) {
                    return GenerateStats.cancelledBeforeStart.toMap()
                }
            }
            val sampler = RssSampler().also { it.start() }
            val stats = try {
                current.generate(request, onText, onThought)
            } finally {
                sampler.stop()
            }
            return stats.toMap() + ("peakRssMb" to sampler.peakMb) + ("peakOwnedMb" to sampler.peakOwnedMb)
        } finally {
            synchronized(lock) {
                running = null
                queued -= requestId
                cancelled -= requestId
                background -= requestId
            }
        }
    }

    /** See [LlmEngine.prepare]; nothing while no model is loaded. */
    fun prepare(turns: List<ChatTurn>, sampling: Sampling, tools: String?, reuse: Boolean) {
        engine?.prepare(turns, sampling, tools, reuse)
    }

    /** Per-turn token counts and prompt overhead; both null without a tokenizer. */
    fun countTokens(turns: List<ChatTurn>): Map<String, Any?> {
        val current = engine ?: throw IllegalStateException("No model is loaded")
        return mapOf(
            "counts" to current.countTurns(turns)?.toList(),
            "overhead" to current.promptOverhead,
        )
    }

    fun unload() {
        val current = engine ?: return
        current.close()
        engine = null
        loadedArgs = null
        loadedResult = null
        Events.send(mapOf("type" to "engine", "kind" to "unloaded"))
    }

    /**
     * Frees the model once the replies already queued have run; housekeeping
     * stops now. For when the app's UI is gone for good (swiped from
     * recents): nothing will use the model again in this process, and a
     * reopened app loads it afresh.
     */
    fun releaseWhenIdle() {
        synchronized(lock) { cancelBackground() }
        submit({ unload() }) {}
    }

    /** Call with [lock] held. */
    private fun cancelBackground() {
        cancelled += background
        if (running in background) engine?.cancel()
    }
}

/**
 * Samples this process's resident set size until stopped and keeps the
 * peak, and the peak of the memory it owns (see [ProcessMemory]). Graphics
 * memory is read once, when sampling stops: GPU buffers are allocated at
 * load and held, and reading it takes far longer than a sampling period.
 */
class RssSampler {
    private val peakKb = AtomicLong(0)
    private val peakResidentKb = AtomicLong(0)
    @Volatile private var running = false
    private var thread: Thread? = null
    private var graphicsKb = 0L

    val peakMb: Double get() = peakKb.get() / 1024.0

    val peakOwnedMb: Double get() = (peakResidentKb.get() + graphicsKb) / 1024.0

    private fun sample() {
        peakKb.accumulateAndGet(currentRssKb()) { a, b -> maxOf(a, b) }
        peakResidentKb.accumulateAndGet(ProcessMemory.residentKb()) { a, b -> maxOf(a, b) }
    }

    fun start() {
        running = true
        thread = Thread({
            while (running) {
                sample()
                Thread.sleep(50)
            }
        }, "aithra-rss").apply { isDaemon = true; start() }
    }

    fun stop() {
        running = false
        thread?.join()
        sample()
        graphicsKb = ProcessMemory.graphicsKb()
    }

    companion object {
        fun currentRssKb(): Long =
            File("/proc/self/status").readLines()
                .first { it.startsWith("VmRSS:") }
                .split(Regex("\\s+"))[1].toLong()
    }
}
