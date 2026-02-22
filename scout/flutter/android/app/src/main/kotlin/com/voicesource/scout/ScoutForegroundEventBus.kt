package com.voicesource.scout

import io.flutter.plugin.common.EventChannel

object ScoutForegroundEventBus {
    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    fun attachSink(sink: EventChannel.EventSink?) {
        eventSink = sink
    }

    fun publish(event: Map<String, Any>) {
        eventSink?.success(event)
    }
}
