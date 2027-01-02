package com.appicator.itp_voice

import android.media.AudioManager
import android.media.ToneGenerator
import android.util.Log

/** Ringing sound for an outgoing call (lib/services/ringback_tone.dart), on the call's own audio route and volume. */
object Ringback {
    private const val VOLUME = 70
    /** Safety net: the network ends an unanswered call long before this. */
    private const val MAX_MS = 180_000
    private var tone: ToneGenerator? = null

    fun set(on: Boolean) {
        stop()
        if (!on) return
        try {
            tone = ToneGenerator(AudioManager.STREAM_VOICE_CALL, VOLUME).also {
                it.startTone(ToneGenerator.TONE_SUP_RINGTONE, MAX_MS)
            }
        } catch (e: RuntimeException) {
            Log.w("Ringback", "tone failed", e) // The call itself goes on.
        }
    }

    fun stop() {
        tone?.apply { stopTone(); release() }
        tone = null
    }
}
