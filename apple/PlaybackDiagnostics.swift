import AVFoundation
import AVKit
import Flutter
import OSLog
import VideoToolbox
#if os(tvOS)
import video_player_tvos
#else
import video_player_avfoundation
#endif

final class PlaybackDiagnostics {
  private weak var plugin: VideoPlayerPlugin?
  private let terminalErrors = NSMapTable<AVPlayerItem, NSError>.weakToStrongObjects()
  private let queue = DispatchQueue(label: "app.altriayu.jellume.avplayer-diagnostics", qos: .utility)
  private let log = Logger(subsystem: "app.altriayu.jellume", category: "AVPlayer")
  private var observer: NSObjectProtocol?
  private var displayOwner: Int64?
  #if os(tvOS)
  private var preparingDolby: String?
  private weak var displayManager: AVDisplayManager?
  #endif

  init(plugin: VideoPlayerPlugin?) {
    self.plugin = plugin
  }

  deinit {
    if let observer { NotificationCenter.default.removeObserver(observer) }
  }

  func register(with messenger: FlutterBinaryMessenger) {
    // The player plugins observe item.status and normal completion.
    // AVPlayer can also fail during playback without changing item.status.
    observer = NotificationCenter.default.addObserver(
      forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main
    ) { [weak self] note in
      guard let self, let item = note.object as? AVPlayerItem else { return }
      if let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError {
        self.terminalErrors.setObject(error, forKey: item)
      }
      self.plugin?.jellumeReportFailure(of: item)
    }

    let channel = FlutterMethodChannel(name: "app.altriayu.jellume/tvos_playback", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      let id = (call.arguments as? [String: Any])?["playerId"] as? NSNumber
      switch call.method {
      case "capabilities":
        // availableHDRModes distinguishes PQ, HLG and Dolby Vision. The newer
        // eligibleForHDRPlayback Boolean alone cannot make that distinction.
        let modes = AVPlayer.availableHDRModes
        let hls: Bool
        #if os(tvOS)
        if #available(tvOS 17.0, *) { hls = true } else { hls = false }
        #else
        hls = self.plugin != nil && AVPlayer.eligibleForHDRPlayback
        #endif
        result([
          "hevcHardware": VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC),
          "dolbyHls": hls,
          "hdr10": modes.contains(.hdr10),
          "hlg": modes.contains(.hlg),
          "dolbyVision": modes.contains(.dolbyVision),
        ])
      case "matchDisplay":
        #if os(tvOS)
        let matching = self.activeDisplay()?.isDisplayCriteriaMatchingEnabled
        #else
        let matching: Bool? = nil
        #endif
        if let id { self.matchDisplay(playerId: id.int64Value) }
        result(matching)
      case "releaseDisplay":
        if let id, self.displayOwner == id.int64Value {
          self.displayOwner = nil
          self.clearDisplay()
        }
        result(nil)
      case "diagnostics":
        guard let id,
              let player = self.plugin?.jellumePlayer(id: id.int64Value), let item = player.currentItem else {
          result(["available": false])
          return
        }
        let state = Self.snapshot(item: item, player: player, endError: self.terminalErrors.object(forKey: item))
        self.queue.async {
          let snapshot = state.merging(Self.logs(for: item)) { _, value in value }
          if let data = try? JSONSerialization.data(withJSONObject: snapshot, options: .sortedKeys),
             let json = String(data: data, encoding: .utf8) {
            self.log.notice("player=\(id.int64Value) \(json, privacy: .public)")
          }
          DispatchQueue.main.async { result(snapshot) }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  #if os(tvOS)
  private func activeDisplay() -> AVDisplayManager? {
    guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?.keyWindow,
          AVDisplayManager.instancesRespond(to: #selector(getter: AVDisplayManager.isDisplayCriteriaMatchingEnabled)),
          window.responds(to: #selector(getter: UIWindow.avDisplayManager)),
          let manager = window.avDisplayManager as AVDisplayManager?,
          manager.responds(to: #selector(setter: AVDisplayManager.preferredDisplayCriteria)) else { return nil }
    return manager
  }

  // AVPlayer validates the PQ variant against the current HDMI mode before
  // loading the init segment. On an SDR home screen this can fail with
  // -11868 before an AVPlayerItem can provide preferredDisplayCriteria.
  func prepareDolby(id: String, width: Int32, height: Int32, fps: Float,
                    completion: @escaping () -> Void) {
    guard #available(tvOS 17.0, *), let manager = activeDisplay(),
          manager.isDisplayCriteriaMatchingEnabled,
          AVPlayer.availableHDRModes.contains(.dolbyVision) else { return completion() }
    var format: CMVideoFormatDescription?
    let status = CMVideoFormatDescriptionCreate(
      allocator: kCFAllocatorDefault, codecType: kCMVideoCodecType_DolbyVisionHEVC,
      width: width, height: height, extensions: nil, formatDescriptionOut: &format)
    guard status == noErr, let format else { return completion() }
    preparingDolby = id
    displayOwner = nil
    displayManager = manager
    manager.preferredDisplayCriteria = AVDisplayCriteria(refreshRate: fps, formatDescription: format)
    NSLog("JellumeDV preparing=true width=%d height=%d", width, height)
    Task { @MainActor [weak self] in
      defer { completion() }
      // Allow for a deferred start and bound the wait for a slow HDMI sink.
      for i in 0..<100 {
        try? await Task.sleep(nanoseconds: 50_000_000)
        guard self?.preparingDolby == id else { return }
        if i >= 4 && !manager.isDisplayModeSwitchInProgress { break }
      }
      NSLog("JellumeDV switching=%@", String(manager.isDisplayModeSwitchInProgress))
    }
  }

  func cancelPreparation(id: String) {
    guard preparingDolby == id else { return }
    preparingDolby = nil
    clearDisplay()
  }

  private func clearDisplay() {
    if let manager = displayManager,
       manager.responds(to: #selector(setter: AVDisplayManager.preferredDisplayCriteria)) {
      manager.preferredDisplayCriteria = nil
    }
    displayManager = nil
  }
  #else
  // iOS presents HDR on the device's own display. HDMI criteria belong to tvOS.
  func prepareDolby(id: String, width: Int32, height: Int32, fps: Float,
                    completion: @escaping () -> Void) { completion() }
  func cancelPreparation(id: String) {}
  private func clearDisplay() {}
  #endif

  private func matchDisplay(playerId: Int64) {
    guard let item = plugin?.jellumeLayerItem(id: playerId) else { return }
    displayOwner = playerId
    let localDV = (item.asset as? AVURLAsset)?.url.lastPathComponent == "dolby.m3u8"
    #if os(tvOS)
    let prepared = localDV && preparingDolby != nil
    preparingDolby = nil
    #endif
    if localDV {
      NSLog("JellumeDV layerOutputs=%d perFrame=%@", item.outputs.count, String(item.appliesPerFrameHDRDisplayMetadata))
      if ProcessInfo.processInfo.environment["JELLUME_TV_ROUTE_TRACE"] == "1" {
        let start = item.currentTime().seconds
        for delay in [12, 30, 60, 80, 100, 120, 180] {
          DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(delay)) { [weak self, weak item] in
            guard let self, let item, self.displayOwner == playerId,
                  let player = self.plugin?.jellumePlayer(id: playerId), player.currentItem === item else { return }
            let now = item.currentTime()
            let end = item.loadedTimeRanges.map { $0.timeRangeValue }
              .first(where: { $0.containsTime(now) })?.end.seconds ?? now.seconds
            let event = item.accessLog()?.events.last
            NSLog("JellumeDV elapsed=%d playing=%@ advanced=%.1f buffered=%.1f stalls=%d drops=%d",
                  delay, String(player.timeControlStatus == .playing), now.seconds - start,
                  max(0, end - now.seconds), event?.numberOfStalls ?? 0, event?.numberOfDroppedVideoFrames ?? 0)
          }
        }
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self, weak item] in
        guard let self, let item, self.displayOwner == playerId,
              let player = self.plugin?.jellumePlayer(id: playerId), player.currentItem === item else { return }
        // A source declaration is separate from a frame in the real output layer.
        func ready(_ layer: CALayer) -> Bool {
          if let output = layer as? AVPlayerLayer, output.player === player { return output.isReadyForDisplay }
          return layer.sublayers?.contains(where: ready) ?? false
        }
        let displayed = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
          .contains { $0.keyWindow.map { ready($0.layer) } == true }
        let active = item.status == .readyToPlay && player.timeControlStatus == .playing
        #if os(tvOS)
        NSLog("JellumeDV layerReady=%@ playing=%@ criteria=%@", String(displayed), String(active),
              String(self.displayManager?.preferredDisplayCriteria != nil))
        #else
        NSLog("JellumeDV layerReady=%@ playing=%@", String(displayed), String(active))
        #endif
        if let group = item.asset.mediaSelectionGroup(forMediaCharacteristic: .audible) {
          let audio = item.currentMediaSelection.selectedMediaOption(in: group)
          NSLog("JellumeDV audioSelected=%@ playable=%@", String(audio != nil), String(audio?.isPlayable == true))
          // Some outputs accept the video while rejecting every option in
          // the audio group. Let the session retry the same track as AAC.
          // An absent or not-yet-loaded group alone is inconclusive.
          if !group.options.isEmpty && group.options.allSatisfy({ !$0.isPlayable }) {
            self.plugin?.jellumeReportFailure(of: item)
          }
        }
      }
    }
    #if os(tvOS)
    Task { @MainActor [weak self] in
      guard let manager = self?.activeDisplay() else { return }
      if localDV {
        NSLog("JellumeDV matchEnabled=%@ dvAvailable=%@", String(manager.isDisplayCriteriaMatchingEnabled),
              String(AVPlayer.availableHDRModes.contains(.dolbyVision)))
      }
      guard !prepared, manager.isDisplayCriteriaMatchingEnabled,
            let criteria = try? await item.asset.load(.preferredDisplayCriteria),
            let self, self.displayOwner == playerId,
            self.plugin?.jellumePlayer(id: playerId)?.currentItem === item else { return }
      self.displayManager = manager
      manager.preferredDisplayCriteria = criteria
    }
    #endif
  }

  private static func logs(for item: AVPlayerItem) -> [String: Any] {
    let errorLog = item.errorLog()?.events.suffix(6).map { event in
      ["domain": safeDomain(event.errorDomain), "code": event.errorStatusCode] as [String: Any]
    } ?? []
    let accessLog = item.accessLog()?.events.suffix(3).map { event in
      [
        "requests": event.numberOfMediaRequests, "stalls": event.numberOfStalls,
        "droppedFrames": event.numberOfDroppedVideoFrames, "bytes": event.numberOfBytesTransferred,
        "observedBps": finite(event.observedBitrate), "indicatedBps": finite(event.indicatedBitrate),
        "startupSeconds": finite(event.startupTime),
      ] as [String: Any]
    } ?? []
    return ["errorLog": errorLog, "accessLog": accessLog]
  }

  // Player and item track properties must be read on the player notification
  // queue (main). Only log collection, which AVFoundation may block, runs off it.
  private static func snapshot(item: AVPlayerItem, player: AVPlayer, endError: NSError?) -> [String: Any] {
    var trackLoadError: NSError?
    let trackStatus = item.asset.statusOfValue(forKey: "tracks", error: &trackLoadError)
    var snapshot: [String: Any] = [
      "available": true, "itemStatus": item.status.rawValue, "playerStatus": player.status.rawValue,
      "videoOutputs": item.outputs.filter { $0 is AVPlayerItemVideoOutput }.count,
      "usesHDRMetadata": item.appliesPerFrameHDRDisplayMetadata,
      "timeControlStatus": player.timeControlStatus.rawValue, "positionSeconds": finite(item.currentTime().seconds),
      "presentationWidth": finite(Double(item.presentationSize.width)),
      "presentationHeight": finite(Double(item.presentationSize.height)),
      "assetTracksStatus": trackStatus.rawValue,
      "itemError": errorChain(item.error), "playerError": errorChain(player.error),
      "assetTracksError": errorChain(trackLoadError), "failedToPlayToEnd": errorChain(endError),
    ]
    // Do not trigger network loads for diagnostics. Failed and HLS items may
    // expose no tracks. Keep reported server metadata separate from these facts.
    if trackStatus == .loaded || item.status == .readyToPlay {
      snapshot["tracks"] = item.tracks.prefix(12).map { current -> [String: Any] in
        var fields: [String: Any] = ["enabled": current.isEnabled, "currentFps": finite(Double(current.currentVideoFrameRate))]
        guard let track = current.assetTrack else { return fields }
        fields["id"] = track.trackID
        if track.statusOfValue(forKey: "nominalFrameRate", error: nil) == .loaded {
          fields["fps"] = finite(Double(track.nominalFrameRate))
        }
        if track.statusOfValue(forKey: "estimatedDataRate", error: nil) == .loaded {
          fields["estimatedBps"] = finite(Double(track.estimatedDataRate))
        }
        if track.statusOfValue(forKey: "formatDescriptions", error: nil) == .loaded {
          fields["formats"] = (track.formatDescriptions as! [CMFormatDescription]).prefix(3).map(format)
        }
        return fields
      }
    }
    if let asset = item.asset as? AVURLAsset, asset.statusOfValue(forKey: "variants", error: nil) == .loaded {
      snapshot["advertisedVariants"] = asset.variants.prefix(6).map { variant -> [String: Any] in
        var fields: [String: Any] = [:]
        fields["peakBps"] = variant.peakBitRate.map(finite)
        if let video = variant.videoAttributes {
          fields["codecs"] = video.codecTypes.map(fourCC)
          fields["width"] = finite(Double(video.presentationSize.width))
          fields["height"] = finite(Double(video.presentationSize.height))
          fields["fps"] = video.nominalFrameRate.map(finite)
          fields["videoRange"] = [AVVideoRange.pq: "PQ", .hlg: "HLG", .sdr: "SDR"][video.videoRange] ?? "other"
        }
        return fields
      }
    }
    return snapshot
  }

  private static func finite(_ value: Double) -> Double {
    value.isFinite ? value : -1
  }

  private static func errorChain(_ error: Error?) -> [[String: Any]] {
    var next = error as NSError?
    var chain: [[String: Any]] = []
    while let current = next, chain.count < 8 {
      chain.append(["domain": safeDomain(current.domain), "code": current.code])
      next = current.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    return chain
  }

  private static func safeDomain(_ domain: String) -> String {
    switch domain {
    case AVFoundationErrorDomain, NSOSStatusErrorDomain, NSURLErrorDomain, NSCocoaErrorDomain, NSPOSIXErrorDomain,
         "CoreMediaErrorDomain", "CoreVideoErrorDomain", "VideoToolboxErrorDomain",
         "kCFErrorDomainCFNetwork", "HTTP", "HTTPErrorDomain":
      return domain
    default: return "other"
    }
  }

  private static func fourCC(_ value: FourCharCode) -> String {
    let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
    guard bytes.allSatisfy({ (32...126).contains($0) }) else { return String(format: "%08x", value) }
    return String(decoding: bytes, as: UTF8.self)
  }

  private static func format(_ description: CMFormatDescription) -> [String: Any] {
    let type = CMFormatDescriptionGetMediaType(description)
    var fields: [String: Any] = [
      "mediaType": fourCC(type), "codec": fourCC(CMFormatDescriptionGetMediaSubType(description)),
    ]
    if type == kCMMediaType_Audio, let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
      fields["channels"] = asbd.mChannelsPerFrame
      fields["sampleRate"] = finite(asbd.mSampleRate)
    }
    guard type == kCMMediaType_Video else { return fields }
    let size = CMVideoFormatDescriptionGetDimensions(description)
    fields["width"] = size.width
    fields["height"] = size.height
    guard let ext = CMFormatDescriptionGetExtensions(description) as NSDictionary? else { return fields }
    for (label, key) in [
      ("primaries", kCVImageBufferColorPrimariesKey), ("transfer", kCVImageBufferTransferFunctionKey),
      ("matrix", kCVImageBufferYCbCrMatrixKey),
    ] {
      if let name = ext[key] as? String {
        let known = ["ITU_R_2020", "ITU_R_709_2", "ITU_R_2100_HLG", "SMPTE_ST_2084_PQ",
                     "P3_D65", "ITU_R_601_4", "SMPTE_C", "sRGB", "Linear", "DCI_P3"]
        fields[label] = known.contains(name) ? name : "other"
      }
    }
    fields["bitsPerComponent"] = ext[kCMFormatDescriptionExtension_BitsPerComponent] as? NSNumber
    fields["masteringDisplayMetadata"] = ext[kCMFormatDescriptionExtension_MasteringDisplayColorVolume] != nil
    fields["contentLightMetadata"] = ext[kCMFormatDescriptionExtension_ContentLightLevelInfo] != nil
    if let atoms = ext[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms] as? [String: Data],
       let config = atoms["dvcC"] ?? atoms["dvvC"] ?? atoms["dvwC"], config.count >= 5 {
      fields["dvProfile"] = config[2] >> 1
      fields["dvLevel"] = ((config[2] & 1) << 5) | (config[3] >> 3)
      fields["dvBaseLayerCompatibility"] = config[4] >> 4
    }
    return fields
  }
}
