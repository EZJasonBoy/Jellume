import Flutter
import Libmpv
import UIKit

private final class VideoSurface: UIView, FlutterPlatformView {
  override class var layerClass: AnyClass { CAMetalLayer.self }
  func view() -> UIView { self }
}

private struct LocalPlaybackError: Error {}

// UI ownership stays on the main thread. All libmpv calls for a player are
// serialized off the main thread, including teardown during a pending load.
private final class LocalDecoder {
  let surface = VideoSurface(frame: UIScreen.main.bounds)
  let queue = DispatchQueue(label: "app.altriayu.jellume.mpv")
  private var handle: OpaquePointer?
  private var loaded = false
  private var completed = false
  private var failed = false
  private var externalSubtitle: String?

  init() {
    surface.isUserInteractionEnabled = false
    surface.contentScaleFactor = UIScreen.main.nativeScale
  }

  func open(_ args: [String: Any], surfaceID: Int64) throws {
    guard let url = args["uri"] as? String, let mpv = mpv_create() else {
      throw LocalPlaybackError()
    }
    handle = mpv
    var wid = surfaceID
    guard mpv_set_option(mpv, "wid", MPV_FORMAT_INT64, &wid) >= 0 else {
      throw LocalPlaybackError()
    }
    // Large windows live in the loopback relay. Never allocate them in libmpv.
    let forward = min(192, max(1, args["forwardMiB"] as? Int ?? 128))
    let back = min(64, max(1, args["backMiB"] as? Int ?? 32))
    var options = [
      "vo": "gpu-next", "gpu-api": "vulkan", "gpu-context": "moltenvk",
      "hwdec": args["hardware"] as? Bool == false ? "no" : "videotoolbox",
      "tls-verify": "yes", "load-unsafe-playlists": "no", "autoload-files": "no",
      "target-colorspace-hint": "yes", "pause": "yes", "keep-open": "yes",
      "swapchain-depth": "2", "cache": "yes", "cache-on-disk": "no",
      "demuxer-max-bytes": "\(forward)MiB", "demuxer-max-back-bytes": "\(back)MiB",
      "sid": "no", "start": String(args["start"] as? Double ?? 0),
    ]
    // libass needs a font file it can load with FreeType on tvOS. Naming
    // the system CJK font alone can still produce missing-glyph boxes.
    if let font = Bundle.main.url(forResource: "NotoSansSC-Regular", withExtension: "otf",
                                  subdirectory: "SubtitleResources/Fonts") {
      options["sub-fonts-dir"] = font.deletingLastPathComponent().path
      options["sub-font"] = "Noto Sans SC"
    }
    for (key, value) in options {
      guard mpv_set_option_string(mpv, key, value) >= 0 else { throw LocalPlaybackError() }
    }
    guard mpv_initialize(mpv) >= 0 else { throw LocalPlaybackError() }
    try command(["loadfile", url])
  }

  private func command(_ args: [String]) throws {
    let strings = args.map { strdup($0) }
    defer { strings.forEach { free($0) } }
    var argv = strings.map { $0.map { UnsafePointer<CChar>($0) } } + [nil]
    guard mpv_command(handle, &argv) >= 0 else { throw LocalPlaybackError() }
  }

  private func string(_ name: String) -> String? {
    guard let value = mpv_get_property_string(handle, name) else { return nil }
    defer { mpv_free(value) }
    return String(cString: value)
  }

  private func number(_ name: String) -> Double {
    var value = 0.0
    guard mpv_get_property(handle, name, MPV_FORMAT_DOUBLE, &value) >= 0, value.isFinite else { return 0 }
    return value
  }

  func snapshot() throws -> [String: Any] {
    while let event = mpv_wait_event(handle, 0), event.pointee.event_id != MPV_EVENT_NONE {
      switch event.pointee.event_id {
      case MPV_EVENT_FILE_LOADED: loaded = true
      case MPV_EVENT_END_FILE:
        if let end = event.pointee.data?.assumingMemoryBound(to: mpv_event_end_file.self) {
          failed = end.pointee.reason == MPV_END_FILE_REASON_ERROR
          completed = end.pointee.reason == MPV_END_FILE_REASON_EOF
        }
      default: break
      }
    }
    guard !failed else { throw LocalPlaybackError() }
    return [
      "ready": loaded, "completed": completed || string("eof-reached") == "yes",
      "position": number("time-pos"), "duration": number("duration"),
      "width": number("dwidth"), "height": number("dheight"),
      "paused": string("pause") == "yes", "buffering": string("paused-for-cache") == "yes",
      "buffer": number("demuxer-cache-time"),
    ]
  }

  func control(_ method: String, _ value: Any?) throws -> Any? {
    switch method {
    case "status": return try snapshot()
    case "tracks":
      let count = Int(number("track-list/count"))
      return (0..<count).compactMap { index -> [String: Any]? in
        let path = "track-list/\(index)"
        guard let type = string("\(path)/type"), let id = string("\(path)/id") else { return nil }
        return ["type": type, "id": id, "title": string("\(path)/title") ?? "",
                "language": string("\(path)/lang") ?? "", "codec": string("\(path)/codec") ?? "",
                "ffIndex": Int(number("\(path)/ff-index"))]
      }
    case "pause", "speed", "volume", "aid", "sid", "sub-delay", "panscan":
      guard let value = value as? String, mpv_set_property_string(handle, method, value) >= 0 else {
        throw LocalPlaybackError()
      }
    case "seek": try command(["seek", value as? String ?? "0", "absolute+exact"])
    case "subtitle":
      guard let file = value as? String else { throw LocalPlaybackError() }
      if let previous = externalSubtitle { try? command(["sub-remove", previous]) }
      try command(["sub-add", file, "select"])
      externalSubtitle = string("sid")
    default: throw LocalPlaybackError()
    }
    return nil
  }

  func close() {
    if let handle { mpv_terminate_destroy(handle) }
    handle = nil
  }
}

final class LocalPlayback: NSObject, FlutterPlatformViewFactory {
  private var players: [Int: LocalDecoder] = [:]

  func register(_ registrar: FlutterApplicationRegistrar) {
    registrar.register(self, withId: "app.altriayu.jellume/mpv-view")
    let channel = FlutterMethodChannel(name: "app.altriayu.jellume/mpv", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { [self] call, result in
      guard let args = call.arguments as? [String: Any], let id = args["id"] as? Int else {
        result(FlutterMethodNotImplemented)
        return
      }
      if call.method == "open" { players[id] = LocalDecoder() }
      guard let decoder = players[id] else { result(nil); return }
      let wid = Int64(Int(bitPattern: Unmanaged.passUnretained(decoder.surface.layer).toOpaque()))
      if call.method == "close" { players.removeValue(forKey: id) }
      decoder.queue.async {
        do {
          var response: Any?
          switch call.method {
          case "open": try decoder.open(args, surfaceID: wid)
          case "close": decoder.close()
          default: response = try decoder.control(call.method, args["value"])
          }
          DispatchQueue.main.async { result(response) }
        } catch {
          DispatchQueue.main.async { result(FlutterError(code: "local-playback", message: "Local playback failed", details: nil)) }
        }
      }
    }
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol { FlutterStandardMessageCodec.sharedInstance() }
  func create(withFrame frame: CGRect, viewIdentifier: Int64, arguments: Any?) -> FlutterPlatformView {
    (arguments as? Int).flatMap { players[$0]?.surface } ?? VideoSurface(frame: frame)
  }
}
