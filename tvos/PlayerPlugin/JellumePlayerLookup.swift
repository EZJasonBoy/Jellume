import AVFoundation

// Built into the pinned video_player_tvos pod. Keep its registry access in one
// place so an upstream change is caught by the compiler.
extension VideoPlayerPlugin {
  public func jellumePlayer(id: Int64) -> AVPlayer? {
    playersByIdentifier[id]?.player
  }

  public func jellumeLayerItem(id: Int64) -> AVPlayerItem? {
    guard let owner = playersByIdentifier[id], !(owner is FVPTextureBasedVideoPlayer),
          let item = owner.player.currentItem else { return nil }
    // Platform views never request a BGRA pixel buffer. The native layer
    // handles per-frame display metadata as well as fit and cropping.
    item.appliesPerFrameHDRDisplayMetadata = true
    return item
  }

  public func jellumeReportFailure(of item: AVPlayerItem) {
    let owner = playersByIdentifier.values.first { $0.player.currentItem === item }
    owner?.eventListener?.videoPlayerDidError(withMessage: "AVPlayerItemFailedToPlayToEndTime")
  }
}
