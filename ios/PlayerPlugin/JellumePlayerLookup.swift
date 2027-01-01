import AVFoundation

// Compiled in the video_player_avfoundation pod. Flutter platform calls and
// AVPlayerItem notifications are dispatched on the main thread.
extension VideoPlayerPlugin {
  public func jellumePlayer(id: Int64) -> AVPlayer? {
    MainActor.assumeIsolated { playersByIdentifier[id]?.player }
  }

  public func jellumeLayerItem(id: Int64) -> AVPlayerItem? {
    MainActor.assumeIsolated {
      guard let owner = playersByIdentifier[id], !(owner is TextureBasedVideoPlayer) else { return nil }
      return owner.player.currentItem
    }
  }

  public func jellumeReportFailure(of item: AVPlayerItem) {
    MainActor.assumeIsolated {
      let owner = playersByIdentifier.values.first { $0.player.currentItem === item }
      guard let owner, !(owner is TextureBasedVideoPlayer) else { return }
      owner.eventListener?.videoPlayerDidError(withMessage: "AVPlayerItemFailedToPlayToEndTime")
    }
  }
}
