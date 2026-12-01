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

    /** Reads the header from [input]; throws [IOException] when it is not a GGUF file. */
    fun read(input: InputStream): GgufInfo {
        val inp = DataInputStream(input.buffered())
        val magic = ByteArray(4).also { inp.readFully(it) }
        if (!magic.contentEquals(MAGIC)) throw IOException("not a GGUF file")
        val version = inp.readLeInt()
        if (version < 2) throw IOException("GGUF version $version is too old")
        inp.readLeLong() // tensor count
        val kvCount = inp.readLeLong()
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
                    key.endsWith(".attention.head_count") || key.endsWith(".attention.head_count_kv")) && type == UINT32 ->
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
        val kv = if (layers != null && embd != null && heads != null && heads > 0 && kvHeads != null) {
            2L * layers * kvHeads * (embd / heads) * 2L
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
        if (n < 0 || n > Int.MAX_VALUE) throw IOException("bad string length $n")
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
            STRING -> skipFully(readLeLong())
            ARRAY -> {
                val elementType = readLeInt()
                val n = readLeLong()
                val fixed = when (elementType) {
                    UINT8, INT8, BOOL -> 1L
                    UINT16, INT16 -> 2L
                    UINT32, INT32, FLOAT32 -> 4L
                    UINT64, INT64, FLOAT64 -> 8L
                    else -> 0L
                }
                if (fixed > 0) skipFully(n * fixed) else for (i in 0 until n) skipValue(elementType)
            }
            else -> throw IOException("unknown GGUF value type $type")
        }
    }
}
