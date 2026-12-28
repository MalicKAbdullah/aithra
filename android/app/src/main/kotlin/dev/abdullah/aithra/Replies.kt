package dev.abdullah.aithra

/**
 * Whether Aithra may hold a model, and what the user should see of the work
 * they wait for.
 *
 * The user is *with* Aithra while one of its activities is on screen, or
 * while a picker or the camera it opened for them covers it: they are in
 * the middle of a message. Once they have left, the models are freed at
 * once, unless a reply or another job they started still runs; then they
 * are freed when the last of those ends.
 *
 * While an activity is on screen, Android keeps the process running and
 * nothing is shown. When the last one leaves with such work in progress,
 * the foreground service keeps the process running and says so; it ends
 * when the user comes back or the work does. A reply that ends while the
 * screen it belongs to (the app, or that Ask sheet) is not showing leaves a
 * "Reply ready" notification, which that screen clears when it shows.
 *
 * Main thread only. Ids are scoped per Flutter engine (see NativeChannels),
 * so the app's and the Ask sheet's never collide.
 */
class Replies(private val host: Host) {
    interface Host {
        /** Starts the foreground service; it must still be allowed to. */
        fun startService(replying: Boolean)
        fun stopService()
        fun postReady(note: ReadyNote)

        /** Whether the user is with Aithra changed. */
        fun presenceChanged(present: Boolean)

        /** Whether any engine has a reply in progress changed. */
        fun replyingChanged(replying: Boolean)

        /** Nobody needs the models: free them. */
        fun freeModels()
    }

    /** A finished reply to announce: [chat] opens it, or null for the Ask sheet in task [askTask]. */
    data class ReadyNote(val title: String, val chat: String?, val askTask: Int)

    private val replies = HashSet<Long>()
    private val jobs = HashSet<Long>()

    /** An activity is on screen; none has started yet when the process starts. */
    private var visible = false

    /** A picker or the camera Aithra opened covers it. */
    var behindPicker = false
        private set

    val present get() = visible || behindPicker
    val replying get() = replies.isNotEmpty()

    /** Whether the models may be loaded. */
    val attended get() = present || replying || jobs.isNotEmpty()

    fun begin(id: Long) {
        replies += id
        if (replies.size == 1) host.replyingChanged(true)
        if (!visible) host.startService(true)
    }

    /** Job [id], which the user started and which gives way to replies, runs. */
    fun beginJob(id: Long) {
        jobs += id
    }

    /**
     * Ends reply [id]; [ready] when it delivered something, announced
     * unless the screen it belongs to is showing ([ownerShown]).
     */
    fun end(id: Long, ready: ReadyNote?, ownerShown: Boolean) {
        if (ready != null && !ownerShown) host.postReady(ready)
        remove { it == id }
    }

    fun endJob(id: Long) = remove { it == id }

    /** Ends all work of [scope] without announcing any: its engine is gone. */
    fun endScope(scope: Long) = remove { (it and SCOPE_MASK) == scope }

    private fun remove(which: (Long) -> Boolean) {
        val reply = replies.removeAll(which)
        val job = jobs.removeAll(which)
        if (!reply && !job) return
        if (replies.isEmpty() && jobs.isEmpty()) host.stopService()
        if (reply && replies.isEmpty()) host.replyingChanged(false)
        if (!attended) host.freeModels()
    }

    fun shown() {
        if (visible) return
        val wasPresent = present
        visible = true
        behindPicker = false
        host.stopService()
        if (!wasPresent) host.presenceChanged(true)
    }

    /**
     * The last activity left the screen; [forPicker] when what covers it is
     * a picker or the camera it opened. The service starts now also in that
     * case: Android refuses it later.
     */
    fun hidden(forPicker: Boolean) {
        if (!visible) return
        visible = false
        if (replies.isNotEmpty() || jobs.isNotEmpty()) host.startService(replying)
        behindPicker = forPicker
        if (!forPicker) left()
    }

    /** The user left Aithra from the picker that covered it. */
    fun leftPicker() {
        if (!behindPicker) return
        behindPicker = false
        left()
    }

    private fun left() {
        host.presenceChanged(false)
        if (!attended) host.freeModels()
    }

    companion object {
        const val SCOPE_MASK = -1L shl 32
    }
}
