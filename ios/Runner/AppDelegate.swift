import Flutter
import Network
import UIKit
import video_player_avfoundation

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate, UIDocumentPickerDelegate {
  private var exportResult: FlutterResult?
  private var batteryStreamHandler: BatteryStreamHandler?
  private let playbackNetworkMonitor = NWPathMonitor()
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    playbackNetworkMonitor.start(queue: DispatchQueue(label: "app.altriayu.jellume.playback_network"))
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
        result(["version": info?["CFBundleShortVersionString"] as? String ?? "—",
                "build": info?["CFBundleVersion"] as? String ?? "—"])
      case "openLegalPage":
        guard let raw = call.arguments as? String,
              ["https://jellume.altriayu.uk/privacy", "https://jellume.altriayu.uk/terms"].contains(raw),
              let link = URL(string: raw) else {
          result(false)
          return
        }
        UIApplication.shared.open(link, options: [:]) { result($0) }
      case "openRepository":
        let link = URL(string: "https://github.com/eater-altria/Jellume")!
        UIApplication.shared.open(link, options: [:]) { result($0) }
      case "openDiscussion":
        let link = URL(string: "https://t.me/AltriaJellume")!
        UIApplication.shared.open(link, options: [:]) { result($0) }
      case "openTraktActivation":
        guard let raw = call.arguments as? String, let link = URL(string: raw),
              link.scheme == "https", let host = link.host,
              ["auth.trakt.tv", "trakt.tv", "app.trakt.tv"].contains(host),
              link.user == nil, link.password == nil, link.port == nil else {
          result(false)
          return
        }
        UIApplication.shared.open(link, options: [:]) { result($0) }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    let channel = FlutterMethodChannel(name: "app.altriayu.jellume/poster_export",
                                       binaryMessenger: engineBridge.applicationRegistrar.messenger())
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "save" else { result(FlutterMethodNotImplemented); return }
      guard let self, self.exportResult == nil,
            let args = call.arguments as? [String: Any], let path = args["path"] as? String,
            var viewController = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive })?.keyWindow?.rootViewController else {
        result(FlutterError(code: "unavailable", message: nil, details: nil))
        return
      }
      while let presented = viewController.presentedViewController { viewController = presented }
      let picker = UIDocumentPickerViewController(forExporting: [URL(fileURLWithPath: path)], asCopy: true)
      picker.delegate = self
      self.exportResult = result
      viewController.present(picker, animated: true)
    }
    let cloudChannel = FlutterMethodChannel(name: "app.altriayu.jellume/cloud",
                                            binaryMessenger: engineBridge.applicationRegistrar.messenger())
    cloudChannel.setMethodCallHandler { call, result in
      Task { @MainActor in CloudBackup.handle(call, result: result) }
    }
    let networkChannel = FlutterMethodChannel(
      name: "app.altriayu.jellume/playback_network",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    networkChannel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "activeTransport" else { result(FlutterMethodNotImplemented); return }
      result(self?.activePlaybackTransport())
    }
    let storageChannel = FlutterMethodChannel(name: "app.altriayu.jellume/storage",
                                              binaryMessenger: engineBridge.applicationRegistrar.messenger())
    storageChannel.setMethodCallHandler { call, result in
      guard call.method == "availableBytes" else { result(FlutterMethodNotImplemented); return }
      guard let args = call.arguments as? [String: Any],
            let path = args["path"] as? String, !path.isEmpty else {
        result(nil)
        return
      }
      do {
        let values = try URL(fileURLWithPath: path).resourceValues(
          forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
        )
        if let available = values.volumeAvailableCapacityForImportantUsage {
          result(available)
        } else if let available = values.volumeAvailableCapacity {
          result(Int64(available))
        } else {
          result(nil)
        }
      } catch {
        result(nil)
      }
    }
    let batteryChannel = FlutterEventChannel(name: "app.altriayu.jellume/battery",
                                             binaryMessenger: engineBridge.applicationRegistrar.messenger())
    let batteryHandler = BatteryStreamHandler()
    batteryStreamHandler = batteryHandler
    batteryChannel.setStreamHandler(batteryHandler)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "DuoPlaybackWindow") {
      let duoChannel = FlutterMethodChannel(name: "app.altriayu.jellume/duo_playback",
                                            binaryMessenger: registrar.messenger())
      duoChannel.setMethodCallHandler { [weak registrar] call, result in
        switch call.method {
        case "isDuo": result(DuoPlaybackWindow.isDuo)
        case "state": result(DuoPlaybackWindow.state(for: registrar?.viewController))
        default: result(FlutterMethodNotImplemented)
        }
      }
    }
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let messenger = engineBridge.applicationRegistrar.messenger()
    let video = engineBridge.pluginRegistry.valuePublished(byPlugin: "VideoPlayerPlugin") as? VideoPlayerPlugin
    let diagnostics = PlaybackDiagnostics(plugin: video)
    diagnostics.register(with: messenger)
    DolbyMuxPlugin().register(with: messenger, display: diagnostics)
  }

  private func activePlaybackTransport() -> String? {
    let path = playbackNetworkMonitor.currentPath
    guard path.status == .satisfied,
          !path.usesInterfaceType(.wiredEthernet),
          !path.usesInterfaceType(.other) else { return nil }
    let wifi = path.usesInterfaceType(.wifi)
    let cellular = path.usesInterfaceType(.cellular)
    if wifi && !cellular { return "wifi" }
    if cellular && !wifi { return "cellular" }
    return nil
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    exportResult?(!urls.isEmpty)
    exportResult = nil
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    exportResult?(false)
    exportResult = nil
  }
}

@MainActor
private enum DuoPlaybackWindow {
  static let isDuo: Bool = {
    guard #available(iOS 27.1, *) else { return false }
    #if targetEnvironment(simulator)
    return ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] == "iPhone19,4"
    #else
    var system = utsname()
    uname(&system)
    let model = withUnsafeBytes(of: &system.machine) { bytes in
      String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
    return model == "iPhone19,4"
    #endif
  }()

  static func state(for controller: UIViewController?) -> [String: Bool]? {
    guard isDuo,
          let controller,
          let scene = controller.viewIfLoaded?.window?.windowScene else { return nil }
    // The scene's physical display is independent of the app's Split View
    // size, Display Zoom and interface orientation.
    let pixels = scene.screen.nativeBounds.size
    let inner = min(pixels.width, pixels.height) == 2007 &&
                max(pixels.width, pixels.height) == 2853
    return [
      "inner": inner,
      // UIKit exposes the controller's native policy for auto-hiding the home
      // indicator. Read both preferences so transient system bars don't toggle
      // the action, including during a system gesture or a window transition.
      "fullscreen": controller.prefersStatusBarHidden && controller.prefersHomeIndicatorAutoHidden,
    ]
  }
}

private final class BatteryStreamHandler: NSObject, FlutterStreamHandler {
  private var eventSink: FlutterEventSink?
  private var observers: [NSObjectProtocol] = []
  private var previousMonitoringState: Bool?

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    stopMonitoring()
    eventSink = events
    let device = UIDevice.current
    previousMonitoringState = device.isBatteryMonitoringEnabled
    device.isBatteryMonitoringEnabled = true

    let center = NotificationCenter.default
    let emit: (Notification) -> Void = { [weak self] _ in
      guard let self, let sink = self.eventSink else { return }
      sink(self.currentSnapshot())
    }
    observers = [
      center.addObserver(
        forName: UIDevice.batteryLevelDidChangeNotification,
        object: nil,
        queue: .main,
        using: emit
      ),
      center.addObserver(
        forName: UIDevice.batteryStateDidChangeNotification,
        object: nil,
        queue: .main,
        using: emit
      ),
    ]
    events(currentSnapshot())
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    stopMonitoring()
    return nil
  }

  deinit {
    stopMonitoring()
  }

  private func stopMonitoring() {
    let center = NotificationCenter.default
    for observer in observers {
      center.removeObserver(observer)
    }
    observers.removeAll()
    eventSink = nil
    if let previous = previousMonitoringState {
      UIDevice.current.isBatteryMonitoringEnabled = previous
      previousMonitoringState = nil
    }
  }

  private func currentSnapshot() -> [String: Any]? {
    let device = UIDevice.current
    let rawLevel = device.batteryLevel
    guard rawLevel >= 0 else { return nil }
    let percent = min(100, max(0, Int((rawLevel * 100.0).rounded())))
    let state = device.batteryState
    let charging = state == .charging || state == .full
    return [
      "level": percent,
      "charging": charging,
    ]
  }
}
