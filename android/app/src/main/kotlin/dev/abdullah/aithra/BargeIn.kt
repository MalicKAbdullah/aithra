package dev.abdullah.aithra

import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer

/**
 * Listens while a reply is being read aloud, so the user can talk over it.
 *
 * The microphone is read through the platform's acoustic echo canceller
 * (the VOICE_COMMUNICATION source with [AcousticEchoCanceler]) and handed to
 * an on-device [SpeechRecognizer] as its audio source, so what the phone
 * itself is saying is largely removed before the recognizer hears it. The
 * first words the recognizer reports send a `bargein` event. Where the
 * device has no echo canceller or no on-device recognizer, [start] says so
 * and the caller keeps the tap-to-interrupt behaviour.
 */
class BargeIn(private val context: Context) {
    private val main = Handler(Looper.getMainLooper())
    private var recognizer: SpeechRecognizer? = null
    private var record: AudioRecord? = null
    private var echo: AcousticEchoCanceler? = null
    private var pump: Thread? = null

    @Volatile private var running = false

    /** Whether this device can listen over its own speech. */
    fun supported(): Boolean =
        AcousticEchoCanceler.isAvailable() && SpeechRecognizer.isOnDeviceRecognitionAvailable(context)

    @SuppressLint("MissingPermission")
    fun start(language: String?): Boolean {
        if (running) return true
        if (!supported()) return false
        val minBuffer = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        val rec = AudioRecord(
            MediaRecorder.AudioSource.VOICE_COMMUNICATION, RATE, AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT, minBuffer * 2,
        )
        if (rec.state != AudioRecord.STATE_INITIALIZED) {
            rec.release()
            return false
        }
        echo = AcousticEchoCanceler.create(rec.audioSessionId)?.also { it.enabled = true }
        if (echo == null) {
            rec.release()
            return false
        }
        record = rec
        this.language = language
        running = true
        rec.startRecording()
        pump = Thread({ pumpAudio(rec, minBuffer) }, "aithra-bargein").apply { isDaemon = true; start() }
        main.post { listen() }
        return true
    }

    /**
     * Copies the echo-cancelled microphone into the pipe the recognizer
     * reads. The pipe lives as long as the recognizer's turn: a new turn
     * gets a new pipe, and the old one is closed with its recognizer.
     */
    private fun pumpAudio(rec: AudioRecord, bufferSize: Int) {
        val buf = ByteArray(bufferSize)
        while (running) {
            val sink = synchronized(this) { sinkStream } ?: run {
                Thread.sleep(PIPE_WAIT_MS)
                null
            } ?: continue
            val n = rec.read(buf, 0, buf.size)
            // A negative count is an error code (the record was stopped or
            // broke): end the pump instead of spinning on it.
            if (n < 0) break
            if (n > 0) {
                try {
                    sink.write(buf, 0, n)
                } catch (_: java.io.IOException) {
                    // The recognizer closed its end; its next turn opens a new pipe.
                    synchronized(this) { if (sinkStream === sink) sinkStream = null }
                }
            }
        }
    }

    @Volatile private var sinkStream: ParcelFileDescriptor.AutoCloseOutputStream? = null
    private var source: ParcelFileDescriptor? = null
    private var language: String? = null

    /** Starts one recognizer turn on the main thread; a turn that ends without speech starts the next while the reply is still being read. */
    private fun listen() {
        if (!running) return
        closeTurn()
        val pipe = ParcelFileDescriptor.createPipe()
        source = pipe[0]
        synchronized(this) { sinkStream = ParcelFileDescriptor.AutoCloseOutputStream(pipe[1]) }
        val r = SpeechRecognizer.createOnDeviceSpeechRecognizer(context)
        recognizer = r
        r.setRecognitionListener(object : RecognitionListener {
            override fun onPartialResults(partialResults: Bundle?) = heard(partialResults)
            override fun onResults(results: Bundle?) {
                heard(results)
                // Silence or no match: listen again.
                if (running) main.post { listen() }
            }
            override fun onReadyForSpeech(params: Bundle?) {}
            override fun onBeginningOfSpeech() {}
            override fun onRmsChanged(rmsdB: Float) {}
            override fun onBufferReceived(buffer: ByteArray?) {}
            override fun onEndOfSpeech() {}
            override fun onError(error: Int) {
                if (running) main.post { listen() }
            }
            override fun onEvent(eventType: Int, params: Bundle?) {}
        })
        r.startListening(
            Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
                putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
                language?.let { putExtra(RecognizerIntent.EXTRA_LANGUAGE, it) }
                putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE, pipe[0])
                putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_CHANNEL_COUNT, 1)
                putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
                putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_SAMPLING_RATE, RATE)
            },
        )
    }

    /** Ends the current recognizer turn and closes both ends of its pipe. */
    private fun closeTurn() {
        recognizer?.destroy()
        recognizer = null
        synchronized(this) {
            sinkStream?.close()
            sinkStream = null
        }
        source?.close()
        source = null
    }

    private fun heard(bundle: Bundle?) {
        val text = bundle?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()
        if (running && !text.isNullOrBlank()) {
            stop()
            Events.send(mapOf("type" to "bargein"))
        }
    }

    /** Stops listening. Any thread; nothing here waits for another thread. */
    fun stop() {
        running = false
        main.post { closeTurn() }
        // The pump sees `running` false (or a failed read) and ends by itself.
        pump = null
        record?.run {
            runCatching { stop() }
            release()
        }
        record = null
        echo?.release()
        echo = null
    }

    private companion object {
        const val RATE = 16000
        const val PIPE_WAIT_MS = 20L
    }
}
