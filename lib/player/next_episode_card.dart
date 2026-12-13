import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/models.dart';
import '../l10n/strings.dart';
import '../ui/playback_glass.dart';

class NextEpisodeCard extends StatefulWidget {
  const NextEpisodeCard({
    super.key,
    required this.next,
    required this.onPlay,
    required this.onCancel,
  });
  final MediaItem next;
  final VoidCallback onPlay, onCancel;
  @override
  State<NextEpisodeCard> createState() => _NextEpisodeCardState();
}

class _NextEpisodeCardState extends State<NextEpisodeCard> {
  final _playFocus = FocusNode(debugLabel: 'Play next episode');
  int seconds = 10;
  late final Timer _timer;
  @override
  void initState() {
    super.initState();
    _playFocus.requestFocus();
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (timer.tick >= 10) {
        _finish(widget.onPlay);
      } else {
        setState(() => seconds = 10 - timer.tick);
      }
    });
  }

  void _finish(VoidCallback action) {
    if (!_timer.isActive) return;
    _timer.cancel();
    action();
  }

  @override
  void dispose() {
    _timer.cancel();
    _playFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      const Positioned.fill(child: ModalBarrier(dismissible: false)),
      SafeArea(
        minimum: const EdgeInsets.all(16),
        child: Align(
          alignment: Alignment.bottomRight,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: PlaybackGlass.controls(
              radius: 24,
              padding: const EdgeInsets.all(18),
              child: SingleChildScrollView(
                child: FocusScope(
                  autofocus: true,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        context.tr('下一集 · {0}', [widget.next.episodeCode]),
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(color: Colors.white),
                      ),
                      Text(
                        widget.next.localizedName(context.strings),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        context.tr('{0} 秒后自动播放', [seconds]),
                        style: const TextStyle(color: Colors.white70),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 12,
                        runSpacing: 6,
                        children: [
                          FilledButton(
                            focusNode: _playFocus,
                            onPressed: () => _finish(widget.onPlay),
                            child: Text(context.tr('立即播放')),
                          ),
                          TextButton(
                            style: TextButton.styleFrom(
                              foregroundColor: Colors.white,
                            ),
                            onPressed: () => _finish(widget.onCancel),
                            child: Text(context.tr('取消')),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ],
  );
}
