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
        val info = GgufHeader.read(w.bytes(), w.out.size().toLong())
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
        val info = GgufHeader.read(w.bytes(), w.out.size().toLong())
        assertFalse(info.hasChatTemplate)
        assertEquals(4096L, info.contextLength)
        assertNull(info.name)
    }

    @Test(expected = IOException::class)
    fun aFileThatIsNotGgufIsRejected() {
        GgufHeader.read(ByteArrayInputStream("LITERTLM-not-gguf-at-all".toByteArray()), 24)
    }

    @Test(expected = IOException::class)
    fun aStringLengthPastTheEndOfTheFileIsRejectedBeforeAllocating() {
        val w = Writer().apply {
            header(1)
            str("general.name")
            out.write(byteArrayOf(8, 0, 0, 0)) // string type
            out.write(ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN).putLong(Long.MAX_VALUE / 2).array())
        }
        GgufHeader.read(w.bytes(), w.out.size().toLong())
    }

    @Test(expected = IOException::class)
    fun aNegativePairCountIsRejected() {
        val out = ByteArrayOutputStream()
        out.write("GGUF".toByteArray())
        out.write(ByteBuffer.allocate(4).order(ByteOrder.LITTLE_ENDIAN).putInt(3).array())
        out.write(ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN).putLong(0).array())
        out.write(ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN).putLong(-5).array())
        GgufHeader.read(ByteArrayInputStream(out.toByteArray()), out.size().toLong())
    }

    @Test
    fun theCacheCostUsesTheHeadsKeyAndValueWidths() {
        val w = Writer().apply {
            header(7)
            kvString("general.architecture", "gemma3")
            kvU32("gemma3.context_length", 8192)
            kvU32("gemma3.block_count", 10)
            kvU32("gemma3.attention.head_count_kv", 2)
            kvU32("gemma3.attention.key_length", 256)
            kvU32("gemma3.attention.value_length", 128)
            kvString("tokenizer.chat_template", "x")
        }
        // 10 layers * 2 kv heads * (256 + 128) * 2 bytes
        assertEquals(15360L, GgufHeader.read(w.bytes(), w.out.size().toLong()).kvBytesPerToken)
    }
}
