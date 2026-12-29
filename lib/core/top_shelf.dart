import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../l10n/strings.dart';
import 'api.dart';
import 'artwork_cache.dart';
import 'models.dart';
import 'state.dart';

typedef _ShelfEntry = ({String id, String title, String url});

String? homeHeroArtwork(MediaApi api, MediaItem item) =>
    api.artwork(item, 'Backdrop', 1920) ?? api.artwork(item);

/// Publishes the same artwork used by the active server's home carousel.
class TopShelfPublisher {
  static const channel = MethodChannel('app.altriayu.jellume/top_shelf');

  TopShelfPublisher(this.app, {ArtworkCache? cache})
    : cache = cache ?? ArtworkCache.instance {
    app.addListener(_syncAccount);
    _syncAccount();
  }

  final AppState app;
  final ArtworkCache cache;
  String? _account;
  List<_ShelfEntry>? _entries;
  Future<bool>? _nativeAccount;
  int _generation = 0;
  bool _enabled = false, _initialized = false;

  void _syncAccount() {
    final active = app.active;
    final account = active == null ? null : app.api(active).artworkAccount;
    final enabled = app.flag('showPreviewImage');
    if (_initialized && account == _account && enabled == _enabled) return;
    _initialized = true;
    _account = account;
    _enabled = enabled;
    _entries = null;
    _generation++;
    _nativeAccount = _selectAccount(enabled ? account : null);
  }

  void publish(MediaApi api, List<MediaItem> heroes, AppStrings strings) {
    if (!_enabled || api.artworkAccount != _account) return;
    final entries = [
      for (final item in heroes)
        if (homeHeroArtwork(api, item) case final url?)
          (id: item.id, title: item.localizedDisplayTitle(strings), url: url),
    ].take(8).toList(growable: false);
    if (listEquals(entries, _entries)) return;
    _entries = entries;
    unawaited(_write(api, entries, ++_generation));
  }

  Future<void> _write(
    MediaApi api,
    List<_ShelfEntry> entries,
    int generation,
  ) async {
    final selected = await (_nativeAccount ??= _selectAccount(_account));
    if (generation != _generation) return;
    if (!selected) {
      _nativeAccount = null;
      _entries = null;
      return;
    }
    final images = <Map<String, Object>>[];
    final keys = <String>[];
    final cacheGeneration = cache.generation;
    for (final entry in entries) {
      try {
        final key = await cache.keyFor(entry.url, api.artworkAccount);
        if (generation != _generation) return;
        final image = await cache.load(
          entry.url,
          key,
          generation: cacheGeneration,
          headers: api.resourceHeaders(Uri.parse(entry.url)),
          approvedServer: api.approvedHttpServer,
        );
        if (generation != _generation) return;
        keys.add(key);
        images.add({'id': entry.id, 'title': entry.title, 'image': image});
      } catch (_) {
        if (generation != _generation) return;
      }
    }
    if (images.isEmpty && entries.isNotEmpty) {
      // Keep a valid snapshot for this account while artwork is unavailable.
      _entries = null;
      return;
    }
    var complete = false;
    try {
      final rejected = await channel.invokeListMethod<int>('publish', {
        'account': api.artworkAccount,
        'items': images,
      });
      if (generation != _generation || rejected == null) return;
      for (final index in rejected) {
        if (generation != _generation || cache.generation != cacheGeneration) {
          return;
        }
        await cache.invalidate(keys[index]);
      }
      complete = rejected.isEmpty && images.length == entries.length;
    } on PlatformException {
      // Retry this snapshot on the next publish.
    } on MissingPluginException {
      // A widget test or a build without the native extension.
    } finally {
      if (!complete && generation == _generation) _entries = null;
    }
  }

  Future<bool> _selectAccount(String? account) async {
    try {
      await channel.invokeMethod<void>('selectAccount', account);
      return true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  void dispose() {
    _generation++;
    app.removeListener(_syncAccount);
  }
}
