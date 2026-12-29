part of 'browse.dart';

const librarySorts = {
  'SortName': '名称',
  'DateCreated': '添加日期',
  'ProductionYear': '年份',
  'PremiereDate': '首播日期',
  'CommunityRating': '评分',
  'CriticRating': '影评人评分',
  'DatePlayed': '播放日期',
  'PlayCount': '播放次数',
  'Runtime': '时长',
};

const _categories = {'Genres': '类型与风格', 'Tags': '标签', 'Years': '年份'};

String _separator(String key) => key == 'Years' ? ',' : '|';

Iterable<String> _selectedValues(Json filters, String key) =>
    string(filters[key]).split(_separator(key)).where((s) => s.isNotEmpty);

typedef _FilterOptions = Map<String, List<String>>;

Future<_FilterOptions> _fetchFilters(
  BuildContext context,
  Server server,
  MediaItem container,
  RequestScope scope,
) async {
  final json = await AppScope.read(context)
      .api(server)
      .filters(container.id, libraryTypes(container), scope);
  scope.check();
  // Normalize each response once. An absent key means the server supplied
  // no choices, which the mobile sheet distinguishes from a search miss.
  return {
    for (final key in _categories.keys)
      if (json[key] case List(isNotEmpty: true)) key: filterValues(json, key),
  };
}

List<String> filterValues(Json json, String key) =>
    (json[key] is List ? json[key] as List : [])
        .map((value) => value is Map ? value['Name'] : value)
        .where((value) => value is String || value is num)
        .map((value) => '$value')
        .where((s) => s.isNotEmpty)
        .toSet()
        .toList();

List<String> _matchingValues(List<String>? options, String query) {
  final values = options ?? const <String>[];
  if (query.isEmpty) return values;
  final search = query.toLowerCase();
  return values.where((value) => value.toLowerCase().contains(search)).toList();
}

Widget _filterSearchField(
  BuildContext context, {
  Key? key,
  required TextEditingController controller,
  required String label,
  required ValueChanged<String> onChanged,
}) {
  final field = TextField(
    key: key,
    controller: controller,
    decoration: InputDecoration(
      hintText: label,
      prefixIcon: const Icon(CupertinoIcons.search),
    ),
    onChanged: onChanged,
  );
  return TvMode.of(context)
      ? TvKeyboardTarget(
          key: key,
          label: label,
          controller: controller,
          onSubmitted: onChanged,
          child: field,
        )
      : field;
}

Future<T?> _browseOptions<T>(
  BuildContext context,
  BuildContext trigger,
  Widget child,
) => TvMode.of(context)
    ? showDialog<T>(
        context: context,
        useRootNavigator: false,
        useSafeArea: false,
        animationStyle: TvMode.animationStyleOf(context),
        builder: (_) => child,
      )
    : sheet<T>(context, child, trigger: trigger);

class _TvBrowsePanel extends StatelessWidget {
  const _TvBrowsePanel({
    required this.title,
    required this.subtitle,
    required this.child,
  });

  final String title, subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Ambient(
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, bounds) {
            final heading = Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.headlineMedium,
                  ),
                ),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium
                      ?.copyWith(color: secondaryText(context)),
                ),
              ],
            );
            final wide = bounds.maxWidth >= 640;
            return Padding(
              padding: EdgeInsets.symmetric(
                horizontal: bounds.maxWidth * .05,
                vertical: bounds.maxHeight * .035,
              ),
              child: Flex(
                direction: wide ? Axis.horizontal : Axis.vertical,
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: wide ? 24 : 12,
                children: [
                  if (wide) Expanded(flex: 2, child: heading) else heading,
                  Expanded(flex: wide ? 3 : 1, child: child),
                ],
              ),
            );
          },
        ),
      ),
    ),
  );
}

Widget _tvOption(Widget child) => Padding(
  padding: const EdgeInsets.only(bottom: 6),
  child: Glass(
    effect: GlassEffect.surface,
    radius: 12,
    padding: EdgeInsets.zero,
    child: child,
  ),
);

Widget _cancelButton(BuildContext context) => TextButton(
  onPressed: () => Navigator.pop(context),
  child: Text(context.tr('取消')),
);

typedef _BrowseSort = ({String field, String order});

Icon _sortIcon(String order) => Icon(
  order == 'Ascending' ? CupertinoIcons.arrow_up : CupertinoIcons.arrow_down,
);

class _SortSheet extends StatefulWidget {
  const _SortSheet({required this.title, required this.initial});
  final String title;
  final _BrowseSort initial;

  @override
  State<_SortSheet> createState() => _SortSheetState();
}

class _SortSheetState extends State<_SortSheet> {
  static const _orders = {'Ascending': '升序', 'Descending': '降序'};
  late String field = widget.initial.field;
  late String order = widget.initial.order;

  void _chooseField(String value) => setState(() => field = value);
  void _chooseOrder(String value) => setState(() => order = value);

  Widget _options(
    Map<String, String> labels,
    String choice,
    ValueChanged<String> select,
  ) => RadioGroup<String>(
    groupValue: choice,
    onChanged: (value) => select(value!),
    child: Column(
      children: [
        for (final entry in labels.entries)
          RadioListTile<String>(
            title: Text(context.tr(entry.value)),
            value: entry.key,
          ),
      ],
    ),
  );

  Widget _tvField(String key, String label) {
    final initial = key == widget.initial.field;
    return _tvOption(
      Builder(
        builder: (row) => ListTile(
          autofocus: initial,
          onFocusChange: (focused) {
            if (focused && initial) {
              Scrollable.ensureVisible(row, alignment: .5);
            }
          },
          selected: key == field,
          title: Text(context.tr(label)),
          trailing: key == field ? _sortIcon(order) : null,
          onTap: () => _chooseField(key),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final title = context.tr('排序方式');
    final done = FilledButton(
      onPressed: () => Navigator.pop(context, (field: field, order: order)),
      child: Text(context.tr('完成')),
    );
    if (TvMode.of(context)) {
      return _TvBrowsePanel(
        title: title,
        subtitle: widget.title,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final entry in librarySorts.entries)
                _tvField(entry.key, entry.value),
              Wrap(
                spacing: 8,
                children: [
                  for (final entry in _orders.entries)
                    ChoiceChip(
                      selected: entry.key == order,
                      label: Text(context.tr(entry.value)),
                      onSelected: (_) => _chooseOrder(entry.key),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              done,
              const SizedBox(height: 8),
              _cancelButton(context),
            ],
          ),
        ),
      );
    }
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SheetHeader(title),
          _options(librarySorts, field, _chooseField),
          const Divider(),
          _options(_orders, order, _chooseOrder),
          Padding(padding: const EdgeInsets.all(20), child: done),
        ],
      ),
    );
  }
}

class FilterSheet extends StatefulWidget {
  final Server server;
  final MediaItem container;
  final Json initial;
  const FilterSheet({
    super.key,
    required this.server,
    required this.container,
    required this.initial,
  });
  @override
  State<FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends State<FilterSheet> {
  final scope = RequestScope();
  final _searchRegion = FocusNode(canRequestFocus: false);
  final search = TextEditingController();
  String? expandedCategory;
  late Future<_FilterOptions> future = _load();
  late final selected = {
    for (final key in _categories.keys)
      key: _selectedValues(widget.initial, key).toSet(),
  };
  late bool favoritesOnly = widget.initial['Filters'] == 'IsFavorite';

  Future<_FilterOptions> _load() =>
      _fetchFilters(context, widget.server, widget.container, scope);

  void _focusFirstOption(FocusNode region) {
    if (!region.hasPrimaryFocus) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !region.hasPrimaryFocus ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      final first = region.traversalDescendants.firstOrNull;
      if (first != null) tvRequestFocus(first);
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && TvMode.of(context)) {
        _searchRegion.traversalDescendants.firstOrNull?.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    scope.cancel();
    _searchRegion.dispose();
    search.dispose();
    super.dispose();
  }

  FilterChip _choice(String key, String value) {
    final choices = selected[key]!;
    return FilterChip(
      key: ValueKey((key, value)),
      label: Text(value),
      selected: choices.contains(value),
      onSelected: (on) =>
          setState(() => on ? choices.add(value) : choices.remove(value)),
    );
  }

  List<Widget> _tvCategory(String key, List<String> values) {
    final searching = search.text.isNotEmpty;
    if (searching && values.isEmpty) return const [];
    final expanded = expandedCategory == key;
    final choices = selected[key]!;
    final heading = ListTile(
      title: Text(context.tr(_categories[key]!)),
      subtitle: choices.isEmpty
          ? null
          : Text(
              choices.join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
      trailing: searching
          ? null
          : Icon(
              expanded
                  ? CupertinoIcons.chevron_up
                  : CupertinoIcons.chevron_down,
            ),
      onTap: searching
          ? null
          : () => setState(() => expandedCategory = expanded ? null : key),
    );
    return [
      SliverToBoxAdapter(child: _tvOption(heading)),
      if (searching || expanded)
        if (values.isEmpty)
          SliverToBoxAdapter(child: Text(context.tr('服务器未提供选项')))
        else
          SliverPadding(
            padding: const EdgeInsetsDirectional.only(start: 16, bottom: 8),
            sliver: SliverList.builder(
              itemCount: values.length,
              itemBuilder: (_, index) => Align(
                alignment: AlignmentDirectional.centerStart,
                child: _choice(key, values[index]),
              ),
            ),
          ),
    ];
  }

  Widget _options(
    BuildContext context,
    AsyncSnapshot<_FilterOptions> snapshot,
  ) {
    final tv = TvMode.of(context);
    // FutureBuilder retains the old error while a retry is in flight.
    if (snapshot.connectionState != ConnectionState.done) {
      const loading = Padding(
        padding: EdgeInsets.all(40),
        child: CircularProgressIndicator(),
      );
      return tv ? const TvFocusHighlight(radius: 16, child: loading) : loading;
    }
    // Directional navigation can also return to the loading region after
    // the request completes. Follow its focus as well as the snapshot.
    final region = tv ? Focus.of(context) : null;
    if (region != null) _focusFirstOption(region);
    if (snapshot.hasError) {
      final failed = future;
      return FeedbackPane(
        title: context.tr('筛选加载失败'),
        message: readableError(snapshot.error!, context.strings),
        retry: () {
          if (!mounted || !identical(future, failed)) return;
          // Keep focus on the region while the button is replaced.
          if (region != null && region.hasFocus) region.requestFocus();
          setState(() {
            future = _load();
          });
        },
      );
    }
    final query = search.text;
    final options = snapshot.requireData;
    final values = {
      for (final key in _categories.keys)
        key: _matchingValues(options[key], query),
    };
    final favorite = CheckboxListTile(
      contentPadding: tv ? null : EdgeInsets.zero,
      value: favoritesOnly,
      title: Text(context.tr('仅看收藏')),
      onChanged: (value) => setState(() => favoritesOnly = value!),
    );
    if (tv) {
      return CustomScrollView(
        shrinkWrap: true,
        slivers: [
          SliverToBoxAdapter(child: _tvOption(favorite)),
          for (final entry in values.entries)
            ..._tvCategory(entry.key, entry.value),
          if (query.isNotEmpty &&
              values.values.every((options) => options.isEmpty))
            SliverToBoxAdapter(child: Text(context.tr('没有匹配的分类'))),
        ],
      );
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          favorite,
          for (final entry in _categories.entries) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                context.tr(entry.value),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final value in values[entry.key]!)
                  _choice(entry.key, value),
              ],
            ),
            if (!options.containsKey(entry.key))
              Text(
                context.tr('服务器未提供选项'),
                style: TextStyle(color: secondaryText(context)),
              ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final searchField = _filterSearchField(
      context,
      controller: search,
      label: context.tr('搜索选项'),
      onChanged: (_) => setState(() {}),
    );
    final options = FutureBuilder<_FilterOptions>(
      future: future,
      builder: _options,
    );
    final clear = TextButton(
      onPressed: () => setState(() {
        favoritesOnly = false;
        for (final values in selected.values) {
          values.clear();
        }
      }),
      child: Text(context.tr('清空')),
    );
    final apply = FilledButton(
      onPressed: () => Navigator.pop(context, <String, dynamic>{
        if (favoritesOnly) 'Filters': 'IsFavorite',
        for (final e in selected.entries)
          if (e.value.isNotEmpty) e.key: e.value.join(_separator(e.key)),
      }),
      child: Text(context.tr('应用筛选')),
    );
    if (TvMode.of(context)) {
      return _TvBrowsePanel(
        title: context.tr('筛选媒体'),
        subtitle: widget.container.localizedName(context.strings),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            Focus(focusNode: _searchRegion, child: searchField),
            Flexible(child: Focus(skipTraversal: true, child: options)),
            Wrap(spacing: 12, children: [apply, clear, _cancelButton(context)]),
          ],
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SheetHeader(context.tr('筛选媒体')),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: searchField,
        ),
        Flexible(child: options),
        Padding(
          padding: const EdgeInsets.all(20),
          child: OverflowBar(
            alignment: MainAxisAlignment.spaceBetween,
            overflowAlignment: OverflowBarAlignment.end,
            spacing: 8,
            overflowSpacing: 8,
            children: [clear, apply],
          ),
        ),
      ],
    );
  }
}
