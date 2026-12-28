package dev.abdullah.aithra.engine

/**
 * One message of a conversation as the engines see it. [context] is
 * material retrieved for this turn only (recalled snippets), read in front
 * of [text]. It is not part of the turn's identity: a kept conversation
 * whose earlier turns carried context still matches a history that no
 * longer repeats it (see [ConversationCache]).
 */
data class ChatTurn(
    val role: String,
    val text: String,
    val images: List<TurnImage>,
    val context: String = "",
    /** Calls a `model` turn made through native tool calling. */
    val toolCalls: List<ToolCallData> = emptyList(),
    /** The results a `tool` turn carries back, in the order of the calls. */
    val toolResults: List<ToolResultData> = emptyList(),
) {
    /** What the model reads for this turn. */
    val prompt: String get() = if (context.isEmpty()) text else "$context\n\n$text"
}

/**
 * An image a turn shows the model. A stored chat image is named by [id]
 * and read from the database only when an engine encodes the turn, which a
 * kept conversation never does for turns it already processed; a stored
 * image never changes under its id, so two of them match by id. Bytes sent
 * with the request itself (a scanned page, a shared picture) match by
 * content.
 */
class TurnImage private constructor(val id: String?, read: () -> ByteArray?) {
    /** The image, or null when it is no longer stored. */
    val bytes: ByteArray? by lazy(read)

    fun sameAs(other: TurnImage): Boolean =
        if (id != null || other.id != null) id == other.id else bytes.contentEquals(other.bytes)

    companion object {
        fun of(bytes: ByteArray) = TurnImage(null) { bytes }
        fun stored(id: String, read: (String) -> ByteArray?) = TurnImage(id) { read(id) }
    }
}

/**
 * How the next token is chosen. Fixed when a conversation opens, so a kept
 * conversation is reused only under the same settings.
 */
data class Sampling(val temperature: Float, val topK: Int, val topP: Float) {
    /** Greedy decoding (calibration, so answers are reproducible). */
    val greedy: Boolean get() = temperature <= 0f
}

/** A call the model made: [arguments] is the decoded JSON object. */
data class ToolCallData(val name: String, val arguments: Map<String, Any?>)

/** What a call came to; [isError] says whether [text] is an error. */
data class ToolResultData(val name: String, val text: String, val isError: Boolean)

data class GenerateRequest(
    val turns: List<ChatTurn>,
    /**
     * Most tokens to write; null lets the reply run until the model ends
     * its turn or the context is full, the only real limits.
     */
    val maxTokens: Int?,
    val sampling: Sampling,
    /** Let the model reason before it answers (Gemma 4's thinking mode). */
    val thinking: Boolean = false,
    /** Keep decoding past end-of-sequence so speed runs always produce [maxTokens]. */
    val ignoreEos: Boolean,
    /**
     * A chat reply: the engine keeps the conversation's processed state
     * afterwards, so a next request that extends these turns prefills only
     * its new turn. Other requests (titles, memory, calibration) run on a
     * state of their own and leave the kept one alone.
     */
    val keepContext: Boolean = false,
    /**
     * False when what the kept state holds beside these turns (material
     * retrieved for earlier ones) leaves too little room for this one: the
     * state is dropped and the turns are processed without it.
     */
    val reuse: Boolean = true,
    /**
     * The engine keeps the system turn and [tools] processed after this
     * request, beside a chat's kept state, for the next request that opens
     * the same: only what follows the system turn is prefilled then. A
     * runtime that cannot hold one processes the whole prompt.
     */
    val holdOpening: Boolean = false,
    /**
     * Function declarations (a JSON array of `{name, description,
     * parameters}`) for the runtime's native tool calling; null offers no
     * tools. Part of what a kept conversation was opened with.
     */
    val tools: String? = null,
    /**
     * A JSON Schema the reply is held to, for a runtime that can: what it
     * writes is then one JSON object of that form and no tool call.
     */
    val schema: String? = null,
)

/**
 * Counts and timings of one generation. A null count means the engine did not
 * report it; Dart shows that as "not measured" rather than guessing.
 */
data class GenerateStats(
    /** Prompt tokens prefilled by this run; reused ones are [reusedTokens]. */
    val promptTokens: Int?,
    val prefillMs: Double?,
    val ttftMs: Double?,
    val decodeTokens: Int?,
    val decodeMs: Double?,
    val contextTokens: Int?,
    val note: String?,
    /** Stopped by [LlmEngine.cancel] before the reply was complete. */
    val cancelled: Boolean,
    /** The reply ended because the context filled up, not because the model finished. */
    val contextFull: Boolean = false,
    /** Prompt tokens already processed by the kept state and not prefilled again. */
    val reusedTokens: Int? = null,
    /** Calls the model made instead of, or after, its text (native tool calling). */
    val toolCalls: List<ToolCallData> = emptyList(),
    /**
     * Calls the model wrote that the engine could not parse, as written:
     * the engine hands such a call back as reply text, which is not the
     * reply's.
     */
    val unreadableCalls: List<String> = emptyList(),
) {
    companion object {
        /** A request cancelled before the engine started on it. */
        val cancelledBeforeStart = GenerateStats(null, null, null, null, null, null, null, cancelled = true)
    }

    fun toMap(): Map<String, Any?> = mapOf(
        "promptTokens" to promptTokens,
        "prefillMs" to prefillMs,
        "ttftMs" to ttftMs,
        "decodeTokens" to decodeTokens,
        "decodeMs" to decodeMs,
        "contextTokens" to contextTokens,
        "note" to note,
        "cancelled" to cancelled,
        "contextFull" to contextFull,
        "reusedTokens" to reusedTokens,
        "toolCalls" to toolCalls.map { mapOf("name" to it.name, "arguments" to it.arguments) },
        "unreadableCalls" to unreadableCalls,
    )
}

interface LlmEngine : AutoCloseable {
    /** Size of the KV cache in tokens: prompt plus reply must fit in it. */
    val contextSize: Int

    /**
     * Runs one generation on the calling thread, streaming text to [onText].
     * [onText] returns false to stop early; [onThought] receives the model's
     * reasoning when [GenerateRequest.thinking] is on.
     */
    fun generate(request: GenerateRequest, onText: (String) -> Boolean, onThought: (String) -> Unit): GenerateStats

    /**
     * Stops the running [generate] from another thread, or the next one if
     * it has not started yet, until [resetCancel].
     */
    fun cancel()

    /** Called on the engine thread before each request. */
    fun resetCancel()

    /**
     * Exact tokens each turn adds to a prompt, template markup included, or
     * null when the runtime exposes no tokenizer; callers then track the
     * context from the counts each [generate] reports.
     */
    fun countTurns(turns: List<ChatTurn>): IntArray?

    /** Tokens a prompt costs beyond its turns; null when [countTurns] is. */
    val promptOverhead: Int?

    /**
     * Processes the [turns] a chat's next reply will start from, with the
     * declared [tools] under [sampling], ahead of that reply, so it prefills
     * only its own message: a new chat's system turn, or a chat whose
     * opening changed. Nothing is done when exactly they are held, unless
     * [reuse] is false (see [GenerateRequest.reuse]), or by a runtime that
     * cannot hold them.
     */
    fun prepare(turns: List<ChatTurn>, sampling: Sampling, tools: String?, reuse: Boolean) {}
}
