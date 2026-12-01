package dev.abdullah.aithra.engine

import java.io.DataInputStream
import java.io.IOException
import java.io.InputStream

/**
 * What a GGUF file says about itself in its header, read from the start of
 * the file so a picked file can be checked before its gigabytes are copied.
 */
data class GgufInfo(
    val name: String?,
    val architecture: String,
    /** Tokens the model was trained to attend to; null when the header omits it. */
    val contextLength: Long?,
    val hasChatTemplate: Boolean,
    /** `general.file_type`, llama.cpp's quantisation id. */
    val fileType: Int?,
    /** `general.size_label`, such as "7.6B". */
    val sizeLabel: String?,
    /** Bytes the key and value caches take per token at 16 bits; null when the header does not say. */
    val kvBytesPerToken: Long?,
)

object GgufHeader {
    private val MAGIC = byteArrayOf('G'.code.toByte(), 'G'.code.toByte(), 'U'.code.toByte(), 'F'.code.toByte())

    /** llama.cpp's names for `general.file_type`. */
    private val FILE_TYPES = mapOf(
        0 to "F32", 1 to "F16", 2 to "Q4_0", 3 to "Q4_1", 7 to "Q8_0", 8 to "Q5_0", 9 to "Q5_1",
        10 to "Q2_K", 11 to "Q3_K_S", 12 to "Q3_K_M", 13 to "Q3_K_L", 14 to "Q4_K_S", 15 to "Q4_K_M",
        16 to "Q5_K_S", 17 to "Q5_K_M", 18 to "Q6_K", 24 to "IQ1_S", 25 to "IQ4_NL", 26 to "IQ3_S",
        28 to "IQ2_S", 29 to "IQ4_XS", 30 to "IQ1_M", 32 to "BF16",
    )

    fun quantName(fileType: Int?): String? = fileType?.let { FILE_TYPES[it] }

    /**
     * Reads the header from [input], a file of [fileSize] bytes; throws
     * [IOException] when it is not a GGUF file or its counts and lengths
     * say more than the file holds.
     */
    fun read(input: InputStream, fileSize: Long): GgufInfo {
        val counting = Counting(input.buffered(), fileSize)
        val inp = Header(counting)
        val magic = ByteArray(4).also { inp.readFully(it) }
        if (!magic.contentEquals(MAGIC)) throw IOException("not a GGUF file")
        val version = inp.readLeInt()
        if (version < 2) throw IOException("GGUF version $version is too old")
        inp.readLeLong() // tensor count
        val kvCount = inp.readLeLong()
        // Every pair takes at least a key length, a type and a value.
        if (kvCount < 0 || kvCount > fileSize / MIN_PAIR_BYTES) throw IOException("bad pair count $kvCount")
        var name: String? = null
        var arch: String? = null
        var sizeLabel: String? = null
        var fileType: Int? = null
        var hasTemplate = false
        val contexts = HashMap<String, Long>()
        val shape = HashMap<String, Long>()
        for (i in 0 until kvCount) {
            val key = inp.readString()
            val type = inp.readLeInt()
            when {
                key == "general.name" && type == STRING -> name = inp.readString()
                key == "general.architecture" && type == STRING -> arch = inp.readString()
                key == "general.size_label" && type == STRING -> sizeLabel = inp.readString()
                key == "general.file_type" && type == UINT32 -> fileType = inp.readLeInt()
                key == "tokenizer.chat_template" && type == STRING -> {
                    hasTemplate = inp.readString().isNotBlank()
                }
                (key.endsWith(".block_count") || key.endsWith(".embedding_length") ||
                    key.endsWith(".attention.head_count") || key.endsWith(".attention.head_count_kv") ||
                    key.endsWith(".attention.key_length") || key.endsWith(".attention.value_length")) && type == UINT32 ->
                    shape[key] = inp.readLeInt().toLong() and 0xFFFFFFFFL
                key.endsWith(".context_length") && (type == UINT32 || type == UINT64) ->
                    contexts[key] = if (type == UINT32) inp.readLeInt().toLong() and 0xFFFFFFFFL else inp.readLeLong()
                else -> inp.skipValue(type)
            }
        }
        val architecture = arch ?: throw IOException("the file names no architecture")
        val layers = shape["$architecture.block_count"]
        val embd = shape["$architecture.embedding_length"]
        val heads = shape["$architecture.attention.head_count"]
        val kvHeads = shape["$architecture.attention.head_count_kv"] ?: heads
        // Each head's key and value are as wide as the header says, else the head size.
        val headSize = if (embd != null && heads != null && heads > 0) embd / heads else null
        val keyLen = shape["$architecture.attention.key_length"] ?: headSize
        val valueLen = shape["$architecture.attention.value_length"] ?: headSize
        val kv = if (layers != null && kvHeads != null && keyLen != null && valueLen != null) {
            layers * kvHeads * (keyLen + valueLen) * 2L
        } else {
            null
        }
        return GgufInfo(name, architecture, contexts["$architecture.context_length"], hasTemplate, fileType, sizeLabel, kv)
    }

    private const val UINT8 = 0
    private const val INT8 = 1
    private const val UINT16 = 2
    private const val INT16 = 3
    private const val UINT32 = 4
    private const val INT32 = 5
    private const val FLOAT32 = 6
    private const val BOOL = 7
    private const val STRING = 8
    private const val ARRAY = 9
    private const val UINT64 = 10
    private const val INT64 = 11
    private const val FLOAT64 = 12

    private fun DataInputStream.readLeInt(): Int = Integer.reverseBytes(readInt())
    private fun DataInputStream.readLeLong(): Long = java.lang.Long.reverseBytes(readLong())

    private fun DataInputStream.readString(): String {
        val n = readLeLong()
        // A length past the end of the file is a corrupt header, not an allocation to try.
        if (n < 0 || n > (this as Header).remaining) throw IOException("bad string length $n")
        val bytes = ByteArray(n.toInt())
        readFully(bytes)
        return String(bytes, Charsets.UTF_8)
    }

    private fun DataInputStream.skipFully(n: Long) {
        var left = n
        while (left > 0) {
            val skipped = skipBytes(minOf(left, Int.MAX_VALUE.toLong()).toInt())
            if (skipped <= 0) {
                readByte()
                left--
            } else {
                left -= skipped
            }
        }
    }

    private fun DataInputStream.skipValue(type: Int) {
        when (type) {
            UINT8, INT8, BOOL -> skipFully(1)
            UINT16, INT16 -> skipFully(2)
            UINT32, INT32, FLOAT32 -> skipFully(4)
            UINT64, INT64, FLOAT64 -> skipFully(8)
            STRING -> {
                val n = readLeLong()
                if (n < 0 || n > (this as Header).remaining) throw IOException("bad string length $n")
                skipFully(n)
            }
            ARRAY -> {
                val elementType = readLeInt()
                val n = readLeLong()
                if (n < 0 || n > (this as Header).remaining) throw IOException("bad array length $n")
                val fixed = when (elementType) {
                    UINT8, INT8, BOOL -> 1L
                    UINT16, INT16 -> 2L
                    UINT32, INT32, FLOAT32 -> 4L
                    UINT64, INT64, FLOAT64 -> 8L
                    else -> 0L
                }
                if (fixed > 0) {
                    if (n > (this as Header).remaining / fixed) throw IOException("bad array length $n")
                    skipFully(n * fixed)
                } else for (i in 0 until n) skipValue(elementType)
            }
            else -> throw IOException("unknown GGUF value type $type")
        }
    }

    private class Header(private val counting: Counting) : DataInputStream(counting) {
        val remaining: Long get() = counting.remaining
    }

    /** The smallest a key-value pair can be: a zero-length key, a type and a one-byte value. */
    private const val MIN_PAIR_BYTES = 13L

    /** Counts what has been read, so lengths can be checked against what remains of the file. */
    private class Counting(input: InputStream, private val size: Long) : java.io.FilterInputStream(input) {
        private var position = 0L
        val remaining: Long get() = size - position

        override fun read(): Int = super.read().also { if (it >= 0) position++ }
        override fun read(b: ByteArray, off: Int, len: Int): Int = super.read(b, off, len).also { if (it > 0) position += it }
        override fun skip(n: Long): Long = super.skip(n).also { position += it }
    }
}
