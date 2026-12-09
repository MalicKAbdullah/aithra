package dev.abdullah.aithra

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.ResolveInfo
import android.graphics.Bitmap
import android.graphics.drawable.BitmapDrawable
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Message
import android.os.Messenger
import android.os.RemoteException
import java.io.ByteArrayOutputStream
import java.util.concurrent.CancellationException
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutionException

/**
 * The protocol other apps use to offer tools to Aithra (docs/tools.md): an
 * exported bound service with the intent action [ACTION], protected by
 * [PERMISSION], that speaks over a Messenger. Its payloads mirror MCP's
 * `tools/list` and `tools/call`.
 */
object ProviderProtocol {
    const val ACTION = "dev.abdullah.aithra.action.TOOL_PROVIDER"
    const val PERMISSION = "dev.abdullah.aithra.permission.PROVIDE_TOOLS"

    /** Request with no data; the reply's [KEY_JSON] is `{"tools":[{name, description, inputSchema}]}`. */
    const val MSG_LIST_TOOLS = 1

    /** Request with [KEY_NAME] and [KEY_ARGUMENTS] (a JSON object); the reply's [KEY_JSON] is `{"content":[{"type":"text","text":...}],"isError":false}`. */
    const val MSG_CALL_TOOL = 2

    /**
     * Protocol v2, sent by the provider while a [MSG_CALL_TOOL] is in flight and
     * any number of times before its reply; it never completes the request.
     * [KEY_JSON] is `{"progress": number, "total"?: number, "message"?: string}`
     * (MCP's `notifications/progress`).
     */
    const val MSG_PROGRESS = 3

    const val KEY_JSON = "json"
    const val KEY_NAME = "name"
    const val KEY_ARGUMENTS = "arguments"
}

/** Finds provider apps and talks to them one request at a time. */
class ToolProviders(private val context: Context) {
    private fun services(): List<ResolveInfo> =
        context.packageManager.queryIntentServices(Intent(ProviderProtocol.ACTION), 0)
            // A service not protected by our permission could be answered by
            // any app; ignore it.
            .filter { it.serviceInfo.exported && it.serviceInfo.permission == ProviderProtocol.PERMISSION }

    private fun updated(pkg: String) = context.packageManager.getPackageInfo(pkg, 0).lastUpdateTime

    /** The installed apps that offer tools: `package`, `label`, `updated` (install or update time), `icon` (PNG). */
    fun discover(): List<Map<String, Any?>> {
        val pm = context.packageManager
        return services().map {
            mapOf(
                "package" to it.serviceInfo.packageName,
                "label" to it.loadLabel(pm).toString(),
                "updated" to updated(it.serviceInfo.packageName),
                "icon" to png(it.loadIcon(pm)),
            )
        }
    }

    /** The installed provider apps as `package|updated`; what [discover] lists, without the icons. */
    fun packages(): List<String> = services().map { "${it.serviceInfo.packageName}|${updated(it.serviceInfo.packageName)}" }

    fun listTools(pkg: String): String = request(pkg, ProviderProtocol.MSG_LIST_TOOLS, Bundle(), null)

    /** [onProgress] gets each progress notification's JSON while the call runs; it runs on the provider thread. */
    fun call(pkg: String, tool: String, argumentsJson: String, onProgress: (String) -> Unit): String = request(
        pkg,
        ProviderProtocol.MSG_CALL_TOOL,
        Bundle().apply {
            putString(ProviderProtocol.KEY_NAME, tool)
            putString(ProviderProtocol.KEY_ARGUMENTS, argumentsJson)
        },
        onProgress,
    )

    private val inFlight = ConcurrentHashMap.newKeySet<CompletableFuture<String>>()

    /** Ends every call still waiting for a provider; the user pressed Stop. */
    fun cancelAll() {
        inFlight.forEach { it.cancel(true) }
    }

    /**
     * One request over a fresh binding. It ends with the reply, or when the
     * provider's process dies or refuses the binding, or on [cancelAll]; progress
     * messages do not end it. A provider that stays alive and silent is the
     * user's to stop.
     */
    private fun request(pkg: String, what: Int, data: Bundle, onProgress: ((String) -> Unit)?): String {
        val service = context.packageManager.queryIntentServices(Intent(ProviderProtocol.ACTION).setPackage(pkg), 0)
            .firstOrNull { it.serviceInfo.exported && it.serviceInfo.permission == ProviderProtocol.PERMISSION }
            ?: throw IllegalStateException("$pkg offers no tool service")
        val thread = HandlerThread("aithra-provider").also { it.start() }
        val result = CompletableFuture<String>()
        val handler = Handler(thread.looper) { message ->
            val json = message.data?.getString(ProviderProtocol.KEY_JSON)
            if (json != null && message.what == ProviderProtocol.MSG_PROGRESS) {
                onProgress?.invoke(json)
            } else if (json != null) {
                result.complete(json)
            } else {
                result.completeExceptionally(IllegalStateException("$pkg answered without ${ProviderProtocol.KEY_JSON}"))
            }
            true
        }
        val died = IBinder.DeathRecipient {
            result.completeExceptionally(IllegalStateException("$pkg stopped before it answered"))
        }
        var binder: IBinder? = null
        val connection = object : ServiceConnection {
            override fun onServiceConnected(name: ComponentName, service: IBinder) {
                binder = service
                try {
                    service.linkToDeath(died, 0)
                    Messenger(service).send(Message.obtain(null, what).apply {
                        this.data = data
                        replyTo = Messenger(handler)
                    })
                } catch (e: RemoteException) {
                    result.completeExceptionally(e)
                }
            }

            override fun onServiceDisconnected(name: ComponentName) {
                result.completeExceptionally(IllegalStateException("$pkg disconnected before it answered"))
            }

            override fun onBindingDied(name: ComponentName) {
                result.completeExceptionally(IllegalStateException("$pkg's service was replaced before it answered"))
            }

            override fun onNullBinding(name: ComponentName) {
                result.completeExceptionally(IllegalStateException("$pkg's service accepts no connections"))
            }
        }
        inFlight.add(result)
        val intent = Intent(ProviderProtocol.ACTION).setComponent(ComponentName(pkg, service.serviceInfo.name))
        try {
            check(context.bindService(intent, connection, Context.BIND_AUTO_CREATE)) { "Could not bind to $pkg" }
            return try {
                result.get()
            } catch (e: ExecutionException) {
                throw e.cause ?: e
            } catch (e: CancellationException) {
                throw IllegalStateException("The call to $pkg was stopped")
            }
        } finally {
            inFlight.remove(result)
            binder?.unlinkToDeath(died, 0)
            context.unbindService(connection)
            thread.quitSafely()
        }
    }
}

/** [icon] as a 96 px square PNG, the size the Dart side shows app icons at. */
fun png(icon: android.graphics.drawable.Drawable): ByteArray {
    val size = 96
    val bitmap = (icon as? BitmapDrawable)?.bitmap?.let { Bitmap.createScaledBitmap(it, size, size, true) }
        ?: Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888).also {
            val canvas = android.graphics.Canvas(it)
            icon.setBounds(0, 0, size, size)
            icon.draw(canvas)
        }
    return ByteArrayOutputStream().also { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
}
