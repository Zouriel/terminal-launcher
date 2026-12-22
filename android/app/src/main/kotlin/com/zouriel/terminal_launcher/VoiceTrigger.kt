package com.zouriel.terminal_launcher

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import android.util.Log
import android.view.KeyEvent

/**
 * A voice button outside the app turns the launcher's voice mode on and off: a headset's voice
 * command (Android sends VOICE_COMMAND, or the digital assistant is started), the side button's
 * long press set to the digital assistant (ASSIST, or the voice interaction session when the
 * launcher holds the assistant role), and, while voice is on, a headset's media button (long
 * press) through a media session. Off until the user turns it on: the components stay disabled,
 * so the launcher isn't offered as an assistant at all.
 *
 * Every path ends in [VoiceTriggerActivity] (shown over the lock screen, so the app is in front
 * for a moment: the foreground service that keeps the mic can start), which hands the press to
 * Dart as the platform event `voiceTrigger`. Dart decides on or off.
 */
object VoiceTrigger {
    private const val TAG = "VoiceTrigger"
    const val EXTRA_SOURCE = "voice_trigger_source"

    /** Voice mode is on (told by Dart). */
    @Volatile
    var active = false

    /** The bridge's way to tell Dart; null while no engine listens. */
    @Volatile
    var listener: (() -> Unit)? = null

    /** A press that came while nothing listened: delivered once Dart listens. */
    @Volatile
    var pending = false

    /** What makes the launcher a voice button target; all disabled in the manifest. */
    val components: List<Class<*>> = listOf(
        VoiceTriggerActivity::class.java,
        AssistantService::class.java,
        AssistantSessionService::class.java,
        AssistantRecognitionService::class.java,
    )

    fun setEnabled(context: Context, on: Boolean) {
        val pm = context.packageManager
        for (c in components) {
            try {
                pm.setComponentEnabledSetting(
                    ComponentName(context, c),
                    if (on) PackageManager.COMPONENT_ENABLED_STATE_ENABLED else PackageManager.COMPONENT_ENABLED_STATE_DEFAULT,
                    PackageManager.DONT_KILL_APP,
                )
            } catch (e: Exception) {
                Log.w(TAG, "could not ${if (on) "enable" else "disable"} ${c.simpleName}", e)
            }
        }
    }

    fun enabled(context: Context): Boolean =
        context.packageManager.getComponentEnabledSetting(ComponentName(context, VoiceTriggerActivity::class.java)) ==
            PackageManager.COMPONENT_ENABLED_STATE_ENABLED

    /** The button was pressed. Called with the app in front (from [VoiceTriggerActivity]). */
    fun fire(context: Context, source: String) {
        Log.i(TAG, "voice button ($source): voice is ${if (active) "on, turning it off" else "off, turning it on"}")
        // Turning on: keep the mic with the screen locked, started now while the app is in front.
        if (!active) VoiceService.start(context)
        val l = listener
        if (l != null) {
            l()
            return
        }
        pending = true
        context.startActivity(
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        )
    }

    /** Hands a press to [VoiceTriggerActivity] from a service (assistant session, lock screen, media button). */
    fun launch(context: Context, source: String) {
        try {
            context.startActivity(
                Intent(context, VoiceTriggerActivity::class.java)
                    .putExtra(EXTRA_SOURCE, source)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_ANIMATION),
            )
        } catch (e: Exception) {
            Log.w(TAG, "could not start the voice button screen ($source)", e)
            fire(context, source)
        }
    }
}

/** Which intents and keys are the voice button (pure, for tests). */
object VoiceTriggerRouting {
    const val ACTION_VOICE_ASSIST = "android.intent.action.VOICE_ASSIST"
    val actions = setOf(Intent.ACTION_VOICE_COMMAND, Intent.ACTION_ASSIST, ACTION_VOICE_ASSIST)

    /** [VoiceTriggerActivity] was started for a press (not, say, by a stray launch). */
    fun isTrigger(action: String?, source: String?): Boolean = action in actions || !source.isNullOrEmpty()

    /** Keys the media session takes while voice is on (so music doesn't start). */
    fun isVoiceKey(keyCode: Int): Boolean = keyCode == KeyEvent.KEYCODE_VOICE_ASSIST ||
        keyCode == KeyEvent.KEYCODE_HEADSETHOOK || keyCode == KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE

    /**
     * While voice is on, the press that turns it off: the voice assist key once, or a long press
     * of the headset button (acted on once, when it becomes long). A short press does nothing.
     */
    fun isStopPress(keyCode: Int, action: Int, longPress: Boolean, repeatCount: Int): Boolean {
        if (action != KeyEvent.ACTION_DOWN) return false
        return when (keyCode) {
            KeyEvent.KEYCODE_VOICE_ASSIST -> repeatCount == 0
            KeyEvent.KEYCODE_HEADSETHOOK, KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE -> (longPress && repeatCount <= 1) || repeatCount == 1
            else -> false
        }
    }

    /** Speech recognition to hand on to while the launcher is the assistant: Google's, Samsung's, then any. */
    fun pickRecognizer(packages: List<String>, own: String): String? {
        val others = packages.filter { it != own }
        val preferred = listOf(
            "com.google.android.as",
            "com.google.android.googlequicksearchbox",
            "com.google.android.tts",
            "com.samsung.android.bixby.agent",
        )
        return preferred.firstOrNull { it in others } ?: others.firstOrNull()
    }
}

/**
 * Invisible, shown over the lock screen for a moment: the press goes to Dart with the app in
 * front, then it closes.
 */
class VoiceTriggerActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        }
        val source = intent?.getStringExtra(VoiceTrigger.EXTRA_SOURCE)
        if (VoiceTriggerRouting.isTrigger(intent?.action, source)) {
            VoiceTrigger.fire(applicationContext, source ?: intent?.action?.substringAfterLast('.') ?: "?")
        }
        finish()
        overridePendingTransition(0, 0)
    }
}

/**
 * Keeps the microphone while voice mode is on with the screen locked or the app in the
 * background (Android silences the mic of a background app without one).
 */
class VoiceService : Service() {
    companion object {
        private const val TAG = "VoiceService"
        private const val CHANNEL = "voice"
        private const val ID = 7790

        fun start(context: Context) {
            // Without the mic permission it couldn't be a microphone service at all.
            if (context.checkSelfPermission(android.Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) return
            try {
                context.startForegroundService(Intent(context, VoiceService::class.java))
            } catch (e: Exception) {
                Log.w(TAG, "voice service not started", e)
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, VoiceService::class.java))
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL, "Voice mode", NotificationManager.IMPORTANCE_LOW).apply {
                description = "Shown while voice mode listens, so it keeps the microphone with the screen locked"
            },
        )
        val open = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val n = Notification.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_terminal)
            .setContentTitle("Voice mode is on")
            .setContentText("Listening. Press the voice button again, or tap the stop button, to end it")
            .setContentIntent(open)
            .setOngoing(true)
            .build()
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
            } else {
                startForeground(ID, n)
            }
        } catch (e: Exception) {
            // Not allowed now (no mic permission, or started from the background): voice still
            // works while the app is in front.
            Log.w(TAG, "foreground not allowed", e)
            stopSelf()
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        // Voice over: never leave the pill on screen.
        VoicePill.voiceEnded()
        super.onDestroy()
    }
}

/** While voice is on: a headset's long press (or voice assist key) turns it off. */
class VoiceButtons(private val context: Context) {
    private var session: MediaSession? = null

    fun set(on: Boolean) {
        if (on && session == null) {
            session = MediaSession(context, "TerminalLauncherVoice").apply {
                setCallback(object : MediaSession.Callback() {
                    override fun onMediaButtonEvent(mediaButtonIntent: Intent): Boolean {
                        @Suppress("DEPRECATION")
                        val e = mediaButtonIntent.getParcelableExtra<KeyEvent>(Intent.EXTRA_KEY_EVENT) ?: return false
                        if (!VoiceTriggerRouting.isVoiceKey(e.keyCode)) return false
                        if (VoiceTriggerRouting.isStopPress(e.keyCode, e.action, e.isLongPress, e.repeatCount)) {
                            // Only ever turns voice off (it is on): no screen needed.
                            VoiceTrigger.fire(context, "media button")
                        }
                        return true
                    }
                })
                setPlaybackState(
                    PlaybackState.Builder()
                        .setActions(PlaybackState.ACTION_PLAY_PAUSE)
                        .setState(PlaybackState.STATE_PLAYING, 0, 1f)
                        .build(),
                )
                isActive = true
            }
        } else if (!on) {
            session?.release()
            session = null
        }
    }
}
