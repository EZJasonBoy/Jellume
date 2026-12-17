part of 'settings.dart';

class _TvSettingsDetail extends StatefulWidget {
  const _TvSettingsDetail({
    super.key,
    required this.title,
    required this.sections,
  });
  final String title;
  final List<_SettingSection> sections;

  @override
  State<_TvSettingsDetail> createState() => _TvSettingsDetailState();
}

class _TvSettingsDetailState extends State<_TvSettingsDetail> {
  final _titleScroll = ScrollController();
  final firstSection = FocusNode(canRequestFocus: false);
  final activeSection = ValueNotifier(0);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && ModalRoute.isCurrentOf(context) == true) {
        firstSection.traversalDescendants.firstOrNull?.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _titleScroll.dispose();
    firstSection.dispose();
    activeSection.dispose();
    super.dispose();
  }

  Widget _contextRail(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FadingRailTitle(
          scroll: _titleScroll,
          child: Semantics(
            header: true,
            namesRoute: true,
            child: Text(
              widget.title,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: text.headlineLarge?.copyWith(fontWeight: FontWeight.w700),
            ),
          ),
        ),
        const SizedBox(height: 14),
        Flexible(
          child: ValueListenableBuilder<int>(
            valueListenable: activeSection,
            builder: (_, index, _) => Text(
              widget.sections[index].title ?? '',
              style: text.titleLarge?.copyWith(color: secondaryText(context)),
            ),
          ),
        ),
      ],
    );
  }

  Widget _section(BuildContext context, int index) {
    final section = widget.sections[index];
    return Focus(
      focusNode: index == 0 ? firstSection : null,
      canRequestFocus: false,
      onFocusChange: (focused) {
        if (focused) activeSection.value = index;
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (index > 0 && section.title != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Semantics(
                header: true,
                child: Text(
                  section.title!,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
            ),
          for (final (rowIndex, row) in section.rows.indexed) ...[
            if (rowIndex > 0) const SizedBox(height: 10),
            if (row is _AccentColorSetting)
              SettingsGroup(children: [row])
            else
              _TvSettingRow(child: row),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final content = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(flex: 4, child: _contextRail(context)),
        const SizedBox(width: 28),
        Expanded(
          flex: 6,
          child: ListView.separated(
            controller: _titleScroll,
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 20),
            itemCount: widget.sections.length,
            separatorBuilder: (_, _) => const SizedBox(height: 20),
            itemBuilder: _section,
          ),
        ),
      ],
    );
    return Scaffold(
      body: Ambient(
        settingsBackground: true,
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1280),
              child: FractionallySizedBox(
                widthFactor: .90,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 28),
                  child: content,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TvSettingRow extends StatelessWidget {
  const _TvSettingRow({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    child: TvFocusHighlight(
      radius: 22,
      child: SettingsGroup(
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 60),
            child: child,
          ),
        ],
      ),
    ),
  );
}
