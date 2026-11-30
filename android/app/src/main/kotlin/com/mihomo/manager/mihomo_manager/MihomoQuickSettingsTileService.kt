package com.mihomo.manager.mihomo_manager

import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

class MihomoQuickSettingsTileService : TileService() {
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onStartListening() {
        super.onStartListening()
        updateTile()
    }

    override fun onClick() {
        super.onClick()
        val state = MihomoForegroundService.currentState(this)["status"]?.toString()
        val running = state == "running" || state == "starting"
        val intent = Intent(this, MihomoForegroundService::class.java)
        if (running) {
            intent.action = MihomoForegroundService.ACTION_STOP
            startService(intent)
            setTileState(active = false)
        } else {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                startForegroundService(intent)
            } else {
                startService(intent)
            }
            setTileState(active = true)
        }
        mainHandler.postDelayed({ updateTile() }, 500)
    }

    private fun updateTile() {
        val tile = qsTile ?: return
        val running = MihomoForegroundService.currentState(this)["status"] == "running"
        setTileState(tile, running)
    }

    private fun setTileState(active: Boolean) {
        val tile = qsTile ?: return
        setTileState(tile, active)
    }

    private fun setTileState(tile: Tile, active: Boolean) {
        tile.label = "Mihomo"
        tile.icon = Icon.createWithResource(this, R.drawable.mihomo_tile_icon)
        tile.state = if (active) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.updateTile()
    }
}
