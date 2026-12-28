package dev.abdullah.aithra

import androidx.test.core.app.ApplicationProvider
import dev.abdullah.aithra.engine.Embedder
import dev.abdullah.aithra.engine.TextEmbedder
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.util.Random

/**
 * Embeds text as a unit vector: a text naming a topic ("topic:ferry ...")
 * lands near that topic's direction with a little noise of its own, and
 * anything else lands at random, as unrelated texts do in a real embedding
 * space.
 */
private class TopicEmbedder : TextEmbedder {
    private fun unit(rnd: Random) = FloatArray(Embedder.DIMS) { rnd.nextGaussian().toFloat() }.also(::normalise)

    private fun normalise(v: FloatArray) {
        var n = 0.0
        for (x in v) n += x * x
        val s = Math.sqrt(n).toFloat()
        for (i in v.indices) v[i] /= s
    }

    override fun embed(modelPath: String, texts: List<String>): List<FloatArray> = texts.map { raw ->
        val text = raw.substringAfter("| query: ").substringAfter("| text: ")
        val topic = Regex("topic:(\\w+)").find(text)?.groupValues?.get(1)
        val own = unit(Random(text.hashCode().toLong()))
        if (topic == null) own else {
            val base = unit(Random(topic.hashCode().toLong()))
            FloatArray(base.size) { base[it] + 0.25f * own[it] }.also(::normalise)
        }
    }
}

@RunWith(RobolectricTestRunner::class)
class RecallRelatednessTest {
    private lateinit var db: ChatDb
    private val embedder = TopicEmbedder()
    private val model = "/models/embed.gguf"
    private var clock = 1L

    @Before
    fun open() {
        db = ChatDb(ApplicationProvider.getApplicationContext())
        db.open(ByteArray(32) { it.toByte() })
    }

    @After
    fun close() = db.close()

    private fun corpus(messages: Int, related: Int) {
        val rnd = Random(1)
        var made = 0
        var conv = 0
        while (made < messages) {
            val id = "c${conv++}"
            db.createConversation(id, "Chat $id", clock++, private = false, direct = false)
            for (i in 0 until 5) {
                if (made >= messages) break
                val text = if (made % (messages / related) == 0) "topic:ferry note $made about the crossing" else "random words ${rnd.nextLong()} filler $made"
                db.addMessage(id, if (made % 2 == 0) "user" else "model", text, emptyList(), null, clock++)
                made++
            }
        }
        while (db.indexVectors(embedder, model, 500) > 0) { /* index everything */ }
    }

    @Test
    fun anUnrelatedQueryFindsNothingInAThousandMessages() {
        corpus(1_000, related = 4)
        assertEquals(0, db.recall(embedder, model, "what is the capital of Peru", "none", foldedUpto = 0, others = true).size)
        assertEquals(0, db.searchMessages(embedder, model, "unrelated question about gardens").size)
    }

    @Test
    fun aRelatedQueryFindsItsFewTrueMatches() {
        corpus(1_000, related = 4)
        val hits = db.recall(embedder, model, "topic:ferry when does it leave", "none", foldedUpto = 0, others = true)
        assertEquals(4, hits.size)
        assertTrue(hits.all { (it["content"] as String).startsWith("topic:ferry") })
    }

    @Test
    fun anUnrelatedQueryStillFindsNothingInTwentyThousand() {
        corpus(20_000, related = 5)
        assertEquals(0, db.recall(embedder, model, "completely different subject", "none", foldedUpto = 0, others = true).size)
        assertEquals(5, db.recall(embedder, model, "topic:ferry tickets", "none", foldedUpto = 0, others = true).size)
    }

    @Test
    fun whatThePromptOfAChatCarriesIsNotRecalledIntoIt() {
        corpus(1_000, related = 4)
        val hits = db.recall(embedder, model, "topic:ferry again", "c0", foldedUpto = 0, others = true)
        assertTrue(hits.isNotEmpty())
        assertTrue(hits.none { it["convId"] == "c0" })
    }

    /** One chat of [messages] in which only message [at] is about the ferry. */
    private fun longChat(messages: Int, at: Int) {
        val rnd = Random(2)
        db.createConversation("long", "Long", clock++, private = false, direct = false)
        for (i in 0 until messages) {
            val text = if (i == at) "topic:ferry leaves at 7.42 from pier 9" else "random words ${rnd.nextLong()} filler $i"
            db.addMessage("long", if (i % 2 == 0) "user" else "model", text, emptyList(), null, clock++)
        }
        while (db.indexVectors(embedder, model, 500) > 0) { /* index everything */ }
    }

    @Test
    fun aFactInTheFoldedPartOfTheOnlyChatIsFound() {
        longChat(80, at = 4)
        fun ask(question: String, foldedUpto: Int) =
            db.recall(embedder, model, question, "long", foldedUpto, others = false).map { it["content"] }
        assertEquals(listOf("topic:ferry leaves at 7.42 from pier 9"), ask("topic:ferry when", foldedUpto = 60))
        assertEquals(emptyList<Any?>(), ask("topic:ferry when", foldedUpto = 4))
        assertEquals(emptyList<Any?>(), ask("a question about gardens", foldedUpto = 60))
    }

    @Test
    fun otherChatsAreLeftOutWhenAsked() {
        corpus(1_000, related = 4)
        longChat(80, at = 4)
        val hits = db.recall(embedder, model, "topic:ferry when", "long", foldedUpto = 60, others = false)
        assertEquals(listOf("long"), hits.map { it["convId"] })
    }
}
