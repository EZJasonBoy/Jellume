import Flutter
import UIKit
import video_player_tvos

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    let device = FlutterMethodChannel(name: "app.altriayu.jellume/device",
                                      binaryMessenger: engineBridge.applicationRegistrar.messenger())
    device.setMethodCallHandler { call, result in
      switch call.method {
      case "startCrashRecording":
        result(LocalCrashRecording.start())
      case "appInfo":
        let info = Bundle.main.infoDictionary
        result(["device": UIDevice.current.name,
                "version": info?["CFBundleShortVersionString"] as? String ?? "—",
                "build": info?["CFBundleVersion"] as? String ?? "—"])
      case "openRepository":
        let link = URL(string: "https://github.com/eater-altria/Jellume")!
        UIApplication.shared.open(link, options: [:]) { result($0) }
      case "openDiscussion":
        let link = URL(string: "https://t.me/AltriaJellume")!
        UIApplication.shared.open(link, options: [:]) { result($0) }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let storage = FlutterMethodChannel(name: "app.altriayu.jellume/storage",
                                       binaryMessenger: engineBridge.applicationRegistrar.messenger())
    storage.setMethodCallHandler { call, result in
      guard call.method == "availableBytes" else { result(FlutterMethodNotImplemented); return }
      let directory = FileManager.default.temporaryDirectory
      let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
      result(values?.volumeAvailableCapacity)
    }
    LocalPlayback().register(engineBridge.applicationRegistrar)
    let messenger = engineBridge.applicationRegistrar.messenger()
    let videoPlugin = engineBridge.pluginRegistry.valuePublished(byPlugin: "VideoPlayerPlugin") as? VideoPlayerPlugin
    let diagnostics = PlaybackDiagnostics(plugin: videoPlugin)
    diagnostics.register(with: messenger)
    DolbyMuxPlugin().register(with: messenger, display: diagnostics)
    TopShelfBridge().register(with: messenger)
    let cloud = FlutterMethodChannel(name: "app.altriayu.jellume/cloud", binaryMessenger: messenger)
    cloud.setMethodCallHandler { call, result in
      Task { @MainActor in CloudBackup.handle(call, result: result) }
    }
    let channel = FlutterMethodChannel(
      name: "app.altriayu.jellume/playback_window",
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { call, result in
      guard call.method == "configure", let values = call.arguments as? [String: Any] else {
        result(FlutterMethodNotImplemented)
        return
      }
      UIApplication.shared.isIdleTimerDisabled =
        values["active"] as? Bool == true && values["playing"] as? Bool == true
      result(nil)
    }
  }
}
