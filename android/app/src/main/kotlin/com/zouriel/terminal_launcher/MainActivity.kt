package com.zouriel.terminal_launcher

import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode
import io.flutter.embedding.android.RenderMode
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor

class MainActivity : FlutterActivity() {

    private var stoppedSinceResume = false

    companion object {
        private const val ENGINE_ID = "main"

        /** One bridge for the one engine; screens come and go around it. */
        private var platformBridge: PlatformBridge? = null

        /**
         * Ensures the shared Flutter engine, [PlatformBridge], and phone bridge
         * are initialized even when started headlessly by an exact alarm while
         * the screen is off or locked. Must run on the main thread.
         */
        fun ensureEngine(context: Context): Pair<FlutterEngine, PlatformBridge> {
            val app = context.applicationContext
            var engine = FlutterEngineCache.getInstance().get(ENGINE_ID)
            if (engine == null) {
                engine = FlutterEngine(app)
                engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
                FlutterEngineCache.getInstance().put(ENGINE_ID, engine)
            }
            var bridge = platformBridge
            if (bridge == null) {
                bridge = PlatformBridge(app, engine.dartExecutor.binaryMessenger)
                platformBridge = bridge
            }
            bridge.canvasPlayers.textures = engine.renderer
            bridge.ensurePhoneBridge()
            return engine to bridge
        }
    }

    /**
     * One Flutter engine for the whole process, kept when this screen is
     * destroyed. Android rebuilds the launcher's screen at times (a new Home
     * task, low memory, a system change); with an engine per screen every
     * terminal tab was lost and its shell left running with nothing attached.
     * The process itself is kept alive by TerminalKeepAliveService while tabs
     * are open.
     */
    override fun provideFlutterEngine(context: Context): FlutterEngine =
        ensureEngine(context).first

    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun getBackgroundMode(): BackgroundMode = BackgroundMode.transparent

    // A transparent background would default to a TextureView, which costs an
    // extra full-screen GPU copy on every frame. A see-through SurfaceView keeps
    // the system wallpaper visible (needed only when it can't be read) for less.
    override fun getRenderMode(): RenderMode = RenderMode.surface

    override fun onCreate(savedInstanceState: Bundle?) {
        window.addFlags(WindowManager.LayoutParams.FLAG_SHOW_WALLPAPER)
        super.onCreate(savedInstanceState)
    }

    override fun onStart() {
        super.onStart()
        // The launcher is on screen: the voice pill over other apps steps aside.
        // Counted per screen: another launcher screen may stop after this starts.
        VoicePill.launcherStarted(this)
    }

    override fun onStop() {
        stoppedSinceResume = true
        // Nothing in the launcher's canvas plays on behind another app.
        platformBridge?.canvasPlayers?.pauseAll()
        VoicePill.launcherStopped(this)
        super.onStop()
    }

    override fun onDestroy() {
        AskHome.paused(System.identityHashCode(this))
        VoicePill.launcherDestroyed(this)
        super.onDestroy()
    }

    override fun onResume() {
        super.onResume()
        stoppedSinceResume = false
        // The home screen is in front: a live `phone ask` shows in the agent conversation, not the pill.
        AskHome.resumed(System.identityHashCode(this))
        // Back from allowing "install unknown apps": the update's installer opens.
        SelfUpdate.resumed(applicationContext)
        Workbook.keep(applicationContext)
    }

    override fun onPause() {
        AskHome.paused(System.identityHashCode(this))
        super.onPause()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val (_, bridge) = ensureEngine(this)
        bridge.attachActivity(this)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        platformBridge?.onNewIntent(intent)
        if (intent.action == Intent.ACTION_MAIN &&
            intent.hasCategory(Intent.CATEGORY_HOME)
        ) {
            if (stoppedSinceResume) platformBridge?.onHomeReturned() else platformBridge?.onHomePressed()
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        if (platformBridge?.onRequestPermissionsResult(requestCode, permissions, grantResults) == true) {
            return
        }
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (platformBridge?.onActivityResult(requestCode, resultCode, data) == true) {
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    // The bridge is not disposed with the screen: it belongs to the engine,
    // which outlives it (see provideFlutterEngine).
}
