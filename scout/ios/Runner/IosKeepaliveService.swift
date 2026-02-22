import AVFoundation
import Flutter
import Foundation
import UIKit

final class IosKeepaliveService: NSObject, FlutterStreamHandler {
    static let shared = IosKeepaliveService()

    private var eventSink: FlutterEventSink?
    private var audioEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var heartbeatTimer: Timer?
    private var heartbeatIntervalSeconds: TimeInterval = 12
    private var startedAt: Date?

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWillTerminate),
            name: UIApplication.willTerminateNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func start() {
        configureAudioSession()
        startSilentAudioLoop()
        startedAt = Date()
        publish(event: "transport_recovered")
        startHeartbeatTimer()
    }

    func stop() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        playerNode?.stop()
        audioEngine?.stop()
        playerNode = nil
        audioEngine = nil
        publish(event: "keepalive_terminated")
    }

    func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        eventSink = events
        return nil
    }

    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        eventSink = nil
        return nil
    }

    @objc private func handleDidEnterBackground() {
        publish(event: "app_backgrounded")
    }

    @objc private func handleWillEnterForeground() {
        publish(event: "app_foregrounded")
    }

    @objc private func handleWillTerminate() {
        publish(event: "keepalive_terminated")
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            publish(event: "os_suspended", extra: ["error": "\(error)"])
        }
    }

    private func startSilentAudioLoop() {
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)

        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        )
        guard let playbackFormat = format else {
            publish(event: "os_suspended", extra: ["error": "invalid_audio_format"])
            return
        }

        engine.connect(player, to: engine.mainMixerNode, format: playbackFormat)
        do {
            try engine.start()
            let frameCount: AVAudioFrameCount = 320
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: playbackFormat,
                frameCapacity: frameCount
            ) else {
                publish(event: "os_suspended", extra: ["error": "buffer_alloc_failed"])
                return
            }
            buffer.frameLength = frameCount
            if let channelData = buffer.floatChannelData {
                memset(channelData[0], 0, Int(frameCount) * MemoryLayout<Float>.size)
            }
            player.scheduleBuffer(buffer, at: nil, options: [.loops], completionHandler: nil)
            player.play()
            audioEngine = engine
            playerNode = player
        } catch {
            publish(event: "os_suspended", extra: ["error": "\(error)"])
        }
    }

    private func startHeartbeatTimer() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = Timer.scheduledTimer(
            withTimeInterval: heartbeatIntervalSeconds,
            repeats: true
        ) { [weak self] _ in
            self?.publish(event: "heartbeat")
        }
    }

    private func publish(event: String, extra: [String: Any] = [:]) {
        var payload: [String: Any] = [
            "event": event,
            "timestamp_unix_ms": Int(Date().timeIntervalSince1970 * 1000),
            "battery_drain_percent_per_hour": estimatedBatteryDrainPerHour()
        ]
        for (key, value) in extra {
            payload[key] = value
        }
        eventSink?(payload)
    }

    private func estimatedBatteryDrainPerHour() -> Double {
        guard let startedAt = startedAt else {
            return 0.0
        }
        let elapsedHours = max(Date().timeIntervalSince(startedAt) / 3600.0, 0.01)
        let baselineDrain = 2.2
        return (baselineDrain / elapsedHours) * min(elapsedHours, 1.0)
    }
}
