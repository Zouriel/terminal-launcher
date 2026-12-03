package com.zouriel.terminal_launcher

import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.widget.Toast

/**
 * Quick Settings tiles for teach mode: open Snapchat or Instagram on a reels
 * screen, pull down the shade and tap "Block this screen"; tap "Allow this
 * screen" on a screen that was blocked by mistake.
 */
abstract class TeachTileService(private val block: Boolean) : TileService() {
    override fun onStartListening() {
        qsTile?.let {
            it.state = if (SnapchatAccessibilityService.isServiceRunning(this)) Tile.STATE_INACTIVE else Tile.STATE_UNAVAILABLE
            it.updateTile()
        }
    }

    override fun onClick() {
        val service = SnapchatAccessibilityService.instance
        val message = service?.teachFromLastScreen(block)
            ?: "Turn on Terminal Launcher's accessibility service first (in the launcher: permissions accessibility)."
        Toast.makeText(applicationContext, message, Toast.LENGTH_LONG).show()
    }
}

class BlockScreenTileService : TeachTileService(block = true)
class AllowScreenTileService : TeachTileService(block = false)
