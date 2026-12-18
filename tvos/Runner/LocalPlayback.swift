import Flutter
import Libmpv
import UIKit

private final class VideoSurface: UIView, FlutterPlatformView {
  override class var layerClass: AnyClass { CAMetalLayer.self }
  func view() -> UIView { self }
}

private struct LocalPlaybackError: Error {
  let stage: String
  let code: Int32?

  init(_ stage: String = "control", _ code: Int32? = nil) {
    self.stage = stage
    self.code = code
  }

  var details: [String: Any] {
    var result: [String: Any] = ["stage": stage]
    if let code { result["mpv"] = Int(code) }
    return result
  }
}

// UI ownership stays on the main thread. All libmpv calls for a player are
// serialized off the main thread, including teardown during a pending load.
private final class LocalDecoder {
  let surface = VideoSurface(frame: UIScreen.main.bounds)
  let queue = DispatchQueue(label: "app.altriayu.jellume.mpv")
  private var handle: OpaquePointer?
  private var loaded = false
  private var completed = false
  private var failure: LocalPlaybackError?
  private var videoError = false
  private var externalSubtitle: String?

  init() {
    surface.isUserInteractionEnabled = false
    surface.contentScaleFactor = UIScreen.main.nativeScale
  }

  func open(_ args: [String: Any], surfaceID: Int64) throws {
    guard let url = args["uri"] as? String,
          let relay = URLComponents(string: url), relay.scheme == "http",
          relay.host == "127.0.0.1", relay.port != nil,
          relay.user == nil, relay.password == nil, relay.query == nil, relay.fragment == nil,
          let mpv = mpv_create() else {
      throw LocalPlaybackError("create")
    }
    handle = mpv
    let hardwareRequested = args["hardware"] as? Bool != false
    var wid = surfaceID
    let surfaceResult = mpv_set_option(mpv, "wid", MPV_FORMAT_INT64, &wid)
    guard surfaceResult >= 0 else { throw LocalPlaybackError("surface", surfaceResult) }
    // Large windows live in the loopback relay. Never allocate them in libmpv.
    let forward = min(192, max(1, args["forwardMiB"] as? Int ?? 128))
    let back = min(64, max(1, args["backMiB"] as? Int ?? 32))
    var options = [
      "vo": "gpu-next", "gpu-api": "vulkan", "gpu-context": "moltenvk",
      "hwdec": hardwareRequested ? "videotoolbox" : "no",
      // Let mpv recover in place before considering a new playback session.
      "hwdec-software-fallback": "1",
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
      let rc = mpv_set_option_string(mpv, key, value)
      guard rc >= 0 else { throw LocalPlaybackError(key == "hwdec" ? "video" : "option", rc) }
    }
    let rc = mpv_initialize(mpv)
    guard rc >= 0 else { throw LocalPlaybackError("init", rc) }
    mpv_request_log_messages(mpv, "error")
    try command(["loadfile", url])
  }

  private func command(_ args: [String]) throws {
    let strings = args.map { strdup($0) }
    defer { strings.forEach { free($0) } }
    var argv = strings.map { $0.map { UnsafePointer<CChar>($0) } } + [nil]
    let rc = mpv_command(handle, &argv)
    guard rc >= 0 else { throw LocalPlaybackError(args.first == "loadfile" ? "load" : "control", rc) }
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
      case MPV_EVENT_LOG_MESSAGE:
        // Never export raw log text, which may contain the URL or credentials.
        if let log = event.pointee.data?.assumingMemoryBound(to: mpv_event_log_message.self),
           let prefix = log.pointee.prefix {
          let module = String(cString: prefix)
          if module == "vd" || module == "ffmpeg/video" { videoError = true }
        }
      case MPV_EVENT_END_FILE:
        if let end = event.pointee.data?.assumingMemoryBound(to: mpv_event_end_file.self) {
          if end.pointee.reason == MPV_END_FILE_REASON_ERROR {
            let code = end.pointee.error
            let stage: String
            switch code {
            case -13: stage = "load"
            case -14: stage = "audio"
            case -15: stage = "output"
            case -16, -17, -18: stage = "format"
            default: stage = videoError ? "video" : (loaded ? "play" : "load")
            }
            failure = LocalPlaybackError(stage, code)
          }
          completed = end.pointee.reason == MPV_END_FILE_REASON_EOF
        }
      default: break
      }
    }
    if let failure { throw failure }
    // An error line by itself can be recoverable. Only report loss of video
    // when mpv has actually deselected the failed track.
    if loaded && videoError && !completed && string("vid") == "no" {
      throw LocalPlaybackError("video")
    }
    let decoder = loaded && number("dwidth") > 0 ? string("hwdec-current") : nil
    let decoderError = videoError
    if decoder == "no" || decoder == "videotoolbox" { videoError = false }
    return [
      "decoderError": decoderError,
      "decoder": decoder == "videotoolbox" ? "videotoolbox" : (decoder == "no" ? "software" : "pending"),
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
          let details = (error as? LocalPlaybackError)?.details
          DispatchQueue.main.async {
            result(FlutterError(code: "local-playback", message: "Local playback failed", details: details))
          }
        }
      }
    }
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol { FlutterStandardMessageCodec.sharedInstance() }
  func create(withFrame frame: CGRect, viewIdentifier: Int64, arguments: Any?) -> FlutterPlatformView {
    (arguments as? Int).flatMap { players[$0]?.surface } ?? VideoSurface(frame: frame)
  }
}
