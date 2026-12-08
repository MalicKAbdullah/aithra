package dev.abdullah.aithra.engine

import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.channels.FileChannel

/**
 * The key and value cache a LiteRT-LM bundle's language model is built
 * with, read from the file itself: [tokens] is how many tokens its cache
 * tensors hold at most, [bytesPerToken] what one token costs across them.
 *
 * LiteRT-LM's `ModelInfo` does not say either: its `maxContextTokens` is
 * the size the engine loads with when given no `maxNumTokens` (4096 for
 * Gemma 4 E2B, whose metadata sets none). The cache tensors of a bundle
 * whose context is chosen at load are exported with their length set to a
 * placeholder the engine replaces with the requested size, and it accepts
 * no size larger than that placeholder, so the placeholder is the limit.
 */
data class KvCache(val tokens: Int, val bytesPerToken: Int)

object LiteRtKvCache {
    /** The container's header flatbuffer starts after its magic, version and header size. */
    private const val HEADER_START = 0x20L
    private const val SECTION_TFLITE = 3
    private const val LANGUAGE_MODEL = "tf_lite_prefill_decode"
    private const val DECODE = "decode"

    /** The cache of [file]'s language model, or null when the file does not describe one. */
    fun read(file: File): KvCache? = RandomAccessFile(file, "r").use { raf ->
        val channel = raf.channel
        val headerEnd = ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN)
            .also { channel.read(it, 0x18) }.getLong(0)
        val header = Flat(channel.map(FileChannel.MapMode.READ_ONLY, HEADER_START, headerEnd - HEADER_START))
        val sections = header.table(header.root()).table(1)?.vector(0) ?: return null
        val model = sections.map(header::table).firstOrNull { s ->
            s.byte(3) == SECTION_TFLITE &&
                s.vector(0).orEmpty().any { kv ->
                    val pair = header.table(kv)
                    pair.string(0) == "model_type" && pair.table(2)?.string(0) == LANGUAGE_MODEL
                }
        } ?: return null
        val begin = model.long(1)
        val length = minOf(model.long(2) - begin, Int.MAX_VALUE.toLong())
        cacheOf(Flat(channel.map(FileChannel.MapMode.READ_ONLY, begin, length)))
    }

    private fun cacheOf(tflite: Flat): KvCache? {
        val subgraphs = tflite.table(tflite.root()).vector(2) ?: return null
        val decode = subgraphs.map(tflite::table).firstOrNull { it.string(4) == DECODE } ?: return null
        val caches = decode.vector(0).orEmpty().map(tflite::table).filter {
            val name = it.string(3).orEmpty()
            "kv_cache_k_" in name || "kv_cache_v_" in name
        }
        if (caches.isEmpty()) return null
        val shapes = caches.map { it.ints(0) }
        // Every cache tensor has the token axis; the other axes are heads
        // and head sizes, which differ between layers.
        val tokens = shapes.map { s -> s.filter { it > 1 }.toSet() }.reduce { a, b -> a intersect b }.singleOrNull()
            ?: return null
        var bits = 0L
        for ((tensor, shape) in caches.zip(shapes)) {
            val elementBits = elementBits(tensor.byte(1)) ?: return null
            bits += shape.fold(1L) { n, d -> n * d } / tokens * elementBits
        }
        return KvCache(tokens, (bits / 8).toInt())
    }

    /** Bits per element of a TFLite `TensorType`, for the types a cache can hold. */
    private fun elementBits(type: Int): Int? = when (type) {
        0 -> 32 // FLOAT32
        1 -> 16 // FLOAT16
        3, 9 -> 8 // UINT8, INT8
        7, 16, 18 -> 16 // INT16, UINT16, BFLOAT16
        17 -> 4 // INT4
        else -> null
    }

    /** Reads FlatBuffers tables from [buf], whose offsets are relative to its start. */
    private class Flat(private val buf: ByteBuffer) {
        init {
            buf.order(ByteOrder.LITTLE_ENDIAN)
        }

        fun root(): Int = buf.getInt(0)

        fun table(at: Int) = Table(at)

        inner class Table(private val at: Int) {
            private fun field(i: Int): Int? {
                val vtable = at - buf.getInt(at)
                val slot = 4 + 2 * i
                if (slot >= buf.getShort(vtable).toInt()) return null
                val offset = buf.getShort(vtable + slot).toInt() and 0xffff
                return if (offset == 0) null else at + offset
            }

            private fun ref(p: Int) = p + buf.getInt(p)

            fun table(i: Int): Table? = field(i)?.let { Table(ref(it)) }

            /** Positions of a vector of tables, to pass to [Flat.table]. */
            fun vector(i: Int): List<Int>? = field(i)?.let { f ->
                val v = ref(f)
                (0 until buf.getInt(v)).map { k -> ref(v + 4 + 4 * k) }
            }

            fun ints(i: Int): List<Int> = field(i)?.let { f ->
                val v = ref(f)
                (0 until buf.getInt(v)).map { k -> buf.getInt(v + 4 + 4 * k) }
            }.orEmpty()

            fun string(i: Int): String? = field(i)?.let { f ->
                val s = ref(f)
                val bytes = ByteArray(buf.getInt(s))
                for (k in bytes.indices) bytes[k] = buf.get(s + 4 + k)
                String(bytes, Charsets.UTF_8)
            }

            fun byte(i: Int): Int = field(i)?.let { buf.get(it).toInt() and 0xff } ?: 0

            fun long(i: Int): Long = field(i)?.let { buf.getLong(it) } ?: 0L
        }
    }
}
