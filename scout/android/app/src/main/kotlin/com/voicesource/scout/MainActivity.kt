package com.voicesource.scout

import android.content.Intent
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            METHOD_CHANNEL_NAME,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "startForegroundService" -> {
                    val intent = Intent(this, ScoutForegroundService::class.java)
                    ContextCompat.startForegroundService(this, intent)
                    result.success(true)
                }

                "stopForegroundService" -> {
                    val intent = Intent(this, ScoutForegroundService::class.java)
                    stopService(intent)
                    result.success(true)
                }

                else -> result.notImplemented()
            }
        }

        EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            EVENT_CHANNEL_NAME,
        ).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    ScoutForegroundEventBus.attachSink(events)
                }

                override fun onCancel(arguments: Any?) {
                    ScoutForegroundEventBus.attachSink(null)
                }
            },
        )
    }

    companion object {
        private const val METHOD_CHANNEL_NAME = "voicesource/scout_foreground_service"
        private const val EVENT_CHANNEL_NAME = "voicesource/scout_foreground_events"
    }
}
