import Flutter
import Foundation
#if os(iOS)
import JellumeDolbyMux
#endif

/// The method channel carries only metadata and private file handles. Video
/// never crosses the engine's platform channel or the main thread.
final class DolbyMuxPlugin {
  private var sessions: [String: DolbyMuxSession] = [:]

  func register(with messenger: FlutterBinaryMessenger, display: PlaybackDiagnostics) {
    let channel = FlutterMethodChannel(name: "app.altriayu.jellume/tvos_dolby", binaryMessenger: messenger)
    channel.setMethodCallHandler { [self] call, result in
      guard let args = call.arguments as? [String: Any], let id = args["id"] as? String,
            UUID(uuidString: id) != nil else { return result(Self.failure(-1)) }
      switch call.method {
      case "open":
        guard sessions[id] == nil, let url = args["url"] as? String,
              let components = URLComponents(string: url),
              components.scheme == "http", components.host == "127.0.0.1",
              let port = components.port, (1...65535).contains(port),
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.percentEncodedPath.range(
                of: "^/[0-9a-f-]{36}/video[.](mkv|bin)$", options: .regularExpression
              ) != nil,
              let session = DolbyMuxSession() else { return result(Self.failure(-1)) }
        sessions[id] = session
        let audio = (args["audio"] as? NSNumber)?.int32Value ?? -1
        let aac = args["aac"] as? Bool == true
        session.open(url: url, audio: audio, aac: aac, reply: result)
      case "segment":
        guard let session = sessions[id], let index = args["index"] as? Int32 else {
          return result(Self.failure(-1))
        }
        session.segment(index, reply: result)
      case "prepareDisplay":
        guard let session = sessions[id], let video = session.displayFormat else {
          return result(Self.failure(-9))
        }
        display.prepareDolby(id: id, width: video.width, height: video.height, fps: video.fps) {
          result(nil)
        }
      case "close":
        guard let session = sessions.removeValue(forKey: id) else { return result(nil) }
        display.cancelPreparation(id: id)
        session.close(reply: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  static func failure(_ code: Int32) -> FlutterError {
    FlutterError(code: "dolby-mux", message: nil, details: Int(code))
  }
}

private final class DolbyMuxSession {
  typealias DisplayFormat = (width: Int32, height: Int32, fps: Float)
  private var sourceFormat: DisplayFormat?
  private(set) var displayFormat: DisplayFormat?
  private let mux: OpaquePointer
  private let folder = FileManager.default.temporaryDirectory
    .appendingPathComponent("jellume-dv-" + UUID().uuidString, isDirectory: true)
  private let queue = DispatchQueue(label: "app.altriayu.jellume.dolby-mux", qos: .userInitiated)

  init?() {
    guard let mux = jdv_create() else { return nil }
    self.mux = mux
  }

  deinit {
    jdv_destroy(mux)
    try? FileManager.default.removeItem(at: folder)
  }

  func close(reply: @escaping FlutterResult) {
    jdv_cancel(mux)
    queue.async { [self] in
      try? FileManager.default.removeItem(at: folder)
      DispatchQueue.main.async { reply(nil) }
    }
  }

  func open(url: String, audio: Int32, aac: Bool, reply: @escaping FlutterResult) {
    queue.async { [self] in
      var info = JDVInfo()
      let status = url.withCString { jdv_open(mux, $0, audio, aac ? 1 : 0, &info) }
      guard status == 0, let times = info.boundaries, let codec = info.codec else {
        NSLog("JellumeDV openError=%d stage=%d code=%d", status, info.inputStage, info.inputError)
        DispatchQueue.main.async { reply(DolbyMuxPlugin.failure(status)) }
        return
      }
      do {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
      } catch {
        DispatchQueue.main.async { reply(DolbyMuxPlugin.failure(-11)) }
        return
      }
      let input = String(cString: info.sourceAudio)
      let audioCodec = ["truehd", "aac", "dts", "ac3", "eac3", "flac", "alac", "none"].contains(input)
        ? input : "other"
      let output = info.audioConverted == 1 ? "flac" : (info.audioConverted == 2 ? "aac" : "copy")
      sourceFormat = (info.width, info.height, Float(info.fps))
      NSLog("JellumeDV profile=%d input=%@ audio=%@ channels=%d rate=%d width=%d height=%d",
            info.profile, audioCodec, output, info.audioChannels, info.audioRate, info.width, info.height)
      let subtitles = UnsafeBufferPointer(start: info.subtitles, count: Int(info.subtitleCount)).map {
        track -> [String: Any] in
        ["index": Int(track.stream), "ordinal": Int(track.ordinal), "default": track.preferred != 0,
         "codec": String(cString: track.codec), "title": String(cString: track.title),
         "language": String(cString: track.language)]
      }
      let bitmapCount = subtitles.filter { $0["codec"] as? String == "pgs" }.count
      NSLog("JellumeDV subtitles=%d bitmap=%d", subtitles.count, bitmapCount)
      let manifest: [String: Any] = [
        "subtitles": subtitles,
        "width": info.width, "height": info.height, "profile": info.profile,
        "level": info.level, "fps": info.fps, "codec": String(cString: codec),
        "audioChannels": info.audioChannels, "audioRate": info.audioRate,
        "audioMode": info.audioConverted, "sourceAudio": audioCodec,
        "audioFrame": info.audioFrame, "folder": folder.path,
        "times": Array(UnsafeBufferPointer(start: times, count: Int(info.segments) + 1)),
      ]
      DispatchQueue.main.async { reply(manifest) }
    }
  }

  func segment(_ index: Int32, reply: @escaping FlutterResult) {
    queue.async { [self] in
      var part = JDVSegment()
      let status = jdv_read(mux, index, &part)
      guard status == 0 else {
        if status != -1 {
          NSLog("JellumeDV fragmentError=%d part=%d stage=%d code=%d seek=%d pictures=%d sound=%d firstUs=%lld lastUs=%lld",
                status, index, part.readStage, part.readStatus, part.sought,
                part.queuedVideo, part.queuedAudio, part.firstDelta, part.lastDelta)
        }
        DispatchQueue.main.async { reply(DolbyMuxPlugin.failure(status)) }
        return
      }
      defer { jdv_release_segment(&part) }
      if index == 0 {
        NSLog("JellumeDV rpus=%d output=8.1", part.rpus)
      }
      func write(_ track: String, _ bytes: UnsafeMutablePointer<UInt8>, _ header: Int32, _ total: Int32) throws {
        func save(_ start: Int, _ count: Int, _ file: String) throws {
          let data = Data(bytesNoCopy: bytes.advanced(by: start), count: count, deallocator: .none)
          try data.write(to: folder.appendingPathComponent(file), options: .atomic)
        }
        if index == 0 { try save(0, Int(header), "\(track).mp4") }
        try save(Int(header), Int(total - header), "\(track)\(index).m4s")
      }
      do {
        try write("v", part.video, part.videoInit, part.videoSize)
        if let audio = part.audio { try write("a", audio, part.audioInit, part.audioSize) }
        let cues = UnsafeBufferPointer(start: part.cues, count: Int(part.cueCount)).map {
          cue -> [Any] in
          [Int(cue.stream), Int(cue.startMs), Int(cue.durationMs),
           FlutterStandardTypedData(bytes: Data(bytes: cue.bytes, count: Int(cue.size)))]
        }
        let record: [String: Any] = [
          "video": Int(part.videoSize - part.videoInit), "audio": Int(part.audioSize - part.audioInit),
          "rpu": Int(part.rpus), "cues": cues, "sought": part.sought != 0,
        ]
        let video = index == 0 && part.rpus > 0 ? sourceFormat : nil
        DispatchQueue.main.async { [self] in
          if let video { displayFormat = video }
          reply(record)
        }
      } catch {
        DispatchQueue.main.async { reply(DolbyMuxPlugin.failure(-11)) }
      }
    }
  }
}
