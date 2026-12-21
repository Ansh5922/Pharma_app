package com.chemistvoice.voice_native

import android.content.Context
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.StatFs
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.vosk.LibVosk
import org.vosk.LogLevel
import org.vosk.Model
import org.vosk.Recognizer
import java.util.Locale
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * ChemistVoice native helpers.
 *
 * Vosk ("chemistvoice/vosk"): every Vosk call runs on ONE background thread (never the
 * Android main thread), results are posted back. State is process-wide, so the UI engine and
 * the foreground-service engine share one loaded model; unloadModel() frees native memory.
 *
 * Text-to-speech ("chemistvoice/tts"): Android's own TextToSpeech, using whatever voices are
 * installed on the phone (offline voices for hi-IN / en-IN ship with Google TTS on most phones).
 *
 * Device ("chemistvoice/device"): free storage before downloading a speech model.
 */
class VoiceNativePlugin : FlutterPlugin {
    private var voskChannel: MethodChannel? = null
    private var ttsChannel: MethodChannel? = null
    private var deviceChannel: MethodChannel? = null
    private var tts: Tts? = null

    companion object {
        private val worker: ExecutorService = Executors.newSingleThreadExecutor { r ->
            Thread(r, "vosk-worker").apply { priority = Thread.NORM_PRIORITY - 1 }
        }
        private val main = Handler(Looper.getMainLooper())

        // Touched only on the worker thread.
        private var model: Model? = null
        private var modelPath: String? = null
        private val recognizers = HashMap<Int, Recognizer>()
        private var nextId = 1
        private var logLevelSet = false
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val messenger = binding.binaryMessenger
        voskChannel = MethodChannel(messenger, "chemistvoice/vosk").also {
            it.setMethodCallHandler { call, result -> onVosk(call, result) }
        }
        val t = Tts(binding.applicationContext)
        tts = t
        ttsChannel = MethodChannel(messenger, "chemistvoice/tts").also {
            it.setMethodCallHandler { call, result -> t.onCall(call, result) }
        }
        deviceChannel = MethodChannel(messenger, "chemistvoice/device").also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    // Short confirmation tone (wake phrase heard). ToneGenerator is
                    // part of Android; released after the tone so nothing stays open.
                    "beep" -> try {
                        val tone = android.media.ToneGenerator(android.media.AudioManager.STREAM_NOTIFICATION, 80)
                        tone.startTone(android.media.ToneGenerator.TONE_PROP_BEEP, 150)
                        main.postDelayed({ tone.release() }, 400)
                        result.success(true)
                    } catch (e: Throwable) {
                        result.success(false)
                    }
                    "freeBytes" -> try {
                        val path = call.argument<String>("path") ?: binding.applicationContext.filesDir.path
                        result.success(StatFs(path).availableBytes)
                    } catch (e: Throwable) {
                        result.error("STATFS", e.message, null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        voskChannel?.setMethodCallHandler(null)
        ttsChannel?.setMethodCallHandler(null)
        deviceChannel?.setMethodCallHandler(null)
        voskChannel = null
        ttsChannel = null
        deviceChannel = null
        tts?.shutdown()
        tts = null
        // The Vosk model is shared with the other engine; Dart releases it explicitly.
    }

    // ------------------------------------------------------------------ Vosk

    private fun onVosk(call: MethodCall, result: MethodChannel.Result) {
        worker.execute {
            try {
                val value: Any? = vosk(call)
                main.post { result.success(value) }
            } catch (e: Throwable) {
                main.post { result.error("VOSK_ERROR", e.message ?: e.javaClass.simpleName, null) }
            }
        }
    }

    private fun vosk(call: MethodCall): Any? {
        if (!logLevelSet) {
            LibVosk.setLogLevel(LogLevel.WARNINGS)
            logLevelSet = true
        }
        return when (call.method) {
            "loadModel" -> {
                val path = call.argument<String>("path") ?: throw IllegalArgumentException("path missing")
                if (modelPath != path) {
                    closeAll()
                    model = Model(path)
                    modelPath = path
                }
                true
            }
            "unloadModel" -> {
                closeAll()
                true
            }
            "loadedModel" -> modelPath
            "createRecognizer" -> {
                val m = model ?: throw IllegalStateException("No speech model loaded")
                val rate = (call.argument<Number>("sampleRate") ?: 16000).toFloat()
                val grammar = call.argument<String>("grammar")
                val r = if (grammar == null) Recognizer(m, rate) else Recognizer(m, rate, grammar)
                r.setWords(true)
                val id = nextId++
                recognizers[id] = r
                id
            }
            "accept" -> {
                val r = recognizer(call)
                val bytes = call.argument<ByteArray>("bytes") ?: ByteArray(0)
                val isFinal = r.acceptWaveForm(bytes, bytes.size)
                mapOf("final" to isFinal, "json" to if (isFinal) r.result else r.partialResult)
            }
            "finalResult" -> recognizer(call).finalResult
            "reset" -> {
                recognizer(call).reset()
                true
            }
            "closeRecognizer" -> {
                val id = call.argument<Int>("id")
                recognizers.remove(id)?.close()
                true
            }
            else -> throw UnsupportedOperationException("Unknown method ${call.method}")
        }
    }

    private fun recognizer(call: MethodCall): Recognizer {
        val id = call.argument<Int>("id")
        return recognizers[id] ?: throw IllegalStateException("Recognizer $id is closed")
    }

    private fun closeAll() {
        for (r in recognizers.values) r.close()
        recognizers.clear()
        model?.close()
        model = null
        modelPath = null
    }

    // ------------------------------------------------------------------ TTS

    private class Tts(private val context: Context) {
        private var engine: TextToSpeech? = null
        private var ready = false
        private var failed = false
        private val waiting = ArrayList<() -> Unit>()
        private val pending = HashMap<String, MethodChannel.Result>()
        private var counter = 0

        private fun withEngine(action: () -> Unit) {
            if (ready) return action()
            if (failed) return action()
            waiting.add(action)
            if (engine != null) return
            engine = TextToSpeech(context) { status ->
                main.post {
                    ready = status == TextToSpeech.SUCCESS
                    failed = !ready
                    engine?.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                        override fun onStart(utteranceId: String?) {}
                        override fun onDone(utteranceId: String?) = finish(utteranceId, true)
                        @Deprecated("Deprecated in Java")
                        override fun onError(utteranceId: String?) = finish(utteranceId, false)
                        override fun onError(utteranceId: String?, errorCode: Int) = finish(utteranceId, false)
                    })
                    val queued = ArrayList(waiting)
                    waiting.clear()
                    queued.forEach { it() }
                }
            }
        }

        private fun finish(id: String?, ok: Boolean) {
            main.post { pending.remove(id ?: return@post)?.success(ok) }
        }

        /** Sets the first available locale of [tags]; returns the one used, or null. */
        private fun useLocale(tags: List<String>): String? {
            val e = engine ?: return null
            for (tag in tags) {
                val r = e.setLanguage(Locale.forLanguageTag(tag))
                if (r != TextToSpeech.LANG_MISSING_DATA && r != TextToSpeech.LANG_NOT_SUPPORTED) return tag
            }
            return null
        }

        fun onCall(call: MethodCall, result: MethodChannel.Result) {
            when (call.method) {
                "speak" -> withEngine {
                    val e = engine
                    val tags = call.argument<List<String>>("locales") ?: listOf("en-IN")
                    if (!ready || e == null || useLocale(tags) == null) {
                        result.success(false)
                        return@withEngine
                    }
                    val id = "u${counter++}"
                    pending[id] = result
                    val text = call.argument<String>("text") ?: ""
                    if (e.speak(text, TextToSpeech.QUEUE_FLUSH, Bundle(), id) != TextToSpeech.SUCCESS) {
                        pending.remove(id)
                        result.success(false)
                    }
                }
                "available" -> withEngine {
                    val tags = call.argument<List<String>>("locales") ?: listOf("en-IN")
                    result.success(if (ready) useLocale(tags) else null)
                }
                "stop" -> {
                    engine?.stop()
                    val all = ArrayList(pending.values)
                    pending.clear()
                    all.forEach { it.success(false) }
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        fun shutdown() {
            engine?.stop()
            engine?.shutdown()
            engine = null
            ready = false
            pending.values.forEach { it.success(false) }
            pending.clear()
        }
    }
}
