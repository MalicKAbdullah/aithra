package dev.abdullah.aithra

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder

@RunWith(RobolectricTestRunner::class)
class ModelFilesTest {
    @get:Rule val tmp = TemporaryFolder()

    private fun le(out: ByteArrayOutputStream, n: Int, v: Long) {
        val b = ByteBuffer.allocate(n).order(ByteOrder.LITTLE_ENDIAN)
        if (n == 4) b.putInt(v.toInt()) else b.putLong(v)
        out.write(b.array())
    }

    private fun str(out: ByteArrayOutputStream, s: String) { le(out, 8, s.toByteArray().size.toLong()); out.write(s.toByteArray()) }

    private fun validGguf(): ByteArray {
        val out = ByteArrayOutputStream()
        out.write("GGUF".toByteArray()); le(out, 4, 3); le(out, 8, 0); le(out, 8, 3)
        str(out, "general.architecture"); le(out, 4, 8); str(out, "llama")
        str(out, "llama.context_length"); le(out, 4, 4); le(out, 4, 4096)
        str(out, "tokenizer.chat_template"); le(out, 4, 8); str(out, "x")
        return out.toByteArray()
    }

    @Test
    fun oneUnreadableGgufDoesNotHideTheOthers() {
        val root = tmp.newFolder("models")
        val dir = java.io.File(root, "imported").apply { mkdirs() }
        java.io.File(dir, "broken.gguf").writeText("this is not a gguf file at all")
        java.io.File(dir, "good.gguf").writeBytes(validGguf())
        val described = dir.listFiles { f -> f.name.endsWith(".gguf") }!!
            .map { Media.describeModelFile(it, root) }
            .associateBy { it["name"] }
        assertNotNull(described["imported/broken.gguf"]!!["problem"])
        assertNull(described["imported/broken.gguf"]!!["meta"])
        assertNull(described["imported/good.gguf"]!!["problem"])
        assertNotNull(described["imported/good.gguf"]!!["meta"])
        assertEquals(2, described.size)
    }
}
