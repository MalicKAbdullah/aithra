package dev.abdullah.aithra

import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * "Ask Aithra" in another app's text selection menu (PROCESS_TEXT): a
 * translucent sheet over that app, drawn by the `askMain` Dart entrypoint
 * in its own engine of the app's engine group.
 */
class AskActivity : FlutterFragmentActivity() {
    private val app get() = application as AithraApplication

    private val channels = NativeChannels(this, ::onCall)

    override fun onCreate(savedInstanceState: Bundle?) {
        app.surfaces++
        super.onCreate(savedInstanceState)
    }

    override fun getCachedEngineGroupId(): String = app.engineGroupId()

    override fun getDartEntrypointFunctionName() = if (intent.action == ACTION_ASSIST) "assistMain" else "askMain"

    override fun getBackgroundMode() = BackgroundMode.transparent

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channels.attach(flutterEngine)
    }

    override fun onDestroy() {
        // The sheet can end without "ask.close" (back, swipe away); the
        // system's assist session must not outlive it.
        if (intent.action == ACTION_ASSIST) {
            AssistHandoff.session?.hide()
            AssistHandoff.session = null
        }
        channels.destroy()
        app.surfaces--
        if (isFinishing && !isChangingConfigurations) app.releaseIfNoSurface()
        super.onDestroy()
    }

    private fun onCall(call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "ask.request" -> result.success(
                mapOf(
                    "text" to intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString().orEmpty(),
                    "readOnly" to intent.getBooleanExtra(Intent.EXTRA_PROCESS_TEXT_READONLY, false),
                ),
            )
            "ask.replace" -> {
                setResult(RESULT_OK, Intent().putExtra(Intent.EXTRA_PROCESS_TEXT, call.argument<String>("text")))
                result.success(null)
                finish()
            }
            "ask.close" -> {
                result.success(null)
                AssistHandoff.session?.hide()
                finish()
            }
            "assist.context" -> result.success(AssistHandoff.take())
            "ask.openChat" -> {
                Inbox.deliver(this, mapOf("kind" to "chat", "id" to call.argument<String>("id")))
                result.success(null)
                finish()
            }
            else -> return false
        }
        return true
    }

    companion object {
        /** The assist session opening the sheet over the app below (see [AithraSession]). */
        const val ACTION_ASSIST = "dev.abdullah.aithra.action.ASSIST"
    }
}
