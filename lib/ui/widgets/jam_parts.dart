import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../l10n/tr.dart';
import '../../services/jam.dart';
import '../../services/user_library.dart';
import '../jam_sheet.dart';
import '../../core/track.dart';
import 'track_actions.dart';

/// What the Jam is called here: by its host's name, where they gave one.
String jamTitle(JamService jam) => jam.role == JamRole.host
    ? tr('Your Jam')
    : jam.hostName.isEmpty ? tr('Jam') : tr('{0}’s Jam', [jam.hostName]);

/// Plays the Jam's music on this device too, or stops that.
void listenToJamHere(BuildContext context, bool on) {
  context.read<JamService>().setListenHere(on);
  toast(context, on ? tr('The Jam plays on this device too') : tr('The music only plays on the host’s device.'));
}

/// Someone in the Jam: the picture they picked, else the first letter of their
/// name, on a colour that is always theirs.
class JamAvatar extends StatelessWidget {
  JamAvatar(JamPerson person, {super.key, this.size = 24})
      : name = person.named ? person.name : '',
        seed = person.name,
        picture = person.picture;

  /// Empty for someone who gave none.
  final String name;

  /// What the colour is made from.
  final String seed;
  final Uint8List? picture;
  final double size;

  @override
  Widget build(BuildContext context) {
    if (picture case final bytes?) {
      return ClipOval(
        child: Image.memory(bytes, width: size, height: size, fit: BoxFit.cover, gaplessPlayback: true, errorBuilder: (_, _, _) => _letter()),
      );
    }
    return _letter();
  }

  Widget _letter() {
    final sum = seed.runes.fold(7, (int h, c) => (h * 31 + c) & 0xffffff);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(shape: BoxShape.circle, color: HSLColor.fromAHSL(1, (sum % 360).toDouble(), .55, .42).toColor()),
      child: name.isEmpty
          ? Icon(Icons.person_rounded, size: size * .65, color: Colors.white)
          : Text(
              String.fromCharCode(name.runes.first).toUpperCase(),
              textScaler: TextScaler.noScaling,
              style: TextStyle(color: Colors.white, fontSize: size * .5, height: 1, fontWeight: FontWeight.w700),
            ),
    );
  }
}

/// Everyone in the Jam in a row, each a little over the one before.
class JamAvatars extends StatelessWidget {
  const JamAvatars(this.people, {super.key, this.size = 24, this.most = 4});
  final List<JamPerson> people;
  final double size;

  /// More than this are a number.
  final int most;

  @override
  Widget build(BuildContext context) {
    final shown = people.take(most).toList(), more = people.length - shown.length;
    final step = size * .72;
    return Semantics(
      label: '${tr('In the Jam')}: ${people.map((p) => p.name).where((name) => name.isNotEmpty).join(', ')}',
      child: ExcludeSemantics(
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(
            width: shown.isEmpty ? 0 : size + step * (shown.length - 1),
            height: size,
            child: Stack(children: [
              for (final (i, person) in shown.indexed) Positioned(left: step * i, child: JamAvatar(person, size: size)),
            ]),
          ),
          if (more > 0)
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: Text('+$more', style: TextStyle(fontSize: size * .5, fontWeight: FontWeight.w600)),
            ),
        ]),
      ),
    );
  }
}

/// The line on top of the small player while a Jam is on: whose it is and who
/// is in it. Opens the Jam's queue.
class JamStrip extends StatelessWidget {
  const JamStrip({super.key});

  @override
  Widget build(BuildContext context) {
    final jam = context.watch<JamService>();
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.primary.withValues(alpha: .16),
      child: InkWell(
        onTap: () => showJamSheet(context),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          child: Row(children: [
            Icon(Icons.groups_rounded, size: 18, color: scheme.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                jam.reconnecting ? tr('Reconnecting to the Jam…') : jamTitle(jam),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ),
            const SizedBox(width: 8),
            JamAvatars(jam.people, size: 22),
          ]),
        ),
      ),
    );
  }
}

/// Keeps a guest's view of the host's place in the song going.
class JamPosition extends StatefulWidget {
  const JamPosition({super.key, required this.builder});
  final Widget Function(BuildContext context, Duration position) builder;

  @override
  State<JamPosition> createState() => _JamPositionState();
}

class _JamPositionState extends State<JamPosition> {
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final jam = context.watch<JamService>();
    final moves = jam.playing && !jam.reconnecting && TickerMode.valuesOf(context).enabled;
    if (moves != (_timer != null)) {
      _timer?.cancel();
      _timer = moves ? Timer.periodic(const Duration(milliseconds: 500), (_) => setState(() {})) : null;
    }
    return RepaintBoundary(child: widget.builder(context, jam.position));
  }
}

/// Where the Jam's song is, and for a guest who may, a way to another place.
class JamSeekBar extends StatefulWidget {
  const JamSeekBar({super.key});

  @override
  State<JamSeekBar> createState() => _JamSeekBarState();
}

class _JamSeekBarState extends State<JamSeekBar> {
  double? _drag;

  @override
  Widget build(BuildContext context) {
    final jam = context.watch<JamService>();
    final song = jam.nowPlaying;
    final length = song?.durationMs ?? 0;
    if (length <= 0) return const SizedBox(height: 24);
    final small = TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant, fontFeatures: const [FontFeature.tabularFigures()]);
    return JamPosition(builder: (context, position) {
      final at = (_drag ?? position.inMilliseconds.toDouble()).clamp(0.0, length.toDouble());
      return Column(mainAxisSize: MainAxisSize.min, children: [
        SliderTheme(
          data: SliderTheme.of(context).copyWith(trackHeight: 4, overlayShape: SliderComponentShape.noOverlay, thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6)),
          child: Slider(
            value: at,
            max: length.toDouble(),
            onChanged: jam.canControl ? (v) => setState(() => _drag = v) : null,
            onChangeEnd: (v) {
              // The song may have changed under the finger.
              if (jam.nowPlaying?.id == song?.id) jam.seek(Duration(milliseconds: v.round()));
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
}

/// The heart for a guest: the song goes to your Liked Songs, one of the host's
/// own files as a copy.
class JamHeart extends StatelessWidget {
  const JamHeart(this.song, {super.key, this.size});
  final JamTrack song;
  final double? size;

  @override
  Widget build(BuildContext context) {
    if (song.track case final track?) return LikeButton(track: track, size: size);
    final jam = context.watch<JamService>();
    // The hearts follow what you like and unlike elsewhere.
    context.watch<UserLibrary?>();
    if (!song.file || !jam.canShareFiles) return const SizedBox.shrink();
    if (jam.working.contains(song.id)) {
      return const Padding(
        padding: EdgeInsets.all(12),
        child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }
    final done = jam.isSaved(song);
    return IconButton(
      tooltip: done ? tr('Saved to your library') : tr('Save to your library'),
      iconSize: size,
      icon: Icon(done ? Icons.favorite_rounded : Icons.favorite_border_rounded, color: done ? Theme.of(context).colorScheme.primary : null),
      onPressed: done
          ? null
          : () async {
              final ok = await jam.saveSong(song);
              if (context.mounted) toast(context, ok ? tr('Saved to your library') : tr('Couldn’t get that song'));
            },
    );
  }
}
