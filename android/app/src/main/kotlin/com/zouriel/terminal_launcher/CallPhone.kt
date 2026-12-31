package com.zouriel.terminal_launcher

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.KeyguardManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.Ringtone
import android.media.RingtoneManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.VibrationEffect
import android.os.Vibrator
import android.util.Log
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.Chronometer
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.core.app.NotificationCompat
import androidx.core.app.Person

/** The phone's side of an agent's call: ringing, notifications, the call screen. Everything on the main thread. */
class CallPhone private constructor(private val context: Context) : CallHost {
    private val main = Handler(Looper.getMainLooper())
    private var ringtone: Ringtone? = null
    private var vibrating = false
    private val vibrator get() = context.getSystemService(Vibrator::class.java)
    private val manager get() = context.getSystemService(NotificationManager::class.java)
    private val audio get() = context.getSystemService(AudioManager::class.java)
    private val wake = context.getSystemService(PowerManager::class.java)
        ?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "${context.packageName}:call")?.apply { setReferenceCounted(false) }

    // The screen goes off at the ear, so a cheek presses nothing.
    private val ear = context.getSystemService(PowerManager::class.java)
        ?.takeIf { it.isWakeLockLevelSupported(PowerManager.PROXIMITY_SCREEN_OFF_WAKE_LOCK) }
        ?.newWakeLock(PowerManager.PROXIMITY_SCREEN_OFF_WAKE_LOCK, "${context.packageName}:ear")?.apply { setReferenceCounted(false) }
    private var phoneVoice: CallAudio? = null

    init { CallRoute.onChange = { main.post(::atEar) } }

    private fun atEar() {
        try {
            if (CallRoute.atEar) ear?.acquire(4 * 60 * 60_000L)
            else if (ear?.isHeld == true) ear.release(PowerManager.RELEASE_FLAG_WAIT_FOR_NO_PROXIMITY)
        } catch (e: Exception) {
            Log.w(TAG, "proximity: ${e.javaClass.simpleName}")
        }
        screen?.render()
    }

    /** The phone's own voice has the call, not the voice server: call mode comes from here. */
    fun ownVoice() {
        main.post {
            if (!CallRoute.inCall || phoneVoice != null) return@post
            phoneVoice = CallAudio(context, TAG).also { it.set(true) }
        }
    }

    override fun onThePhone(): Boolean = when (audio?.mode) {
        AudioManager.MODE_IN_CALL, AudioManager.MODE_RINGTONE -> true
        // Voice mode uses it too; that ends when the call is picked up.
        AudioManager.MODE_IN_COMMUNICATION -> !VoiceTrigger.active
        else -> false
    }

    override fun dart(event: String, text: String) { main.post { toDart?.invoke(event, text) } }

    override fun ringFor(id: Int, ms: Long) { main.postDelayed({ call(context).ringingOver(id) }, ms) }

    override fun changed() { main.post { screen?.render() } }

    override fun ring(from: String) {
        main.post {
            try { wake?.acquire(130_000) } catch (_: Exception) { }
            startRinging()
            val shown = notifyIncoming(from)
            // In use, a call slides in on top as any other does; else it takes the screen.
            val busy = context.getSystemService(PowerManager::class.java)?.isInteractive == true &&
                context.getSystemService(KeyguardManager::class.java)?.isKeyguardLocked != true
            if (!shown || !busy || VoicePill.launcherInFront()) open()
        }
    }

    override fun talk(from: String) {
        main.post {
            stopRinging()
            CallRoute.begin()
            manager?.cancel(RINGING_ID)
            CallService.start(context)
        }
    }

    override fun over(from: String, opening: String, missed: Boolean) {
        main.post {
            stopRinging()
            manager?.cancel(RINGING_ID)
            CallService.stop(context)
            phoneVoice?.set(false)
            phoneVoice = null
            CallRoute.end()
            try { wake?.release() } catch (_: Exception) { }
            if (missed) notifyMissed(from, opening)
        }
    }

    private fun open() {
        try {
            context.startActivity(CallActivity.intent(context))
        } catch (e: Exception) {
            Log.w(TAG, "call screen not opened: ${e.javaClass.simpleName}")
        }
    }

    // ------------------------------------------------------------ ringing

    private fun startRinging() {
        stopRinging()
        // The user's own choice: silent, vibrate only and do not disturb hold for this call as well.
        val filter = manager?.currentInterruptionFilter ?: NotificationManager.INTERRUPTION_FILTER_ALL
        val (sound, vibration) = CallRules.ringing(
            audio?.ringerMode ?: AudioManager.RINGER_MODE_NORMAL,
            filter != NotificationManager.INTERRUPTION_FILTER_ALL && filter != NotificationManager.INTERRUPTION_FILTER_UNKNOWN,
        )
        val attributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build()
        if (sound) {
            try {
                val uri = RingtoneManager.getActualDefaultRingtoneUri(context, RingtoneManager.TYPE_RINGTONE)
                    ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
                ringtone = RingtoneManager.getRingtone(context, uri)?.apply {
                    audioAttributes = attributes
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) isLooping = true
                    play()
                }
            } catch (e: Exception) {
                Log.w(TAG, "no ringtone: ${e.javaClass.simpleName}")
            }
        }
        if (vibration) {
            try {
                vibrator?.vibrate(VibrationEffect.createWaveform(longArrayOf(0, 1000, 1000), 0), attributes)
                vibrating = true
            } catch (_: Exception) { }
        }
    }

    /** Also from a volume key: quiet, but it still waits to be picked up. */
    fun stopRinging() {
        try { ringtone?.stop() } catch (_: Exception) { }
        ringtone = null
        if (vibrating) vibrator?.cancel()
        vibrating = false
    }

    // ------------------------------------------------------------ notifications

    private fun person(from: String) = Person.Builder().setName(from).setImportant(true).build()

    private fun notifyIncoming(from: String): Boolean {
        val m = manager ?: return false
        if (!m.areNotificationsEnabled()) return false
        m.createNotificationChannel(
            NotificationChannel(INCOMING, "Calls from agents", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "Rings when one of your agents calls you"
                setSound(null, null) // the launcher rings itself, over and over
                enableVibration(false)
                lockscreenVisibility = android.app.Notification.VISIBILITY_PUBLIC
            },
        )
        val screen = CallActivity.pending(context, null)
        val n = NotificationCompat.Builder(context, INCOMING)
            .setSmallIcon(R.drawable.ic_stat_terminal)
            .setContentTitle(from).setContentText("Agent calling")
            .setStyle(NotificationCompat.CallStyle.forIncomingCall(person(from), hangUp(context), CallActivity.pending(context, CallActivity.ANSWER)))
            .setCategory(NotificationCompat.CATEGORY_CALL).setPriority(NotificationCompat.PRIORITY_MAX)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setContentIntent(screen).setFullScreenIntent(screen, true)
            .setOngoing(true).setAutoCancel(false).build()
        return try { m.notify(RINGING_ID, n); true } catch (e: Exception) {
            Log.w(TAG, "call not notified: ${e.javaClass.simpleName}")
            false
        }
    }

    private fun notifyMissed(from: String, opening: String) {
        val m = manager ?: return
        m.createNotificationChannel(NotificationChannel(MISSED, "Missed calls from agents", NotificationManager.IMPORTANCE_DEFAULT))
        val open = PendingIntent.getActivity(
            context, 7792, Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK), PendingIntent.FLAG_IMMUTABLE,
        )
        val n = NotificationCompat.Builder(context, MISSED)
            .setSmallIcon(R.drawable.ic_stat_terminal)
            .setContentTitle("Missed call: $from").setContentText(opening)
            .setStyle(NotificationCompat.BigTextStyle().bigText(opening))
            .setCategory(NotificationCompat.CATEGORY_MISSED_CALL)
            .setContentIntent(open).setAutoCancel(true).build()
        try { m.notify(MISSED_ID, n) } catch (_: Exception) { }
    }

    companion object {
        private const val TAG = "AgentCall"
        const val INCOMING = "agent_calls"
        const val ONGOING = "agent_call_ongoing"
        private const val MISSED = "agent_calls_missed"
        private const val RINGING_ID = 7791
        private const val MISSED_ID = 7792
        const val ONGOING_ID = 7793

        /** Set by [PlatformBridge]: hands an event to Dart. Main thread. */
        @Volatile var toDart: ((event: String, text: String) -> Unit)? = null

        /** The call screen while it is there. Main thread. */
        @SuppressLint("StaticFieldLeak") // cleared in its onDestroy
        var screen: CallActivity? = null

        @SuppressLint("StaticFieldLeak") // the application context
        private var phone: CallPhone? = null
        @Volatile private var call: AgentCall? = null

        /** The app's one call. */
        fun call(context: Context): AgentCall = call ?: synchronized(this) {
            call ?: CallPhone(context.applicationContext).let { p -> phone = p; AgentCall(p).also { call = it } }
        }

        fun ownVoice() { phone?.ownVoice() }

        fun quiet() { phone?.stopRinging() }

        fun hangUp(context: Context): PendingIntent =
            PendingIntent.getBroadcast(context, 7791, Intent(context, CallReceiver::class.java), PendingIntent.FLAG_IMMUTABLE)
    }
}

object CallRules {
    /** Whether to ring and to vibrate: as the phone's ringer is set, and neither while do not disturb is on. */
    fun ringing(ringerMode: Int, doNotDisturb: Boolean): Pair<Boolean, Boolean> = when {
        doNotDisturb -> false to false
        ringerMode == AudioManager.RINGER_MODE_NORMAL -> true to true
        ringerMode == AudioManager.RINGER_MODE_VIBRATE -> false to true
        else -> false to false
    }
}

/** Decline, or hang up, from the notification. */
class CallReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) = CallPhone.call(context).hangUp()
}

/** Keeps the mic, and a notification to come back or hang up, while in a call with an agent. */
class CallService : Service() {
    companion object {
        fun start(context: Context) {
            if (context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) return
            try {
                context.startForegroundService(Intent(context, CallService::class.java))
            } catch (e: Exception) {
                Log.w("AgentCall", "call service not started: ${e.javaClass.simpleName}")
            }
        }

        fun stop(context: Context) { context.stopService(Intent(context, CallService::class.java)) }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val call = CallPhone.call(this)
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CallPhone.ONGOING, "In a call with an agent", NotificationManager.IMPORTANCE_LOW),
        )
        val n = NotificationCompat.Builder(this, CallPhone.ONGOING)
            .setSmallIcon(R.drawable.ic_stat_terminal)
            .setContentTitle(call.from).setContentText("In a call")
            .setStyle(NotificationCompat.CallStyle.forOngoingCall(Person.Builder().setName(call.from.ifEmpty { "Agent" }).build(), CallPhone.hangUp(this)))
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setContentIntent(CallActivity.pending(this, null))
            .setUsesChronometer(true).setWhen(System.currentTimeMillis()).setOngoing(true).build()
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) startForeground(CallPhone.ONGOING_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
            else startForeground(CallPhone.ONGOING_ID, n)
        } catch (e: Exception) {
            Log.w("AgentCall", "foreground not allowed: ${e.javaClass.simpleName}")
            stopSelf()
        }
        // It ended while this was starting.
        if (call.state != AgentCall.State.TALKING) stopSelf()
        return START_NOT_STICKY
    }
}

/** The call: who is calling with answer and decline, then what is said, mute and hang up. Over the lock screen. */
class CallActivity : Activity() {
    private lateinit var colours: AskColors
    private lateinit var code: FontFace
    private lateinit var body: FontFace
    private lateinit var status: TextView
    private lateinit var time: Chronometer
    private lateinit var lines: LinearLayout
    private lateinit var scroll: ScrollView
    private lateinit var buttons: LinearLayout
    private var shown: AgentCall.State? = null
    private var shownLines = 0
    private var shownMuted = false
    private var shownSpeaker = false
    private val call get() = CallPhone.call(this)
    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        }
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        colours = AskColors(LauncherPrefs.overlayAccent(this), LauncherPrefs.overlayTheme(this))
        code = LauncherFonts.code(this)
        body = LauncherFonts.body(this)
        build()
        CallPhone.screen = this
        render()
        act(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        render()
        act(intent)
    }

    override fun onDestroy() {
        if (CallPhone.screen === this) CallPhone.screen = null
        super.onDestroy()
    }

    private fun act(intent: Intent?) {
        if (intent?.action == ANSWER) answer()
    }

    /** Answers here, with this screen in front: only then may the mic's service start. */
    private fun answer() {
        if (call.state != AgentCall.State.RINGING) return
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), 1)
        } else {
            call.answer()
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) call.answer()
        else status.text = "a call needs the microphone"
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        if (call.state == AgentCall.State.RINGING && (keyCode == KeyEvent.KEYCODE_VOLUME_DOWN || keyCode == KeyEvent.KEYCODE_VOLUME_UP)) {
            CallPhone.quiet()
            return true
        }
        return super.onKeyDown(keyCode, event)
    }

    private fun text(size: Float, colour: Int, font: FontFace, bold: Boolean = false) = TextView(this).apply {
        textSize = size
        setTextColor(colour)
        typeface = font.of(bold)
    }

    private fun build() {
        window.statusBarColor = colours.surface
        window.navigationBarColor = colours.surface
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(colours.surface)
            setPadding(dp(24), dp(72), dp(24), dp(40))
            gravity = Gravity.CENTER_HORIZONTAL
            fitsSystemWindows = false
        }
        root.addView(ImageView(this).apply {
            setImageResource(R.drawable.ic_stat_terminal)
            setColorFilter(colours.accentTone)
            setPadding(dp(20), dp(20), dp(20), dp(20))
            background = round(colours.raised)
        }, LinearLayout.LayoutParams(dp(84), dp(84)))
        root.addView(text(24f, colours.text, code, bold = true).apply {
            text = call.from
            gravity = Gravity.CENTER
            maxLines = 2
        }, column(dp(18)))
        status = text(14f, colours.muted, body).apply { gravity = Gravity.CENTER }
        root.addView(status, column(dp(6)))
        time = Chronometer(this).apply {
            textSize = 14f
            setTextColor(colours.muted)
            typeface = code.regular
            gravity = Gravity.CENTER
            visibility = View.GONE
        }
        root.addView(time, column(dp(2)))
        lines = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        scroll = ScrollView(this).apply { addView(lines); isVerticalScrollBarEnabled = false }
        root.addView(scroll, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f).apply { topMargin = dp(20); bottomMargin = dp(20) })
        buttons = LinearLayout(this).apply { gravity = Gravity.CENTER }
        root.addView(buttons, column(0))
        setContentView(root)
    }

    private fun column(top: Int) = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { topMargin = top }

    private fun round(colour: Int) = android.graphics.drawable.GradientDrawable().apply {
        shape = android.graphics.drawable.GradientDrawable.OVAL
        setColor(colour)
    }

    private fun button(icon: Int, label: String, fill: Int, tint: Int, turned: Boolean = false, onTap: () -> Unit) {
        val column = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER }
        val face = FrameLayout(this).apply {
            background = round(fill)
            contentDescription = label
            isClickable = true
            isFocusable = true
            setOnClickListener { onTap() }
            addView(ImageView(context).apply {
                setImageResource(icon)
                setColorFilter(tint)
                if (turned) rotation = 135f
            }, FrameLayout.LayoutParams(dp(30), dp(30), Gravity.CENTER))
        }
        column.addView(face, LinearLayout.LayoutParams(dp(72), dp(72)))
        column.addView(text(12f, colours.muted, body).apply { text = label; gravity = Gravity.CENTER; importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO }, column(dp(8)))
        buttons.addView(column, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
    }

    /** Shows the call as it is now; closes shortly after it is over. */
    fun render() {
        if (!::status.isInitialized) return
        val c = call
        val state = c.state
        if (state != shown || c.muted != shownMuted || CallRoute.speaker != shownSpeaker) {
            shownMuted = c.muted
            shownSpeaker = CallRoute.speaker
            buttons.removeAllViews()
            when (state) {
                AgentCall.State.RINGING -> {
                    button(R.drawable.ic_call, "Decline", RED, WHITE, turned = true) { call.hangUp() }
                    button(R.drawable.ic_call, "Answer", GREEN, WHITE) { answer() }
                }
                AgentCall.State.TALKING -> {
                    button(if (c.muted) R.drawable.ic_mic_off else R.drawable.ic_mic, if (c.muted) "Unmute" else "Mute",
                        if (c.muted) colours.text else colours.raised, if (c.muted) colours.surface else colours.text) { call.mute(!call.muted) }
                    val loud = CallRoute.speaker
                    button(R.drawable.ic_speaker, if (loud) "Speaker off" else "Speaker",
                        if (loud) colours.text else colours.raised, if (loud) colours.surface else colours.text) {
                        CallRoute.speaker(!loud)
                        render()
                    }
                    button(R.drawable.ic_call, "Hang up", RED, WHITE, turned = true) { call.hangUp() }
                }
                AgentCall.State.NONE -> Unit
            }
        }
        if (state == AgentCall.State.TALKING && shown != state) {
            volumeControlStream = AudioManager.STREAM_VOICE_CALL
            time.base = android.os.SystemClock.elapsedRealtime()
            time.visibility = View.VISIBLE
            time.start()
        }
        status.text = when (state) {
            AgentCall.State.RINGING -> "agent calling"
            AgentCall.State.TALKING -> if (!c.up) "connecting" else if (c.muted) "muted" else if (c.agentsTurn) "thinking" else if (c.note.isNotEmpty()) "in a call, phone voice" else "in a call"
            AgentCall.State.NONE -> "call ended"
        }
        val all = c.lines.toList()
        if (all.size < shownLines) { lines.removeAllViews(); shownLines = 0 }
        for (l in all.drop(shownLines)) {
            lines.addView(text(16f, if (l.mine) colours.accentTone else colours.text, body).apply {
                text = l.text
                gravity = if (l.mine) Gravity.END else Gravity.START
                setPadding(if (l.mine) dp(40) else 0, dp(6), if (l.mine) 0 else dp(40), dp(6))
            })
        }
        if (all.size != shownLines) scroll.post { scroll.fullScroll(View.FOCUS_DOWN) }
        shownLines = all.size
        if (state == AgentCall.State.NONE) {
            time.stop()
            window.decorView.postDelayed({ if (call.state == AgentCall.State.NONE) finishAndRemoveTask() }, 900)
        }
        shown = state
    }

    companion object {
        const val ANSWER = "com.zouriel.terminal_launcher.ANSWER_CALL"
        private const val RED = 0xffd64545.toInt()
        private const val GREEN = 0xff2f9e5b.toInt()
        private const val WHITE = 0xffffffff.toInt()

        fun intent(context: Context, action: String? = null): Intent = Intent(context, CallActivity::class.java)
            .setAction(action).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)

        fun pending(context: Context, action: String?): PendingIntent = PendingIntent.getActivity(
            context, if (action == null) 7793 else 7794, intent(context, action), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
    }
}
