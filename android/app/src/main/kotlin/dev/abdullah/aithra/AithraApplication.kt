package dev.abdullah.aithra

import android.app.Activity
import android.app.ActivityManager
import android.app.Application
import android.content.ComponentCallbacks2
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import dev.abdullah.aithra.engine.Embedder
import dev.abdullah.aithra.engine.EngineCache
import dev.abdullah.aithra.engine.EngineHost
import io.flutter.embedding.engine.FlutterEngineGroup
import io.flutter.embedding.engine.FlutterEngineGroupCache
import java.io.File
import java.util.concurrent.Executors

/**
 * Owns everything that must exist once per process: the loaded model, the
 * chat database and the embedder. Android can destroy and recreate the
 * activity (opening the app from recents after it was finished) while the
 * process lives on; activity-owned copies would load a second model.
 */
class AithraApplication : Application() {
    val io = Executors.newSingleThreadExecutor { r -> Thread(r, "aithra-io") }
    val dbExec = Executors.newSingleThreadExecutor { r -> Thread(r, "aithra-db") }

    // Embedding runs off the db thread so chat-list and message reads never
    // wait behind it; SQLite (WAL) handles the two threads.
    val embedExec = Executors.newSingleThreadExecutor { r -> Thread(r, "aithra-embed") }

    // Library scanning and extraction can take minutes on a large folder;
    // they get their own thread so picking a file or a photo never waits.
    val libraryExec = Executors.newSingleThreadExecutor { r -> Thread(r, "aithra-library") }

    lateinit var engineHost: EngineHost
        private set
    lateinit var db: ChatDb
        private set
    lateinit var embedder: Embedder
        private set

    private val main = Handler(Looper.getMainLooper())

    /** The work the user waits for, and whether they are with Aithra. Main thread. */
    val replies = Replies(object : Replies.Host {
        override fun startService(replying: Boolean) = InferenceService.start(this@AithraApplication, replying)
        override fun stopService() = InferenceService.stop(this@AithraApplication)
        override fun postReady(note: Replies.ReadyNote) = ReplyNotifications.post(this@AithraApplication, note)
        override fun presenceChanged(present: Boolean) =
            Events.send(mapOf("type" to "visibility", "visible" to present))
        override fun replyingChanged(replying: Boolean) =
            Events.send(mapOf("type" to "replying", "replying" to replying))
        override fun freeModels() {
            Log.i(MEMORY_TAG, "models freed: nobody is with Aithra")
            engineHost.releaseWhenIdle()
            embedder.releaseNow()
        }
    })

    /** Aithra activities between onStart and onStop. */
    private var started = 0

    /**
     * Aithra is on screen while any of its activities is started. The last
     * one stopping is still within Android's grace period for starting a
     * foreground service, which is why the service starts there and not
     * later.
     */
    private val visibility = object : ActivityLifecycleCallbacks {
        override fun onActivityStarted(activity: Activity) {
            if (started++ == 0) replies.shown()
            // The screen a finished reply belongs to is showing it now.
            when (activity) {
                is MainActivity -> ReplyNotifications.clearChats(activity)
                is AskActivity -> ReplyNotifications.clearAsk(activity, activity.taskId)
            }
        }

        override fun onActivityStopped(activity: Activity) {
            // A configuration change stops one instance and starts the next.
            if (--started > 0 || activity.isChangingConfigurations) return
            // A picker opens in the task of the activity that asked for it,
            // so that task stays visible until the user leaves the picker.
            pickerTask = activity.taskId
            replies.hidden(forPicker = (activity as? MainActivity)?.picking == true && taskVisible(activity.taskId))
            if (replies.behindPicker) main.postDelayed(watchPicker, WATCH_MS)
        }

        override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) = Unit
        override fun onActivityResumed(activity: Activity) = Unit
        override fun onActivityPaused(activity: Activity) = Unit
        override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) = Unit
        override fun onActivityDestroyed(activity: Activity) = Unit
    }

    private var pickerTask = 0

    /**
     * Android tells an app nothing when a picker over it is left for the
     * home screen, but answers at any time whether a task is visible.
     */
    private val watchPicker = object : Runnable {
        override fun run() {
            checkPicker()
            if (replies.behindPicker) main.postDelayed(this, WATCH_MS)
        }
    }

    private fun checkPicker() {
        if (replies.behindPicker && !taskVisible(pickerTask)) {
            main.removeCallbacks(watchPicker)
            replies.leftPicker()
        }
    }

    /**
     * Whether the user sees [task]. Android 12 cannot say, so there a
     * covered Aithra counts as left.
     */
    private fun taskVisible(task: Int): Boolean =
        Build.VERSION.SDK_INT >= 32 &&
            getSystemService(ActivityManager::class.java).appTasks.any { it.taskInfo.taskId == task && it.taskInfo.isVisible }

    /**
     * The app and the Ask sheet run in engines of one group: a second
     * engine starts in a fraction of the time and memory of the first.
     * Created by the first activity before its super.onCreate, because
     * creating it finishes Flutter's initialization on the calling thread.
     */
    fun ensureEngineGroup() {
        val cache = FlutterEngineGroupCache.getInstance()
        if (cache.get(ENGINE_GROUP) == null) cache.put(ENGINE_GROUP, FlutterEngineGroup(this))
    }

    companion object {
        const val ENGINE_GROUP = "aithra"
        private const val WATCH_MS = 1_000L
        private const val MEMORY_TAG = "aithra.memory"
    }

    override fun onCreate() {
        super.onCreate()
        CrashLog.install(this)
        registerActivityLifecycleCallbacks(visibility)
        engineHost = EngineHost(this)
        db = ChatDb(this)
        embedder = Embedder(embedExec)
        io.execute {
            sweepPartialImports()
            // Shared files wait in memory for the app (Inbox); a new process
            // has none waiting, so any copy left is from a process that died.
            Inbox.sharedDir(this).listFiles()!!.forEach { it.delete() }
            EngineCache.migrate(this)
            ChatExport.clear(this)

        }
    }

    /**
     * The models are gone when nobody is with Aithra (see [Replies]), so
     * what is left to give back is one held behind a picker or for a reply
     * being written, and only when the phone is short of memory: Android
     * would end the process next. The chats are stored as they are written.
     */
    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        val memory = ActivityManager.MemoryInfo().also { getSystemService(ActivityManager::class.java).getMemoryInfo(it) }
        Log.i(MEMORY_TAG, "trim level=$level low=${memory.lowMemory} availMb=${memory.availMem / 1_048_576}")
        checkPicker()
        if (level >= ComponentCallbacks2.TRIM_MEMORY_BACKGROUND && memory.lowMemory) {
            engineHost.release()
            embedder.releaseNow()
        }
    }

    /**
     * An import interrupted by the process dying leaves its partial copy;
     * no import can be running yet when the process starts. Unmounted
     * shared storage (null) has nothing to sweep.
     */
    private fun sweepPartialImports() {
        val models = File(getExternalFilesDir(null) ?: return, "models")
        models.walk().filter { it.isFile && it.name.endsWith(Media.PARTIAL_SUFFIX) }.forEach { it.delete() }
    }
}
