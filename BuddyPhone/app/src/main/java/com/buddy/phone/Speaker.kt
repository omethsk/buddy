package com.buddy.phone

import android.content.Context
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.speech.tts.Voice

/** Speaks with the voice you picked in the app (the phone's own voices, free and offline once downloaded). */
class Speaker(ctx: Context, private val ready: (Speaker) -> Unit = {}) {
    private val api = Api(ctx)
    var onDone: (() -> Unit)? = null
    private var ok = false
    private val tts: TextToSpeech = TextToSpeech(ctx.applicationContext) { status ->
        ok = status == TextToSpeech.SUCCESS
        if (ok) { applyVoice(api.voice); ready(this) }
    }

    init {
        tts.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(id: String?) {}
            override fun onDone(id: String?) { onDone?.invoke() }
            @Deprecated("") override fun onError(id: String?) { onDone?.invoke() }
        })
    }

    fun voices(): List<Voice> = runCatching { tts.voices.filter { !it.isNetworkConnectionRequired || true }
        .filter { it.locale.language == java.util.Locale.getDefault().language || it.locale.language == "en" }
        .sortedWith(compareBy({ it.locale.toString() }, { it.name })) }.getOrDefault(emptyList())

    fun applyVoice(name: String) { tts.voices?.firstOrNull { it.name == name }?.let { tts.voice = it } }

    fun say(text: String) { if (ok) tts.speak(text.replace(Regex("[*_#`]"), ""), TextToSpeech.QUEUE_FLUSH, null, "buddy") }
    fun stop() = tts.stop()
    fun shutdown() = tts.shutdown()
}
