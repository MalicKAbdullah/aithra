package dev.abdullah.aithra

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.LocaleList
import android.provider.Settings
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.FileProvider
import androidx.lifecycle.Lifecycle
import dev.abdullah.aithra.engine.ChatTurn
import dev.abdullah.aithra.engine.CpuFeatures
import dev.abdullah.aithra.engine.Embedder
import dev.abdullah.aithra.engine.EngineCache
import dev.abdullah.aithra.engine.GenerateRequest
import dev.abdullah.aithra.engine.NoModel
import dev.abdullah.aithra.engine.ProcessMemory
import dev.abdullah.aithra.engine.Sampling
import dev.abdullah.aithra.engine.ToolCallData
import dev.abdullah.aithra.engine.ToolResultData
import dev.abdullah.aithra.engine.TurnImage
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.Locale
import java.util.concurrent.Executor
import java.util.concurrent.atomic.AtomicInteger
import org.json.JSONObject

/**
 * The `aithra/native` method channel and `aithra/events` stream of one
 * Flutter engine, hosted by [activity]: the app (MainActivity) or the Ask
 * sheet (AskActivity). Both reach the same process-wide model, database and
 * embedder (AithraApplication). Create it while the activity is being
 * constructed or in onCreate, since it registers activity-result launchers;
 * [extra] answers the methods only its activity has.
 */
class NativeChannels(
    val activity: FlutterFragmentActivity,
    private val extra: (MethodCall, MethodChannel.Result) -> Boolean = { _, _ -> false },
) {
    private val app get() = activity.application as AithraApplication
    private val engineHost get() = app.engineHost
    private val db get() = app.db
    private val docs get() = app.db.documents
    private val embedder get() = app.embedder
    private val io get() = app.io

    /** This engine's events: reply tokens and import progress go here alone. */
    private val events = EventStream()

    /** Dart numbers requests from 0 in every engine; this keeps them apart natively. */
    private val scope = nextScope.getAndIncrement().toLong() shl 32
    private fun nativeId(requestId: Int) = scope or requestId.toLong()

    // The Ask sheet never speaks or listens; it does not pay for starting either.
    private val speechLazy = lazy { SpeechBridge(activity) }
    private val ttsLazy = lazy { TtsBridge(activity) }
    private val speech by speechLazy
    private val bargeIn by lazy { BargeIn(activity) }
    private val tts by ttsLazy

    // One request of each kind can be open at a time: each launcher has one
    // result slot.
    private var pendingImage: MethodChannel.Result? = null
    private var pendingModel: MethodChannel.Result? = null

    /** The model file the user picked, inspected and waiting for their go-ahead. */
    private var pickedModel: Uri? = null
    private var pendingDocument: MethodChannel.Result? = null
    private var pendingFolder: MethodChannel.Result? = null
    private var pendingPermission: MethodChannel.Result? = null
    private var captureFile: File? = null

    /** Whether something the user was sent to for an answer is open. */
    val picking
        get() = listOf(pendingImage, pendingModel, pendingDocument, pendingFolder, pendingPermission, pendingToolPermission, pendingNote)
            .any { it != null }

    private val pickImage: ActivityResultLauncher<PickVisualMediaRequest> =
        activity.registerForActivityResult(ActivityResultContracts.PickVisualMedia()) { deliverImage(it) }
    private val takePicture: ActivityResultLauncher<Uri> =
        activity.registerForActivityResult(ActivityResultContracts.TakePicture()) { ok ->
            val file = captureFile
            deliverImage(if (ok && file != null) Uri.fromFile(file) else null)
        }
    private val pickModel: ActivityResultLauncher<Array<String>> =
        activity.registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
            val result = pendingModel ?: return@registerForActivityResult
            pendingModel = null
            if (uri == null) {
                result.success(null)
            } else {
                pickedModel = uri
                onIo(result) { Media.inspectModel(activity, uri) }
            }
        }
    private val pickDocument: ActivityResultLauncher<Array<String>> =
        activity.registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
            val result = pendingDocument ?: return@registerForActivityResult
            pendingDocument = null
            if (uri == null) result.success(null) else onIo(result) { importDocument(uri) }
        }

    private val pickFolder: ActivityResultLauncher<Uri?> =
        activity.registerForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
            val result = pendingFolder ?: return@registerForActivityResult
            pendingFolder = null
            if (uri == null) {
                result.success(null)
            } else {
                activity.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                onLibrary(result) { db.library.addFolder(uri.toString(), treeFiles.folderName(uri.toString()), System.currentTimeMillis()) }
            }
        }
    private val treeFiles by lazy { TreeFiles(activity) }

    // Downloads run the same either way; the answer only decides whether
    // their progress notification shows.
    private val askNotifications: ActivityResultLauncher<String> =
        activity.registerForActivityResult(ActivityResultContracts.RequestPermission()) {}
    // Android 13+ only shows the dialog while the permission is undecided, and
    // a denied app is never asked again, so the first ask is the only one.
    private fun askNotificationsOnce() {
        if (Build.VERSION.SDK_INT < 33) return
        if (activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) return
        val prefs = activity.getSharedPreferences("notification_permission", Context.MODE_PRIVATE)
        if (prefs.getBoolean("asked", false)) return
        prefs.edit().putBoolean("asked", true).apply()
        askNotifications.launch(Manifest.permission.POST_NOTIFICATIONS)
    }

    private val askPermission: ActivityResultLauncher<String> =
        activity.registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
            pendingPermission?.success(microphoneState(granted))
            pendingPermission = null
        }

    private val deviceOps by lazy { DeviceOps(activity.applicationContext) }
    private val toolProviders by lazy { ToolProviders(activity.applicationContext) }
    private var pendingToolPermission: MethodChannel.Result? = null
    private var pendingNote: Pair<MethodChannel.Result, String>? = null

    private val askToolPermission: ActivityResultLauncher<String> =
        activity.registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
            pendingToolPermission?.success(granted)
            pendingToolPermission = null
        }

    private val createNote: ActivityResultLauncher<String> =
        activity.registerForActivityResult(ActivityResultContracts.CreateDocument("text/plain")) { uri ->
            val (result, text) = pendingNote ?: return@registerForActivityResult
            pendingNote = null
            if (uri == null) {
                result.success(OpResult(false, "The user did not choose a place to save it.", problem = "cancelled").toMap())
            } else {
                onIo(result) {
                    activity.contentResolver.openOutputStream(uri, "wt")!!.use { it.write(text.toByteArray()) }
                    OpResult(true, "Saved.").toMap()
                }
            }
        }

    fun attach(flutterEngine: FlutterEngine) {
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        EventChannel(messenger, "aithra/events").setStreamHandler(events)
        MethodChannel(messenger, "aithra/native").setMethodCallHandler(::onCall)
    }

    /** Sends [event] to this engine alone. */
    fun notify(event: Map<String, Any?>) = events.send(event)

    fun destroy() {
        events.close()
        // This engine's replies end with it, unannounced: nothing is left to save them.
        app.replies.endScope(scope)
        if (speechLazy.isInitialized()) speech.destroy()
        if (ttsLazy.isInitialized()) tts.shutdown()
    }

    /** Reads a picked or shared file into a stored, unattached document. */
    fun importDocument(uri: Uri): Map<String, Any?> {
        val doc = Documents.extract(activity, uri) { done, total ->
            events.send(mapOf("type" to "document", "done" to done, "total" to total))
        }
        return docs.put(doc, System.currentTimeMillis())
    }

    /**
     * Opens a library file in the app the phone uses for its type. The
     * provider's persisted tree grant lets Aithra hand the app read access;
     * [page] goes along as the `page` extra, which PDF viewers that honour
     * one use to land on it.
     */
    private fun openLibraryFile(docId: String, page: Int) {
        val (uri, mime) = requireNotNull(db.library.locate(docId)) { "This file is no longer in the library." }
        val intent = Intent(Intent.ACTION_VIEW)
            .setDataAndType(Uri.parse(uri), mime ?: "*/*")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        if (page > 0) intent.putExtra("page", page)
        try {
            activity.startActivity(intent)
        } catch (_: android.content.ActivityNotFoundException) {
            error("No app on this phone can open this file.")
        }
    }

    /**
     * After a denial Android shows the rationale flag only while asking
     * again can still show the dialog; without it the denial is permanent
     * and only Settings can grant the microphone.
     */
    private fun microphoneState(granted: Boolean) = when {
        granted -> "granted"
        activity.shouldShowRequestPermissionRationale(Manifest.permission.RECORD_AUDIO) -> "denied"
        else -> "blocked"
    }

    /** Claims [slot] for [result], or answers `busy` when it is taken. */
    private inline fun claim(slot: MethodChannel.Result?, result: MethodChannel.Result, launch: () -> Unit) {
        if (slot != null) {
            result.error("busy", "Another request of this kind is still open", null)
        } else {
            launch()
        }
    }

    private fun deliverImage(uri: Uri?) {
        val result = pendingImage ?: return
        pendingImage = null
        if (uri == null) {
            result.success(null)
            return
        }
        val capture = captureFile
        captureFile = null
        runOn(io, "image", result) {
            try {
                Media.normalizeImage(activity, uri)
            } finally {
                capture?.delete()
            }
        }
    }

    private fun <T> onEngine(result: MethodChannel.Result, block: () -> T) =
        engineHost.submit(block) { reply(result, "engine", it) }

    fun <T> onIo(result: MethodChannel.Result, block: () -> T) = runOn(io, "io", result, block)

    private fun <T> onDb(result: MethodChannel.Result, block: () -> T) = runOn(app.dbExec, "db", result, block)

    private fun <T> onLibrary(result: MethodChannel.Result, block: () -> T) = runOn(app.libraryExec, "library", result, block)

    private fun <T> onEmbed(result: MethodChannel.Result, block: () -> T) = runOn(app.embedExec, "embed", result, block)

    private fun <T> runOn(executor: Executor, code: String, result: MethodChannel.Result, block: () -> T) =
        executor.execute { reply(result, code, runCatching(block)) }

    /**
     * The one place a background outcome reaches the channel. A Kotlin
     * function with no return value yields [Unit], which StandardMessageCodec
     * cannot encode (it throws on the main thread and kills the process), so
     * it is sent as null, the channel's void.
     */
    private fun <T> reply(result: MethodChannel.Result, code: String, outcome: Result<T>) = activity.runOnUiThread {
        outcome.fold(
            { result.success(if (it is Unit) null else it) },
            { result.error(if (it is NoModel) "unloaded" else code, it.message ?: it.javaClass.simpleName, null) },
        )
    }

    private fun startDownload(call: MethodCall, result: MethodChannel.Result) = onIo(result) {
        ModelDownloads.start(
            activity,
            call.argument<String>("url")!!,
            call.argument<String>("fileName")!!,
            call.argument<String>("title")!!,
            call.argument<Number>("size")!!.toLong(),
            call.argument<String>("sha256")!!,
        )
    }

    /** The user's languages first, then every other one the phone knows, by name. */
    private fun languages(): List<Map<String, String>> {
        val preferred = LocaleList.getDefault().let { list -> (0 until list.size()).map { list[it] } }
        val all = (preferred + Locale.getAvailableLocales().filter { it.country.isEmpty() && it.variant.isEmpty() })
        return all.map { it.language }.distinct()
            .map { Locale.forLanguageTag(it) }
            .filter { it.displayLanguage.isNotEmpty() && it.displayLanguage != it.language }
            .map { mapOf("tag" to it.toLanguageTag(), "name" to it.getDisplayLanguage(Locale.ENGLISH)) }
    }

    @Suppress("UNCHECKED_CAST")
    private fun chatTurns(call: MethodCall) = call.argument<List<Map<String, Any?>>>("turns")!!.map {
        ChatTurn(
            role = it["role"] as String,
            text = it["text"] as String,
            images = (it["images"] as List<ByteArray>).map(TurnImage::of) +
                (it["imageIds"] as List<String>).map { id -> TurnImage.stored(id) { db.image(it, thumb = false) } },
            context = it["context"] as String,
            toolCalls = (it["toolCalls"] as List<Map<String, Any?>>).map { c ->
                ToolCallData(c["name"] as String, c["arguments"] as Map<String, Any?>)
            },
            toolResults = (it["toolResults"] as List<Map<String, Any?>>).map { r ->
                val error = r["error"] as String?
                ToolResultData(r["name"] as String, error ?: r["result"] as String, error != null)
            },
        )
    }

    @Suppress("UNCHECKED_CAST")
    private fun onCall(call: MethodCall, result: MethodChannel.Result) {
        if (extra(call, result)) return
        when (call.method) {
            // Dart asks before it knows that the user has just left.
            "engine.load" -> if (app.replies.attended) {
                onEngine(result) { engineHost.load(call.arguments as Map<String, Any?>) }
            } else {
                result.error("away", "Nobody is with Aithra", null)
            }
            "engine.generate" -> {
                val requestId = call.argument<Int>("requestId")!!
                val id = nativeId(requestId)
                val turns = chatTurns(call)
                val request = GenerateRequest(
                    turns = turns,
                    maxTokens = call.argument<Int>("maxTokens"),
                    sampling = Sampling(
                        temperature = call.argument<Double>("temperature")!!.toFloat(),
                        topK = call.argument<Int>("topK")!!,
                        topP = call.argument<Double>("topP")!!.toFloat(),
                    ),
                    thinking = call.argument<Boolean>("thinking") == true,
                    ignoreEos = call.argument<Boolean>("ignoreEos")!!,
                    keepContext = call.argument<Boolean>("keepContext")!!,
                    reuse = call.argument<Boolean>("reuse") != false,
                    holdOpening = call.argument<Boolean>("holdOpening") == true,
                    tools = call.argument<String>("tools"),
                    schema = call.argument<String>("schema"),
                )
                engineHost.enqueue(id, call.argument<Boolean>("background") == true)
                onEngine(result) {
                    engineHost.generate(
                        id,
                        request,
                        onText = { text ->
                            events.send(mapOf("type" to "token", "requestId" to requestId, "text" to text))
                            true
                        },
                        onThought = { text ->
                            events.send(mapOf("type" to "thought", "requestId" to requestId, "text" to text))
                        },
                    )
                }
            }
            "engine.countTokens" -> {
                val turns = (call.argument<List<Map<String, Any?>>>("turns")!!).map {
                    ChatTurn(role = it["role"] as String, text = it["text"] as String, images = emptyList())
                }
                onEngine(result) { engineHost.countTokens(turns) }
            }
            "engine.prepare" -> onEngine(result) {
                engineHost.prepare(
                    chatTurns(call),
                    Sampling(
                        temperature = call.argument<Double>("temperature")!!.toFloat(),
                        topK = call.argument<Int>("topK")!!,
                        topP = call.argument<Double>("topP")!!.toFloat(),
                    ),
                    call.argument<String>("tools"),
                    call.argument<Boolean>("reuse")!!,
                )
                null
            }
            "engine.cancel" -> {
                engineHost.cancel(nativeId(call.argument<Int>("requestId")!!))
                result.success(null)
            }
            "engine.unload" -> onEngine(result) { engineHost.unload() }

            "assist.isDefault" -> result.success(
                activity.getSystemService(android.app.role.RoleManager::class.java)
                    .isRoleHeld(android.app.role.RoleManager.ROLE_ASSISTANT),
            )
            "assist.openSettings" -> {
                activity.startActivity(Intent(Settings.ACTION_VOICE_INPUT_SETTINGS))
                result.success(null)
            }
            "tool.intent" -> result.success(ToolIntents.start(activity, call.argument<Map<String, Any?>>("spec")!!))
            "tool.resolve" -> result.success(ToolIntents.resolve(activity, call.argument<Map<String, Any?>>("spec")!!))
            "tool.icon" -> onIo(result) {
                try {
                    png(activity.packageManager.getApplicationIcon(call.argument<String>("package")!!))
                } catch (e: PackageManager.NameNotFoundException) {
                    null
                }
            }
            "tool.granted" -> result.success(deviceOps.hasPermission(call.argument<String>("permission")!!))
            "tool.device" -> {
                val op = call.argument<String>("op")!!
                val args = call.argument<Map<String, Any?>>("args")!!
                if (op == "note.save") {
                    claim(pendingNote?.first, result) {
                        pendingNote = result to (args["text"] as String)
                        createNote.launch(args["file_name"] as String)
                    }
                } else {
                    onIo(result) { deviceOps.run(op, args).toMap() }
                }
            }
            "tool.apps" -> onIo(result) { deviceOps.appLabels() }
            "tool.permission" -> {
                val permission = call.argument<String>("permission")!!
                if (activity.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED) {
                    result.success(true)
                } else {
                    claim(pendingToolPermission, result) {
                        pendingToolPermission = result
                        askToolPermission.launch(permission)
                    }
                }
            }
            "tool.providers" -> onIo(result) { toolProviders.discover() }
            "tool.providerPackages" -> onIo(result) { toolProviders.packages() }
            "tool.providerTools" -> onIo(result) { toolProviders.listTools(call.argument<String>("package")!!) }
            "tool.providerCancel" -> {
                toolProviders.cancelAll()
                result.success(null)
            }
            "tool.providerCall" -> onIo(result) {
                val callId = call.argument<Int>("callId")!!
                toolProviders.call(
                    call.argument<String>("package")!!,
                    call.argument<String>("tool")!!,
                    call.argument<String>("arguments")!!,
                ) { json ->
                    val progress = JSONObject(json)
                    events.send(
                        mapOf(
                            "type" to "toolProgress",
                            "callId" to callId,
                            "progress" to progress.getDouble("progress"),
                            "total" to if (progress.has("total")) progress.getDouble("total") else null,
                            "message" to if (progress.has("message")) progress.getString("message") else null,
                        ),
                    )
                }
            }

            "app.visible" -> result.success(app.replies.present)
            "app.replying" -> result.success(app.replies.replying)
            "reply.begin" -> {
                app.replies.begin(nativeId(call.argument<Int>("id")!!))
                result.success(null)
            }
            "job.begin" -> {
                app.replies.beginJob(nativeId(call.argument<Int>("id")!!))
                result.success(null)
            }
            "job.end" -> {
                app.replies.endJob(nativeId(call.argument<Int>("id")!!))
                result.success(null)
            }
            "reply.end" -> {
                val title = call.argument<String>("title")
                app.replies.end(
                    nativeId(call.argument<Int>("id")!!),
                    title?.let { Replies.ReadyNote(it, call.argument<String>("convId"), activity.taskId) },
                    ownerShown = activity.lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED),
                )
                result.success(null)
            }

            "db.open" -> onDb(result) { db.open(call.argument<ByteArray>("key")!!) }
            "db.conversations" -> onDb(result) {
                db.listConversations(call.argument<Int>("offset")!!, call.argument<Int>("limit")!!)
            }
            "db.conversation" -> onDb(result) { db.getConversation(call.argument<String>("id")!!) }
            "db.createConversation" -> onDb(result) {
                db.createConversation(
                    call.argument<String>("id")!!,
                    call.argument<String>("title")!!,
                    call.argument<Number>("now")!!.toLong(),
                    call.argument<Boolean>("private")!!,
                    call.argument<Boolean>("direct")!!,
                    call.argument<Boolean>("searchLibrary")!!,
                )
            }
            "db.updateConversation" -> onDb(result) {
                db.updateConversation(call.argument<String>("id")!!, call.argument<Map<String, Any?>>("fields")!!)
            }
            "db.deleteConversation" -> onDb(result) { db.deleteConversation(call.argument<String>("id")!!) }
            "db.messages" -> onDb(result) {
                db.messages(call.argument<String>("convId")!!, call.argument<Int>("beforeSeq")!!, call.argument<Int>("limit")!!)
            }
            "db.messageRange" -> onDb(result) {
                db.messageRange(call.argument<String>("convId")!!, call.argument<Int>("fromSeq")!!, call.argument<Int>("toSeq")!!)
            }
            "db.addMessage" -> onDb(result) {
                db.addMessage(
                    call.argument<String>("convId")!!,
                    call.argument<String>("role")!!,
                    call.argument<String>("content")!!,
                    call.argument<List<String>>("images")!!,
                    call.argument<String>("stats"),
                    call.argument<Number>("now")!!.toLong(),
                )
            }
            "db.updateMessage" -> onDb(result) {
                db.updateMessage(call.argument<Number>("id")!!.toLong(), call.argument<String>("content")!!, call.argument<String>("stats"))
            }
            "db.setStats" -> onDb(result) {
                db.setStats(call.argument<Number>("id")!!.toLong(), call.argument<String>("stats")!!)
            }
            "db.setTokens" -> onDb(result) {
                val counts = (call.argument<Map<String, Int>>("counts")!!).mapKeys { it.key.toLong() }
                db.setTokens(counts, call.argument<String>("model")!!)
            }
            "db.truncate" -> onDb(result) {
                db.truncate(
                    call.argument<String>("convId")!!,
                    call.argument<Int>("fromSeq")!!,
                    call.argument<List<String>>("keepImages")!!.toSet(),
                    call.argument<List<String>>("keepDocs")!!.toSet(),
                    call.argument<Boolean>("archive")!!,
                )
            }
            "db.messageVersions" -> onDb(result) {
                db.messageVersions(call.argument<String>("convId")!!, call.argument<Int>("seq")!!)
            }
            "db.branchFrom" -> onDb(result) {
                db.branchFrom(call.argument<String>("convId")!!, call.argument<Int>("seq")!!)
            }
            "db.selectVersion" -> onDb(result) {
                db.selectVersion(call.argument<String>("convId")!!, call.argument<Int>("seq")!!, call.argument<Int>("ord")!!)
            }
            "db.putImage" -> onDb(result) {
                val jpeg = call.argument<ByteArray>("jpeg")!!
                db.putImage(call.argument<String>("id")!!, jpeg, Media.thumbnail(jpeg))
            }
            "db.putActions" -> onDb(result) {
                db.putActions(call.argument<Number>("msgId")!!.toLong(), call.argument<List<String>>("calls")!!)
            }
            "db.updateAction" -> onDb(result) {
                db.updateAction(call.argument<Number>("msgId")!!.toLong(), call.argument<Int>("ord")!!, call.argument<String>("data")!!)
            }
            "db.actions" -> onDb(result) { db.actions(call.argument<String>("convId")!!) }
            "db.recentActions" -> onDb(result) { db.recentActions() }
            "db.image" -> onDb(result) { db.image(call.argument<String>("id")!!, call.argument<Boolean>("thumb")!!) }
            "db.search" -> onDb(result) { db.search(call.argument<String>("query")!!, call.argument<Int>("limit")!!) }
            "db.searchText" -> onDb(result) { db.searchText(call.argument<String>("query")!!, call.argument<Int>("limit")!!) }
            "db.findInChat" -> onDb(result) { db.findInChat(call.argument<String>("convId")!!, call.argument<String>("query")!!) }
            "db.recall" -> onEmbed(result) {
                db.recall(
                    embedder,
                    call.argument<String>("modelPath")!!,
                    call.argument<String>("query")!!,
                    call.argument<String>("convId")!!,
                    call.argument<Int>("foldedUpto")!!,
                    call.argument<Boolean>("others")!!,
                )
            }
            "db.searchMessages" -> onEmbed(result) {
                db.searchMessages(
                    embedder,
                    call.argument<String>("modelPath")!!,
                    call.argument<String>("query")!!,
                )
            }
            "db.relatedness" -> onEmbed(result) {
                db.relatedness(embedder, call.argument<String>("modelPath")!!)
            }
            "db.vectorStatus" -> onDb(result) { db.vectorStatus() }
            "embed.texts" -> onEmbed(result) {
                val query = call.argument<Boolean>("query")!!
                val modelPath = call.argument<String>("modelPath")!!
                val texts = call.argument<List<String>>("texts")!!
                if (query && texts.size == 1) {
                    listOf(embedder.embedQuery(modelPath, texts.single()))
                } else {
                    embedder.embed(modelPath, texts.map { if (query) Embedder.query(it) else Embedder.document(it) })
                }
            }
            "embed.hold" -> onEmbed(result) { embedder.hold(call.argument<String>("modelPath")!!) }
            "embed.unhold" -> {
                embedder.unhold()
                result.success(null)
            }
            "db.indexVectors" -> onEmbed(result) {
                db.indexVectors(embedder, call.argument<String>("modelPath")!!, call.argument<Int>("limit")!!)
            }
            "db.selfTest" -> onDb(result) { db.selfTest(call.argument<Int>("messages")!!) }

            "doc.pick" -> claim(pendingDocument, result) {
                pendingDocument = result
                // Code and data files often have no registered MIME type;
                // extraction decides by content and extension.
                pickDocument.launch(arrayOf("*/*"))
            }
            "doc.importUri" -> onIo(result) { importDocument(Uri.parse(call.argument<String>("uri")!!)) }
            // A file a share copied in (Inbox.read); the copy goes once read.
            "doc.importShared" -> onIo(result) {
                val file = File(call.argument<String>("path")!!)
                try {
                    docs.put(
                        Documents.extract(activity, call.argument<String>("name")!!, call.argument<String>("mime"), { _, _ -> }) {
                            file.inputStream()
                        },
                        System.currentTimeMillis(),
                    )
                } finally {
                    file.delete()
                }
            }
            "inbox.take" -> result.success(Inbox.take())
            "doc.importText" -> onIo(result) {
                val text = call.argument<String>("text")!!
                docs.put(
                    ExtractedDocument(call.argument<String>("name")!!, "text/plain", listOf(PageContent(0, text, null)), false),
                    System.currentTimeMillis(),
                )
            }
            "doc.get" -> onDb(result) { docs.document(call.argument<String>("id")!!) }
            "doc.ofConversation" -> onDb(result) { docs.ofConversation(call.argument<String>("convId")!!) }
            "doc.attach" -> onDb(result) {
                docs.attach(call.argument<String>("convId")!!, call.argument<Number>("msgId")!!.toLong(), call.argument<List<String>>("ids")!!)
            }
            "doc.delete" -> onDb(result) { docs.delete(call.argument<String>("id")!!) }
            "doc.pages" -> onDb(result) { docs.pages(call.argument<String>("id")!!) }
            "doc.unreadPages" -> onDb(result) { docs.unreadPages(call.argument<String>("id")!!) }
            "doc.setPageText" -> onDb(result) {
                docs.setPageText(call.argument<String>("id")!!, call.argument<Int>("page")!!, call.argument<String>("text")!!)
            }
            "doc.setSummary" -> onDb(result) {
                docs.setSummary(call.argument<String>("id")!!, call.argument<String>("parts"), call.argument<String>("summary"))
            }
            "doc.pendingSummaries" -> onDb(result) { docs.pendingSummaries() }
            "doc.backfillTerms" -> onDb(result) { docs.backfillPassageTerms() }
            "doc.passagesInOrder" -> onDb(result) {
                docs.passagesInOrder(call.argument<List<String>>("ids")!!)
            }
            "doc.passage" -> onDb(result) { docs.passage(call.argument<String>("docId")!!, call.argument<Int>("ord")!!) }
            "doc.search" -> onEmbed(result) {
                docs.search(
                    embedder,
                    call.argument<String>("modelPath"),
                    call.argument<List<String>>("ids")!!,
                    call.argument<String>("query")!!,
                    call.argument<Boolean>("perDocument")!!,
                )
            }
            "doc.index" -> onEmbed(result) {
                docs.indexSome(
                    embedder,
                    call.argument<String>("modelPath")!!,
                    call.argument<String>("id")!!,
                    call.argument<Int>("limit")!!,
                )
            }
            "doc.unprepared" -> onDb(result) { docs.unprepared(call.argument<Boolean>("withPassages")!!) }
            "doc.putCitations" -> onDb(result) {
                docs.putCitations(call.argument<Number>("msgId")!!.toLong(), call.argument<List<Map<String, Any?>>>("cites")!!)
            }
            "doc.citations" -> onDb(result) { docs.citations(call.argument<String>("convId")!!) }

            "library.pickFolder" -> claim(pendingFolder, result) {
                pendingFolder = result
                pickFolder.launch(null)
            }
            "library.folders" -> onDb(result) { db.library.folders() }
            "library.files" -> onDb(result) {
                db.library.filesPage(
                    call.argument<String>("folderId")!!,
                    call.argument<String>("state"),
                    call.argument<Int>("offset")!!,
                    call.argument<Int>("limit")!!,
                )
            }
            "library.scan" -> onLibrary(result) {
                val scan = db.library.scan(
                    call.argument<String>("folderId")!!, treeFiles, System.currentTimeMillis(), call.argument<Boolean>("retryFailed")!!,
                )
                mapOf("added" to scan.added, "changed" to scan.changed, "removed" to scan.removed)
            }
            "library.remove" -> onLibrary(result) {
                val id = call.argument<String>("folderId")!!
                val uri = db.library.folderUri(id)
                db.library.removeFolder(id)
                if (uri != null) activity.contentResolver.releasePersistableUriPermission(Uri.parse(uri), Intent.FLAG_GRANT_READ_URI_PERMISSION)
                null
            }
            "library.indexNext" -> onLibrary(result) {
                db.library.nextPending()?.let { file ->
                    mapOf(
                        "name" to file.entry.name,
                        "document" to db.library.index(activity, treeFiles, file, System.currentTimeMillis()),
                    )
                }
            }
            "library.unprepared" -> onDb(result) {
                db.library.nextUnprepared(call.argument<Number>("cursor")!!.toLong(), call.argument<Boolean>("withPassages")!!)
            }
            "library.search" -> onEmbed(result) {
                docs.searchLibrary(
                    embedder,
                    call.argument<String>("modelPath"),
                    call.argument<String>("query")!!,
                    call.argument<Int>("offset")!!,
                    call.argument<Int>("limit")!!,
                )
            }
            "library.open" -> runCatching {
                openLibraryFile(call.argument<String>("docId")!!, call.argument<Int>("page")!!)
            }.fold({ result.success(null) }, { result.error("library", it.message ?: "Could not open the file", null) })

            "locale.languages" -> onIo(result) { languages() }


            "device.info" -> onIo(result) { DeviceInfo.collect(activity) }
            "device.runsLlama" -> result.success(CpuFeatures.runsLlama)
            "process.closedCleanly" -> onIo(result) { ProcessMemory.closedCleanly(activity, call.argument<Number>("since")!!.toLong()) }

            "crash.read" -> result.success(CrashLog.read(activity))
            "crash.record" -> onIo(result) {
                CrashLog.record(activity, call.argument<String>("title")!!, call.argument<String>("detail")!!)
            }
            "crash.clear" -> onIo(result) { CrashLog.clear(activity) }

            // Internal storage: always present, so startup never depends on
            // shared storage being mounted.
            "storage.dataDir" -> result.success(activity.filesDir.path)
            "storage.info" -> onIo(result) { Storage.info(activity) }
            "storage.hasData" -> onIo(result) { Storage.hasData(activity) }
            "storage.erase" -> onIo(result) { Storage.erase(activity) }

            "download.start" -> {
                askNotificationsOnce()
                startDownload(call, result)
            }
            "notifications.askOnce" -> {
                askNotificationsOnce()
                result.success(null)
            }
            "download.query" -> onIo(result) { ModelDownloads.query(activity) }
            "download.remove" -> onIo(result) { ModelDownloads.remove(activity, (call.argument<Number>("id")!!).toLong()) }
            "file.delete" -> onIo(result) {
                val path = call.argument<String>("path")!!
                EngineCache.forget(activity, path)
                File(path).delete()
            }
            // Complete files only, named relative to the models folder
            // ("imported/x.gguf" for imports).
            "file.list" -> onIo(result) {
                val root = modelsDir(activity)
                root.walk()
                    .filter {
                        it.isFile && !it.name.endsWith(Media.PARTIAL_SUFFIX) &&
                            !it.name.endsWith(ModelDownloads.PART_SUFFIX)
                    }
                    .filter { !it.name.endsWith(Media.SIDECAR_SUFFIX) }
                    .map { Media.describeModelFile(it, root) }
                    .toList()
            }

            // Model files have no registered MIME type; Media.importModel
            // checks the extension.
            "import.model" -> claim(pendingModel, result) {
                pendingModel = result
                pickModel.launch(arrayOf("*/*"))
            }
            "import.confirm" -> onIo(result) {
                Media.importModel(activity, checkNotNull(pickedModel) { "No model file was picked" })
            }
            "media.pickImage" -> claim(pendingImage, result) {
                pendingImage = result
                pickImage.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
            }
            "media.capture" -> claim(pendingImage, result) {
                pendingImage = result
                val file = File(activity.cacheDir, "capture/photo.jpg").apply { parentFile!!.mkdirs() }
                captureFile = file
                takePicture.launch(FileProvider.getUriForFile(activity, "${activity.packageName}.files", file))
            }
            "export.markdown" -> onIo(result) {
                ChatExport.markdown(activity, call.argument<String>("name")!!, call.argument<String>("text")!!)
            }
            "export.pdf" -> onIo(result) {
                ChatExport.pdf(
                    activity,
                    call.argument<String>("name")!!,
                    call.argument<String>("title")!!,
                    call.argument<List<Map<String, Any?>>>("entries")!!,
                )
            }
            "share.file" -> {
                val file = File(call.argument<String>("path")!!)
                val send = Intent(Intent.ACTION_SEND).apply {
                    type = call.argument<String>("mime")!!
                    putExtra(Intent.EXTRA_STREAM, FileProvider.getUriForFile(activity, "${activity.packageName}.files", file))
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
                activity.startActivity(Intent.createChooser(send, null))
                result.success(null)
            }
            "clipboard.copy" -> {
                RichOutput.copy(activity, call.argument<String>("text")!!, call.argument<String>("html"))
                result.success(null)
            }
            "share.image" -> {
                val png = call.argument<ByteArray>("png")!!
                val name = call.argument<String>("name")!!
                io.execute {
                    val staged = runCatching { RichOutput.stageImage(activity, png, name) }
                    activity.runOnUiThread {
                        staged.fold(
                            {
                                RichOutput.shareImage(activity, it)
                                result.success(null)
                            },
                            { result.error("share", it.message ?: it.javaClass.simpleName, null) },
                        )
                    }
                }
            }
            "media.saveImage" -> onIo(result) {
                RichOutput.saveImage(activity, call.argument<ByteArray>("png")!!, call.argument<String>("name")!!)
            }
            "url.open" -> result.success(RichOutput.openUrl(activity, call.argument<String>("url")!!))
            "share.text" -> {
                val send = Intent(Intent.ACTION_SEND).apply {
                    type = "text/plain"
                    putExtra(Intent.EXTRA_TEXT, call.argument<String>("text"))
                }
                activity.startActivity(Intent.createChooser(send, null))
                result.success(null)
            }

            "permission.microphone" -> {
                if (activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
                    result.success("granted")
                } else {
                    claim(pendingPermission, result) {
                        pendingPermission = result
                        askPermission.launch(Manifest.permission.RECORD_AUDIO)
                    }
                }
            }
            "permission.openSettings" -> {
                activity.startActivity(
                    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", activity.packageName, null)),
                )
                result.success(null)
            }
            "speech.status" -> speech.status { result.success(it) }
            "bargein.start" -> result.success(bargeIn.start(call.argument<String>("language")))
            "bargein.stop" -> {
                bargeIn.stop()
                result.success(null)
            }
            "speech.start" -> {
                speech.start(call.argument<Boolean>("continuous")!!)
                result.success(null)
            }
            "speech.stop" -> {
                speech.stop()
                result.success(null)
            }
            "speech.cancel" -> {
                speech.cancel()
                result.success(null)
            }
            "speech.downloadModel" -> result.success(speech.downloadModel())
            "speech.openSettings" -> {
                activity.startActivity(speech.settingsIntent())
                result.success(null)
            }
            "tts.speak" -> {
                tts.speak(
                    Utterance(
                        text = call.argument<String>("text")!!,
                        id = call.argument<String>("id")!!,
                        language = call.argument<String>("language"),
                        voice = call.argument<String>("voice"),
                        rate = call.argument<Double>("rate")!!.toFloat(),
                    ),
                )
                result.success(null)
            }
            "tts.voices" -> tts.voices { result.success(it) }
            "tts.detectLanguage" -> onIo(result) { TtsBridge.detectLanguage(activity, call.argument<String>("text")!!) }
            "quickAction.take" -> result.success(QuickActions.take())
            "tts.stop" -> {
                tts.stop()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    companion object {
        private val nextScope = AtomicInteger(1)
    }
}
