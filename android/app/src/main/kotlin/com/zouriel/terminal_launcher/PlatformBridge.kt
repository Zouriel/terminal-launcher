package com.zouriel.terminal_launcher

import android.Manifest
import android.animation.ValueAnimator
import android.app.Activity
import android.app.SearchManager
import android.app.WallpaperManager
import android.app.role.RoleManager
import android.content.ActivityNotFoundException
import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.ComponentName
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.LauncherApps
import android.content.pm.PackageManager
import android.content.pm.ResolveInfo
import android.database.ContentObserver
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.os.storage.StorageManager
import android.provider.CalendarContract
import android.provider.CallLog
import android.provider.ContactsContract
import android.provider.MediaStore
import android.provider.Settings
import android.media.MediaMetadata
import android.media.session.MediaController
import android.app.NotificationManager
import android.media.session.MediaSessionManager
import android.util.LruCache
import android.webkit.CookieManager
import android.webkit.MimeTypeMap
import android.webkit.WebStorage
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import com.zouriel.asl.flutter.AslFlutterPlugin
import com.zouriel.asl.phone.PhoneBridgeConfig
import com.zouriel.asl.phone.PhoneBridgeServer
import com.zouriel.asl.phone.PhoneCommandRegistry
import com.zouriel.asl.phone.PhoneEventKinds
import com.zouriel.asl.phone.PhoneEvents
import com.zouriel.asl.phone.PhoneReply
import com.zouriel.asl.phone.android.AndroidPhoneActions
import com.zouriel.asl.phone.handlers.BleCommands
import com.zouriel.asl.phone.handlers.CaptureCommands
import com.zouriel.asl.phone.handlers.CommsCommands
import com.zouriel.asl.phone.handlers.PhoneRadios
import com.zouriel.asl.phone.handlers.SensorCommands
import com.zouriel.asl.phone.handlers.SpeechCommands
import com.zouriel.asl.phone.handlers.SystemCommands
import com.zouriel.asl.phone.handlers.hasUsageAccess
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.net.URLConnection
import java.nio.file.Files
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

class PlatformBridge(
    context: Context,
    messenger: BinaryMessenger,
    initialActivity: Activity? = null,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    /**
     * The screen currently showing the app (null when started headlessly by an
     * exact alarm before MainActivity opens). The bridge lives as long as the
     * Flutter engine; each new MainActivity attaches itself here.
     */
    private var activity: Activity? = initialActivity
    private var lastShowSystemWallpaper: Boolean? = null

    fun attachActivity(next: Activity) {
        activity = next
        lastShowSystemWallpaper?.let { setShowSystemWallpaper(it) }
        handleIntent(next.intent)
    }

    private val appContext: Context = context.applicationContext
    private val aslRuntime = ArchUserland.runtime(appContext)
    private val mainHandler = Handler(Looper.getMainLooper())
    private val executor: ExecutorService = Executors.newCachedThreadPool()
    private val secureKeys by lazy { SecureKeys(appContext) }

    private val methodChannel = MethodChannel(messenger, METHOD_CHANNEL_NAME)
    private val eventChannel = EventChannel(messenger, EVENT_CHANNEL_NAME)
    private val musicEventChannel = EventChannel(messenger, MUSIC_EVENT_CHANNEL_NAME)
    private val speechAudioEventChannel = EventChannel(messenger, SPEECH_AUDIO_EVENT_CHANNEL_NAME)

    @Volatile
    private var speechAudioSink: EventChannel.EventSink? = null

    /** The custom voice server's mic and speaker, while it runs. */
    @Volatile
    private var speechAudio: SpeechServerAudio? = null
    private val speechAudioLock = Any()

    /** While voice mode is on: a headset's long press turns it off. */
    private val voiceButtons by lazy { VoiceButtons(appContext) }

    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    @Volatile
    private var pendingOpenHistory = false

    /** A tapped answer notification, until Flutter listens. */
    private var pendingAnswer: String? = null

    @Volatile
    private var musicEventSink: EventChannel.EventSink? = null

    private val mediaSessionManager = appContext.getSystemService(MediaSessionManager::class.java)
    private val mediaListenerComponent = ComponentName(appContext, MediaNotificationListenerService::class.java)
    private var activeMediaController: MediaController? = null
    private val mediaControllerCallback = object : MediaController.Callback() {
        override fun onMetadataChanged(metadata: MediaMetadata?) = refreshMusicController()
        override fun onPlaybackStateChanged(state: android.media.session.PlaybackState?) = refreshMusicController()
        override fun onSessionDestroyed() = refreshMusicController()
    }
    private val activeSessionsListener = MediaSessionManager.OnActiveSessionsChangedListener { refreshMusicController(it) }
    private var mediaSessionsRegistered = false

    private val iconCache = object : LruCache<String, ByteArray>(4 * 1024 * 1024) {
        override fun sizeOf(key: String, value: ByteArray): Int = value.size
    }

    private var pendingPermResult: MethodChannel.Result? = null
    private var pendingPermName: String? = null
    private var pendingPermRequestedAtMs: Long = 0L
    private var pendingPermHadRationaleBefore: Boolean = false

    private var pendingHomeRoleResult: MethodChannel.Result? = null
    private var pendingWallpaperResult: MethodChannel.Result? = null

    init {
        // Phone bridge remains application policy, but starts after every ASL
        // prepare/shell/exec path just as it did on the old platform channel.
        AslFlutterPlugin.setRuntimeUsedListener(::preparePhoneBridge)
        handleIntent(initialActivity?.intent)
    }

    private var packageReceiverRegistered = false
    private var externalAppsReceiverRegistered = false
    private var contactsObserverRegistered = false
    private var wallpaperReceiverRegistered = false
    private var pendingPackagesChanged = false

    private val emitContactsChangedRunnable = Runnable {
        emitEvent("contactsChanged")
    }

    private val packageReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            iconCache.evictAll()
            notifyPackagesChanged()
            if (intent?.data?.schemeSpecificPart == Workbook.PACKAGE) Workbook.keep(appContext)
        }
    }

    private val externalAppsReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            iconCache.evictAll()
            notifyPackagesChanged()
        }
    }

    private fun notifyPackagesChanged() {
        if (eventSink == null) {
            pendingPackagesChanged = true
        } else {
            emitEvent("packagesChanged")
        }
    }

    private val contactsObserver = object : ContentObserver(mainHandler) {
        override fun onChange(selfChange: Boolean) {
            mainHandler.removeCallbacks(emitContactsChangedRunnable)
            mainHandler.postDelayed(emitContactsChangedRunnable, 300L)
        }
    }

    /**
     * Screen off / the user back on the phone: the home chat's kept-running agent
     * stops and starts again. "On" is the unlock (USER_PRESENT), not SCREEN_ON,
     * which a notification or the lock screen also fires.
     */
    private val screenReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                Intent.ACTION_SCREEN_OFF -> {
                    ScreenWake.off()
                    // tapon's screen snapshot is dropped: nothing kept while no one drives the phone.
                    ScreenCache.clear()
                    Thread { ScreenLabels.release() }.start()
                    emitEvent("screenOff")
                }
                // Only noted: the side button's press tells a press that woke the screen (see AssistantSession).
                Intent.ACTION_SCREEN_ON -> ScreenWake.on()
                Intent.ACTION_USER_PRESENT -> emitEvent("screenOn")
            }
        }
    }
    private var screenReceiverRegistered = false
    /** The home agent was running at the last pill update (its end drops tapon's snapshot). */
    private var agentWasRunning = false

    private val wallpaperReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            emitEvent("wallpaperChanged")
        }
    }

    init {
        mainHandler.post { clearOldInstagramWebData() }
        methodChannel.setMethodCallHandler(this)
        eventChannel.setStreamHandler(this)
        musicEventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                musicEventSink = events
                refreshMusicController()
            }

            override fun onCancel(arguments: Any?) {
                musicEventSink = null
            }
        })
        speechAudioEventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                speechAudioSink = events
            }

            override fun onCancel(arguments: Any?) {
                speechAudioSink = null
            }
        })
        VoiceTrigger.listener = {
            if (eventSink == null) VoiceTrigger.pending = true else emitEvent("voiceTrigger")
        }
        TaskRecorder.listener = { payload ->
            sendTaskRecordingPayload(payload)
        }
        ScheduledTaskManager.onChanged = {
            emitEvent("scheduledTasksChanged")
        }
        registerPackageObserver()
        ensureContactsObserverRegistered()
        registerWallpaperObserver()
        registerScreenObserver()
        SnapchatAccessibilityService.reloadRules(
            appContext,
            LauncherPrefs.getSnapchatRulesOverride(appContext),
        )
        // Notification access granted later: start watching media sessions then.
        MediaNotificationListenerService.onConnected = { mainHandler.post { registerMediaSessionObserver() } }
        registerMediaSessionObserver()
        // Self-update: the daily check's alarm, and what an installed update left behind.
        executor.execute {
            try {
                SelfUpdate.cleanUp(appContext)
                SelfUpdate.scheduleDaily(appContext)
            } catch (_: Exception) {
            }
        }
    }

    fun dispose() {
        MediaNotificationListenerService.onConnected = null
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        musicEventChannel.setStreamHandler(null)
        musicEventSink = null
        VoiceTrigger.listener = null
        TaskRecorder.listener = null
        ScheduledTaskManager.onChanged = null
        voiceButtons.set(false)
        speechAudioEventChannel.setStreamHandler(null)
        speechAudioSink = null
        speechAudio?.let { a -> Thread({ a.stop() }, "speech-audio-stop").start() }
        speechAudio = null
        unregisterMediaSessionObserver()
        unregisterObservers()
        mainHandler.removeCallbacksAndMessages(null)
        executor.shutdown()
    }

    fun onNewIntent(intent: Intent) {
        // Complete any pending home-role callback if returning via the Home gesture.
        pendingHomeRoleResult?.let { res ->
            pendingHomeRoleResult = null
            res.success(hasLauncherPermission("home"))
        }
        handleIntent(intent)
    }

    private fun handleIntent(intent: Intent?) {
        AnswerNotice.consume(intent)?.let { at ->
            val event = AnswerNotice.EVENT_PREFIX + at
            if (eventSink == null) pendingAnswer = event else emitEvent(event)
            return
        }
        if (!VoicePill.consumeOpenHistory(intent)) return
        if (eventSink == null) {
            pendingOpenHistory = true
        } else {
            emitEvent("voicePill:history")
        }
    }

    /** A Home intent delivered while the already-visible launcher is resumed. */
    /** Home was pressed in another app: the launcher comes back. */
    fun onHomeReturned() = emitEvent("homeReturned")

    fun onHomePressed() = emitEvent("homePressed")

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
        // The voice pill over other apps answers through the same events.
        VoicePill.emit = { name -> emitEvent(name) }
        PillViewer.onClosed = { emitEvent("voicePill:cardClosed") }
        if (VoiceTrigger.pending) {
            VoiceTrigger.pending = false
            emitEvent("voiceTrigger")
        }
        if (pendingPackagesChanged) {
            pendingPackagesChanged = false
            emitEvent("packagesChanged")
        }
        if (pendingOpenHistory) {
            pendingOpenHistory = false
            emitEvent("voicePill:history")
        }
        pendingAnswer?.let { pendingAnswer = null; emitEvent(it) }
        pendingShow?.let { pendingShow = null; emitEvent(it) }
        synchronized(pendingRecords) {
            pendingRecords.forEach { emitEvent(SHOW_RECORD_PREFIX + it) }
            pendingRecords.clear()
        }
        // A live question may now show inline (when home is in front).
        AskHome.emit = { name -> emitEvent(name) }
        mainHandler.post { AskHome.changed() }
        TaskRecorder.pendingResult?.let {
            TaskRecorder.pendingResult = null
            sendTaskRecordingPayload(it)
        }
        ensureContactsObserverRegistered()
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
        AskHome.emit = null
        mainHandler.post { AskHome.changed() }
        // Nobody left to answer the pill's mute/end: it goes.
        VoicePill.emit = null
        PillViewer.onClosed = null
        VoicePill.clear()
    }

    private fun emitEvent(name: String) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            eventSink?.success(name)
        } else {
            mainHandler.post { eventSink?.success(name) }
        }
    }

    private fun registerMediaSessionObserver() {
        if (mediaSessionsRegistered) return
        try {
            mediaSessionManager?.addOnActiveSessionsChangedListener(
                activeSessionsListener,
                mediaListenerComponent,
                mainHandler,
            )
            mediaSessionsRegistered = true
            refreshMusicController()
        } catch (_: SecurityException) {
            mediaSessionsRegistered = false
        } catch (_: Throwable) {
            mediaSessionsRegistered = false
        }
    }

    private fun unregisterMediaSessionObserver() {
        if (mediaSessionsRegistered) {
            try {
                mediaSessionManager?.removeOnActiveSessionsChangedListener(activeSessionsListener)
            } catch (_: Throwable) {
            }
            mediaSessionsRegistered = false
        }
        activeMediaController?.unregisterCallback(mediaControllerCallback)
        activeMediaController = null
    }

    private fun refreshMusicController(
        controllers: List<MediaController>? = null,
    ) {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post { refreshMusicController(controllers) }
            return
        }
        val sessions = controllers ?: try {
            mediaSessionManager?.getActiveSessions(mediaListenerComponent).orEmpty()
        } catch (_: SecurityException) {
            emptyList()
        } catch (_: Throwable) {
            emptyList()
        }
        val selected = selectMusicController(sessions)
        if (selected?.sessionToken != activeMediaController?.sessionToken) {
            activeMediaController?.unregisterCallback(mediaControllerCallback)
            activeMediaController = selected
            activeMediaController?.registerCallback(mediaControllerCallback, mainHandler)
        }
        emitMusicState(musicStateMap(activeMediaController))
    }

    private fun selectMusicController(controllers: List<MediaController>): MediaController? {
        val eligible = controllers.filter { controller ->
            val title = controller.metadata?.getString(MediaMetadata.METADATA_KEY_TITLE).orEmpty().trim()
            val playback = controller.playbackState?.state
            title.isNotEmpty() && (playback == android.media.session.PlaybackState.STATE_PLAYING ||
                playback == android.media.session.PlaybackState.STATE_PAUSED)
        }
        return eligible.firstOrNull { it.playbackState?.state == android.media.session.PlaybackState.STATE_PLAYING }
            ?: eligible
                .filter { it.playbackState?.state == android.media.session.PlaybackState.STATE_PAUSED }
                .maxByOrNull { it.playbackState?.lastPositionUpdateTime ?: Long.MIN_VALUE }
    }

    private fun musicStateMap(controller: MediaController?): Map<String, Any?>? {
        if (controller == null) return null
        val metadata = controller.metadata ?: return null
        val title = metadata.getString(MediaMetadata.METADATA_KEY_TITLE).orEmpty().trim()
        if (title.isEmpty()) return null
        val playback = controller.playbackState ?: return null
        val updateElapsed = playback.lastPositionUpdateTime
        val updateWallClock = if (updateElapsed > 0L) {
            System.currentTimeMillis() - (SystemClock.elapsedRealtime() - updateElapsed)
        } else {
            System.currentTimeMillis()
        }
        val packageName = controller.packageName.orEmpty()
        val label = try {
            appContext.packageManager.getApplicationLabel(
                appContext.packageManager.getApplicationInfo(packageName, 0),
            ).toString()
        } catch (_: Throwable) {
            packageName
        }
        val duration = metadata.getLong(MediaMetadata.METADATA_KEY_DURATION).coerceAtLeast(0L)
        val position = playback.position.coerceAtLeast(0L)
        val actions = playback.actions
        val artwork = metadata.getBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART)
            ?: metadata.getBitmap(MediaMetadata.METADATA_KEY_ART)
        val artworkPng = artwork?.let { bitmap ->
            ByteArrayOutputStream().use { stream ->
                bitmap.compress(Bitmap.CompressFormat.PNG, 100, stream)
                stream.toByteArray()
            }
        }
        return mapOf(
            "package" to packageName,
            "appLabel" to label,
            "title" to title,
            "artist" to metadata.getString(MediaMetadata.METADATA_KEY_ARTIST).orEmpty(),
            "artwork" to artworkPng,
            "durationMs" to duration,
            "positionMs" to position,
            "positionUpdateTime" to updateWallClock,
            "speed" to playback.playbackSpeed.toDouble(),
            "playing" to (playback.state == android.media.session.PlaybackState.STATE_PLAYING),
            "canSeek" to ((actions and android.media.session.PlaybackState.ACTION_SEEK_TO) != 0L),
            "canNext" to ((actions and android.media.session.PlaybackState.ACTION_SKIP_TO_NEXT) != 0L),
            "canPrev" to ((actions and android.media.session.PlaybackState.ACTION_SKIP_TO_PREVIOUS) != 0L),
        )
    }

    private fun emitMusicState(state: Map<String, Any?>?) {
        PhoneEvents.mediaState(state) // `phone events media`
        if (Looper.myLooper() == Looper.getMainLooper()) {
            musicEventSink?.success(state)
        } else {
            mainHandler.post { musicEventSink?.success(state) }
        }
    }

    private fun currentMusicState(): Map<String, Any?>? {
        registerMediaSessionObserver()
        refreshMusicController()
        return musicStateMap(activeMediaController)
    }

    private fun controlMusic(action: String, positionMs: Long?): Boolean {
        registerMediaSessionObserver()
        val controller = activeMediaController ?: run {
            refreshMusicController()
            activeMediaController
        } ?: return false
        return try {
            when (action) {
                "play" -> controller.transportControls.play()
                "pause" -> controller.transportControls.pause()
                "toggle" -> if (controller.playbackState?.state == android.media.session.PlaybackState.STATE_PLAYING) {
                    controller.transportControls.pause()
                } else {
                    controller.transportControls.play()
                }
                "next" -> controller.transportControls.skipToNext()
                "prev" -> controller.transportControls.skipToPrevious()
                "seek" -> {
                    if (positionMs == null) return false
                    controller.transportControls.seekTo(positionMs.coerceAtLeast(0L))
                }
                else -> return false
            }
            true
        } catch (_: Throwable) {
            false
        }
    }

    private fun registerPackageObserver() {
        if (packageReceiverRegistered) return
        try {
            val pkgFilter = IntentFilter().apply {
                addAction(Intent.ACTION_PACKAGE_ADDED)
                addAction(Intent.ACTION_PACKAGE_REMOVED)
                addAction(Intent.ACTION_PACKAGE_CHANGED)
                addAction(Intent.ACTION_PACKAGE_REPLACED)
                addDataScheme("package")
            }
            ContextCompat.registerReceiver(
                appContext,
                packageReceiver,
                pkgFilter,
                ContextCompat.RECEIVER_NOT_EXPORTED,
            )
            packageReceiverRegistered = true

            val extFilter = IntentFilter().apply {
                addAction(Intent.ACTION_EXTERNAL_APPLICATIONS_AVAILABLE)
                addAction(Intent.ACTION_EXTERNAL_APPLICATIONS_UNAVAILABLE)
            }
            ContextCompat.registerReceiver(
                appContext,
                externalAppsReceiver,
                extFilter,
                ContextCompat.RECEIVER_NOT_EXPORTED,
            )
            externalAppsReceiverRegistered = true
        } catch (_: Throwable) {
            if (packageReceiverRegistered) {
                try { appContext.unregisterReceiver(packageReceiver) } catch (_: Throwable) { }
            }
            if (externalAppsReceiverRegistered) {
                try { appContext.unregisterReceiver(externalAppsReceiver) } catch (_: Throwable) { }
            }
            packageReceiverRegistered = false
            externalAppsReceiverRegistered = false
        }
    }

    private fun registerScreenObserver() {
        if (screenReceiverRegistered) return
        try {
            ContextCompat.registerReceiver(
                appContext,
                screenReceiver,
                IntentFilter().apply {
                    addAction(Intent.ACTION_SCREEN_OFF)
                    addAction(Intent.ACTION_SCREEN_ON)
                    addAction(Intent.ACTION_USER_PRESENT)
                },
                ContextCompat.RECEIVER_NOT_EXPORTED,
            )
            screenReceiverRegistered = true
        } catch (_: Throwable) {
            screenReceiverRegistered = false
        }
    }

    private fun registerWallpaperObserver() {
        if (wallpaperReceiverRegistered) return
        try {
            ContextCompat.registerReceiver(
                appContext,
                wallpaperReceiver,
                IntentFilter(Intent.ACTION_WALLPAPER_CHANGED),
                ContextCompat.RECEIVER_NOT_EXPORTED,
            )
            wallpaperReceiverRegistered = true
        } catch (_: Throwable) {
            wallpaperReceiverRegistered = false
        }
    }

    private fun ensureContactsObserverRegistered() {
        if (contactsObserverRegistered) return
        if (!isRuntimePermissionGranted(Manifest.permission.READ_CONTACTS)) return
        try {
            appContext.contentResolver.registerContentObserver(
                ContactsContract.Contacts.CONTENT_URI,
                true,
                contactsObserver,
            )
            contactsObserverRegistered = true
        } catch (_: SecurityException) {
            contactsObserverRegistered = false
        } catch (_: Throwable) {
            contactsObserverRegistered = false
        }
    }

    private fun unregisterObservers() {
        if (screenReceiverRegistered) {
            try {
                appContext.unregisterReceiver(screenReceiver)
            } catch (_: Throwable) {
            }
            screenReceiverRegistered = false
        }
        if (packageReceiverRegistered) {
            try {
                appContext.unregisterReceiver(packageReceiver)
            } catch (_: Throwable) {
            }
            packageReceiverRegistered = false
        }
        if (externalAppsReceiverRegistered) {
            try {
                appContext.unregisterReceiver(externalAppsReceiver)
            } catch (_: Throwable) {
            }
            externalAppsReceiverRegistered = false
        }
        if (contactsObserverRegistered) {
            try {
                appContext.contentResolver.unregisterContentObserver(contactsObserver)
            } catch (_: Throwable) {
            }
            contactsObserverRegistered = false
        }
        if (wallpaperReceiverRegistered) {
            try { appContext.unregisterReceiver(wallpaperReceiver) } catch (_: Throwable) { }
            wallpaperReceiverRegistered = false
        }
        aslRuntime.close()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "secureKeySet" -> {
                val provider = call.argument<String>("provider").orEmpty()
                val key = call.argument<String>("key").orEmpty().trim()
                if (provider.isBlank() || key.isBlank()) result.error("KEY", "empty key", null)
                else runAsync(result, "KEY", "couldn't save the key") { secureKeys.set(provider, key); null }
            }
            // KeyStore work off the main thread; errors name the step, never the key.
            "secureKeyGet" -> {
                val provider = call.argument<String>("provider").orEmpty()
                runAsync(result, "KEY", "couldn't read the key") { secureKeys.get(provider) }
            }
            "secureKeyDelete" -> {
                val provider = call.argument<String>("provider").orEmpty()
                runAsync(result, "KEY", "couldn't clear the key") { secureKeys.delete(provider); null }
            }
            "secureKeyHas" -> {
                val provider = call.argument<String>("provider").orEmpty()
                runAsync(result, "KEY", "couldn't read the key") { secureKeys.has(provider) }
            }
            "listApps" -> runAsync(result) { queryLaunchableApps() }
            "appIcon" -> {
                val pkg = call.argument<String>("package")
                val sizePx = (call.argument<Int>("sizePx") ?: 48).coerceIn(1, 512)
                if (pkg.isNullOrBlank()) {
                    result.success(null)
                } else {
                    runAsync(result) { loadAppIconPng(pkg, sizePx) }
                }
            }
            "launchApp" -> {
                val pkg = call.argument<String>("package").orEmpty()
                result.success(launchPackage(pkg))
            }
            "uninstallApp" -> {
                // Android's uninstall confirmation (the user confirms or cancels there).
                val pkg = call.argument<String>("package").orEmpty()
                result.success(AppUninstall.start(appContext, pkg))
            }
            "openDefaultApp" -> {
                val role = call.argument<String>("role").orEmpty()
                if (role == "workbook") runAsync(result) { Workbook.open(activity ?: appContext) }
                else result.success(openDefaultApp(role))
            }
            "defaultAppFor" -> {
                val role = call.argument<String>("role").orEmpty()
                result.success(if (role == "workbook") Workbook.installed(appContext)?.packageName else defaultAppFor(role))
            }
            "listContacts" -> {
                ensureContactsObserverRegistered()
                runAsync(result) { queryContacts() }
            }
            "callLog" -> {
                val limit = (call.argument<Int>("limit") ?: 100).coerceIn(1, 1000)
                runAsync(result) { queryCallLog(limit) }
            }
            "placeCall" -> {
                val number = call.argument<String>("number").orEmpty()
                result.success(placePhoneCall(number))
            }
            "openSms" -> {
                val number = call.argument<String>("number").orEmpty()
                result.success(openSmsComposer(number))
            }
            "hasPermission" -> {
                val perm = call.argument<String>("permission").orEmpty()
                result.success(hasLauncherPermission(perm))
            }
            "requestPermission" -> {
                val perm = call.argument<String>("permission").orEmpty()
                requestLauncherPermission(perm, result)
            }
            "openUrl" -> {
                val url = call.argument<String>("url").orEmpty()
                result.success(openUrlFromTerminal(url))
            }
            "openFile" -> {
                val path = call.argument<String>("path").orEmpty()
                result.success(openFileWithIntent(path))
            }
            "shareFeedbackFile" -> {
                val path = call.argument<String>("path").orEmpty()
                result.success(shareFile(path))
            }
            "feedbackOpenedNotes" -> result.success(
                LauncherPrefs.prefs(appContext).getStringSet("feedback_opened_notes", emptySet())?.toList() ?: emptyList<String>(),
            )
            "setFeedbackOpenedNotes" -> {
                val names = (call.arguments as? List<*>)
                    ?.filterIsInstance<String>()
                    ?.filter { it.matches(Regex("[A-Za-z0-9_.-]+\\.md")) }
                    ?.toSet()
                    ?: emptySet()
                LauncherPrefs.prefs(appContext).edit().putStringSet("feedback_opened_notes", names).apply()
                result.success(null)
            }
            "searchWeb" -> {
                val query = call.argument<String>("query").orEmpty()
                openWebSearch(query)
                result.success(null)
            }
            "openSystemSettings" -> {
                openAndroidSettings()
                result.success(null)
            }
            "pickWallpaper" -> startWallpaperPicker(result)
            "setLockWallpaper" -> {
                val path = call.argument<String>("path").orEmpty()
                if (path.isBlank()) result.error("LOCK_WALLPAPER", "no wallpaper image selected", null)
                else runAsync(result) {
                    LockScreenWallpaper.set(appContext, path)
                    android.util.Log.i("TerminalLauncher", "lock screen updated")
                    true
                }
            }
            "lockScreenWallpaper" -> {
                val maxWidth = (call.argument<Int>("maxWidth") ?: 180).coerceIn(1, 1024)
                runAsync(result) { LockScreenWallpaper.preview(appContext, maxWidth) }
            }
            "systemUsage" -> runAsync(result) { systemUsage() }
            "calendarEventDays" -> {
                val year = call.argument<Int>("year") ?: 0
                val month = call.argument<Int>("month") ?: 0
                if (year !in 1..9999 || month !in 1..12) result.success(emptyList<Int>())
                else runAsync(result) { calendarEventDays(year, month) }
            }
            "lockScreen" -> {
                // Android 9+: the accessibility service's lock action keeps
                // fingerprint/face unlock working (a device-admin lock would not).
                // "locked", or why not: "old" (before Android 9), "off" (switched
                // off in Accessibility), "stopped" (switched on, but Android isn't
                // running it), "failed" (Android refused the action).
                val service = SnapchatAccessibilityService.instance
                val status = when {
                    Build.VERSION.SDK_INT < Build.VERSION_CODES.P -> "old"
                    service != null -> if (service.performGlobalAction(
                            android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_LOCK_SCREEN,
                        )) "locked" else "failed"
                    SnapchatAccessibilityService.isAccessibilityEnabled(appContext) -> "stopped"
                    else -> "off"
                }
                android.util.Log.i("TerminalLauncher", "lockScreen $status")
                result.success(status)
            }
            "expandNotifications" -> {
                mainHandler.post { expandNotifications() }
                result.success(null)
            }
            "systemWallpaper" -> {
                val maxWidth = (call.argument<Int>("maxWidth") ?: 1080).coerceIn(1, 4096)
                runAsync(result) { systemWallpaperImage(maxWidth) }
            }
            "setShowSystemWallpaper" -> {
                val show = call.argument<Boolean>("show") ?: true
                mainHandler.post { setShowSystemWallpaper(show) }
                result.success(null)
            }
            "externalStorageRoot" -> {
                result.success(Environment.getExternalStorageDirectory().absolutePath)
            }
            "sdCardRoot" -> runAsync(result) { findMountedSdCardRoot() }
            "privateDir" -> result.success(appContext.filesDir.absolutePath)
            "prepareHostFiles" -> {
                File(appContext.filesDir, "tmp").mkdirs()
                // The old Termux userland is a Terminal Launcher migration,
                // deliberately kept outside the generic ASL runtime.
                if (aslRuntime.isInstalled()) {
                    try { com.zouriel.asl.core.AslRuntimeFiles.deleteTree(File(appContext.filesDir, "usr")) } catch (_: Throwable) { }
                }
                result.success(null)
            }
            "voiceListen" -> {
                // Voice mode's listen: the words, plus voiceSpeech:start/end events.
                val seconds = (call.argument<Int>("seconds") ?: 15).coerceIn(2, 60)
                runAsync(result) {
                    val (ok, text) = VoiceListen.listen(appContext, mainHandler, seconds) { emitEvent(it) }
                    mapOf("ok" to ok, "text" to text)
                }
            }
            "speech" -> {
                // Voice mode on the home bar: ["say", text] or ["listen", secs].
                val args = call.argument<List<String>>("args").orEmpty()
                runAsync(result) {
                    val reply = PhoneCommandRegistry(listOf(speech)).dispatch(args)
                        ?: PhoneReply.fail("unknown speech command")
                    mapOf("ok" to !reply.failed, "text" to reply.text)
                }
            }
            "screenInteractive" -> result.success(
                appContext.getSystemService(PowerManager::class.java)?.isInteractive ?: true,
            )
            "speechStop" -> {
                speech.stop()
                // Voice off: the voice mode's listen under way ends too (the mic is free at once).
                VoiceListen.cancel()
                result.success(true)
            }
            "voiceReadyTone" -> runAsync(result) {
                agyAudio.readyTone()
                true
            }
            "agyAudio" -> {
                // agy's live voice: the phone's mic and speaker as its mic server.
                val on = call.argument<Boolean>("on") ?: false
                runAsync(result) {
                    if (on) {
                        agyAudio.start()
                    } else {
                        agyAudio.stop()
                        true
                    }
                }
            }
            "phoneVoiceState" -> {
                phoneAskVoice.active = call.argument<Boolean>("active") ?: false
                phoneAskVoice.live = call.argument<Boolean>("live") ?: false
                result.success(null)
            }
            // The inbox's messages that wait for a turn of the home agent, and that turn's start and end.
            "agentCallEvent" -> {
                val text = call.argument<String>("text").orEmpty()
                val agentCall = CallPhone.call(appContext)
                when (call.argument<String>("event")) {
                    "up" -> {
                        if (text.isNotEmpty()) CallPhone.ownVoice()
                        agentCall.voiceUp(text)
                    }
                    "speaking" -> agentCall.speaking(text == "on")
                    "heard" -> agentCall.userSaid(text)
                    "hungUp" -> agentCall.userHungUp()
                    "ended" -> agentCall.voiceEnded(text)
                }
                result.success(null)
            }
            "inboxPending" -> runAsync(result) { inbox.pending().map { it.map() } }
            "inboxTurnStarted" -> runAsync(result) { inbox.turnStarted(call.argument<List<Int>>("ids").orEmpty()) }
            "inboxTurnEnded" -> runAsync(result) { inbox.turnEnded(call.argument<List<Int>>("ids").orEmpty()); true }
            "foregroundPackage" -> result.success(SnapchatAccessibilityService.foregroundPackage)
            "askInline" -> {
                // The inline question in the agent conversation: an answer, ×, a touch or "browse".
                val token = call.argument<String>("token").orEmpty()
                val action = call.argument<String>("action").orEmpty()
                SnapchatAccessibilityService.instance?.askInlineAction(
                    token, action, call.argument<String>("answer"), call.argument<Int>("index"),
                )
                result.success(null)
            }
            "askInlineImage" -> {
                val token = call.argument<String>("token").orEmpty()
                val index = call.argument<Int>("index") ?: -1
                val size = call.argument<Int>("size") ?: 480
                runAsync(result) { SnapchatAccessibilityService.instance?.askInlineImage(token, index, size) }
            }
            "agentAsk" -> {
                val question = call.argument<String>("question")?.trim().orEmpty()
                val service = SnapchatAccessibilityService.instance
                if (question.isEmpty() || service == null || !SnapchatAccessibilityService.isServiceRunning(appContext)) {
                    result.success(null)
                } else {
                    runAsync(result) {
                        try {
                            service.showAsk(AskRequest(question, AskKind.TEXT, emptyList(), PhoneAskText.DEFAULT_TIMEOUT_SECONDS))
                                ?.get(PhoneAskText.DEFAULT_TIMEOUT_SECONDS + 5, java.util.concurrent.TimeUnit.SECONDS)
                                ?.takeIf { it.exitCode == 0 }
                                ?.answer
                        } catch (_: Throwable) {
                            null
                        }
                    }
                }
            }
            "cameraTask" -> {
                // The image task: the full-screen camera; answers the captioned photo (or null).
                CameraTask.launch(appContext, aslRuntime.rootfs).whenComplete { shot, _ ->
                    mainHandler.post { result.success(shot?.toMap()) }
                }
            }
            "galleryPick" -> {
                // "Choose from gallery" in the home chat: Android's photo picker; answers the copy in
                // ~/images (like the camera's photos): its Linux path and the file the app reads for the
                // caption step's preview. Null when closed.
                val rootfs = aslRuntime.rootfs
                val picked = PhonePhotoPickerActivity.launch(appContext, rootfs, PhonePhotoPickerText.CHAT_FOLDER)
                if (picked == null) result.error("BUSY", "another photo picker is open", null)
                else picked.whenComplete { path, _ ->
                    val shot = path?.let { mapOf("path" to it, "file" to File(rootfs, it.trimStart('/')).path) }
                    mainHandler.post { result.success(shot) }
                }
            }
            "voicePill" -> {
                // The voice pill over other apps: voice state and colours from Flutter.
                val pill = VoicePillState.from(call.arguments as? Map<*, *>)
                // The agent's run ended: tapon's screen snapshot goes with it.
                if (agentWasRunning && !pill.canStop) ScreenCache.clear()
                agentWasRunning = pill.canStop
                VoicePill.update(appContext, pill)
                result.success(Settings.canDrawOverlays(appContext))
            }
            "pillHistory" -> {
                // Long press on the pill over another app: the history rows, listed out of the pill there.
                if (!PillCards.canShow(VoicePill.launcherInFront(), VoicePill.canDraw(appContext))) {
                    result.success(false)
                } else {
                    val rows = (call.argument<List<*>>("rows") ?: emptyList<Any>()).mapNotNull { (it as? Map<*, *>)?.let(PillHistoryRow::from) }
                    PillViewer.showHistory(appContext, rows) { i -> emitEvent("voicePill:historyOpen:$i") }
                    result.success(true)
                }
            }
            "pillHistoryRows" -> {
                // Fresher rows for the over-app history (an entry there finished).
                val rows = (call.argument<List<*>>("rows") ?: emptyList<Any>()).mapNotNull { (it as? Map<*, *>)?.let(PillHistoryRow::from) }
                result.success(PillViewer.updateHistory(rows))
            }
            "pillShowCanvas" -> {
                // A canvas from history, reopened over the app in front.
                val update = PillCards.canvas(call.argument<List<*>>("events").orEmpty().filterIsInstance<String>(), call.argument<String>("title").orEmpty())
                if (update == null || !PillCards.canShow(VoicePill.launcherInFront(), VoicePill.canDraw(appContext))) {
                    result.success(false)
                } else {
                    PillViewer.showDetail(appContext, update)
                    result.success(true)
                }
            }
            "pillShowText" -> {
                // The agent's reply (or a command's output) in full over the app in front.
                // A reply arriving by itself waits while a canvas or history is open there (as on home).
                val arrived = call.argument<Boolean>("reply") == true
                if (!PillCards.canShow(VoicePill.launcherInFront(), VoicePill.canDraw(appContext)) || (arrived && PillViewer.showing)) {
                    result.success(false)
                } else {
                    val update = PillCards.text(
                        call.argument<String>("title").orEmpty(),
                        call.argument<String>("text").orEmpty(),
                        mono = call.argument<Boolean>("mono") ?: false,
                    )
                    if (call.argument<Boolean>("detail") == true) {
                        PillViewer.showDetail(appContext, update, text = true, live = call.argument<Boolean>("live") == true)
                    } else {
                        PillViewer.show(appContext, update.copy(fresh = true))
                    }
                    result.success(true)
                }
            }
            "pillAnswer" -> {
                // A request typed at home (voice off) was answered with the launcher away: in the card
                // out of the pill, or as a notification without the right to draw over apps.
                val route = VoicePillRules.answerRoute(
                    launcherInFront = VoicePill.launcherInFront(),
                    screenUsable = VoicePill.usable(appContext),
                    permitted = VoicePill.canDraw(appContext),
                    cardOpen = PillViewer.showing,
                    canNotify = AnswerNotice.allowed(appContext),
                )
                val text = call.argument<String>("text").orEmpty()
                when (route) {
                    AnswerRoute.CARD ->
                        PillViewer.show(appContext, PillCards.text(call.argument<String>("title").orEmpty(), text, mono = true).copy(fresh = true))
                    AnswerRoute.NOTIFY ->
                        AnswerNotice.show(appContext, call.argument<String>("request").orEmpty(), call.argument<String>("reply").orEmpty().ifBlank { text }, call.argument<Number>("at")?.toLong() ?: 0L)
                    else -> {}
                }
                result.success(route.word)
            }
            "pillUpdateText" -> {
                // A running entry opened from the over-app history grew: false once it isn't open there.
                val update = PillCards.text(
                    call.argument<String>("title").orEmpty(),
                    call.argument<String>("text").orEmpty(),
                    mono = call.argument<Boolean>("mono") ?: false,
                )
                result.success(PillViewer.updateDetail(update, live = call.argument<Boolean>("live") == true))
            }
            "agyAudioMute" -> {
                // Voice muted: agy's call stays up, its mic link carries silence.
                agyAudio.muted = call.argument<Boolean>("on") ?: false
                result.success(true)
            }
            "setVoiceTrigger" -> {
                // The voice button: the launcher offered as the digital assistant, or not at all.
                VoiceTrigger.setEnabled(appContext, call.argument<Boolean>("on") ?: false)
                result.success(true)
            }
            "voiceActive" -> {
                // Voice mode on: the mic is kept with the screen locked, and a headset's
                // long press turns it off.
                val on = call.argument<Boolean>("on") ?: false
                VoiceTrigger.active = on
                if (on) VoiceService.start(appContext) else VoiceService.stop(appContext)
                if (!on) VoicePill.voiceEnded()
                voiceButtons.set(on)
                result.success(true)
            }
            "speechAudioStart" -> runAsync(result) {
                // The custom voice server (SSH): the mic and speaker here, the protocol in Dart.
                synchronized(speechAudioLock) {
                    speechAudio?.stop()
                    val audio = SpeechServerAudio(
                        appContext,
                        onMic = { pcm -> mainHandler.post { speechAudioSink?.success(pcm) } },
                        onPlaying = { on -> mainHandler.post { speechAudioSink?.success(on) } },
                    )
                    val ok = audio.start()
                    speechAudio = if (ok) audio else null
                    ok
                }
            }
            "speechAudioPlay" -> {
                (call.arguments as? ByteArray)?.let { speechAudio?.play(it) }
                result.success(speechAudio != null)
            }
            "speechAudioOpus" -> runAsync(result) {
                OpusVoiceDecoder.isSupported(SpeechServerAudio.OUT_RATE)
            }
            "speechAudioPlayOpus" -> {
                (call.arguments as? ByteArray)?.let { speechAudio?.playOpus(it) }
                result.success(speechAudio != null)
            }
            "speechAudioFlush" -> {
                speechAudio?.flush()
                result.success(speechAudio != null)
            }
            "speechAudioStop" -> runAsync(result) {
                synchronized(speechAudioLock) {
                    speechAudio?.stop()
                    speechAudio = null
                }
                true
            }
            "animationsDisabled" -> result.success(areAnimationsDisabled())
            "setSnapchatBlocking" -> {
                val enabled = call.argument<Boolean>("enabled") ?: true
                LauncherPrefs.setSnapchatBlocked(appContext, enabled)
                result.success(null)
            }
            "setOverlayAccent" -> {
                call.argument<Number>("accent")?.toInt()?.let { LauncherPrefs.setOverlayAccent(appContext, it) }
                result.success(null)
            }
            "setOverlayTheme" -> {
                call.argument<String>("theme")?.let { LauncherPrefs.setOverlayTheme(appContext, it) }
                result.success(null)
            }
            "setOverlayFont" -> {
                call.argument<String>("font")?.let { LauncherPrefs.setOverlayFont(appContext, it) }
                result.success(null)
            }
            "recordSnapchatScreens" -> {
                val seconds = (call.argument<Int>("seconds") ?: 30).coerceIn(5, 120)
                // Recording is for these two apps.
                val pkg = if (call.argument<String>("app") == "instagram") INSTAGRAM_NATIVE_PACKAGE else "com.snapchat.android"
                val name = if (pkg == INSTAGRAM_NATIVE_PACKAGE) "instagram" else "snapchat"
                val downloads = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
                val dir = if (downloads.canWrite()) downloads else (appContext.getExternalFilesDir(null) ?: appContext.filesDir)
                val file = File(dir, "$name-screens.txt")
                try {
                    file.writeText("Terminal Launcher: $name screens (${Build.MODEL}, Android ${Build.VERSION.RELEASE}, app " +
                        (try { appContext.packageManager.getPackageInfo(pkg, 0).versionName } catch (_: Throwable) { "?" }) + ")\n")
                    LauncherPrefs.setSnapchatRecording(appContext, System.currentTimeMillis() + seconds * 1000L, file.path, pkg)
                    // The real Instagram app is hidden from the launcher, so open it here.
                    if (pkg == INSTAGRAM_NATIVE_PACKAGE) {
                        appContext.packageManager.getLaunchIntentForPackage(pkg)?.let {
                            appContext.startActivity(it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        }
                    }
                    result.success(mapOf("path" to file.path, "service" to SnapchatAccessibilityService.isServiceRunning(appContext)))
                } catch (t: Throwable) {
                    result.error("record", t.message, null)
                }
            }
            "setInstagramReelsBlocking" -> {
                LauncherPrefs.setInstagramBlocked(appContext, call.argument<Boolean>("enabled") ?: true)
                result.success(null)
            }
            "setAppReelsBlocking" -> {
                LauncherPrefs.setAppReelsBlocked(appContext, call.argument<String>("app").orEmpty(), call.argument<Boolean>("enabled") ?: true)
                result.success(null)
            }
            "learnedScreensSummary" -> {
                val learned = SnapchatAccessibilityService.learnedScreens(appContext)
                val lines = learnableApps().map { (name, pkgs) ->
                    val rules = pkgs.flatMap { learned.rules(it) }
                    if (rules.isEmpty()) "$name: nothing taught" else
                        "$name: ${rules.size} rule${if (rules.size == 1) "" else "s"} (" +
                            rules.joinToString("; ") { r -> r.joinToString(" + ") { it.substringAfter(':') } } + ")"
                }
                result.success(lines.joinToString("\n"))
            }
            "forgetLearnedScreens" -> {
                val pkgs = learnableApps()[call.argument<String>("app").orEmpty()].orEmpty()
                for (pkg in pkgs) SnapchatAccessibilityService.learnedScreens(appContext).forget(pkg)
                result.success(pkgs.isNotEmpty())
            }
            "snapchatServiceRunning" -> {
                result.success(SnapchatAccessibilityService.isServiceRunning(appContext))
            }
            "reloadSnapchatRules" -> {
                val overridePath = call.argument<String>("overridePath")
                SnapchatAccessibilityService.reloadRules(appContext, overridePath)
                result.success(null)
            }
            "getMusicState" -> result.success(currentMusicState())
            "controlMusic" -> {
                val action = call.argument<String>("action").orEmpty()
                val positionMs = call.argument<Number>("positionMs")?.toLong()
                result.success(controlMusic(action, positionMs))
            }
            "startTaskRecording" -> {
                val slug = call.argument<String>("slug").orEmpty().trim()
                val taskName = call.argument<String>("taskName").orEmpty().trim()
                if (slug.isEmpty() || taskName.isEmpty()) {
                    result.success("give the task a name")
                } else {
                    val error = TaskRecorder.start(appContext, slug, taskName)
                    result.success(error)
                }
            }
            "stopTaskRecording" -> {
                val cancel = call.argument<Boolean>("cancel") ?: false
                val payload = TaskRecorder.stop(appContext, cancel)
                result.success(payload?.toMap())
            }
            "syncScheduledTasks" -> {
                val raw = call.argument<List<Map<*, *>>>("tasks").orEmpty()
                runAsync(result) {
                    ScheduledTaskManager.syncFromDart(appContext, raw).map { it.toMap() }
                }
            }
            "loadScheduledTasks" -> runAsync(result) {
                ScheduledTaskManager.load(appContext).map { it.toMap() }
            }
            "canScheduleExactAlarms" -> result.success(
                ScheduledTaskManager.canScheduleExactAlarms(appContext),
            )
            "requestExactAlarmPermission" -> result.success(
                ScheduledTaskManager.openExactAlarmSettings(appContext),
            )
            "runScheduledTaskNow" -> {
                val id = call.argument<String>("id").orEmpty().trim()
                if (id.isNotEmpty()) ScheduledTaskManager.enqueueRun(appContext, id, fromAlarm = false)
                result.success(null)
            }
            "dartTaskRunnerReady" -> {
                dartTaskRunnerReady = true
                drainPendingDartCallbacks()
                result.success(null)
            }
            // `phone show`'s canvas in the launcher: videos in textures, Save and Share.
            "canvasVideoOpen" -> try {
                result.success(canvasPlayers.open(VideoSourceSpec.from(call.arguments as? Map<*, *> ?: emptyMap<String, Any>())))
            } catch (e: Exception) {
                result.error("VIDEO", "couldn't open the video", null)
            }
            "canvasVideoCommand" -> {
                canvasPlayers.command(call.argument<Int>("id") ?: -1, call.argument<String>("command").orEmpty(), call.argument<Number>("value"))
                result.success(null)
            }
            "canvasVideoState" -> result.success(canvasPlayers.state(call.argument<Int>("id") ?: -1))
            "canvasVideoClose" -> {
                canvasPlayers.close(call.argument<Int>("id") ?: -1)
                result.success(null)
            }
            "updateInfo" -> runAsync(result) { SelfUpdate.installInfo(appContext) }
            "updateCheck" -> runAsync(result) { SelfUpdate.check(appContext, notify = true) }
            "updateInstall" -> runAsync(result) { SelfUpdate.install(appContext) }
            "updateNotes" -> {
                val version = call.argument<String>("version").orEmpty()
                runAsync(result) { SelfUpdate.notes(version) }
            }
            "markdownCanvas" -> {
                val title = call.argument<String>("title").orEmpty()
                val markdown = call.argument<String>("markdown").orEmpty()
                runAsync(result) { CanvasJson.event(PillCards.text(title, markdown)) }
            }
            "canvasSave" -> {
                val ref = CanvasMediaRef.from(call.arguments as? Map<*, *> ?: emptyMap<String, Any>())
                executor.execute {
                    try {
                        val message = CanvasMedia.save(appContext, ref)
                        mainHandler.post { result.success(message) }
                    } catch (e: Exception) {
                        android.util.Log.w(TAG, "canvas save failed: ${e.javaClass.simpleName}")
                        mainHandler.post { result.error("SAVE", "couldn't save: ${e.message ?: "error"}", null) }
                    }
                }
            }
            "canvasShare" -> {
                val ref = CanvasMediaRef.from(call.arguments as? Map<*, *> ?: emptyMap<String, Any>())
                runAsync(result, "SHARE", "couldn't share") { CanvasMedia.share(activity ?: appContext, ref); true }
            }
            else -> result.notImplemented()
        }
    }

    /** Teach-mode apps by command name ("tiktok" covers both of its packages). */
    private fun learnableApps(): Map<String, List<String>> =
        SnapchatAccessibilityService.TEACHABLE_APPS.entries
            .groupBy({ it.value.lowercase() }, { it.key })

    @Volatile private var phoneBridge: PhoneBridgeServer? = null
    @Volatile private var dartTaskRunnerReady = false
    private val pendingScheduledCalls = ArrayList<Pair<Map<String, Any?>, java.util.concurrent.CompletableFuture<Pair<Boolean, String>>>>()

    fun ensurePhoneBridge() = preparePhoneBridge()

    private fun sendTaskRecordingPayload(payload: TaskRecordingPayload) {
        mainHandler.post {
            methodChannel.invokeMethod("taskRecordingFinished", payload.toMap())
        }
    }

    private fun drainPendingDartCallbacks() {
        TaskRecorder.pendingResult?.let {
            TaskRecorder.pendingResult = null
            sendTaskRecordingPayload(it)
        }
        val queued = synchronized(pendingScheduledCalls) {
            val copy = pendingScheduledCalls.toList()
            pendingScheduledCalls.clear()
            copy
        }
        for ((scheduleMap, future) in queued) {
            dispatchScheduledTaskToDart(scheduleMap, future)
        }
    }

    private fun dispatchScheduledTaskToDart(
        scheduleMap: Map<String, Any?>,
        future: java.util.concurrent.CompletableFuture<Pair<Boolean, String>>,
    ) {
        mainHandler.post {
            methodChannel.invokeMethod(
                "runScheduledTask",
                scheduleMap,
                object : MethodChannel.Result {
                    override fun success(result: Any?) {
                        val map = result as? Map<*, *>
                        val ok = map?.get("ok") == true
                        val summary = (map?.get("summary") as? String).orEmpty()
                        future.complete(ok to summary)
                    }

                    override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                        future.complete(false to (errorMessage ?: errorCode))
                    }

                    override fun notImplemented() {
                        future.complete(false to "scheduled task runner not ready")
                    }
                },
            )
        }
    }

    /** Called on a background thread by [ScheduledTaskManager] to run a scheduled task in Dart. */
    fun invokeScheduledTaskInDart(scheduleMap: Map<String, Any?>, timeoutMs: Long): Pair<Boolean, String> {
        preparePhoneBridge()
        val future = java.util.concurrent.CompletableFuture<Pair<Boolean, String>>()
        mainHandler.post {
            if (dartTaskRunnerReady) {
                dispatchScheduledTaskToDart(scheduleMap, future)
            } else {
                synchronized(pendingScheduledCalls) {
                    pendingScheduledCalls += scheduleMap to future
                }
            }
        }
        return future.get(timeoutMs, java.util.concurrent.TimeUnit.MILLISECONDS)
    }

    /** Keeps Arch's launcher files current and the phone bridge running. */
    private fun preparePhoneBridge() {
        if (!aslRuntime.rootfs.isDirectory) return
        synchronized(this) {
            if (phoneBridge == null) {
                val sensors = SensorCommands(appContext)
                val registry = PhoneCommandRegistry(listOf(
                    CommsCommands(appContext), ObservedCommands(NotificationCommands(appContext)) { if (it == "notify") inbox.notified() },
                    PhoneInboxCommands(inbox), PhoneTalkCommands(CallPhone.call(appContext)), DeviceCommands(appContext, aslRuntime.rootfs),
                    PhoneAskCommands(appContext, aslRuntime.rootfs, phoneAskVoice, inbox),
                    PhoneUnlockCommands(appContext, phoneAskVoice),
                    PhoneVoiceCommands(PhoneVoiceCommands.viaChannel(methodChannel, mainHandler)) { phoneAskVoice.active },
                    PhoneGalleryCommands(appContext, aslRuntime.rootfs),
                    PhoneScreenshotCommands(appContext, aslRuntime.rootfs),
                    PhoneShowCommands(aslRuntime.rootfs, appContext.cacheDir, phoneShowHost, File(appContext.filesDir, CANVAS_HISTORY_FILE)),
                    PhonePermissionCommands(phonePermissionHost),
                    PhonePhotoPickerCommands(appContext, aslRuntime.rootfs),
                    PhoneLockScreenCommands(appContext, aslRuntime.rootfs),
                    SystemCommands(appContext), sensors, speech,
                    CaptureCommands(appContext), BleCommands(appContext),
                ))
                val actions = AndroidPhoneActions(appContext, mainHandler, registry, PhoneRadios(appContext)) { kinds, emit ->
                    val parts = mutableListOf<java.io.Closeable>()
                    try {
                        for (kind in kinds) PhoneEventKinds.sensorName(kind)?.let { parts += sensors.stream(kind, it, emit) }
                        val hubKinds = kinds.filter { PhoneEventKinds.sensorName(it) == null }
                        if (kinds.isEmpty() || hubKinds.isNotEmpty()) parts += PhoneEvents.hub.subscribe(hubKinds, emit)
                    } catch (e: Exception) {
                        parts.forEach { it.close() }
                        throw e
                    }
                    java.io.Closeable { parts.forEach { it.close() } }
                }
                phoneBridge = PhoneBridgeServer(aslRuntime.rootfs, actions, registry, PhoneBridgeConfig("etc/terminal-launcher")).also { it.start() }
                InboxPhone.voice = phoneAskVoice
                CallPhone.toDart = { event, text ->
                    methodChannel.invokeMethod("agentCall", mapOf("event" to event, "text" to text, "from" to text, "on" to (text == "on")))
                }
                InboxPhone.poke = { mainHandler.post { methodChannel.invokeMethod("inbox", null) } }
                // Off the main thread: it reads and writes the saved messages.
                executor.execute { inbox.resume() }
            }
        }
    }

    /** The launcher canvas's video players (textures set by [MainActivity.ensureEngine]). */
    val canvasPlayers by lazy { FlutterCanvasPlayers(appContext) }

    /** A `phone show` waiting for the engine to listen (the launcher was brought forward for it). */
    @Volatile private var pendingShow: String? = null

    /** Over-app shows Flutter hasn't recorded in its canvas history yet (no engine listening then). */
    private val pendingRecords = mutableListOf<String>()

    /** Hands an over-app show's event to Flutter's canvas history, now or once it listens. */
    private fun recordShow(event: String) {
        mainHandler.post {
            val sink = eventSink
            if (sink == null) {
                synchronized(pendingRecords) {
                    pendingRecords += event
                    while (pendingRecords.size > 50) pendingRecords.removeAt(0)
                }
            } else {
                sink.success(SHOW_RECORD_PREFIX + event)
            }
        }
    }

    private val phoneShowHost = object : PhoneShowHost {
        override fun launcherInFront() = VoicePill.launcherInFront()
        override fun flutterListening() = eventSink != null
        override fun canDrawOverlays() = VoicePill.canDraw(appContext)
        override fun toFlutter(event: String) = emitEvent(event)

        override fun overApp(update: CanvasUpdate) {
            mainHandler.post {
                val added = PillViewer.show(appContext, update)
                // Every canvas goes into the launcher's history, wherever it
                // showed; "+": it added to the canvas already open there.
                recordShow((if (added) "+" else "") + CanvasJson.event(update))
            }
        }

        override fun pdfPages(pdf: File, max: Int, page: (Int) -> File): Int = CanvasPdf.render(appContext, pdf, max, page)

        override fun contentType(url: String): String? = CanvasMedia.contentType(url)

        override fun download(url: String, target: File, maxBytes: Long): Boolean = CanvasMedia.download(url, target, maxBytes)

        override fun snapshot(route: ShowRoute, update: CanvasUpdate, output: File): Boolean {
            if (route != ShowRoute.OVERLAY) {
                // Flutter owns the launcher canvas. It waits for its next frame,
                // then writes its RepaintBoundary to this rootfs-visible path.
                val done = CountDownLatch(1)
                var ok = false
                mainHandler.post {
                    methodChannel.invokeMethod("canvasSnapshot", mapOf("path" to output.absolutePath), object : MethodChannel.Result {
                        override fun success(result: Any?) { ok = result == true; done.countDown() }
                        override fun error(code: String, message: String?, details: Any?) { done.countDown() }
                        override fun notImplemented() { done.countDown() }
                    })
                }
                return done.await(3, TimeUnit.SECONDS) && ok
            }
            // The overlay is a native view; wait for its posted update/layout before drawing it.
            val done = CountDownLatch(1)
            var ok = false
            mainHandler.postDelayed({
                ok = PillViewer.snapshot(output)
                done.countDown()
            }, 120)
            return done.await(3, TimeUnit.SECONDS) && ok
        }

        override fun snapshotCurrent(output: File): Boolean {
            if (PillViewer.snapshot(output)) return true
            val done = CountDownLatch(1)
            var ok = false
            mainHandler.post {
                methodChannel.invokeMethod("canvasSnapshot", mapOf("path" to output.absolutePath), object : MethodChannel.Result {
                    override fun success(result: Any?) { ok = result == true; done.countDown() }
                    override fun error(code: String, message: String?, details: Any?) { done.countDown() }
                    override fun notImplemented() { done.countDown() }
                })
            }
            return done.await(3, TimeUnit.SECONDS) && ok
        }

        override fun bringLauncher(event: String) {
            if (eventSink == null) pendingShow = event else emitEvent(event)
            // The accessibility service may start the launcher from the background; the app alone may not.
            val starter: Context = SnapchatAccessibilityService.instance ?: appContext
            try {
                starter.startActivity(
                    Intent(appContext, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
                )
            } catch (e: Exception) {
                android.util.Log.w(TAG, "phone show: couldn't bring the launcher forward", e)
            }
        }
    }

    private val phonePermissionNames = listOf(
        "home", "phone", "contacts", "callLog", "files", "accessibility", "overlay", "battery", "music",
        "wifi", "bluetooth", "sms", "location", "mic", "camera", "gallery", "dnd", "settings", "calendar", "usage",
    )

    private val phonePermissionHost = object : PhonePermissionHost {
        override fun knownPermissions() = phonePermissionNames
        override fun granted(name: String) = hasLauncherPermission(name)

        override fun request(name: String, timeoutMs: Long): Boolean {
            if (granted(name)) return true
            val latch = CountDownLatch(1)
            var value = false
            mainHandler.post {
                requestLauncherPermission(name, object : MethodChannel.Result {
                    override fun success(result: Any?) { value = result == true || granted(name); latch.countDown() }
                    override fun error(code: String, message: String?, details: Any?) { latch.countDown() }
                    override fun notImplemented() { latch.countDown() }
                })
            }
            latch.await(timeoutMs, TimeUnit.MILLISECONDS)
            return value || granted(name)
        }
    }

    /** Messages other agents left for the home agent (`phone inbox`). */
    private val inbox by lazy { InboxPhone.inbox(appContext) }

    private val speech by lazy { SpeechCommands(appContext, mainHandler) }
    private val phoneAskVoice by lazy { PhoneAskVoice(methodChannel, speech) }
    private val agyAudio by lazy { AgyAudioServer(appContext).also { it.onSpeech = { e -> emitEvent(e) } } }

    /**
     * Runs [block] on the bridge executor and answers on the main thread. A
     * fixed [errorMessage] replaces the exception's own (which may hold data
     * that must not reach Flutter or logs there).
     */
    private fun <T> runAsync(
        result: MethodChannel.Result,
        errorCode: String = "PLATFORM_ERROR",
        errorMessage: String? = null,
        block: () -> T,
    ) {
        executor.execute {
            try {
                val value = block()
                mainHandler.post { result.success(value) }
            } catch (t: Throwable) {
                if (errorMessage != null) android.util.Log.w(TAG, "$errorMessage: ${t.javaClass.simpleName}")
                mainHandler.post {
                    result.error(errorCode, errorMessage ?: t.message ?: "Platform call failed", null)
                }
            }
        }
    }

    // ---------------------------------------------------------------- apps & icons

    private fun queryLaunchableApps(): List<Map<String, String?>> =
        AppIndexer.queryLaunchableApps(appContext)

    private fun loadAppIconPng(packageName: String, sizePx: Int): ByteArray? {
        val cacheKey = "$packageName:$sizePx"
        iconCache.get(cacheKey)?.let { return it }

        val drawable: Drawable = try {
            appContext.packageManager.getApplicationIcon(packageName)
        } catch (_: PackageManager.NameNotFoundException) {
            return null
        } catch (_: Throwable) {
            return null
        }

        val bitmap = Bitmap.createBitmap(sizePx, sizePx, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        drawable.setBounds(0, 0, sizePx, sizePx)
        drawable.draw(canvas)

        val stream = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.PNG, 100, stream)
        bitmap.recycle()

        val bytes = stream.toByteArray()
        iconCache.put(cacheKey, bytes)
        return bytes
    }

    // One cheap snapshot, read only when the launcher asks (every few seconds while
    // it is in front). Apps can't read /proc/stat any more, so CPU is the average
    // of each core's current clock against its maximum, when the phone allows it.
    // Pull-down on the launcher opens the notification shade, like other home
    // screens. StatusBarManager has no public call for it; launchers use this one
    // (EXPAND_STATUS_BAR). If a phone blocks it, the accessibility service can.
    private fun expandNotifications() {
        try {
            val manager = appContext.getSystemService("statusbar")
            Class.forName("android.app.StatusBarManager")
                .getMethod("expandNotificationsPanel")
                .invoke(manager)
            return
        } catch (_: Throwable) {
        }
        SnapchatAccessibilityService.instance?.performGlobalAction(
            android.accessibilityservice.AccessibilityService.GLOBAL_ACTION_NOTIFICATIONS,
        )
    }

    private fun systemUsage(): Map<String, Any?> {
        val am = appContext.getSystemService(Context.ACTIVITY_SERVICE) as android.app.ActivityManager
        val mem = android.app.ActivityManager.MemoryInfo().also { am.getMemoryInfo(it) }
        val stat = android.os.StatFs(Environment.getDataDirectory().path)
        val total = stat.totalBytes
        return mapOf(
            "ramUsed" to (mem.totalMem - mem.availMem),
            "ramTotal" to mem.totalMem,
            "storageUsed" to (total - stat.availableBytes),
            "storageTotal" to total,
            "cpu" to cpuLoad(),
        )
    }

    private fun cpuLoad(): Double? {
        val loads = ArrayList<Double>()
        var i = 0
        while (true) {
            val dir = java.io.File("/sys/devices/system/cpu/cpu$i/cpufreq")
            if (!java.io.File("/sys/devices/system/cpu/cpu$i").exists()) break
            i++
            val cur = readLong(java.io.File(dir, "scaling_cur_freq")) ?: continue
            val max = readLong(java.io.File(dir, "cpuinfo_max_freq")) ?: continue
            if (max > 0) loads.add(cur.toDouble() * 100.0 / max.toDouble())
        }
        return if (loads.isEmpty()) null else loads.average().coerceIn(0.0, 100.0)
    }

    private fun readLong(f: java.io.File): Long? =
        try { f.readText().trim().toLongOrNull() } catch (_: Throwable) { null }

    private fun systemWallpaperImage(maxWidth: Int): ByteArray? {
        val drawable = try {
            WallpaperManager.getInstance(appContext).drawable
        } catch (_: SecurityException) {
            return null
        } catch (_: Throwable) {
            return null
        } ?: return null
        val width = drawable.intrinsicWidth.takeIf { it > 0 } ?: maxWidth
        val height = drawable.intrinsicHeight.takeIf { it > 0 } ?: maxWidth
        val scale = minOf(1f, maxWidth.toFloat() / width.toFloat())
        val outWidth = (width * scale).toInt().coerceAtLeast(1)
        val outHeight = (height * scale).toInt().coerceAtLeast(1)
        val bitmap = Bitmap.createBitmap(outWidth, outHeight, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        drawable.setBounds(0, 0, outWidth, outHeight)
        drawable.draw(canvas)
        return ByteArrayOutputStream().use { stream ->
            // JPEG: a full-screen PNG takes several times as long to make and to
            // decode, and home shows without its wallpaper until it is there.
            bitmap.compress(Bitmap.CompressFormat.JPEG, 95, stream)
            bitmap.recycle()
            stream.toByteArray()
        }
    }

    // Cross-window blur was removed: the compositor re-blurred the wallpaper on
    // every frame, which heated the phone. When the app draws its own wallpaper
    // the system layer is hidden as well, so only one full-screen layer is drawn.
    private fun setShowSystemWallpaper(show: Boolean) {
        lastShowSystemWallpaper = show
        val window = activity?.window ?: return
        if (show) {
            window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SHOW_WALLPAPER)
        } else {
            window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SHOW_WALLPAPER)
        }
    }

    /** Intents that open the phone's own app for a role, best first. */
    private fun defaultAppIntents(role: String): List<Intent> = when (role) {
        "camera" -> listOf(
            Intent(android.provider.MediaStore.INTENT_ACTION_STILL_IMAGE_CAMERA),
            Intent(android.provider.MediaStore.ACTION_IMAGE_CAPTURE),
        )
        "assistant" -> listOf(Intent(Intent.ACTION_ASSIST), Intent(Intent.ACTION_VOICE_COMMAND))
        "clock" -> listOf(
            Intent(android.provider.AlarmClock.ACTION_SHOW_ALARMS),
            Intent(android.provider.AlarmClock.ACTION_SET_ALARM),
        )
        "calendar" -> listOf(
            Intent.makeMainSelectorActivity(Intent.ACTION_MAIN, Intent.CATEGORY_APP_CALENDAR),
            Intent(Intent.ACTION_VIEW, android.net.Uri.parse("content://com.android.calendar/time/${System.currentTimeMillis()}")),
        )
        else -> emptyList()
    }

    private fun openDefaultApp(role: String): Boolean {
        val starter: Context = activity ?: appContext
        for (intent in defaultAppIntents(role)) {
            try {
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                starter.startActivity(intent)
                return true
            } catch (_: Throwable) {
            }
        }
        // No app answers the role's intent: open the app that holds it.
        val pkg = defaultAppFor(role) ?: return false
        return launchPackage(pkg)
    }

    /** The package that opens for [role] (for its icon), or null when Android would ask. */
    private fun defaultAppFor(role: String): String? {
        val pm = appContext.packageManager
        if (role == "assistant") {
            val flat = try {
                android.provider.Settings.Secure.getString(appContext.contentResolver, "assistant")
            } catch (_: Throwable) { null }
            ComponentName.unflattenFromString(flat.orEmpty())?.packageName?.let { return it }
        }
        for (intent in defaultAppIntents(role)) {
            val info = try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    pm.resolveActivity(intent, PackageManager.ResolveInfoFlags.of(PackageManager.MATCH_DEFAULT_ONLY.toLong()))
                } else {
                    @Suppress("DEPRECATION")
                    pm.resolveActivity(intent, PackageManager.MATCH_DEFAULT_ONLY)
                }
            } catch (_: Throwable) { null }
            val pkg = info?.activityInfo?.packageName
            // "android" is the chooser: no single default app.
            if (!pkg.isNullOrBlank() && pkg != "android") return pkg
        }
        return null
    }

    private fun launchPackage(packageName: String): Boolean {
        if (packageName.isBlank()) return false
        val pm = appContext.packageManager
        try {
            val launchIntent = pm.getLaunchIntentForPackage(packageName)?.apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED)
            }
            if (launchIntent != null) {
                appContext.startActivity(launchIntent)
                return true
            }

            // getLaunchIntentForPackage already tried INFO and LAUNCHER. What is
            // left is an activity only the system's LauncherApps lists.
            val launcherApps = appContext.getSystemService(Context.LAUNCHER_APPS_SERVICE) as? LauncherApps
                ?: return false
            val user = android.os.Process.myUserHandle()
            val activity = launcherApps.getActivityList(packageName, user).firstOrNull() ?: return false
            launcherApps.startMainActivity(activity.componentName, user, null, null)
            return true
        } catch (_: Throwable) {
            return false
        }
    }

    // ---------------------------------------------------------------- contacts & calls

    private data class MutablePhoneEntry(
        val number: String,
        var label: String,
        var isDefault: Boolean,
    )

    private data class MutableContact(
        val id: String,
        val name: String,
        val numbers: MutableList<MutablePhoneEntry> = mutableListOf(),
    )

    private fun queryContacts(): List<Map<String, Any?>> {
        if (!isRuntimePermissionGranted(Manifest.permission.READ_CONTACTS)) {
            return emptyList()
        }

        val projection = arrayOf(
            ContactsContract.CommonDataKinds.Phone.CONTACT_ID,
            ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME_PRIMARY,
            ContactsContract.CommonDataKinds.Phone.NUMBER,
            ContactsContract.CommonDataKinds.Phone.TYPE,
            ContactsContract.CommonDataKinds.Phone.LABEL,
            ContactsContract.CommonDataKinds.Phone.IS_SUPER_PRIMARY,
            ContactsContract.CommonDataKinds.Phone.IS_PRIMARY,
        )

        val grouped = LinkedHashMap<String, MutableContact>()
        try {
            appContext.contentResolver.query(
                ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                projection,
                null,
                null,
                "${ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME_PRIMARY} COLLATE LOCALIZED ASC",
            )?.use { cursor ->
                val idIdx = cursor.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.CONTACT_ID)
                val nameIdx = cursor.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME_PRIMARY)
                val numIdx = cursor.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.NUMBER)
                val typeIdx = cursor.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.TYPE)
                val labelIdx = cursor.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.LABEL)
                val superIdx = cursor.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.IS_SUPER_PRIMARY)
                val primIdx = cursor.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.IS_PRIMARY)

                while (cursor.moveToNext()) {
                    val contactId = cursor.getString(idIdx) ?: continue
                    val displayName = cursor.getString(nameIdx)?.trim().takeUnless { it.isNullOrEmpty() } ?: continue
                    val rawNumber = cursor.getString(numIdx)?.trim().takeUnless { it.isNullOrEmpty() } ?: continue
                    val type = cursor.getInt(typeIdx)
                    val customLabel = cursor.getString(labelIdx)
                    val typeLabel = ContactsContract.CommonDataKinds.Phone
                        .getTypeLabel(appContext.resources, type, customLabel)
                        ?.toString()
                        ?.trim()
                        ?.lowercase()
                        .orEmpty()
                    val isDefault = cursor.getInt(superIdx) > 0 || cursor.getInt(primIdx) > 0

                    val entry = grouped.getOrPut(contactId) { MutableContact(contactId, displayName) }
                    val normalizedKey = rawNumber.replace(Regex("[\\s()-]"), "")
                    val existing = entry.numbers.firstOrNull {
                        it.number.replace(Regex("[\\s()-]"), "") == normalizedKey
                    }
                    if (existing != null) {
                        if (isDefault) existing.isDefault = true
                        if (existing.label.isEmpty() && typeLabel.isNotEmpty()) existing.label = typeLabel
                    } else {
                        entry.numbers.add(MutablePhoneEntry(rawNumber, typeLabel, isDefault))
                    }
                }
            }
        } catch (_: SecurityException) {
            return emptyList()
        }

        return grouped.values.map { c ->
            mapOf(
                "id" to c.id,
                "name" to c.name,
                "numbers" to c.numbers.map { n ->
                    mapOf(
                        "number" to n.number,
                        "label" to n.label,
                        "isDefault" to n.isDefault,
                    )
                },
            )
        }
    }

    /**
     * The days of [month] (1-12) in the device's zone that have at least one
     * event instance (recurring and all-day included). Only day numbers leave
     * here. Without READ_CALENDAR this returns nothing and never asks.
     */
    private fun calendarEventDays(year: Int, month: Int): List<Int> {
        if (!isRuntimePermissionGranted(Manifest.permission.READ_CALENDAR)) return emptyList()
        val zone = java.time.ZoneId.systemDefault()
        val (start, end) = CalendarDays.queryWindow(zone, year, month)
        val uri = CalendarContract.Instances.CONTENT_URI.buildUpon().also {
            ContentUris.appendId(it, start)
            ContentUris.appendId(it, end)
        }.build()
        val projection = arrayOf(
            CalendarContract.Instances.BEGIN,
            CalendarContract.Instances.END,
            CalendarContract.Instances.ALL_DAY,
        )
        val instances = ArrayList<Triple<Long, Long, Boolean>>()
        try {
            appContext.contentResolver.query(uri, projection, null, null, null)?.use { cursor ->
                val beginIdx = cursor.getColumnIndexOrThrow(CalendarContract.Instances.BEGIN)
                val endIdx = cursor.getColumnIndexOrThrow(CalendarContract.Instances.END)
                val allDayIdx = cursor.getColumnIndexOrThrow(CalendarContract.Instances.ALL_DAY)
                while (cursor.moveToNext()) {
                    val begin = cursor.getLong(beginIdx)
                    val finish = if (cursor.isNull(endIdx)) begin else cursor.getLong(endIdx)
                    instances += Triple(begin, finish, cursor.getInt(allDayIdx) != 0)
                }
            }
        } catch (_: SecurityException) {
            return emptyList()
        }
        return CalendarDays.daysWithEvents(instances, zone, year, month)
    }

    private fun queryCallLog(limit: Int): List<Map<String, Any?>> {
        if (!isRuntimePermissionGranted(Manifest.permission.READ_CALL_LOG)) {
            return emptyList()
        }

        val canLookupContacts = isRuntimePermissionGranted(Manifest.permission.READ_CONTACTS)
        val nameLookupCache = HashMap<String, String?>()

        val projection = arrayOf(
            CallLog.Calls.NUMBER,
            CallLog.Calls.CACHED_NAME,
            CallLog.Calls.TYPE,
            CallLog.Calls.DATE,
            CallLog.Calls.DURATION,
        )

        val entries = ArrayList<Map<String, Any?>>(limit.coerceAtMost(100))
        try {
            appContext.contentResolver.query(
                CallLog.Calls.CONTENT_URI,
                projection,
                null,
                null,
                "${CallLog.Calls.DATE} DESC",
            )?.use { cursor ->
                val numIdx = cursor.getColumnIndexOrThrow(CallLog.Calls.NUMBER)
                val nameIdx = cursor.getColumnIndexOrThrow(CallLog.Calls.CACHED_NAME)
                val typeIdx = cursor.getColumnIndexOrThrow(CallLog.Calls.TYPE)
                val dateIdx = cursor.getColumnIndexOrThrow(CallLog.Calls.DATE)
                val durIdx = cursor.getColumnIndexOrThrow(CallLog.Calls.DURATION)

                while (cursor.moveToNext() && entries.size < limit) {
                    val number = cursor.getString(numIdx)?.trim().orEmpty()
                    val cachedName = cursor.getString(nameIdx)?.trim()?.takeIf { it.isNotEmpty() }
                    val rawType = cursor.getInt(typeIdx)
                    val dateMs = cursor.getLong(dateIdx)
                    val durationSec = cursor.getLong(durIdx).coerceAtLeast(0L)

                    val callType = when (rawType) {
                        CallLog.Calls.OUTGOING_TYPE -> "outgoing"
                        CallLog.Calls.MISSED_TYPE,
                        CallLog.Calls.REJECTED_TYPE,
                        CallLog.Calls.BLOCKED_TYPE -> "missed"
                        else -> "incoming"
                    }

                    val resolvedName = cachedName ?: if (canLookupContacts && number.isNotEmpty()) {
                        nameLookupCache.getOrPut(number) { lookupContactNameByNumber(number) }
                    } else {
                        null
                    }

                    entries.add(
                        mapOf(
                            "number" to number,
                            "name" to resolvedName,
                            "type" to callType,
                            "timeMs" to dateMs,
                            "durationSec" to durationSec,
                        ),
                    )
                }
            }
        } catch (_: SecurityException) {
            return emptyList()
        }

        return entries
    }

    private fun lookupContactNameByNumber(number: String): String? {
        val uri = Uri.withAppendedPath(
            ContactsContract.PhoneLookup.CONTENT_FILTER_URI,
            Uri.encode(number),
        )
        return try {
            appContext.contentResolver.query(
                uri,
                arrayOf(ContactsContract.PhoneLookup.DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { c ->
                if (c.moveToFirst()) c.getString(0)?.trim()?.takeIf { it.isNotEmpty() } else null
            }
        } catch (_: Throwable) {
            null
        }
    }

    private fun placePhoneCall(number: String): Boolean {
        if (number.isBlank()) return false
        if (!isRuntimePermissionGranted(Manifest.permission.CALL_PHONE)) return false
        return try {
            val intent = Intent(
                Intent.ACTION_CALL,
                Uri.parse("tel:${Uri.encode(number, "+")}"),
            ).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            appContext.startActivity(intent)
            true
        } catch (_: Throwable) {
            false
        }
    }

    private fun openSmsComposer(number: String): Boolean {
        if (number.isBlank()) return false
        return try {
            val intent = Intent(Intent.ACTION_SENDTO, Uri.fromParts("smsto", number, null)).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            appContext.startActivity(intent)
            true
        } catch (_: Throwable) {
            false
        }
    }

    // ---------------------------------------------------------------- permissions

    private fun isRuntimePermissionGranted(permission: String): Boolean =
        ContextCompat.checkSelfPermission(appContext, permission) == PackageManager.PERMISSION_GRANTED

    private fun hasLauncherPermission(perm: String): Boolean = when (perm) {
        "home" -> isDefaultHomeApp()
        "phone" -> isRuntimePermissionGranted(Manifest.permission.CALL_PHONE) && isRuntimePermissionGranted(Manifest.permission.READ_PHONE_STATE)
        "contacts" -> isRuntimePermissionGranted(Manifest.permission.READ_CONTACTS)
        "callLog" -> isRuntimePermissionGranted(Manifest.permission.READ_CALL_LOG)
        "files" -> hasAllFilesPermission()
        "accessibility" -> SnapchatAccessibilityService.isAccessibilityEnabled(appContext)
        "overlay" -> Settings.canDrawOverlays(appContext)
        "battery" -> isIgnoringBatteryOptimizations()
        "music" -> hasNotificationListenerAccess()
        "wifi" -> wifiPermissions().all { isRuntimePermissionGranted(it) }
        "bluetooth" -> bluetoothPermissions().all { isRuntimePermissionGranted(it) }
        "sms" -> arrayOf(Manifest.permission.READ_SMS, Manifest.permission.SEND_SMS, Manifest.permission.RECEIVE_SMS).all { isRuntimePermissionGranted(it) }
        "location" -> arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION).any { isRuntimePermissionGranted(it) }
        "mic" -> isRuntimePermissionGranted(Manifest.permission.RECORD_AUDIO)
        "camera" -> isRuntimePermissionGranted(Manifest.permission.CAMERA)
        "gallery" -> isRuntimePermissionGranted(galleryPermission())
        "dnd" -> appContext.getSystemService(NotificationManager::class.java)?.isNotificationPolicyAccessGranted == true
        "settings" -> Settings.System.canWrite(appContext)
        "calendar" -> calendarPermissions().all { isRuntimePermissionGranted(it) }
        "usage" -> hasUsageAccess(appContext)
        else -> false
    }

    private fun calendarPermissions() = arrayOf(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR)

    private fun galleryPermission() = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) Manifest.permission.READ_MEDIA_IMAGES else Manifest.permission.READ_EXTERNAL_STORAGE

    /** What `phone wifi scan` (and the network name) needs. */
    private fun wifiPermissions() = if (Build.VERSION.SDK_INT >= 33) {
        arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.NEARBY_WIFI_DEVICES)
    } else {
        arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)
    }

    /** What `phone bt paired|scan` needs ("Nearby devices"; location before Android 12). */
    private fun bluetoothPermissions() = if (Build.VERSION.SDK_INT >= 31) {
        arrayOf(Manifest.permission.BLUETOOTH_CONNECT, Manifest.permission.BLUETOOTH_SCAN)
    } else {
        arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)
    }

    private fun hasNotificationListenerAccess(): Boolean = try {
        Settings.Secure.getString(
            appContext.contentResolver,
            "enabled_notification_listeners",
        )?.split(':')?.any { it.equals(mediaListenerComponent.flattenToString(), ignoreCase = true) } == true
    } catch (_: Throwable) {
        false
    }

    private fun isDefaultHomeApp(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val rm = appContext.getSystemService(RoleManager::class.java)
            if (rm != null && rm.isRoleHeld(RoleManager.ROLE_HOME)) {
                return true
            }
        }
        val homeIntent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME)
        val resolved = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            appContext.packageManager.resolveActivity(
                homeIntent,
                PackageManager.ResolveInfoFlags.of(PackageManager.MATCH_DEFAULT_ONLY.toLong()),
            )
        } else {
            @Suppress("DEPRECATION")
            appContext.packageManager.resolveActivity(homeIntent, PackageManager.MATCH_DEFAULT_ONLY)
        }
        return resolved?.activityInfo?.packageName == appContext.packageName
    }

    private fun hasAllFilesPermission(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Environment.isExternalStorageManager()
        } else {
            isRuntimePermissionGranted(Manifest.permission.READ_EXTERNAL_STORAGE) &&
                isRuntimePermissionGranted(Manifest.permission.WRITE_EXTERNAL_STORAGE)
        }
    }

    private fun isIgnoringBatteryOptimizations(): Boolean {
        val pm = appContext.getSystemService(PowerManager::class.java)
        return pm?.isIgnoringBatteryOptimizations(appContext.packageName) == true
    }

    private fun requestLauncherPermission(perm: String, result: MethodChannel.Result) {
        if (hasLauncherPermission(perm)) {
            if (perm == "contacts") ensureContactsObserverRegistered()
            result.success(true)
            return
        }

        when (perm) {
            "home" -> requestHomeRole(result)
            "phone" -> requestRuntimePermission(Manifest.permission.CALL_PHONE, result, arrayOf(Manifest.permission.CALL_PHONE, Manifest.permission.READ_PHONE_STATE))
            "contacts" -> requestRuntimePermission(Manifest.permission.READ_CONTACTS, result)
            "callLog" -> requestRuntimePermission(Manifest.permission.READ_CALL_LOG, result)
            "files" -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    openSettingsIntent(
                        Intent(
                            Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                            Uri.parse("package:${appContext.packageName}"),
                        ),
                        fallback = Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION),
                    )
                    waitForPermissionReturn(perm, result)
                } else {
                    requestRuntimePermission(Manifest.permission.WRITE_EXTERNAL_STORAGE, result)
                }
            }
            "accessibility" -> {
                openSettingsIntent(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                waitForPermissionReturn(perm, result)
            }
            "overlay" -> {
                // "Display over other apps": the voice pill over other apps.
                openSettingsIntent(
                    Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:${appContext.packageName}")),
                    fallback = Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION),
                )
                waitForPermissionReturn(perm, result)
            }
            "battery" -> {
                openSettingsIntent(
                    Intent(
                        Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                        Uri.parse("package:${appContext.packageName}"),
                    ),
                    fallback = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS),
                )
                waitForPermissionReturn(perm, result)
            }
            "music" -> {
                openSettingsIntent(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                waitForPermissionReturn(perm, result)
            }
            "wifi" -> requestRuntimePermission(wifiPermissions().first(), result, wifiPermissions())
            "bluetooth" -> requestRuntimePermission(bluetoothPermissions().first(), result, bluetoothPermissions())
            "sms" -> requestRuntimePermission(Manifest.permission.READ_SMS, result, arrayOf(Manifest.permission.READ_SMS, Manifest.permission.SEND_SMS, Manifest.permission.RECEIVE_SMS))
            "location" -> requestRuntimePermission(Manifest.permission.ACCESS_FINE_LOCATION, result, arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION))
            "mic" -> requestRuntimePermission(Manifest.permission.RECORD_AUDIO, result)
            "camera" -> requestRuntimePermission(Manifest.permission.CAMERA, result)
            "gallery" -> requestRuntimePermission(galleryPermission(), result)
            "calendar" -> requestRuntimePermission(Manifest.permission.READ_CALENDAR, result, calendarPermissions())
            "dnd" -> {
                openSettingsIntent(Intent(Settings.ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS))
                waitForPermissionReturn(perm, result)
            }
            "settings" -> {
                openSettingsIntent(
                    Intent(Settings.ACTION_MANAGE_WRITE_SETTINGS, Uri.parse("package:${appContext.packageName}")),
                    fallback = Intent(Settings.ACTION_MANAGE_WRITE_SETTINGS),
                )
                waitForPermissionReturn(perm, result)
            }
            "usage" -> {
                openSettingsIntent(Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS))
                waitForPermissionReturn(perm, result)
            }
            else -> result.success(false)
        }
    }

    /** Special permissions do not send an activity result. Polling lets both
     * Settings and `phone permission request` resume with an honest answer. */
    private fun waitForPermissionReturn(perm: String, result: MethodChannel.Result) {
        executor.execute {
            val until = SystemClock.elapsedRealtime() + 120_000L
            while (SystemClock.elapsedRealtime() < until && !hasLauncherPermission(perm)) {
                try { Thread.sleep(250) } catch (_: InterruptedException) { break }
            }
            mainHandler.post { result.success(hasLauncherPermission(perm)) }
        }
    }

    private fun requestHomeRole(result: MethodChannel.Result) {
        val act = activity
        if (act != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val rm = appContext.getSystemService(RoleManager::class.java)
            if (rm != null && rm.isRoleAvailable(RoleManager.ROLE_HOME)) {
                pendingHomeRoleResult?.success(false)
                pendingHomeRoleResult = result
                try {
                    val intent = rm.createRequestRoleIntent(RoleManager.ROLE_HOME)
                    act.startActivityForResult(intent, REQ_HOME_ROLE)
                    return
                } catch (_: Throwable) {
                    pendingHomeRoleResult = null
                }
            }
        }
        openSettingsIntent(Intent(Settings.ACTION_HOME_SETTINGS))
        result.success(false)
    }

    private fun requestRuntimePermission(
        manifestPermission: String,
        result: MethodChannel.Result,
        all: Array<String>? = null,
    ) {
        val act = activity
        if (act == null) {
            result.success(false)
            return
        }
        pendingPermResult?.success(false)
        pendingPermResult = result
        pendingPermName = manifestPermission
        pendingPermRequestedAtMs = SystemClock.elapsedRealtime()
        pendingPermHadRationaleBefore =
            ActivityCompat.shouldShowRequestPermissionRationale(act, manifestPermission)

        val perms = all ?: if (manifestPermission == Manifest.permission.WRITE_EXTERNAL_STORAGE) {
            arrayOf(
                Manifest.permission.READ_EXTERNAL_STORAGE,
                Manifest.permission.WRITE_EXTERNAL_STORAGE,
            )
        } else {
            arrayOf(manifestPermission)
        }
        try {
            ActivityCompat.requestPermissions(act, perms, REQ_RUNTIME_PERMISSION)
        } catch (_: Throwable) {
            pendingPermResult = null
            pendingPermName = null
            result.success(false)
        }
    }

    fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQ_RUNTIME_PERMISSION) return false
        val callback = pendingPermResult ?: return false
        val requestedPerm = pendingPermName
        pendingPermResult = null
        pendingPermName = null

        val granted = grantResults.isNotEmpty() && grantResults.all { it == PackageManager.PERMISSION_GRANTED }
        if (granted) {
            if (requestedPerm == Manifest.permission.READ_CONTACTS) {
                ensureContactsObserverRegistered()
            }
            callback.success(true)
            return true
        }

        // If Android auto-dismissed immediately because "Don't ask again" is active, open App Details.
        val elapsedMs = SystemClock.elapsedRealtime() - pendingPermRequestedAtMs
        val act = activity
        val rationaleAfter = act != null && requestedPerm != null &&
            ActivityCompat.shouldShowRequestPermissionRationale(act, requestedPerm)
        if (!pendingPermHadRationaleBefore && !rationaleAfter && elapsedMs < 350L) {
            openSettingsIntent(
                Intent(
                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.parse("package:${appContext.packageName}"),
                ),
            )
        }
        callback.success(false)
        return true
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        when (requestCode) {
            REQ_HOME_ROLE -> {
                val callback = pendingHomeRoleResult ?: return true
                pendingHomeRoleResult = null
                callback.success(resultCode == Activity.RESULT_OK || isDefaultHomeApp())
                return true
            }
            REQ_PICK_WALLPAPER -> {
                val callback = pendingWallpaperResult ?: return true
                pendingWallpaperResult = null
                val sourceUri = if (resultCode == Activity.RESULT_OK) data?.data else null
                if (sourceUri == null) {
                    callback.success(null)
                } else {
                    runAsync(callback) { copyPickedWallpaperToPrivateDir(sourceUri) }
                }
                return true
            }
            else -> return false
        }
    }

    private fun openSettingsIntent(primary: Intent, fallback: Intent? = null) {
        val starter: Context = activity ?: appContext
        try {
            starter.startActivity(primary.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        } catch (_: ActivityNotFoundException) {
            if (fallback != null) {
                try {
                    starter.startActivity(fallback.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                } catch (_: Throwable) {
                }
            }
        } catch (_: Throwable) {
        }
    }

    // ---------------------------------------------------------------- files, search, settings, wallpaper

    /** Web, mail, phone and map links only: a script can't open arbitrary screens. */
    private fun openUrlFromTerminal(url: String): Boolean {
        val uri = try { Uri.parse(url.trim()) } catch (_: Throwable) { return false }
        val scheme = uri.scheme?.lowercase() ?: return false
        if (scheme !in setOf("http", "https", "mailto", "tel", "geo", "sms")) return false
        return try {
            appContext.startActivity(
                Intent(Intent.ACTION_VIEW, uri).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            true
        } catch (_: Throwable) {
            false
        }
    }

    private fun openFileWithIntent(path: String): Boolean {
        if (path.isBlank()) return false
        val file = File(path)
        if (!file.exists() || !file.isFile) return false

        val mimeType = resolveMimeType(file) ?: return false
        val uri = try {
            FileProvider.getUriForFile(appContext, "${appContext.packageName}.fileprovider", file)
        } catch (_: Throwable) {
            return false
        }

        val viewIntent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, mimeType)
            clipData = ClipData.newRawUri("", uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        }

        val pm = appContext.packageManager
        val handlers = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pm.queryIntentActivities(viewIntent, PackageManager.ResolveInfoFlags.of(0L))
        } else {
            @Suppress("DEPRECATION")
            pm.queryIntentActivities(viewIntent, 0)
        }
        if (handlers.isEmpty()) return false

        val starter: Context = activity ?: appContext
        return try {
            if (handlers.size > 1) {
                val defaultResolved = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    pm.resolveActivity(
                        viewIntent,
                        PackageManager.ResolveInfoFlags.of(PackageManager.MATCH_DEFAULT_ONLY.toLong()),
                    )
                } else {
                    @Suppress("DEPRECATION")
                    pm.resolveActivity(viewIntent, PackageManager.MATCH_DEFAULT_ONLY)
                }
                val defaultPkg = defaultResolved?.activityInfo?.packageName
                val hasConcreteDefault = defaultPkg != null && handlers.any { it.activityInfo?.packageName == defaultPkg }
                if (hasConcreteDefault) {
                    starter.startActivity(viewIntent)
                } else {
                    val chooser = Intent.createChooser(viewIntent, file.name).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    starter.startActivity(chooser)
                }
            } else {
                starter.startActivity(viewIntent)
            }
            true
        } catch (_: Throwable) {
            false
        }
    }

    private fun shareFile(path: String): Boolean = try {
        val file = File(path)
        if (!file.isFile) return false
        val uri = FileProvider.getUriForFile(appContext, "${appContext.packageName}.fileprovider", file)
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = resolveMimeType(file) ?: "text/markdown"
            putExtra(Intent.EXTRA_STREAM, uri)
            clipData = ClipData.newRawUri(file.name, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        (activity ?: appContext).startActivity(Intent.createChooser(intent, file.name).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        true
    } catch (_: Throwable) { false }

    private fun resolveMimeType(file: File): String? {
        val ext = file.extension.lowercase()
        if (ext.isNotEmpty()) {
            MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)?.let { return it }
            TEXT_EXTENSION_FALLBACKS[ext]?.let { return it }
        }
        return URLConnection.guessContentTypeFromName(file.name)
    }

    private fun openWebSearch(query: String) {
        if (query.isBlank()) return
        val starter: Context = activity ?: appContext
        val searchUri = Uri.parse("https://www.google.com/search?q=${Uri.encode(query)}")
        val browserIntent = Intent(Intent.ACTION_VIEW, searchUri).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        try {
            starter.startActivity(browserIntent)
        } catch (_: Throwable) {
            try {
                val fallback = Intent(Intent.ACTION_WEB_SEARCH).apply {
                    putExtra(SearchManager.QUERY, query)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                starter.startActivity(fallback)
            } catch (_: Throwable) {
            }
        }
    }

    private fun openAndroidSettings() {
        val starter: Context = activity ?: appContext
        try {
            starter.startActivity(Intent(Settings.ACTION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        } catch (_: Throwable) {
        }
    }

    private fun startWallpaperPicker(result: MethodChannel.Result) {
        val act = activity
        if (act == null) {
            result.success(null)
            return
        }
        pendingWallpaperResult?.success(null)
        pendingWallpaperResult = result

        val pickIntent = Intent(Intent.ACTION_PICK, MediaStore.Images.Media.EXTERNAL_CONTENT_URI).apply {
            type = "image/*"
        }
        try {
            act.startActivityForResult(pickIntent, REQ_PICK_WALLPAPER)
        } catch (_: ActivityNotFoundException) {
            val getContent = Intent(Intent.ACTION_GET_CONTENT).apply {
                type = "image/*"
                addCategory(Intent.CATEGORY_OPENABLE)
            }
            try {
                act.startActivityForResult(getContent, REQ_PICK_WALLPAPER)
            } catch (_: Throwable) {
                pendingWallpaperResult = null
                result.success(null)
            }
        } catch (_: Throwable) {
            pendingWallpaperResult = null
            result.success(null)
        }
    }

    private fun copyPickedWallpaperToPrivateDir(uri: Uri): String? {
        val mime = appContext.contentResolver.getType(uri)
        val ext = MimeTypeMap.getSingleton().getExtensionFromMimeType(mime)
            ?.takeIf { it.isNotBlank() }
            ?: "jpg"
        val destDir = appContext.filesDir
        // Keep every picked copy: the Dart settings list owns which ones are
        // still selected and deletes a copy when it is removed from the set.
        val destFile = File(destDir, "wallpaper_${System.currentTimeMillis()}_${System.nanoTime()}.$ext")

        appContext.contentResolver.openInputStream(uri)?.use { input ->
            FileOutputStream(destFile).use { output ->
                input.copyTo(output)
                output.flush()
            }
        } ?: return null

        return destFile.absolutePath
    }

    private fun findMountedSdCardRoot(): String? {
        val sm = appContext.getSystemService(StorageManager::class.java)
        if (sm != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            for (vol in sm.storageVolumes) {
                if (vol.isRemovable && vol.state == Environment.MEDIA_MOUNTED) {
                    val path = vol.directory?.absolutePath
                    if (!path.isNullOrBlank()) return path
                }
            }
        }

        val suffix = "/Android/data/${appContext.packageName}/files"
        val extDirs = appContext.getExternalFilesDirs(null)
        for (dir in extDirs) {
            if (dir == null) continue
            try {
                if (Environment.isExternalStorageRemovable(dir) &&
                    Environment.getExternalStorageState(dir) == Environment.MEDIA_MOUNTED
                ) {
                    val abs = dir.absolutePath
                    return if (abs.endsWith(suffix)) abs.removeSuffix(suffix) else abs
                }
            } catch (_: Throwable) {
            }
        }
        return null
    }

    private fun areAnimationsDisabled(): Boolean {
        if (!ValueAnimator.areAnimatorsEnabled()) return true
        val scale = Settings.Global.getFloat(
            appContext.contentResolver,
            Settings.Global.ANIMATOR_DURATION_SCALE,
            1f,
        )
        return scale == 0f
    }

    // ---------------------------------------------------------------- Instagram

    /**
     * The built-in Instagram (a WebView) was removed: Instagram is now the
     * real app. Its saved login (cookies, web storage) is cleared once.
     */
    private fun clearOldInstagramWebData() {
        val prefs = appContext.getSharedPreferences("terminal_launcher_prefs", Context.MODE_PRIVATE)
        if (prefs.getBoolean("old_instagram_web_cleared", false)) return
        try {
            CookieManager.getInstance().removeAllCookies(null)
            CookieManager.getInstance().flush()
            WebStorage.getInstance().deleteAllData()
        } catch (_: Throwable) {
        }
        prefs.edit().putBoolean("old_instagram_web_cleared", true).apply()
    }

    companion object {
        private const val TAG = "TerminalLauncher"
        const val METHOD_CHANNEL_NAME = "terminal_launcher/platform"
        const val EVENT_CHANNEL_NAME = "terminal_launcher/events"
        const val MUSIC_EVENT_CHANNEL_NAME = "terminal_launcher/music_events"
        const val SPEECH_AUDIO_EVENT_CHANNEL_NAME = "terminal_launcher/speech_audio"

        /** Flutter's canvas history (lib/core/canvas_history.dart), in filesDir. */
        const val CANVAS_HISTORY_FILE = "canvas-history/canvases.json"

        /** An over-app `phone show`, for Flutter's canvas history only (nothing opens on home). */
        const val SHOW_RECORD_PREFIX = "agentShowRecord:"

        private const val INSTAGRAM_NATIVE_PACKAGE = "com.instagram.android"

        private const val REQ_RUNTIME_PERMISSION = 4101
        private const val REQ_HOME_ROLE = 4102
        private const val REQ_PICK_WALLPAPER = 4103

        private val TEXT_EXTENSION_FALLBACKS = mapOf(
            "txt" to "text/plain",
            "md" to "text/markdown",
            "json" to "application/json",
            "log" to "text/plain",
            "csv" to "text/csv",
            "yaml" to "text/plain",
            "yml" to "text/plain",
            "sh" to "text/plain",
            "conf" to "text/plain",
            "ini" to "text/plain",
            "dart" to "text/plain",
            "kt" to "text/plain",
            "py" to "text/plain",
            "js" to "text/plain",
            "ts" to "text/plain",
        )
    }
}
