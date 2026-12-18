import 'dart:async';
import 'package:jellume/core/api.dart';
import 'package:jellume/core/models.dart';
import 'package:jellume/core/state.dart';

const fixtureServer = Server(
  id: 'fixture',
  name: 'Fixture',
  address: 'https://fixture.invalid/proxy',
  protocol: 'jellyfin',
  userId: 'u',
  userName: 'fixture',
  token: 'synthetic',
  deviceId: 'device',
);
final library = MediaItem({
  'Id': 'movies',
  'Name': '电影',
  'Type': 'CollectionFolder',
  'CollectionType': 'movies',
});
MediaItem media(String id, {bool favorite = false}) => MediaItem({
  'Id': id,
  'Name': id,
  'Type': 'Movie',
  'ProductionYear': 2026,
  'RunTimeTicks': 600000000,
  'UserData': {'IsFavorite': favorite},
  'MediaSources': [
    {
      'Size': 1073741824,
      'MediaStreams': [
        {'Type': 'Video', 'Width': 1920, 'Height': 1080, 'RealFrameRate': 24},
      ],
    },
  ],
});

class FixtureApi extends MediaApi {
  FixtureApi() : super(fixtureServer);
  final List<({String kind, Json params, RequestScope scope})> calls = [];
  Future<MediaPage> Function(RequestScope)? onViews;
  Future<MediaPage> Function(Json, RequestScope)? onQuery;
  Future<Json> Function(RequestScope)? onFilters;
  @override
  Future<MediaPage> views(RequestScope scope) {
    calls.add((kind: 'views', params: {}, scope: scope));
    return onViews?.call(scope) ?? Future.value(MediaPage([library], 1));
  }

  @override
  Future<MediaPage> query(Json params, RequestScope scope) {
    calls.add((kind: 'query', params: params, scope: scope));
    return onQuery?.call(params, scope) ??
        Future.value(
          MediaPage([
            media('Alpha', favorite: params['Filters'] == 'IsFavorite'),
            media('Beta', favorite: params['Filters'] == 'IsFavorite'),
          ], 2),
        );
  }

  @override
  Future<MediaPage> resume(int start, RequestScope scope) {
    calls.add((kind: 'resume', params: {'StartIndex': start}, scope: scope));
    return Future.value(MediaPage([], 0));
  }

  @override
  Future<MediaPage> nextUp(int start, RequestScope scope) {
    calls.add((kind: 'next', params: {'StartIndex': start}, scope: scope));
    return Future.value(MediaPage([], 0));
  }

  @override
  Future<Json> filters(String parent, String types, RequestScope scope) {
    calls.add((
      kind: 'filters',
      params: {'ParentId': parent, 'IncludeItemTypes': types},
      scope: scope,
    ));
    return onFilters?.call(scope) ??
        Future.value({
          'Genres': ['科幻', '冒险'],
          'Tags': ['精选'],
          'Years': [2026, 2025],
        });
  }

  @override
  Future<void> favorite(String id, bool value, RequestScope scope) async {
    calls.add((
      kind: 'favorite',
      params: {'Id': id, 'value': value},
      scope: scope,
    ));
  }
}

class FixtureApp extends AppState {
  final FixtureApi fixture;
  FixtureApp(
    super.preferences,
    this.fixture, {
    super.supportsNetworkProxy,
    super.reports,
  }) {
    servers = [fixtureServer];
    activeId = fixtureServer.id;
    settings = {
      ...AppState.defaults,
      'showPreviewImage': false,
      'language': 'zh-Hans',
    };
  }
  @override
  MediaApi api(Server server) => fixture;
}

Future<void> drain() async {
  for (var i = 0; i < 10; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}
