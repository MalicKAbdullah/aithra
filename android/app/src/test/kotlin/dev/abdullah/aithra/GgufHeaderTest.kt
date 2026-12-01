package dev.abdullah.aithra

import dev.abdullah.aithra.engine.GgufHeader
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder

class GgufHeaderTest {
    private class Writer {
        val out = ByteArrayOutputStream()
        private fun le(n: Int, v: Long) {
            val b = ByteBuffer.allocate(n).order(ByteOrder.LITTLE_ENDIAN)
            if (n == 4) b.putInt(v.toInt()) else b.putLong(v)
            out.write(b.array())
        }
        fun header(kvs: Int) { out.write("GGUF".toByteArray()); le(4, 3); le(8, 0); le(8, kvs.toLong()) }
        fun str(s: String) { le(8, s.toByteArray().size.toLong()); out.write(s.toByteArray()) }
        fun kvString(k: String, v: String) { str(k); le(4, 8); str(v) }
        fun kvU32(k: String, v: Long) { str(k); le(4, 4); le(4, v) }
        fun kvStringArray(k: String, items: List<String>) {
            str(k); le(4, 9); le(4, 8); le(8, items.size.toLong()); items.forEach { str(it) }
        }
        fun bytes() = ByteArrayInputStream(out.toByteArray())
    }

    @Test
    fun readsNameArchitectureContextAndTemplate() {
        val w = Writer().apply {
            header(10)
            kvString("general.architecture", "qwen2")
            kvString("general.name", "Qwen2.5 7B Instruct")
            kvStringArray("tokenizer.ggml.tokens", listOf("a", "b", "c"))
            kvU32("qwen2.context_length", 32768)
            kvU32("qwen2.block_count", 28)
            kvU32("qwen2.embedding_length", 3584)
            kvU32("qwen2.attention.head_count", 28)
            kvU32("qwen2.attention.head_count_kv", 4)
            kvU32("general.file_type", 15)
            kvString("tokenizer.chat_template", "{{ messages }}")
        }
        val info = GgufHeader.read(w.bytes())
        assertEquals("qwen2", info.architecture)
        assertEquals("Qwen2.5 7B Instruct", info.name)
        assertEquals(32768L, info.contextLength)
        assertTrue(info.hasChatTemplate)
        // 2 caches * 28 layers * 4 kv heads * 128 head dim * 2 bytes
        assertEquals(57344L, info.kvBytesPerToken)
        assertEquals("Q4_K_M", GgufHeader.quantName(info.fileType))
    }

    @Test
    fun aFileWithoutAChatTemplateSaysSo() {
        val w = Writer().apply {
            header(2)
            kvString("general.architecture", "llama")
            kvU32("llama.context_length", 4096)
        }
        val info = GgufHeader.read(w.bytes())
        assertFalse(info.hasChatTemplate)
        assertEquals(4096L, info.contextLength)
        assertNull(info.name)
    }

    @Test(expected = IOException::class)
    fun aFileThatIsNotGgufIsRejected() {
        GgufHeader.read(ByteArrayInputStream("LITERTLM-not-gguf-at-all".toByteArray()))
    }
}
