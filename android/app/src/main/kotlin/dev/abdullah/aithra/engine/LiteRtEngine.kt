@file:OptIn(ExperimentalApi::class)

package dev.abdullah.aithra.engine

import com.google.ai.edge.litertlm.ActivationDataType
import com.google.ai.edge.litertlm.Backend
import com.google.ai.edge.litertlm.Channel
import com.google.ai.edge.litertlm.Content
import com.google.ai.edge.litertlm.Contents
import com.google.ai.edge.litertlm.Conversation
import com.google.ai.edge.litertlm.ConversationConfig
import com.google.ai.edge.litertlm.Engine
import com.google.ai.edge.litertlm.EngineConfig
import com.google.ai.edge.litertlm.ExperimentalApi
import com.google.ai.edge.litertlm.ExperimentalFlags
import com.google.ai.edge.litertlm.Message
import com.google.ai.edge.litertlm.MessageCallback
import com.google.ai.edge.litertlm.OpenApiTool
import com.google.ai.edge.litertlm.ResponseFormat
import com.google.ai.edge.litertlm.SamplerConfig
import com.google.ai.edge.litertlm.SpeculativeDecodingConfig
import com.google.ai.edge.litertlm.SpeculativeDecodingMode
import com.google.ai.edge.litertlm.ThinkingConfig
import com.google.ai.edge.litertlm.ToolCall
import com.google.ai.edge.litertlm.tool
import org.json.JSONArray
import java.util.concurrent.CountDownLatch

/**
 * LiteRT-LM for `.litertlm` bundles (Gemma 4 and the Tensor NPU builds).
 *
 * [backend] is one of `cpu`, `cpu_gpu_photos` (text on the CPU, photos read
 * by the GPU), `gpu`, `gpu_fp32` (GPU with float32 activations,
 * which some Mali drivers need for correct output), `npu` (LiteRT dispatch
 * library bundled from litert-npu-runtime-google-tensor) or `tensor`
 * (LiteRT-LM's Google Tensor backend).
 *
 * A Conversation is stateful: each sendMessage appends to the history it
 * has already prefilled. The last chat reply's Conversation is kept in
 * [kept], so the next message in that chat prefills only itself. Requests
 * that do not keep context (titles, memory, calibration) open a
 * Conversation of their own beside it; LiteRT-LM holds a processed
 * context (KV cache) per live session, so neither disturbs the other.
 */
class LiteRtEngine(
    path: String,
    backend: String,
    vision: Boolean,
    maxTokens: Int?,
    contextSize: Int,
    drafts: Boolean,
    cacheDir: String,
    nativeLibraryDir: String,
) : LlmEngine {
    private val engine: Engine
    @Volatile private var active: Conversation? = null
    private val cancelled = java.util.concurrent.atomic.AtomicBoolean(false)

    /**
     * The one chat state held: what the last reply left, or what [prepare]
     * processed for the next. One reply takes it, never a copy: the
     * sampler's seed is fixed when a conversation opens, so copies would
     * give every chat the same seed.
     */
    private val kept = ConversationCache<Conversation>()

    private class Opening(val system: ChatTurn, val openedWith: Any, val conversation: Conversation)

    /**
     * The processed opening of the last [GenerateRequest.holdOpening]
     * request. Each such request runs on a clone, which shares the
     * processed state until it writes, so the opening itself never changes
     * and serves the next one. Its sampler is copied with it, which only a
     * greedy request can accept.
     */
    private var held: Opening? = null
    private val random = java.security.SecureRandom()

    override val contextSize: Int

    init {
        // Per-conversation prefill/decode counters; must be set before the
        // engine is created.
        ExperimentalFlags.enableBenchmark = true
        // Left to itself, LiteRT-LM 0.21.0 runs the CPU backend on YNNPACK,
        // and replies there have been reported never to end
        // (https://github.com/google-ai-edge/LiteRT-LM/issues/5289). XNNPACK
        // is what it uses without it.
        ExperimentalFlags.enableYnnpack = false
        val main = when (backend) {
            "cpu", "cpu_gpu_photos" -> Backend.CPU()
            "gpu", "gpu_fp32" -> Backend.GPU()
            "npu" -> Backend.NPU(nativeLibraryDir)
            "tensor" -> Backend.GOOGLE_TENSOR()
            else -> throw IllegalArgumentException("Unknown LiteRT-LM backend $backend")
        }
        val visionBackend = if (!vision) null else if (backend == "cpu") Backend.CPU() else Backend.GPU()
        val config = EngineConfig(
            modelPath = path,
            backend = main,
            visionBackend = visionBackend,
            audioBackend = null,
            maxNumTokens = maxTokens,
            cacheDir = cacheDir,
            activationDataType = if (backend == "gpu_fp32") ActivationDataType.FLOAT32 else null,
            speculativeDecodingConfig = SpeculativeDecodingConfig(
                if (backend == "gpu" && drafts) SpeculativeDecodingMode.ADAPTIVE else SpeculativeDecodingMode.OFF,
                // Only words the model itself would have written are taken
                // from the drafts, so drafting never changes an answer.
                lenience = 0f,
            ),
        )
        engine = Engine(config)
        engine.initialize()
        this.contextSize = contextSize
    }

    override fun generate(request: GenerateRequest, onText: (String) -> Boolean, onThought: (String) -> Unit): GenerateStats {
        require(request.schema == null || !request.keepContext && !request.holdOpening) {
            "A conversation is opened with or without a reply format, so one with it is not kept"
        }
        val prefix = request.turns.dropLast(1)
        val last = toMessage(request.turns.last())
        // Reasoning changes what the conversation has processed, so a
        // thinking request neither reuses nor leaves a kept state.
        val keep = request.keepContext && !request.thinking
        // The declared tools are part of how a conversation was opened.
        val openedWith = request.sampling to request.tools
        if (keep && !request.reuse) kept.clear()
        val reused = if (keep) kept.take(prefix, openedWith) else null
        if (keep && reused == null) kept.lastMiss?.let { android.util.Log.i("aithra.reuse", "not reused: $it") }
        val branch = if (request.holdOpening) branchOf(prefix, request) else null
        val conversation = reused ?: branch ?: engine.createConversation(
            conversationConfig(prefix, request.tools, request.sampling, request.thinking, prefillOnInit = false, formatted = request.schema != null),
        )
        val reusedTokens = (reused ?: branch)?.getTokenCount() ?: 0
        active = conversation
        // A cancel that arrived before [active] was set only raised the flag.
        if (cancelled.get()) {
            active = null
            conversation.close()
            return GenerateStats.cancelledBeforeStart
        }
        val start = System.nanoTime()
        var firstTokenNs = 0L
        var failure: Throwable? = null
        var stoppedEarly = false
        val reply = StringBuilder()
        val calls = mutableListOf<ToolCallData>()
        // From the call marker on, the text is a call the engine could not
        // parse; it never reaches the reply.
        var unreadable: StringBuilder? = null
        var complete = false
        val done = CountDownLatch(1)
        try {
            conversation.sendMessageAsync(
                last,
                object : MessageCallback {
                    override fun onMessage(message: Message) {
                        if (firstTokenNs == 0L) firstTokenNs = System.nanoTime()
                        message.channels[THOUGHT_CHANNEL.channelName]?.let { if (it.isNotEmpty()) onThought(it) }
                        val all = message.contents.contents
                            .filterIsInstance<Content.Text>()
                            .joinToString("") { it.text }
                        val text = when (val held = unreadable) {
                            null -> {
                                val at = all.indexOf(TOOL_CALL_OPEN)
                                if (at < 0) {
                                    all
                                } else {
                                    unreadable = StringBuilder(all.substring(at))
                                    all.substring(0, at)
                                }
                            }
                            else -> {
                                held.append(all)
                                ""
                            }
                        }
                        reply.append(text)
                        message.toolCalls.forEach { calls += ToolCallData(it.name, it.arguments.mapValues { (_, v) -> plain(v) }) }
                        if (text.isNotEmpty() && !onText(text)) {
                            stoppedEarly = true
                            conversation.cancelProcess()
                        }
                    }

                    override fun onDone() = done.countDown()

                    override fun onError(throwable: Throwable) {
                        failure = throwable
                        done.countDown()
                    }
                },
                maxOutputToken = request.maxTokens,
                thinkingConfig = if (request.thinking) ThinkingConfig(true) else null,
                responseFormat = request.schema?.let { ResponseFormat.json(it) },
            )
            done.await()
            failure?.let {
                when (val call = unparsedCall(it.message)) {
                    null -> if (it !is java.util.concurrent.CancellationException) throw it
                    else -> unreadable = StringBuilder(call)
                }
            }
            // A cut-off reply, or one holding a call the engine could not
            // parse, leaves the Conversation's history in a state the stored
            // chat does not describe.
            complete = failure == null && !stoppedEarly && !cancelled.get() && unreadable == null
            val unreadableCalls = listOfNotNull(unreadable?.toString())

            val ttftMs = if (firstTokenNs == 0L) null else (firstTokenNs - start) / 1e6
            return try {
                val info = conversation.getBenchmarkInfo()
                GenerateStats(
                    promptTokens = info.lastPrefillTokenCount,
                    prefillMs = msFor(info.lastPrefillTokenCount, info.lastPrefillTokensPerSecond),
                    ttftMs = ttftMs,
                    decodeTokens = info.lastDecodeTokenCount,
                    decodeMs = msFor(info.lastDecodeTokenCount, info.lastDecodeTokensPerSecond),
                    contextTokens = conversation.getTokenCount(),
                    note = null,
                    cancelled = cancelled.get(),
                    // The engine stops decoding when its cache is full.
                    contextFull = complete && info.lastDecodeTokenCount > 0 && conversation.getTokenCount() >= contextSize - 1,
                    reusedTokens = reusedTokens,
                    toolCalls = calls,
                    unreadableCalls = unreadableCalls,
                )
            } catch (e: Exception) {
                GenerateStats(null, null, ttftMs, null, null, null, "benchmark info: ${e.message}", cancelled.get(), reusedTokens = reusedTokens, toolCalls = calls, unreadableCalls = unreadableCalls)
            }
        } finally {
            active = null
            if (keep && complete) {
                // After an action the model may have nothing to add. The chat
                // stores no message for that, so the state is that of the
                // turns before it.
                val written = if (reply.isBlank() && calls.isEmpty()) {
                    emptyList()
                } else {
                    listOf(ChatTurn("model", reply.toString(), emptyList(), toolCalls = calls))
                }
                kept.keep(conversation, request.turns + written, openedWith)
            } else {
                conversation.close()
            }
        }
    }

    override fun prepare(turns: List<ChatTurn>, sampling: Sampling, tools: String?, reuse: Boolean) {
        val openedWith = sampling to tools
        if (reuse && kept.holds(turns, openedWith)) return
        // Closed before the next one opens: each is a full processed state,
        // and the context was measured for one.
        kept.clear()
        val start = System.nanoTime()
        val conversation = engine.createConversation(
            conversationConfig(turns, tools, sampling, thinking = false, prefillOnInit = true),
        )
        kept.keep(conversation, turns, openedWith)
        android.util.Log.i(
            "aithra.reuse",
            "prepared ${turns.size} turns: ${conversation.getTokenCount()} tokens in ${(System.nanoTime() - start) / 1_000_000} ms",
        )
    }

    /** A copy of the held opening that [prefix] starts with, holding it first if another is held. */
    private fun branchOf(prefix: List<ChatTurn>, request: GenerateRequest): Conversation? {
        require(request.sampling.greedy) { "A held opening is copied with its sampler, so its requests are greedy" }
        // A corrected call repeats the turns before it, which a clone cannot take.
        if (prefix.size != 1) return null
        val openedWith = request.sampling to request.tools
        val current = held?.takeIf { ConversationCache.sameTurn(it.system, prefix[0]) && it.openedWith == openedWith }
            ?: run {
                held?.conversation?.close()
                held = null
                Opening(
                    prefix[0],
                    openedWith,
                    engine.createConversation(
                        conversationConfig(prefix, request.tools, request.sampling, thinking = false, prefillOnInit = true),
                    ),
                ).also { held = it }
            }
        return current.conversation.clone()
    }

    private fun conversationConfig(
        prefix: List<ChatTurn>,
        tools: String?,
        sampling: Sampling,
        thinking: Boolean,
        prefillOnInit: Boolean,
        formatted: Boolean = false,
    ) = ConversationConfig(
        initialMessages = prefix.map(::toMessage),
        tools = declared(tools),
        samplerConfig = sampler(sampling),
        // The app runs the calls (the user confirms them) and sends the
        // results back as the next turn.
        automaticToolCalling = false,
        channels = if (thinking) listOf(THOUGHT_CHANNEL) else null,
        prefillPrefaceOnInit = prefillOnInit,
        enableResponseFormat = formatted,
    )

    /** A fresh seed per conversation, so regenerating a reply gives a new one. */
    private fun sampler(sampling: Sampling) = if (sampling.greedy) {
        SamplerConfig(topK = 1, topP = 1.0, temperature = 1.0, seed = 0)
    } else {
        SamplerConfig(
            topK = sampling.topK,
            topP = sampling.topP.toDouble(),
            temperature = sampling.temperature.toDouble(),
            seed = random.nextInt(),
        )
    }

    override fun cancel() {
        cancelled.set(true)
        active?.cancelProcess()
    }

    override fun resetCancel() = cancelled.set(false)

    // LiteRT-LM has no tokenizer API; usage comes from each
    // conversation's reported token count instead.
    override fun countTurns(turns: List<ChatTurn>): IntArray? = null

    override val promptOverhead: Int? = null

    override fun close() {
        kept.clear()
        held?.conversation?.close()
        held = null
        engine.close()
    }

    private fun msFor(tokens: Int, perSecond: Double): Double? =
        if (tokens <= 0 || perSecond <= 0.0) null else tokens / perSecond * 1000.0

    /**
     * A tool-call argument as the Flutter channel codec carries it. LiteRT-LM
     * parses the model's call with Gson, whose numbers are its own
     * `LazilyParsedNumber` (the literal as written), a type the codec cannot
     * send; the literal is read back as the integer or decimal it spells.
     */
    private fun plain(value: Any?): Any? = when (value) {
        null, is String, is Boolean, is Int, is Long, is Double -> value
        is Number -> value.toString().let { it.toLongOrNull() ?: it.toDouble() }
        is Map<*, *> -> value.entries.associate { (k, v) -> k as String to plain(v) }
        is List<*> -> value.map(::plain)
        else -> throw IllegalArgumentException("Unexpected tool argument type ${value::class.java.name}")
    }

    private fun declared(json: String?): List<com.google.ai.edge.litertlm.ToolProvider> {
        if (json == null) return emptyList()
        val array = JSONArray(json)
        return (0 until array.length()).map { tool(DeclaredTool(array.getJSONObject(it).toString())) }
    }

    private fun toMessage(turn: ChatTurn): Message {
        if (turn.role == "tool") {
            return Message.tool(
                Contents.of(turn.toolResults.map { Content.ToolResponse(it.name, mapOf(if (it.isError) "error" to it.text else "result" to it.text)) }),
            )
        }
        if (turn.role == "model" && turn.toolCalls.isNotEmpty()) {
            return Message.model(Contents.of(if (turn.prompt.isEmpty()) emptyList() else listOf(Content.Text(turn.prompt))), turn.toolCalls.map { call -> ToolCall(call.name, call.arguments.filterValues { it != null }.mapValues { it.value!! }) })
        }
        val parts = turn.images.mapNotNull { it.bytes }.map { Content.ImageBytes(it) } + Content.Text(turn.prompt)
        val contents = Contents.of(parts)
        return when (turn.role) {
            "user" -> Message.user(contents)
            "system" -> Message.system(contents)
            else -> Message.model(contents)
        }
    }

    /**
     * A function the model may call. The app, not the engine, runs calls
     * (automaticToolCalling is off), so this only carries the declaration.
     */
    private class DeclaredTool(private val description: String) : OpenApiTool {
        override fun getToolDescriptionJsonString() = description

        override fun execute(paramsJsonString: String): String =
            throw UnsupportedOperationException("Tool calls are run by the app")
    }

    private companion object {
        /** Gemma 4 writes its reasoning between these markers. */
        val THOUGHT_CHANNEL = Channel("thought", "<|channel>thought\n", "<channel|>")
    }
}
