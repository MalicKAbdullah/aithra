package dev.abdullah.aithra.engine

/** Gemma 4 opens a tool call with this token. */
internal const val TOOL_CALL_OPEN = "<|tool_call>"

/**
 * The call, as the model wrote it, in LiteRT-LM's [error] that it could not
 * parse one; null for any other error. The engine ends such a reply with the
 * error, and the call's text is nowhere else.
 */
internal fun unparsedCall(error: String?): String? {
    val response = error?.substringAfter("full response: ", "") ?: return null
    val at = response.indexOf(TOOL_CALL_OPEN)
    return if (at < 0) null else response.substring(at).substringBefore("\nerror:")
}
