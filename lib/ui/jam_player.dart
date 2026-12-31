import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/track.dart';
import '../l10n/tr.dart';
import '../services/jam.dart';
import 'jam_sheet.dart';
import 'widgets/artwork.dart';
import 'widgets/jam_parts.dart';
import 'widgets/live_badge.dart';
import 'widgets/sheet_route.dart';
import 'widgets/track_actions.dart';

/// The queue button of the large player: in a Jam it also says how many are
/// in it, like Spotify's.
class QueueButton extends StatelessWidget {
  const QueueButton({super.key});

  @override
  Widget build(BuildContext context) {
    final count = context.select<JamService?, int?>((jam) => jam != null && jam.active ? jam.people.length : null);
    if (count == null) {
      return IconButton(tooltip: tr('Queue'), icon: const Icon(Icons.queue_music_rounded), onPressed: () => openQueue(context));
    }
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(right: 12),
      child: Tooltip(
        message: tr('Queue'),
        child: Material(
          color: scheme.primary.withValues(alpha: .2),
          borderRadius: BorderRadius.circular(18),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => openQueue(context),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.groups_rounded, size: 20),
                const SizedBox(width: 4),
                Text('$count', style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(width: 8),
                const Icon(Icons.queue_music_rounded, size: 22),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// A guest's large player: the song the host's device plays, with the same
/// controls as for your own.
class JamPlayerPage extends StatefulWidget {
  const JamPlayerPage({super.key});

  static Route<void>? _open;

  /// Opens it once, however often it is tapped.
  static void open(NavigatorState from) {
    final navigator = Navigator.of(from.context, rootNavigator: true);
    final current = _open;
    if (current != null && current.isActive && current.navigator == navigator) return;
    navigator.push(_open = SheetRoute(pageBuilder: (_, _, _) => const JamPlayerPage()));
  }

  @override
  State<JamPlayerPage> createState() => _JamPlayerPageState();
}

class _JamPlayerPageState extends State<JamPlayerPage> {
  double? _drag;
  bool _closing = false;

  void _close() {
    if (_closing) return;
    _closing = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final route = mounted ? ModalRoute.of(context) : null;
      if (route != null && route.isActive && !route.isFirst) Navigator.of(context).removeRoute(route);
    });
  }

  Widget _seekBar(JamService jam, JamTrack song) {
    final length = song.durationMs ?? 0;
    if (length <= 0) return const SizedBox(height: 24);
    final small = TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant, fontFeatures: const [FontFeature.tabularFigures()]);
    return JamPosition(builder: (context, position) {
      final at = (_drag ?? position.inMilliseconds.toDouble()).clamp(0.0, length.toDouble());
      return Column(children: [
        SliderTheme(
          data: SliderTheme.of(context).copyWith(trackHeight: 4, overlayShape: SliderComponentShape.noOverlay, thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6)),
          child: Slider(
            value: at,
            max: length.toDouble(),
            onChanged: jam.canControl ? (v) => setState(() => _drag = v) : null,
            onChangeEnd: (v) {
              // The song may have changed under the finger.
              if (jam.nowPlaying?.id == song.id) jam.seek(Duration(milliseconds: v.round()));
              setState(() => _drag = null);
            },
          ),
        ),
        const SizedBox(height: 8),
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text(formatDuration(Duration(milliseconds: at.round())), style: small),
          Text(formatDuration(Duration(milliseconds: length)), style: small),
        ]),
      ]);
    });
  }

  @override
  Widget build(BuildContext context) {
    final jam = context.watch<JamService>();
    final scheme = Theme.of(context).colorScheme;
    if (jam.role != JamRole.guest) {
      _close();
      return const Scaffold();
    }
    final now = jam.nowPlaying;
    final text = Theme.of(context).textTheme;
    final sheet = SheetRoute.of(context);
    final radio = now?.track?.isRadio ?? false;

    final controls = Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(now?.title ?? tr('Nothing is playing. Add a song!'),
                maxLines: 2, overflow: TextOverflow.ellipsis, style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
            if (now != null) ...[
              const SizedBox(height: 4),
              Text(now.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 16)),
            ],
          ]),
        ),
        if (now != null) JamHeart(now, size: 28),
      ]),
      const SizedBox(height: 20),
      if (radio) const Padding(padding: EdgeInsets.symmetric(vertical: 10), child: LiveStatus()) else if (now != null) _seekBar(jam, now),
      const SizedBox(height: 16),
      if (now != null)
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          IconButton(tooltip: tr('Previous'), iconSize: 40, onPressed: jam.canControl ? jam.previous : null, icon: const Icon(Icons.skip_previous_rounded)),
          const SizedBox(width: 16),
          SizedBox(
            width: 72,
            height: 72,
            child: FilledButton(
              style: FilledButton.styleFrom(shape: const CircleBorder(), padding: EdgeInsets.zero),
              onPressed: jam.canControl ? jam.toggle : null,
              child: Icon(jam.playing ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 44, semanticLabel: jam.playing ? tr('Pause') : tr('Play')),
            ),
          ),
          const SizedBox(width: 16),
          IconButton(tooltip: tr('Next'), iconSize: 40, onPressed: jam.hostAllowsControl ? jam.skip : null, icon: const Icon(Icons.skip_next_rounded)),
        ]),
      const SizedBox(height: 12),
      Row(children: [
        // Spotify's place for where the sound comes from.
        Expanded(
          child: Align(alignment: Alignment.centerLeft, child: TextButton.icon(
            style: TextButton.styleFrom(padding: EdgeInsets.zero, foregroundColor: jam.listenHere ? scheme.primary : scheme.onSurfaceVariant),
            onPressed: () => listenToJamHere(context, !jam.listenHere),
            icon: Icon(jam.listenHere ? Icons.headphones_rounded : Icons.headphones_outlined),
            label: Text(tr('Listen on this device'), maxLines: 1, overflow: TextOverflow.ellipsis),
          )),
        ),
        Transform.translate(offset: const Offset(12, 0), child: const QueueButton()),
      ]),
    ]);

    final cover = Container(
      decoration: BoxDecoration(
        borderRadius: coverCorners(context, 28),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: .45), blurRadius: 40, offset: const Offset(0, 16))],
      ),
      child: AspectRatio(aspectRatio: 1, child: Artwork(track: now?.track, url: now?.artUrl, radius: 28)),
    );

    // Pulled down with the finger, like the large player for your own songs.
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onVerticalDragUpdate: sheet == null ? null : (d) => sheet.pull(d.delta.dy),
      onVerticalDragCancel: sheet == null ? null : () => sheet.letGo(0),
      onVerticalDragEnd: sheet == null ? null : (d) => sheet.letGo(d.primaryVelocity ?? 0),
      child: Theme(
        data: Theme.of(context).copyWith(iconButtonTheme: IconButtonThemeData(style: IconButton.styleFrom(foregroundColor: scheme.onSurface))),
        child: Scaffold(
          appBar: AppBar(
            leading: IconButton(tooltip: tr('Close'), icon: const Icon(Icons.keyboard_arrow_down_rounded), onPressed: () => Navigator.pop(context)),
            centerTitle: true,
            title: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(jam.reconnecting ? tr('Reconnecting to the Jam…') : tr('PLAYING FROM'), style: TextStyle(fontSize: 11, letterSpacing: 1.2, color: scheme.onSurfaceVariant)),
              Text(jamTitle(jam), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
            ]),
            actions: [
              if (now?.track case final track?)
                IconButton(tooltip: tr('More'), icon: const Icon(Icons.more_vert_rounded), onPressed: () => showTrackActions(context, track))
              else
                const SizedBox(width: 48),
            ],
          ),
          body: SafeArea(
            child: LayoutBuilder(builder: (context, box) {
              final wide = box.maxWidth > 760;
              return Padding(
                padding: wide ? const EdgeInsets.all(40) : const EdgeInsets.fromLTRB(24, 8, 24, 16),
                child: wide
                    ? Row(children: [
                        Expanded(child: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 480), child: cover))),
                        const SizedBox(width: 48),
                        Expanded(child: Center(child: SingleChildScrollView(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 520), child: controls)))),
                      ])
                    : Column(children: [
                        Expanded(child: Center(child: cover)),
                        const SizedBox(height: 28),
                        controls,
                      ]),
              );
            }),
          ),
        ),
      ),
    );
  }
}
