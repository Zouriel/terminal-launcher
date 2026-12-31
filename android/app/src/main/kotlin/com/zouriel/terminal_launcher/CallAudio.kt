package com.zouriel.terminal_launcher

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import android.util.Log

/**
 * Where a call with an agent (`phone talk`) sounds: at the ear like any phone call, or on the
 * loudspeaker when the user asks for it on the call screen. Voice mode isn't a call: loudspeaker.
 */
object CallRoute {
    @Volatile var inCall = false; private set
    @Volatile var speaker = false; private set

    /** The voice comes from the earpiece now: the screen goes off at the ear. */
    @Volatile var atEar = false
        set(value) { if (field != value) { field = value; onChange?.invoke() } }
    @Volatile var onChange: (() -> Unit)? = null

    /** The call audio that is on now. */
    @Volatile var current: CallAudio? = null

    fun begin() { speaker = false; inCall = true; current?.route() }

    fun end() { inCall = false; speaker = false; atEar = false }

    fun speaker(on: Boolean) { speaker = on; current?.route() }

    /** Without a headset: the earpiece in a call, else (or without one, a tablet) the loudspeaker. */
    fun builtIn(inCall: Boolean, speaker: Boolean, available: Collection<Int>): Int =
        if (inCall && !speaker && AudioDeviceInfo.TYPE_BUILTIN_EARPIECE in available) AudioDeviceInfo.TYPE_BUILTIN_EARPIECE
        else AudioDeviceInfo.TYPE_BUILTIN_SPEAKER
}

/**
 * The phone in call mode for a voice conversation (agy's live voice, a speech server): MODE_IN_COMMUNICATION,
 * so the platform's echo canceller keeps the assistant from hearing its own voice, audio focus,
 * and a headset when one is in use (wired, USB, or Bluetooth earbuds), else the loudspeaker (in a
 * call with an agent the earpiece, see [CallRoute]).
 * Follows headsets connecting and disconnecting while it is on.
 */
class CallAudio(private val context: Context, private val tag: String) {
    private var savedMode: Int? = null
    private var savedSpeaker: Boolean? = null
    private var focus: AudioFocusRequest? = null
    private var devicesCallback: android.media.AudioDeviceCallback? = null
    private val handler = android.os.Handler(android.os.Looper.getMainLooper())
    private val audio get() = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager

    /**
     * A wired/USB headset when one is plugged in, else Bluetooth earbuds or headphones that are
     * playing the phone's media, else the phone itself ([CallRoute.builtIn]). A Bluetooth device that only takes calls
     * is never picked: a watch that takes calls (HUAWEI WATCH GT 4) counts as a headset, and
     * choosing it left the voice on the earpiece. Earbuds are told apart by also being a media
     * output (A2DP or LE audio) at the same address, preferring the one media plays on now.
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
                val builtIn = CallRoute.builtIn(CallRoute.inCall, CallRoute.speaker, devices.map { it.type })
                // The loudspeaker button goes over a headset too.
                val headset = if (CallRoute.inCall && CallRoute.speaker) null
                    else devices.firstOrNull { it.type in wired } ?: bluetoothEarbuds(am, devices)
                val target = headset ?: devices.firstOrNull { it.type == builtIn }
                val ok = target != null && am.setCommunicationDevice(target)
                val now = am.communicationDevice?.type
                Log.i(tag, "route: wanted ${target?.type}, set $ok, now $now")
                CallRoute.atEar = CallRoute.inCall && target?.type == AudioDeviceInfo.TYPE_BUILTIN_EARPIECE
                if (target != null && now == target.type) return
                if (target?.type != AudioDeviceInfo.TYPE_BUILTIN_SPEAKER) return
            } else {
                @Suppress("DEPRECATION")
                if (am.isWiredHeadsetOn && !CallRoute.speaker) return
                if (CallRoute.inCall && !CallRoute.speaker) {
                    @Suppress("DEPRECATION")
                    am.isSpeakerphoneOn = false
                    CallRoute.atEar = true
                    return
                }
                CallRoute.atEar = false
            }
            @Suppress("DEPRECATION")
            am.isSpeakerphoneOn = true
        } catch (e: Exception) {
            Log.w(tag, "route failed", e)
        }
    }

    private fun bluetoothEarbuds(am: AudioManager, devices: List<AudioDeviceInfo>): AudioDeviceInfo? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return null
        val call = setOf(AudioDeviceInfo.TYPE_BLUETOOTH_SCO, AudioDeviceInfo.TYPE_BLE_HEADSET)
        val media = setOf(
            AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
            AudioDeviceInfo.TYPE_BLE_HEADSET,
            AudioDeviceInfo.TYPE_BLE_SPEAKER,
        )
        val candidates = devices.filter { it.type in call && it.address.isNotEmpty() }
        if (candidates.isEmpty()) return null
        // Where media plays right now (what the user is listening on).
        val playing = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            runCatching {
                am.getAudioDevicesForAttributes(
                    AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).build(),
                ).filter { it.type in media }.map { it.address }.toSet()
            }.getOrDefault(emptySet())
        } else {
            emptySet()
        }
        candidates.firstOrNull { it.address in playing }?.let { return it }
        val sinks = am.getDevices(AudioManager.GET_DEVICES_OUTPUTS).filter { it.type in media }.map { it.address }.toSet()
        return candidates.firstOrNull { it.address in sinks }
    }

    /** Devices come and go in bursts (a Bluetooth link brings several): route once it settles. */
    private fun reroute() {
        handler.removeCallbacksAndMessages(null)
        handler.postDelayed({ if (savedMode != null) route() }, 400)
    }

    /** Call mode on (echo cancelling, loudspeaker or headset) or back to how it was. */
    fun set(on: Boolean) {
        val am = audio
        try {
            if (on) {
                // Taking over from another (the server's voice failed in a call): back to how it was before both.
                val before = CallRoute.current?.takeIf { it !== this }
                savedMode = before?.savedMode ?: am.mode
                CallRoute.current = this
                am.mode = AudioManager.MODE_IN_COMMUNICATION
                @Suppress("DEPRECATION")
                savedSpeaker = before?.savedSpeaker ?: am.isSpeakerphoneOn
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
                // Earbuds put in or taken out, a cable plugged: follow it.
                devicesCallback = object : android.media.AudioDeviceCallback() {
                    override fun onAudioDevicesAdded(added: Array<out AudioDeviceInfo>) = reroute()
                    override fun onAudioDevicesRemoved(removed: Array<out AudioDeviceInfo>) = reroute()
                }.also { am.registerAudioDeviceCallback(it, handler) }
            } else {
                devicesCallback?.let { am.unregisterAudioDeviceCallback(it) }
                devicesCallback = null
                handler.removeCallbacksAndMessages(null)
                focus?.let { am.abandonAudioFocusRequest(it) }
                focus = null
                if (CallRoute.current !== this) {
                    // Another has the call: leave the phone as that one needs it.
                    savedSpeaker = null
                    savedMode = null
                    return
                }
                CallRoute.current = null
                CallRoute.atEar = false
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
