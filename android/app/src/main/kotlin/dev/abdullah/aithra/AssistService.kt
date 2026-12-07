package dev.abdullah.aithra

import android.app.assist.AssistContent
import android.app.assist.AssistStructure
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.os.Bundle
import android.service.voice.VoiceInteractionService
import android.service.voice.VoiceInteractionSession
import android.service.voice.VoiceInteractionSessionService
import android.speech.RecognitionService
import android.speech.SpeechRecognizer
import java.io.ByteArrayOutputStream

/**
 * What the system gave the assist session about the app below it, handed
 * to the Ask sheet in this process. It lives in memory only: the screen's
 * text and picture are never written anywhere.
 */
object AssistHandoff {
    @Volatile var screenText: String? = null
    @Volatile var screenshot: ByteArray? = null
    @Volatile var session: AithraSession? = null

    fun take(): Map<String, Any?> {
        val out = mapOf("screenText" to screenText, "screenshot" to screenshot)
        screenText = null
        screenshot = null
        return out
    }
}

/**
 * Makes Aithra selectable under Settings → Default apps → Digital
 * assistant app. The system starts a session (see [AithraSession]) when
 * the user long-presses power or swipes from a corner.
 */
class AithraVoiceInteractionService : VoiceInteractionService()

class AithraSessionService : VoiceInteractionSessionService() {
    override fun onNewSession(args: Bundle?): VoiceInteractionSession = AithraSession(this)
}

/**
 * One assist invocation. The system delivers the screen's structure
 * ([onHandleAssist]) and, if the user allows screenshots for assistants,
 * a screenshot ([onHandleScreenshot]) after [onShow]; once everything
 * requested has arrived, the Ask sheet opens over the app, in the
 * assistant task, with that context.
 */
class AithraSession(private val service: Context) : VoiceInteractionSession(service) {
    private var awaitingAssist = false

    /** One entry per visible activity, by [AssistState.getIndex]; null until it arrives. */
    private var assistPieces: Array<String?> = emptyArray()
    private var awaitingScreenshot = false

    override fun onCreate() {
        // The sheet is an activity of ours; the session draws nothing.
        setUiEnabled(false)
    }

    override fun onShow(args: Bundle?, showFlags: Int) {
        AssistHandoff.session = this
        AssistHandoff.take()
        assistPieces = emptyArray()
        awaitingAssist = showFlags and SHOW_WITH_ASSIST != 0
        awaitingScreenshot = showFlags and SHOW_WITH_SCREENSHOT != 0
        openSheetIfReady()
    }

    override fun onHandleAssist(state: AssistState) {
        // The system calls this once per visible activity (split screen,
        // picture-in-picture); the sheet opens when the last has arrived. A
        // count of 0 means no activity shares its content (assist data off
        // in system settings, or a secure window): there is no screen text.
        if (state.count == 0) {
            AssistHandoff.screenText = ""
            awaitingAssist = false
            openSheetIfReady()
            return
        }
        if (assistPieces.size != state.count) assistPieces = arrayOfNulls(state.count)
        assistPieces[state.index] = state.assistStructure?.let(::screenText).orEmpty()
        if (assistPieces.any { it == null }) return
        AssistHandoff.screenText = assistPieces.filter { !it.isNullOrEmpty() }.joinToString("\n")
        awaitingAssist = false
        openSheetIfReady()
    }

    override fun onHandleScreenshot(screenshot: Bitmap?) {
        AssistHandoff.screenshot = screenshot?.let {
            ByteArrayOutputStream().also { out -> it.compress(Bitmap.CompressFormat.JPEG, 90, out) }.toByteArray()
        }
        awaitingScreenshot = false
        openSheetIfReady()
    }

    override fun onHide() {
        if (AssistHandoff.session === this) AssistHandoff.session = null
    }

    private fun openSheetIfReady() {
        if (awaitingAssist || awaitingScreenshot) return
        startAssistantActivity(
            Intent(service, AskActivity::class.java).setAction(AskActivity.ACTION_ASSIST),
        )
    }

    /** The visible text of every window, a line per node. */
    private fun screenText(structure: AssistStructure): String {
        val lines = mutableListOf<String>()
        fun visit(node: AssistStructure.ViewNode) {
            if (node.visibility == android.view.View.VISIBLE && !node.isAssistBlocked) {
                node.text?.toString()?.takeIf { it.isNotBlank() }?.let(lines::add)
                    ?: node.contentDescription?.toString()?.takeIf { it.isNotBlank() }?.let(lines::add)
                for (i in 0 until node.childCount) visit(node.getChildAt(i))
            }
        }
        for (i in 0 until structure.windowNodeCount) visit(structure.getWindowNodeAt(i).rootViewNode)
        return lines.joinToString("\n")
    }
}

/**
 * Android requires a digital assistant to declare a recognition service.
 * Aithra recognizes speech through the platform's own on-device
 * SpeechRecognizer (see SpeechBridge), so this one offers none and says
 * so to anything that asks.
 */
class AithraRecognitionService : RecognitionService() {
    override fun onStartListening(recognizerIntent: Intent, listener: Callback) {
        listener.error(SpeechRecognizer.ERROR_CLIENT)
    }

    override fun onStopListening(listener: Callback) = Unit

    override fun onCancel(listener: Callback) = Unit
}
