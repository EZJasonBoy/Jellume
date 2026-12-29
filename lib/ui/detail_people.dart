part of 'detail.dart';

class PersonCard extends StatelessWidget {
  final Json person;
  final Server server;
  final double? shelfWidth;
  static double extent(BuildContext context, {double? shelfWidth}) {
    final scaler = MediaQuery.textScalerOf(context);
    final imageHeight = shelfWidth == null ? 78.0 : shelfWidth / 1.65;
    return imageHeight + 18 + 3 * scaler.scale(12) + 1.5 * scaler.scale(10);
  }

  const PersonCard({
    super.key,
    required this.person,
    required this.server,
    this.shelfWidth,
  });

  void _open(BuildContext context) {
    if (!context.mounted) return;
    final backdrop = context.findAncestorWidgetOfExactType<Ambient>()?.image;
    _openDetailBrowse(
      context,
      server,
      (_) => BrowsePage(
        server: server,
        title: string(person['Name']),
        backdrop: backdrop,
        params: {
          'PersonIds': person['Id'],
          'IncludeItemTypes': 'Movie,Series,BoxSet,MusicAlbum',
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.select(context, (s) => s.flag('showPreviewImage'))!;
    return PressableCard(
      onTap: () => _open(context),
      child: SizedBox(
        width: shelfWidth ?? 88,
        child: Column(
          crossAxisAlignment: shelfWidth == null
              ? CrossAxisAlignment.center
              : CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: shelfWidth ?? 78,
              height: shelfWidth == null ? 78 : shelfWidth! / 1.65,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(
                  shelfWidth == null ? 39 : 12,
                ),
                child: Artwork(
                  url:
                      app.flag('showPreviewImage') &&
                          person['PrimaryImageTag'] != null
                      ? app
                            .api(server)
                            .image(
                              string(person['Id']),
                              'Primary',
                              tag: person['PrimaryImageTag'],
                              width: shelfWidth == null
                                  ? 180
                                  : (shelfWidth! * 2).ceil(),
                            )
                      : null,
                  fallback: ColoredBox(
                    color: Theme.of(context)
                        .colorScheme
                        .surfaceContainerHighest,
                    child: const Icon(
                      CupertinoIcons.person,
                      color: Color(0xff8c9db8),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              string(person['Name']),
              maxLines: 2,
              textAlign: shelfWidth == null
                  ? TextAlign.center
                  : TextAlign.start,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 3),
            Text(
              string(person['Role'], string(person['Type'])),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10, color: secondaryText(context)),
            ),
          ],
        ),
      ),
    );
  }
}

void showPeople(BuildContext context, List<Json> people, Server server) {
  if (!_canOpenDetail(context, server)) return;
  final grid = GridView.builder(
    shrinkWrap: true,
    padding: const EdgeInsets.all(20),
    itemCount: people.length,
    gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
      maxCrossAxisExtent: 120,
      mainAxisExtent: PersonCard.extent(context),
      crossAxisSpacing: 12,
      mainAxisSpacing: 12,
    ),
    itemBuilder: (context, i) => PersonCard(person: people[i], server: server),
  );
  sheet(
    context,
    Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SheetHeader(context.tr('全部演职人员')),
        Flexible(
          child: Builder(
            builder: (context) => _watchDetailLogin(context, server)
                ? grid
                : Padding(
                    padding: const EdgeInsets.all(20),
                    child: Text(context.tr('操作已取消')),
                  ),
          ),
        ),
      ],
    ),
  );
}
