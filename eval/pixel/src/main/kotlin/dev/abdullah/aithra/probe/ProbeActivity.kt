@file:OptIn(ExperimentalApi::class)

package dev.abdullah.aithra.probe

import android.app.Activity
import android.os.Bundle
import android.os.Debug
import android.os.PowerManager
import android.view.WindowManager
import android.widget.TextView
import com.google.ai.edge.litertlm.ActivationDataType
import com.google.ai.edge.litertlm.Backend
import com.google.ai.edge.litertlm.Content
import com.google.ai.edge.litertlm.Contents
import com.google.ai.edge.litertlm.ConversationConfig
import com.google.ai.edge.litertlm.Engine
import com.google.ai.edge.litertlm.EngineConfig
import com.google.ai.edge.litertlm.ExperimentalApi
import com.google.ai.edge.litertlm.ExperimentalFlags
import com.google.ai.edge.litertlm.OpenApiTool
import com.google.ai.edge.litertlm.SamplerConfig
import com.google.ai.edge.litertlm.SpeculativeDecodingConfig
import com.google.ai.edge.litertlm.SpeculativeDecodingMode
import com.google.ai.edge.litertlm.tool
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.Random
import kotlin.concurrent.thread

/**
 * Answers what only the phone can: whether each model file reads exactly at
 * each GPU precision, and what drafting and constrained decoding change.
 * Models and prompts are read from this app's external files; each answer is
 * appended to `report.jsonl` there as it comes, so a crash loses only the
 * step it happened in.
 */
class ProbeActivity : Activity() {
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val shown = TextView(this).apply { setPadding(48, 160, 48, 48) }
        setContentView(shown)
        val dir = getExternalFilesDir(null)!!
        val seconds = intent.getIntExtra("seconds", 540)
        thread(name = "probe") {
            Probe(dir, getSystemService(PowerManager::class.java), seconds) { line -> runOnUiThread { shown.append("$line\n") } }.run()
        }
    }
}

private class Probe(
    private val dir: File,
    private val power: PowerManager,
    seconds: Int,
    private val show: (String) -> Unit,
) {
    private val end = System.nanoTime() + seconds * 1_000_000_000L
    private val report = File(dir, "report.jsonl").apply { delete() }
    private val prompts = JSONObject(File(dir, "prompts.json").readText())
    private val picture = File(dir, "invoice.jpg").readBytes()

    private class Setup(val file: String, val fp32: Boolean, val drafting: Boolean = false, val tools: Boolean = false)

    fun run() {
        ExperimentalFlags.enableBenchmark = true
        // Most wanted first: what does not fit the time is reported as skipped.
        for (setup in listOf(
            Setup(NEW, fp32 = false, tools = true),
            Setup(NEW, fp32 = false, drafting = true),
            Setup(NEW, fp32 = true),
            Setup(OLD, fp32 = false),
            Setup(OLD, fp32 = true),
        )) {
            try {
                measure(setup)
            } catch (e: Exception) {
                write(setup, "failed", JSONObject().put("error", "$e"))
            }
        }
        report.appendText("${JSONObject().put("step", "done")}\n")
        show("Done. You can unplug the phone.")
    }

    private fun measure(setup: Setup) {
        if (late(setup, "load")) return
        // LiteRT-LM names its cache after the model alone, not the precision.
        val cache = File(dir, "cache").apply { deleteRecursively(); mkdirs() }
        val start = System.nanoTime()
        val engine = Engine(
            EngineConfig(
                modelPath = File(dir, setup.file).path,
                backend = Backend.GPU(),
                visionBackend = Backend.GPU(),
                audioBackend = null,
                maxNumTokens = 4096,
                cacheDir = cache.path,
                activationDataType = if (setup.fp32) ActivationDataType.FLOAT32 else null,
                speculativeDecodingConfig = SpeculativeDecodingConfig(if (setup.drafting) SpeculativeDecodingMode.ADAPTIVE else SpeculativeDecodingMode.OFF),
            ),
        )
        try {
            engine.initialize()
            write(setup, "load", JSONObject().put("ms", since(start)))
            write(setup, "text", ask(setup, engine, listOf(Content.Text(prompts.getString("text")))))
            if (setup.drafting) return
            for (items in listOf(60, 160)) numbers(setup, engine, items)
            // A picture on its own reads right at either precision; behind a long prompt 16 bits can misread it.
            for (items in listOf(0, 160)) invoice(setup, engine, items)
            if (setup.tools) for (constrained in listOf(false, true)) tools(setup, engine, constrained)
        } finally {
            engine.close()
            cache.deleteRecursively()
        }
    }

    /** Copies three codes out of a list; past about 2,000 tokens a 16-bit GPU path can corrupt them. */
    private fun numbers(setup: Setup, engine: Engine, items: Int) {
        if (late(setup, "numbers$items")) return
        val codes = codes(items)
        val wanted = listOf(1, items / 2, items)
        val list = listing(codes)
        val answer = ask(setup, engine, listOf(Content.Text("$list\n\nCopy the codes of items ${wanted.joinToString()} exactly, one per line, nothing else.")))
        val exact = wanted.count { answer.getString("reply").contains("${codes[it - 1]}") }
        write(setup, "numbers$items", answer.put("exact", exact).put("of", wanted.size))
    }

    /** Reads the invoice number in the picture behind a list of [items] codes. */
    private fun invoice(setup: Setup, engine: Engine, items: Int) {
        if (late(setup, "image$items")) return
        val parts = listOf(Content.Text(listing(codes(items))), Content.ImageBytes(picture), Content.Text(prompts.getString("image")))
        val answer = ask(setup, engine, if (items == 0) parts.drop(1) else parts)
        write(setup, "image$items", answer.put("right", answer.getString("reply").contains(prompts.getString("imageAnswer"))))
    }

    private fun codes(items: Int): List<Int> {
        val random = Random(items.toLong())
        return List(items) { 10_000_000 + random.nextInt(90_000_000) }
    }

    private fun listing(codes: List<Int>) = codes.withIndex().joinToString("\n") { (i, code) -> "Item ${i + 1}: code $code" }

    /** The requests Aithra's action writer sends, on copies of one held opening. */
    private fun tools(setup: Setup, engine: Engine, constrained: Boolean) {
        val name = if (constrained) "constrained" else "free"
        if (late(setup, "tools-$name")) return
        ExperimentalFlags.enableConversationConstrainedDecoding = constrained
        try {
            val writer = prompts.getJSONObject("writer")
            val declared = writer.getJSONArray("tools")
            val start = System.nanoTime()
            engine.createConversation(
                config(writer.getString("system"), List(declared.length()) { declared.getJSONObject(it).toString() }, prefill = true),
            ).use { opening ->
                write(setup, "opening-$name", JSONObject().put("ms", since(start)))
                val asks = writer.getJSONArray("asks")
                for (i in 0 until asks.length()) {
                    if (late(setup, "tool$i-$name")) return
                    val began = System.nanoTime()
                    val message = opening.clone().use { it.sendMessage(asks.getJSONObject(i).getString("ask")) }
                    val calls = message.toolCalls.map { JSONObject().put("name", it.name).put("arguments", JSONObject(it.arguments)) }
                    write(
                        setup,
                        "tool$i-$name",
                        JSONObject().put("ms", since(began)).put("calls", JSONArray(calls)).put("reply", message.contents.contents.filterIsInstance<Content.Text>().joinToString("") { it.text }),
                    )
                }
            }
        } finally {
            ExperimentalFlags.enableConversationConstrainedDecoding = false
        }
    }

    private fun ask(setup: Setup, engine: Engine, parts: List<Content>): JSONObject {
        val start = System.nanoTime()
        return engine.createConversation(config(null, emptyList(), prefill = false)).use { conversation ->
            val message = conversation.sendMessage(Contents.of(parts))
            val info = conversation.getBenchmarkInfo()
            JSONObject()
                .put("ms", since(start))
                .put("promptTokens", info.lastPrefillTokenCount)
                .put("prefillTps", info.lastPrefillTokensPerSecond)
                .put("decodeTokens", info.lastDecodeTokenCount)
                .put("decodeTps", info.lastDecodeTokensPerSecond)
                .put("reply", message.contents.contents.filterIsInstance<Content.Text>().joinToString("") { it.text })
        }
    }

    private fun config(system: String?, tools: List<String>, prefill: Boolean) = ConversationConfig(
        systemInstruction = system?.let { Contents.of(it) },
        tools = tools.map { tool(Declared(it)) },
        samplerConfig = SamplerConfig(topK = 1, topP = 1.0, temperature = 1.0, seed = 0),
        automaticToolCalling = false,
        prefillPrefaceOnInit = prefill,
    )

    private class Declared(private val json: String) : OpenApiTool {
        override fun getToolDescriptionJsonString() = json

        override fun execute(paramsJsonString: String): String = throw UnsupportedOperationException("Calls are only read")
    }

    private fun late(setup: Setup, step: String): Boolean {
        if (System.nanoTime() < end) return false
        write(setup, step, JSONObject().put("skipped", "out of time"))
        return true
    }

    private fun since(start: Long) = (System.nanoTime() - start) / 1_000_000

    private fun write(setup: Setup, step: String, what: JSONObject) {
        val memory = Debug.MemoryInfo().also { Debug.getMemoryInfo(it) }
        what.put("step", step).put("file", setup.file).put("precision", if (setup.fp32) "fp32" else "fp16").put("drafting", setup.drafting)
            .put("pssMb", memory.totalPss / 1024).put("thermal", power.currentThermalStatus)
        report.appendText("$what\n")
        show("${setup.file.take(3)} ${what.getString("precision")} $step")
    }

    private companion object {
        const val OLD = "old.litertlm"
        const val NEW = "new.litertlm"
    }
}
