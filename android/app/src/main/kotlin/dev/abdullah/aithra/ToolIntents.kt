package dev.abdullah.aithra

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri

/** What a tool run came to: [text] goes back to the model. */
data class OpResult(val ok: Boolean, val text: String) {
    fun toMap() = mapOf("ok" to ok, "text" to text)
}

/**
 * Starts the activity a Dart tool describes (`tool.intent`): `action`, an
 * optional `uri` and `type`, `extras` (strings, numbers, booleans and
 * lists of strings or integers) and `chooser`. Tools that only open
 * another app are written entirely in Dart on top of this.
 */
object ToolIntents {
    fun build(spec: Map<String, Any?>): Intent {
        val intent = Intent(spec["action"] as String)
        val uri = (spec["uri"] as String?)?.let(Uri::parse)
        val type = spec["type"] as String?
        when {
            uri != null && type != null -> intent.setDataAndType(uri, type)
            uri != null -> intent.data = uri
            type != null -> intent.type = type
        }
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

    fun start(context: Context, spec: Map<String, Any?>): OpResult {
        val intent = build(spec).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return try {
            context.startActivity(intent)
            OpResult(true, "Opened the app; the user finishes it there.")
        } catch (e: ActivityNotFoundException) {
            OpResult(false, "No app on this phone can do that.")
        } catch (e: SecurityException) {
            OpResult(false, "Android did not allow it: ${e.message}")
        }
    }
}
