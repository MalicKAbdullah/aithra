package dev.abdullah.aithra.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class UnparsedCallTest {
    @Test
    fun `the call is read from the engine's message`() {
        val call = "<|tool_call>call:chart{series:[{name\":\"Spending\"}]}<tool_call|>"
        assertEquals(
            call,
            unparsedCall(
                "INVALID_ARGUMENT: Failed to parse tool calls from code block: call:chart{}\n" +
                    "full response: Here you go.$call\nerror: Failed to parse FC tool calls",
            ),
        )
    }

    @Test
    fun `any other error stays an error`() {
        assertNull(unparsedCall("INTERNAL: Failed to invoke the compiled model"))
        assertNull(unparsedCall(null))
    }
}
