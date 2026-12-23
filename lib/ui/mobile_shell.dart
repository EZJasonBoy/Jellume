import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as liquid;
// The package publishes resolved strip geometry, but its native edge signal
// distinguishes UIKit's strip from ordinary asymmetric screen insets.
// ignore: implementation_imports
import 'package:liquid_glass_widgets/src/widgets/surfaces/vertical_bar_regions.dart';
import 'package:material_ui/material_ui.dart';

import '../core/distribution.dart';
import '../core/models.dart';
import '../core/state.dart';
import '../core/top_shelf.dart';
import '../l10n/strings.dart';
import 'components.dart';
import 'home.dart';
import 'page_visibility.dart';
import 'report_dialog.dart';
import 'search_history.dart';
import 'servers.dart';
import 'settings.dart';
import 'tab_bar_glass.dart';
import 'theme.dart';
import 'tv_mode.dart';

part 'shell_navigation.dart';
part 'tv_shell_layout.dart';

// The order is persisted as defaultModule and shared by all navigation layouts.
enum _ShellTab {
  home('首页', CupertinoIcons.house),
  servers('服务器', CupertinoIcons.square_stack_3d_up),
  search('搜索', CupertinoIcons.search),
  history('记录', CupertinoIcons.clock, tvLabel: '观看记录'),
  settings('设置', CupertinoIcons.gear);

  const _ShellTab(this._label, this.icon, {String? tvLabel})
    : _tvLabel = tvLabel ?? _label;

  final String _label, _tvLabel;
  final IconData icon;

  String label(BuildContext context) =>
      context.tr(TvMode.of(context) ? _tvLabel : _label);

  static _ShellTab initial(AppState app) {
    if (app.active == null) return servers;
    final index = app.value('defaultModule').round();
    return values[index.clamp(0, values.length - 1)];
  }
}

class MobileShell extends StatefulWidget {
  final DistributionPolicy? distribution;
  const MobileShell({super.key, this.distribution});
  @override
  State<MobileShell> createState() => _MobileShellState();
}

class _MobileShellState extends State<MobileShell> {
  bool _promptScheduled = false;
  final _liveBackdrop = SnapshotController();
  late _ShellTab _selected;
  final _loaded = <_ShellTab>{};
  TopShelfPublisher? _topShelf;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = AppScope.read(context);
    if (_loaded.isEmpty) {
      _selected = _ShellTab.initial(app);
      _loaded.add(_selected);
    }
    if (TvMode.isAppleTv(context) && !identical(_topShelf?.app, app)) {
      _topShelf?.dispose();
      _topShelf = TopShelfPublisher(app);
      _loaded.add(_ShellTab.home);
    }
  }

  void _select(_ShellTab tab) => setState(() {
    _selected = tab;
    _loaded.add(tab);
  });

  @override
  void dispose() {
    _topShelf?.dispose();
    _liveBackdrop.dispose();
    super.dispose();
  }

  Widget _page(_ShellTab tab, Server? server, double bottomInset, bool tv) {
    if (!_loaded.contains(tab)) return const SizedBox.shrink();
    final active = tab == _selected;
    Key accountKey() =>
        ValueKey('${tab.name}/${server?.id}/${server?.token.hashCode}');

    final page = switch (tab) {
      _ShellTab.home => HomePage(
        bottomInset: bottomInset,
        key: accountKey(),
        server: server,
        active: active,
        topShelf: _topShelf,
        search: () => _select(_ShellTab.search),
      ),
      _ShellTab.servers => ServersPage(
        bottomInset: bottomInset,
        open: (_) => _select(_ShellTab.home),
      ),
      _ShellTab.search || _ShellTab.history => SearchHistoryPage(
        bottomInset: bottomInset,
        key: accountKey(),
        server: server,
        history: tab == _ShellTab.history,
        active: active,
      ),
      _ShellTab.settings => SettingsPage(
        bottomInset: bottomInset,
        distribution: widget.distribution,
      ),
    };
    return TickerMode(
      enabled: active,
      child: tv ? ExcludeFocus(excluding: !active, child: page) : page,
    );
  }

  void _scheduleReportPrompt(AppState app) {
    final reports = app.reports;
    final pending = reports?.previous;
    if (_promptScheduled ||
        reports == null ||
        pending == null ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    _promptScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (mounted &&
          ModalRoute.isCurrentOf(context) == true &&
          identical(pending, reports.previous)) {
        await requestReport(context, reports, pending);
      }
      _promptScheduled = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.select(context, (s) => (s.active, s.reports))!;
    _scheduleReportPrompt(app);
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.iOS ||
        TvMode.isTelevision(context)) {
      return _buildShell(context, app.active);
    }
    return ValueListenableBuilder(
      valueListenable: VerticalBarRegions.instance.edge,
      builder: (context, nativeEdge, _) {
        final bar = nativeEdge == null
            ? null
            : liquid.GlassVerticalBar.maybeOf(context);
        final matchesNativeStrip =
            bar != null &&
            bar.edge == nativeEdge &&
            bar.width >=
                liquid.GlassVerticalBarMetrics.controlExtent +
                    liquid.GlassVerticalBarMetrics.inset;
        return _buildShell(
          context,
          app.active,
          verticalBar: matchesNativeStrip ? bar : null,
        );
      },
    );
  }

  Widget _buildShell(
    BuildContext context,
    Server? server, {
    liquid.GlassVerticalBarData? verticalBar,
  }) {
    final tv = TvMode.of(context);
    final lightweight = TvMode.usesLightweightRendering(context);
    final useWidth = !tv && verticalBar == null;
    final showBottomBar = useWidth && MediaQuery.sizeOf(context).width < 700;
    final padding = MediaQuery.paddingOf(context).bottom;
    final tabBarBottom = padding + TabBarGlass.bottomGap;
    final bottomInset = showBottomBar
        ? tabBarBottom +
              TabBarGlass.height(MediaQuery.textScalerOf(context)) +
              2
        : padding;
    final liveLens =
        !lightweight &&
        Glass.shadersReady &&
        !MediaQuery.highContrastOf(context) &&
        !MediaQuery.disableAnimationsOf(context);
    late final bars = _ShellNavigation(_selected, _select, liveLens: liveLens);
    final tabContent = Stack(
      children: [
        IndexedStack(
          index: _selected.index,
          children: [
            for (final tab in _ShellTab.values)
              _page(tab, server, bottomInset, tv),
          ],
        ),
        if (showBottomBar)
          Positioned(
            left: 14,
            right: 14,
            bottom: tabBarBottom,
            child: bars.bottom(context),
          ),
      ],
    );
    final content = SafeArea(
      bottom: false,
      minimum: tv ? const EdgeInsets.fromLTRB(22, 10, 22, 10) : EdgeInsets.zero,
      child: tv
          ? _TvShellLayout(tab: _selected, onSelect: _select, child: tabContent)
          : Row(
              children: [
                if (useWidth && !showBottomBar) bars.rail(context),
                Expanded(key: const ValueKey('tab-content'), child: tabContent),
              ],
            ),
    );
    final scaffold = Scaffold(
      body: Ambient(
        contentBackground: _selected == _ShellTab.home && server != null,
        settingsBackground: _selected == _ShellTab.settings,
        child: Stack(
          fit: StackFit.expand,
          children: [
            content,
            if (verticalBar != null)
              // The content's SafeArea leaves this strip free. Anchor the bar
              // in the window so the package can follow either native edge.
              Positioned.fill(
                top: verticalBar.top,
                child: ClipRect(child: bars.vertical(context, verticalBar)),
              ),
          ],
        ),
      ),
    );
    // The static server list includes the live bottom bar. Cache them together
    // so the bar's own backdrop is present when the sheet samples the scene.
    if (lightweight) return scaffold;
    final cacheServerList =
        _selected == _ShellTab.servers &&
        liveLens &&
        Theme.of(context).platform == TargetPlatform.android;
    return SnapshotWidget(
      controller: cacheServerList
          ? NavigationActivity.of(context)?.sheetBackdrop ?? _liveBackdrop
          : _liveBackdrop,
      mode: SnapshotMode.permissive,
      autoresize: true,
      child: scaffold,
    );
  }
}
