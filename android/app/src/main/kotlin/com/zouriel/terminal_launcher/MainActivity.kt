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
    }

    /**
     * One Flutter engine for the whole process, kept when this screen is
     * destroyed. Android rebuilds the launcher's screen at times (a new Home
     * task, low memory, a system change); with an engine per screen every
     * terminal tab was lost and its shell left running with nothing attached.
     * The process itself is kept alive by TerminalKeepAliveService while tabs
     * are open.
     */
    override fun provideFlutterEngine(context: Context): FlutterEngine {
        FlutterEngineCache.getInstance().get(ENGINE_ID)?.let { return it }
        val engine = FlutterEngine(context.applicationContext)
        engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        FlutterEngineCache.getInstance().put(ENGINE_ID, engine)
        return engine
    }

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

    override fun onStop() {
        stoppedSinceResume = true
        super.onStop()
    }

    override fun onResume() {
        super.onResume()
        stoppedSinceResume = false
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val bridge = platformBridge
        if (bridge == null) {
            platformBridge = PlatformBridge(this, flutterEngine.dartExecutor.binaryMessenger)
        } else {
            bridge.attachActivity(this)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        platformBridge?.onNewIntent(intent)
        if (intent.action == Intent.ACTION_MAIN &&
            intent.hasCategory(Intent.CATEGORY_HOME) &&
            !stoppedSinceResume
        ) {
            platformBridge?.onHomePressed()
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
