package com.voicesource.scout

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import androidx.core.content.ContextCompat

class ScoutForegroundService : Service() {
    private val handler = Handler(Looper.getMainLooper())
    private val heartbeatRunnable = object : Runnable {
        override fun run() {
            ScoutForegroundEventBus.publish(
                mapOf(
                    "event" to "heartbeat",
                    "timestamp_unix_ms" to System.currentTimeMillis(),
                )
            )
            handler.postDelayed(this, HEARTBEAT_INTERVAL_MS)
        }
    }

    override fun onCreate() {
        super.onCreate()
        ensureNotificationChannel()
        startForeground(NOTIFICATION_ID, buildNotification())
        ScoutForegroundEventBus.publish(
            mapOf(
                "event" to "service_started",
                "timestamp_unix_ms" to System.currentTimeMillis(),
            )
        )
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        handler.removeCallbacks(heartbeatRunnable)
        handler.postDelayed(heartbeatRunnable, HEARTBEAT_INTERVAL_MS)
        return START_STICKY
    }

    override fun onDestroy() {
        handler.removeCallbacks(heartbeatRunnable)
        ScoutForegroundEventBus.publish(
            mapOf(
                "event" to "service_stopped",
                "timestamp_unix_ms" to System.currentTimeMillis(),
            )
        )
        super.onDestroy()
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        ScoutForegroundEventBus.publish(
            mapOf(
                "event" to "transport_failure",
                "timestamp_unix_ms" to System.currentTimeMillis(),
            )
        )
        val restartIntent = Intent(applicationContext, ScoutForegroundService::class.java)
        try {
            ContextCompat.startForegroundService(applicationContext, restartIntent)
        } catch (_: RuntimeException) {
            ScoutForegroundEventBus.publish(
                mapOf(
                    "event" to "transport_failure",
                    "timestamp_unix_ms" to System.currentTimeMillis(),
                )
            )
        }
        super.onTaskRemoved(rootIntent)
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            return
        }
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val channel = NotificationChannel(
            CHANNEL_ID,
            CHANNEL_NAME,
            NotificationManager.IMPORTANCE_LOW,
        )
        channel.description = "Scout persistent tunnel foreground service"
        manager.createNotificationChannel(channel)
    }

    private fun buildNotification(): Notification {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            Notification.Builder(this)
        }
        return builder
            .setContentTitle("VoiceSource Scout")
            .setContentText("Maintaining secure foreground tunnel")
            .setSmallIcon(android.R.drawable.stat_notify_sync)
            .setOngoing(true)
            .build()
    }

    companion object {
        private const val CHANNEL_ID = "voicesource.scout.foreground"
        private const val CHANNEL_NAME = "Scout Tunnel"
        private const val NOTIFICATION_ID = 41021
        private const val HEARTBEAT_INTERVAL_MS = 12_000L
    }
}
