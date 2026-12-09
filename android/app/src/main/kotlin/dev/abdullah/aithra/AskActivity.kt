package dev.abdullah.aithra

import android.app.KeyguardManager
import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * "Ask Aithra" in another app's text selection menu (PROCESS_TEXT), and
 * the digital assistant sheet ([ACTION_ASSIST]): a translucent sheet over
 * that app, drawn by the `askMain` or `assistMain` Dart entrypoint in its
 * own engine of the app's engine group.
 */
class AskActivity : FlutterFragmentActivity() {
    private val app get() = application as AithraApplication

    private val channels = NativeChannels(this, ::onCall)

    /** Passes screen context that arrives after the sheet opened to its engine. */
    private val sheetListener: (Map<String, Any?>) -> Unit = { context -> channels.notify(mapOf("type" to "assist") + context) }

    override fun onCreate(savedInstanceState: Bundle?) {
        app.surfaces++
        // A screen restored after Android killed the process looks the
        // engine group up while super.onCreate restores its Flutter
        // fragment, so the group has to exist before that.
        app.ensureEngineGroup()
        super.onCreate(savedInstanceState)
        if (intent.action == ACTION_ASSIST) {
            AssistHandoff.sheet = sheetListener
            showOverLockScreen()
        }
    }

    /**
     * The assistant can be invoked on the lock screen (long-press power).
     * The sheet then shows over it only long enough for the user to unlock:
     * the system asks for the PIN, pattern or fingerprint, and the sheet
     * closes if they cancel. Once unlocked it no longer shows over the lock
     * screen, so locking the phone hides it again.
     */
    private fun showOverLockScreen() {
        if (getSystemService(KeyguardManager::class.java).isKeyguardLocked) setShowWhenLocked(true)
    }

    /**
     * Unlocking is asked for once the sheet is on screen: asked any earlier,
     * the sheet covering the lock screen as it opens hides the PIN prompt,
     * which the system reports as cancelled.
     */
    override fun onEnterAnimationComplete() {
        super.onEnterAnimationComplete()
        val keyguard = getSystemService(KeyguardManager::class.java)
        if (intent.action != ACTION_ASSIST || !keyguard.isKeyguardLocked) return
        keyguard.requestDismissKeyguard(
            this,
            object : KeyguardManager.KeyguardDismissCallback() {
                override fun onDismissSucceeded() = setShowWhenLocked(false)

                override fun onDismissCancelled() = finish()

                override fun onDismissError() = finish()
            },
        )
    }

    override fun getCachedEngineGroupId(): String = AithraApplication.ENGINE_GROUP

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
            // A sheet opened since then has its own listener.
            if (AssistHandoff.sheet === sheetListener) AssistHandoff.sheet = null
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
