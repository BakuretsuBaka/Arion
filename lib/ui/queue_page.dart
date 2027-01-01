import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/queue_summary.dart';
import '../core/track.dart';
import '../services/player.dart';
import '../services/settings.dart';
import '../services/user_library.dart';
import 'widgets/playback_position.dart';
import 'widgets/track_actions.dart' show SuggestionButton;
import 'widgets/track_tile.dart';
import '../l10n/tr.dart';

/// Now playing + up next, with drag to reorder and remove.
class QueuePage extends StatelessWidget {
  const QueuePage({super.key});

  /// The mark of a smart shuffle suggestion, and the choice to keep it.
  List<Widget> _suggestion(BuildContext context, PlayerService player, int at) {
    final song = player.trackAt(at);
    final user = context.read<UserLibrary>();
    final color = Theme.of(context).colorScheme.primary;
    final list = SuggestionButton.listFor(player, user, at);
    return [
      Tooltip(message: tr('Suggested by smart shuffle'), child: Icon(Icons.auto_awesome_rounded, size: 18, color: color)),
      if (player.playingContext?.kind == 'liked')
        IconButton(
          tooltip: tr('Add to Liked Songs'),
          icon: const Icon(Icons.add_circle_outline_rounded),
          onPressed: () {
            if (!user.isLiked(song)) user.toggleLike(song);
            player.keepSuggestion(song);
          },
        )
      else
        SuggestionButton(at: at),
      // Once added, the one minus is there to take it out again.
      if (player.isSuggested(at) && !(list?.trackIds.contains(song.id) ?? false))
        IconButton(
          tooltip: tr('Don’t suggest this'),
          icon: const Icon(Icons.remove_circle_outline_rounded),
          onPressed: () => player.turnDown(at),
        ),
    ];
  }

  /// Whether the song at [at] came from smart shuffle, and can be told so. One
  /// added to a playlist stays so; in Liked Songs the heart does that.
  bool _fromSmartShuffle(PlayerService player, int at) =>
      player.isSuggested(at) || player.isKeptSuggestion(at) && player.playingContext?.kind == 'playlist';

  void _clear(BuildContext context, PlayerService player, VoidCallback clear) {
    clear();
    if (!player.canUndoClear) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(tr('Queue cleared')),
        behavior: SnackBarBehavior.floating,
        persist: false,
        action: SnackBarAction(label: tr('Undo'), onPressed: player.undoClear),
      ));
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final totals = context.select<SettingsService, bool>((s) => s.queueTotals);
    final current = player.current;
    final upNextCount = player.upNextCount;
    final start = player.index + 1;
    final queued = player.queuedCount;
    final text = Theme.of(context).textTheme;

    // A reorderable run of the queue: [first] = its index in player.queue.
    Widget section(int first, int count) => SliverReorderableList(
          itemCount: count,
          // onReorderItem gives the final position (already adjusted).
          onReorderItem: (from, to) => player.move(first + from, first + to),
          itemBuilder: (context, i) {
            final t = player.trackAt(first + i);
            return ReorderableDelayedDragStartListener(
              key: ValueKey('${t.id}#${first + i}'),
              index: i,
              child: Material(
                type: MaterialType.transparency,
                child: TrackTile(
                  track: t,
                  swipeToQueue: false,
                  onTap: () => player.jumpTo(first + i),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    if (_fromSmartShuffle(player, first + i))
                      ..._suggestion(context, player, first + i)
                    else
                      IconButton(
                        tooltip: tr('Remove from queue'),
                        icon: const Icon(Icons.remove_circle_outline_rounded),
                        onPressed: () => player.removeAt(first + i),
                      ),
                    ReorderableDragStartListener(
                      index: i,
                      child: const Padding(padding: EdgeInsets.all(8), child: Icon(Icons.drag_handle_rounded)),
                    ),
                  ]),
                ),
              ),
            );
          },
        );
    // How long a song takes at the speed it plays; a remix's length has its own.
    Duration? heard(Track t) => t.remix != null || t.duration == null ? t.duration : t.duration! * (1 / player.speed);
    // Repeating, the album or playlist has no end to count down to. What was
    // added to the queue does: it is [endless] that says which this is.
    String summary(int first, int count, {bool endless = false}) => endless
        ? songCountText(count)
        : queueSummary(
            Iterable.generate(count, (i) => heard(player.trackAt(first + i))),
            countLabel: songCountText,
          );

    // What repeats never runs out: a sign for that where its time would be.
    Widget heading(String s, {String? details, bool forever = false, Widget? beside, Widget? trailing}) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 12, 4),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Flexible(child: Text(s, style: text.titleMedium?.copyWith(fontWeight: FontWeight.w800))),
                  if (beside != null) ...[const SizedBox(width: 8), beside],
                ]),
                if (details != null)
                  Text.rich(
                    TextSpan(text: details, children: [
                      if (forever) ...[
                        const TextSpan(text: ' · '),
                        WidgetSpan(
                          alignment: PlaceholderAlignment.middle,
                          child: Icon(Icons.all_inclusive_rounded,
                              size: (text.bodySmall?.fontSize ?? 12) * 1.35, color: text.bodySmall?.color, semanticLabel: tr('Repeats without end')),
                        ),
                      ],
                    ]),
                    style: text.bodySmall,
                  ),
              ]),
            ),
            ?trailing,
          ]),
        );

    // What's left of the song playing, counting down. A live station has no end.
    Widget? timeLeft() {
      if (!totals || current == null || current.isRadio) return null;
      final length = player.duration > Duration.zero ? player.duration : current.duration;
      if (length == null || length <= Duration.zero) return null;
      return PlaybackPosition<int>(
        project: (position) => (length - position).inMicroseconds.clamp(0, length.inMicroseconds) ~/ (player.clockRate * Duration.microsecondsPerSecond),
        builder: (_, seconds) => Text(
          formatDuration(Duration(seconds: seconds)),
          style: text.bodyMedium?.copyWith(color: text.bodySmall?.color, fontFeatures: const [FontFeature.tabularFigures()]),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: Text(tr('Queue')), centerTitle: true),
      body: CustomScrollView(slivers: [
        if (current != null) ...[
          SliverToBoxAdapter(
            child: heading(
              tr('Now playing'),
              beside: timeLeft(),
              trailing: _fromSmartShuffle(player, player.index)
                  ? Row(mainAxisSize: MainAxisSize.min, children: _suggestion(context, player, player.index))
                  : null,
            ),
          ),
          SliverToBoxAdapter(
            child: TrackTile(
              track: current,
              onTap: player.toggle,
              swipeToQueue: false,
              inPlaceOfLike: IconButton(
                tooltip: player.playingOrStarting ? tr('Pause') : tr('Play'),
                icon: Icon(player.playingOrStarting ? Icons.pause_rounded : Icons.play_arrow_rounded),
                onPressed: player.toggle,
              ),
            ),
          ),
        ],
        if (upNextCount == 0) SliverToBoxAdapter(child: heading(tr('Nothing up next'))),
        // Spotify: what you added to the queue plays first, then the rest of
        // the album/playlist.
        if (queued > 0) ...[
          SliverToBoxAdapter(
            child: heading(tr('Next in queue'),
                details: totals ? summary(start, queued) : null,
                trailing: TextButton(onPressed: () => _clear(context, player, player.clearQueued), child: Text(tr('Clear queue')))),
          ),
          section(start, queued),
        ],
        if (upNextCount > queued) ...[
          SliverToBoxAdapter(
            child: heading(
              player.playingFrom == null ? tr('Next up') : tr('Next from: {0}', [player.playingFrom]),
              details: totals ? summary(start + queued, upNextCount - queued, endless: player.repeat != LoopMode.off) : null,
              forever: player.repeat != LoopMode.off,
              trailing: TextButton(onPressed: () => _clear(context, player, player.clearUpNext), child: Text(tr('Clear'))),
            ),
          ),
          section(start + queued, upNextCount - queued),
        ],
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ]),
    );
  }
}
