import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
    private let keepaliveService = IosKeepaliveService.shared
    private let methodChannelName = "voicesource/scout_ios_keepalive"
    private let eventChannelName = "voicesource/scout_ios_keepalive_events"

    override func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        GeneratedPluginRegistrant.register(with: self)

        guard let controller = window?.rootViewController as? FlutterViewController else {
            return super.application(application, didFinishLaunchingWithOptions: launchOptions)
        }

        let methodChannel = FlutterMethodChannel(
            name: methodChannelName,
            binaryMessenger: controller.binaryMessenger
        )
        methodChannel.setMethodCallHandler { [weak self] call, result in
            guard let self = self else {
                result(FlutterError(code: "bridge_unavailable", message: "keepalive bridge unavailable", details: nil))
                return
            }
            switch call.method {
            case "startSilentKeepalive":
                self.keepaliveService.start()
                result(true)
            case "stopSilentKeepalive":
                self.keepaliveService.stop()
                result(true)
            default:
                result(FlutterMethodNotImplemented)
            }
        }

        let eventChannel = FlutterEventChannel(
            name: eventChannelName,
            binaryMessenger: controller.binaryMessenger
        )
        eventChannel.setStreamHandler(keepaliveService)

        return super.application(application, didFinishLaunchingWithOptions: launchOptions)
    }
}
