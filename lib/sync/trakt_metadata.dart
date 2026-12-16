part of 'trakt_coordinator.dart';

enum TraktMatch {
  missingId,
  conflictingIds,
  missingRuntime,
  differentEdition,
  checking,
  unavailable,
  noPosition,
  matched,
  estimated,
  choose,
  server,
}

extension TraktMetadata on TraktCoordinator {
  /// Describe the same decision used by the play button, without another
  /// network request or exposing the server URL, item path or credentials.
  ({TraktMatch status, TraktMedia? media})? match(
    Server server,
    MediaItem item,
  ) {
    if (!resume ||
        !appliesTo(server) ||
        (item.type != 'Movie' && !item.isAvailableEpisode)) {
      return null;
    }
    final media = TraktMedia.fromItem(item);
    if (media == null) return (status: TraktMatch.missingId, media: null);
    final plan = _resolve(server, item);
    final status = switch (plan?.source) {
      null => TraktMatch.conflictingIds,
      TraktSource.incompatible when item.ticks <= 0 =>
        TraktMatch.missingRuntime,
      TraktSource.incompatible => TraktMatch.differentEdition,
      TraktSource.ask => TraktMatch.choose,
      TraktSource.trakt when plan!.needsRuntime => TraktMatch.estimated,
      TraktSource.trakt when (plan!.remote?.percent ?? 0) > 0 =>
        TraktMatch.matched,
      TraktSource.trakt => TraktMatch.noPosition,
      _ when (plan?.remote?.percent ?? 0) > 0 => TraktMatch.server,
      _ when _index == null && lastError != null => TraktMatch.unavailable,
      _ when _index == null => TraktMatch.checking,
      _ => TraktMatch.noPosition,
    };
    return (status: status, media: media);
  }
}
