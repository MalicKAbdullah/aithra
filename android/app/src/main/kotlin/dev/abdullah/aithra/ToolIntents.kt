package dev.abdullah.aithra

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri

/**
 * What a tool run came to: [text] goes back to the model, [data] is what the
 * Dart tool reads to build its card and undo, and [problem] names why a run
 * that did not happen could not (a state the card can offer a fix for).
 */
data class OpResult(
    val ok: Boolean,
    val text: String,
    val data: Map<String, Any?> = emptyMap(),
    val problem: String? = null,
) {
    fun toMap() = mapOf("ok" to ok, "text" to text, "data" to data, "problem" to problem)
}

/**
 * Starts the activity a Dart tool describes (`tool.intent`): `action`, an
 * optional `uri` and `type`, `extras` (strings, numbers, booleans and
 * lists of strings or integers), `categories`, `package` and `chooser`; or
 * an `intentUri` (a provider's own "view" link) with the `package` it must
 * open in. Tools that only open another app are written entirely in Dart on
 * top of this.
 */
object ToolIntents {
    /**
     * An `intentUri` comes from a third-party provider, so it may only open
     * that provider's own app: the package is forced, a component or selector
     * aiming elsewhere is refused, and URI permission grants are dropped.
     */
    private fun fromIntentUri(spec: Map<String, Any?>): Intent {
        val pkg = requireNotNull(spec["package"] as String?) { "An intentUri needs the package it opens in" }
        val intent = Intent.parseUri(spec["intentUri"] as String, Intent.URI_INTENT_SCHEME)
        intent.component?.let { if (it.packageName != pkg) throw SecurityException("The link points outside $pkg") }
        if (intent.selector != null) throw SecurityException("The link carries a selector")
        intent.flags = intent.flags and GRANT_FLAGS.inv()
        return intent.setPackage(pkg)
    }

    private const val GRANT_FLAGS = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
        Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or Intent.FLAG_GRANT_PREFIX_URI_PERMISSION

    fun build(spec: Map<String, Any?>): Intent {
        if (spec["intentUri"] != null) return fromIntentUri(spec)
        val intent = Intent(spec["action"] as String)
        val uri = (spec["uri"] as String?)?.let(Uri::parse)
        val type = spec["type"] as String?
        when {
            uri != null && type != null -> intent.setDataAndType(uri, type)
            uri != null -> intent.data = uri
            type != null -> intent.type = type
        }
        (spec["package"] as String?)?.let(intent::setPackage)
        @Suppress("UNCHECKED_CAST")
        for (category in (spec["categories"] as List<String>?).orEmpty()) intent.addCategory(category)
        @Suppress("UNCHECKED_CAST")
        for ((key, value) in (spec["extras"] as Map<String, Any?>?).orEmpty()) {
            when (value) {
                is String -> intent.putExtra(key, value)
                is Int -> intent.putExtra(key, value)
                is Long -> intent.putExtra(key, value)
                is Double -> intent.putExtra(key, value)
                is Boolean -> intent.putExtra(key, value)
                is List<*> -> if (value.all { it is String }) {
                    intent.putStringArrayListExtra(key, ArrayList(value.map { it as String }))
                } else {
                    intent.putIntegerArrayListExtra(key, ArrayList(value.map { (it as Number).toInt() }))
                }
                else -> throw IllegalArgumentException("Extra $key has an unsupported type")
            }
        }
        return if (spec["chooser"] == true) Intent.createChooser(intent, null) else intent
    }

    /**
     * The app [spec] would open without asking, as `package` and `label`; null
     * when the user would be asked (or shown a chooser) or nothing resolves.
     * Starts nothing.
     */
    fun resolve(context: Context, spec: Map<String, Any?>): Map<String, String>? = try {
        handler(context, build(spec))
    } catch (e: java.net.URISyntaxException) {
        null
    }

    // Android's resolver UI lives in the "android" package, and in the
    // com.android.intentresolver module on newer releases; resolving to it
    // means no default app was chosen.
    private val RESOLVER_PACKAGES = setOf("android", "com.android.intentresolver")

    private fun handler(context: Context, intent: Intent): Map<String, String>? {
        if (intent.action == Intent.ACTION_CHOOSER) return null
        val pm = context.packageManager
        val info = pm.resolveActivity(intent, PackageManager.MATCH_DEFAULT_ONLY)?.activityInfo ?: return null
        if (info.packageName in RESOLVER_PACKAGES) return null
        return mapOf("package" to info.packageName, "label" to info.applicationInfo.loadLabel(pm).toString())
    }

    /**
     * Starts it and reports `launched`: `ok` (with the `handler` when one was
     * chosen by default), `none` when no app can do it, `refused` with a
     * `message` when Android or the link's own rules disallow it.
     */
    fun start(context: Context, spec: Map<String, Any?>): Map<String, Any?> {
        val intent = try {
            build(spec).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        } catch (e: SecurityException) {
            return mapOf("launched" to "refused", "message" to e.message)
        } catch (e: java.net.URISyntaxException) {
            return mapOf("launched" to "refused", "message" to "The link is not a valid intent link.")
        }
        val handler = handler(context, intent)
        return try {
            context.startActivity(intent)
            if (handler == null) mapOf("launched" to "ok") else mapOf("launched" to "ok", "handler" to handler)
        } catch (e: ActivityNotFoundException) {
            mapOf("launched" to "none")
        } catch (e: SecurityException) {
            mapOf("launched" to "refused", "message" to e.message)
        }
    }
}
