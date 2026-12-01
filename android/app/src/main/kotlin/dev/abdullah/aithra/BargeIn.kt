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
        val pipe = ParcelFileDescriptor.createPipe()
        running = true
        rec.startRecording()
        val sink = ParcelFileDescriptor.AutoCloseOutputStream(pipe[1])
        pump = Thread({
            val buf = ByteArray(minBuffer)
            try {
                while (running) {
                    val n = rec.read(buf, 0, buf.size)
                    if (n > 0) sink.write(buf, 0, n)
                }
            } catch (_: java.io.IOException) {
                // The recognizer closed its end.
            } finally {
                sink.close()
            }
        }, "aithra-bargein").apply { isDaemon = true; start() }
        main.post {
            if (!running) return@post
            val r = SpeechRecognizer.createOnDeviceSpeechRecognizer(context)
            recognizer = r
            r.setRecognitionListener(object : RecognitionListener {
                override fun onPartialResults(partialResults: Bundle?) = heard(partialResults)
                override fun onResults(results: Bundle?) = heard(results)
                override fun onReadyForSpeech(params: Bundle?) {}
                override fun onBeginningOfSpeech() {}
                override fun onRmsChanged(rmsdB: Float) {}
                override fun onBufferReceived(buffer: ByteArray?) {}
                override fun onEndOfSpeech() {}
                override fun onError(error: Int) {}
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
        return true
    }

    private fun heard(bundle: Bundle?) {
        val text = bundle?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()
        if (running && !text.isNullOrBlank()) {
            stop()
            Events.send(mapOf("type" to "bargein"))
        }
    }

    fun stop() {
        running = false
        main.post {
            recognizer?.destroy()
            recognizer = null
        }
        pump?.join(200)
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
    }
}
