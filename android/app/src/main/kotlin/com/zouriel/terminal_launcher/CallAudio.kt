package com.zouriel.terminal_launcher

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import android.util.Log

/**
 * The phone in call mode for a voice conversation (agy's live voice, a speech server): MODE_IN_COMMUNICATION,
 * so the platform's echo canceller keeps the assistant from hearing its own voice, audio focus,
 * and the loudspeaker unless a wired/USB headset is plugged in.
 */
class CallAudio(private val context: Context, private val tag: String) {
    private var savedMode: Int? = null
    private var savedSpeaker: Boolean? = null
    private var focus: AudioFocusRequest? = null
    private val audio get() = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager

    /**
     * The loudspeaker, or a wired/USB headset when one is plugged in. Never a Bluetooth
     * "headset" picked on its own: a watch that takes calls (HUAWEI WATCH GT 4) counts as one,
     * and choosing it left the voice on the earpiece.
     */
    fun route() {
        val am = audio
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val devices = am.availableCommunicationDevices
                val wired = setOf(
                    AudioDeviceInfo.TYPE_WIRED_HEADSET,
                    AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
                    AudioDeviceInfo.TYPE_USB_HEADSET,
                )
                val target = devices.firstOrNull { it.type in wired }
                    ?: devices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
                val ok = target != null && am.setCommunicationDevice(target)
                val now = am.communicationDevice?.type
                Log.i(tag, "route: wanted ${target?.type}, set $ok, now $now")
                if (target != null && now == target.type) return
                if (target?.type != AudioDeviceInfo.TYPE_BUILTIN_SPEAKER) return
            } else {
                @Suppress("DEPRECATION")
                if (am.isWiredHeadsetOn) return
            }
            @Suppress("DEPRECATION")
            am.isSpeakerphoneOn = true
        } catch (e: Exception) {
            Log.w(tag, "route failed", e)
        }
    }

    /** Call mode on (echo cancelling, loudspeaker or headset) or back to how it was. */
    fun set(on: Boolean) {
        val am = audio
        try {
            if (on) {
                savedMode = am.mode
                am.mode = AudioManager.MODE_IN_COMMUNICATION
                @Suppress("DEPRECATION")
                savedSpeaker = am.isSpeakerphoneOn
                route()
                focus = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                            .build(),
                    )
                    .build()
                    .also { am.requestAudioFocus(it) }
            } else {
                focus?.let { am.abandonAudioFocusRequest(it) }
                focus = null
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) am.clearCommunicationDevice()
                @Suppress("DEPRECATION")
                savedSpeaker?.let { am.isSpeakerphoneOn = it }
                savedSpeaker = null
                savedMode?.let { am.mode = it }
                savedMode = null
            }
        } catch (e: Exception) {
            Log.w(tag, "call audio ${if (on) "on" else "off"} failed", e)
        }
    }
}
