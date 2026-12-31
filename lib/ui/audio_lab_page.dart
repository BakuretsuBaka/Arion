import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/errors.dart';
import '../core/remix.dart';
import '../core/track.dart';
import '../l10n/tr.dart';
import '../services/library.dart';
import '../services/player.dart';
import '../services/user_library.dart';
import 'playlist_actions.dart' show pickPhoto;
import 'widgets/artwork.dart';
import 'widgets/playback_position.dart';
import 'widgets/track_actions.dart' show LikeButton, showAddToPlaylist, toast;
import 'widgets/track_tile.dart';
import 'widgets/audio_lab_icon.dart';
import 'widgets/mini_player.dart';
import 'widgets/tab_shell.dart';

/// Whether [t] is a song Audio Lab can work from.
bool canRemix(Track t) => !t.isRadio && !t.isPodcast && !t.fromJamHost && t.openedFile == null && t.isPlayable;

/// Opens the editor: a new remix of [track], or [track] itself when it already
/// is one.
Future<void> openInAudioLab(BuildContext context, Track track) {
  final user = context.read<UserLibrary>();
  final library = context.read<LibraryService>();
  final Track original;
  final Track? remix;
  if (track.remix != null) {
    remix = user.stored(track.id) ?? track;
    original = remix.remix!.source;
  } else {
    remix = null;
    // As saved, not pointed at a download: a remix keeps where the song is from.
    original = track.isLocal ? library.byId(track.id) ?? track : user.stored(track.id) ?? track;
  }
  return wholeScreen(context).push(MaterialPageRoute(builder: (_) => RemixEditor(original: original, remix: remix)));
}

/// The starting points; each leaves the cuts and fades as they are.
List<(String, RemixFx)> remixPresets() => [
  (tr('Nightcore'), const RemixFx(speed: 1.25, preservePitch: false)),
  (tr('Slowed'), const RemixFx(speed: 0.85, preservePitch: false)),
  (tr('Slowed + Reverb'), const RemixFx(speed: 0.85, preservePitch: false, reverb: 0.5, decay: 0.6)),
  (tr('Sped Up'), const RemixFx(speed: 1.2)),
  (tr('Bass Boosted'), const RemixFx(bass: 8)),
];

RemixFx _withPreset(RemixFx fx, RemixFx preset) =>
    preset.copyWith(trimStart: fx.trimStart, trimEnd: () => fx.trimEnd, fadeIn: fx.fadeIn, fadeOut: fx.fadeOut);

/// Audio Lab: your remixes, and a way to make another.
class AudioLabPage extends StatelessWidget {
  const AudioLabPage({super.key});

  @override
  Widget build(BuildContext context) {
    final user = context.watch<UserLibrary>();
    final library = context.watch<LibraryService>();
    final remixes = [for (final t in user.remixes.reversed) library.resolveForDisplay(t)];
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(tr('Audio Lab'))),
      bottomNavigationBar: const MiniPlayer(),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                icon: const Icon(Icons.add_rounded),
                label: Text(tr('New remix')),
                onPressed: () => wholeScreen(context).push(MaterialPageRoute(builder: (_) => const _PickSong())),
              ),
            ),
          ),
          if (remixes.isEmpty)
            Padding(
              padding: const EdgeInsets.all(32),
              child: Text(
                tr('Change the speed, pitch and sound of a song from your library, and keep the result as a song of its own. The original stays as it is.'),
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
            ),
          for (final (i, t) in remixes.indexed)
            TrackTile(
              track: t,
              onTap: () => context.read<PlayerService>().playQueue(remixes, start: i),
              action: IconButton(
                tooltip: tr('Edit in Audio Lab'),
                icon: const AudioLabIcon(),
                onPressed: () => openInAudioLab(context, t),
              ),
            ),
        ],
      ),
    );
  }
}

class _PickSong extends StatefulWidget {
  const _PickSong();

  @override
  State<_PickSong> createState() => _PickSongState();
}

class _PickSongState extends State<_PickSong> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final library = context.watch<LibraryService>();
    final wanted = _query.trim().toLowerCase();
    final songs = [
      for (final t in library.tracks)
        if (t.remix == null && canRemix(t) && (wanted.isEmpty || '${t.title} ${t.artist} ${t.album}'.toLowerCase().contains(wanted))) t,
    ];
    return Scaffold(
      appBar: AppBar(title: Text(tr('Choose a song'))),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: TextField(
            decoration: InputDecoration(prefixIcon: const Icon(Icons.search_rounded), hintText: tr('Search your library')),
            onChanged: (v) => setState(() => _query = v),
          ),
        ),
        Expanded(
          child: songs.isEmpty
              ? Center(child: Text(tr('No songs here')))
              : ListView.builder(
                  itemCount: songs.length,
                  itemBuilder: (context, i) => TrackTile(
                    track: songs[i],
                    showLike: false,
                    swipeToQueue: false,
                    onTap: () => openInAudioLab(context, songs[i]),
                  ),
                ),
        ),
      ]),
    );
  }
}

/// The controls for one remix, heard while you change them.
class RemixEditor extends StatefulWidget {
  const RemixEditor({super.key, required this.original, this.remix});

  final Track original;

  /// The saved remix being changed; null while making a new one.
  final Track? remix;

  @override
  State<RemixEditor> createState() => _RemixEditorState();
}

class _RemixEditorState extends State<RemixEditor> {
  late final PlayerService _player = context.read<PlayerService>();
  late final String _id = widget.remix?.id ?? Remix.newId();
  late RemixFx _fx = widget.remix?.remix!.fx ?? const RemixFx();

  /// The preset last picked, for the title it suggests.
  String? _preset;

  /// Saved while this is open: the next save changes that one.
  Track? _saved;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _play();
    });
  }

  @override
  void dispose() {
    _player.endPreview().ignore();
    super.dispose();
  }

  /// How long the original lasts, as far as is known.
  Duration get _length {
    final known = widget.original.duration;
    if (known != null) return known;
    return _player.previewing && _player.current?.id == _id ? _player.sourceDuration : Duration.zero;
  }

  /// The remix as it stands, for the player.
  Track get _draft {
    final library = context.read<LibraryService>();
    final original = widget.original;
    final art = library.resolveForDisplay(widget.remix ?? original);
    final length = _length;
    return Track(
      id: _id,
      origin: TrackOrigin.remix,
      title: widget.remix?.rawTitle ?? original.rawTitle,
      artist: widget.remix?.rawArtist ?? original.rawArtist,
      album: widget.remix?.album ?? 'Remixes',
      artUrl: art.artUrl,
      artBytes: art.artBytes,
      artPath: art.artPath,
      duration: length == Duration.zero ? null : _fx.lengthOf(length),
      remix: Remix(original, _fx),
    );
  }

  Future<void> _play() async {
    if (_player.previewing && _player.current?.id == _id) {
      await _player.toggle();
      return;
    }
    await _player.preview(_draft);
    if (mounted && !_player.previewing) toast(context, tr('This song can’t be previewed right now'));
  }

  /// Takes [fx] over; [hear] once a slider is let go.
  void _set(RemixFx fx, {bool hear = true}) {
    setState(() => _fx = fx);
    if (hear) unawaited(_player.updatePreview(_draft));
  }

  Widget _slider({
    required String label,
    required String shown,
    required double value,
    required double min,
    required double max,
    required int divisions,
    required RemixFx Function(double) apply,
    required bool changed,
    required RemixFx Function() reset,
  }) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    _heading(label, shown, changed ? () => _set(reset()) : null),
    Slider(
      value: value.clamp(min, max),
      min: min,
      max: max,
      divisions: divisions,
      label: shown,
      onChanged: (v) => _set(apply(v), hear: false),
      onChangeEnd: (v) => _set(apply(v)),
    ),
  ]);

  Widget _heading(String label, String shown, VoidCallback? reset) => Padding(
    padding: const EdgeInsets.only(left: 16, right: 8),
    child: Row(children: [
      Expanded(child: Text(label, style: const TextStyle(fontWeight: FontWeight.w600))),
      Text(shown, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
      IconButton(tooltip: tr('Reset'), icon: const Icon(Icons.restart_alt_rounded, size: 20), onPressed: reset),
    ]),
  );

  static String _signed(int v) => v > 0 ? '+$v' : '$v';

  List<Widget> _trim(Duration length) {
    final total = length.inMilliseconds.toDouble();
    final known = total >= 2000;
    final end = _fx.trimEnd ?? length;
    double ms(Duration d) => d.inMilliseconds.toDouble().clamp(0.0, known ? total : 0.0);
    RemixFx cut(Duration from, Duration to) => _fx.copyWith(
      trimStart: from,
      // The very end means all of it.
      trimEnd: () => to >= length - const Duration(milliseconds: 250) ? null : to,
    );
    // Where the preview is, in the original's time.
    void here({required bool start}) {
      if (_player.current?.id != _id) return;
      final at = _player.sourcePosition(_player.position);
      if (start && at < end - const Duration(seconds: 1)) _set(cut(at, end));
      if (!start && at > _fx.trimStart + const Duration(seconds: 1)) _set(cut(_fx.trimStart, at));
    }

    return [
      _heading(
        tr('Trim'),
        known ? '${formatDuration(_fx.trimStart)} – ${formatDuration(end)}' : '',
        _fx.trimStart > Duration.zero || _fx.trimEnd != null ? () => _set(_fx.copyWith(trimStart: Duration.zero, trimEnd: () => null)) : null,
      ),
      RangeSlider(
        values: RangeValues(min(ms(_fx.trimStart), ms(end)), ms(end)),
        max: known ? total : 1,
        onChanged: known
            ? (v) {
                if (v.end - v.start < 1000) return;
                _set(cut(Duration(milliseconds: v.start.round()), Duration(milliseconds: v.end.round())), hear: false);
              }
            : null,
        onChangeEnd: known ? (_) => _set(_fx) : null,
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Wrap(spacing: 8, children: [
          TextButton(onPressed: known ? () => here(start: true) : null, child: Text(tr('Start here'))),
          TextButton(onPressed: known ? () => here(start: false) : null, child: Text(tr('End here'))),
        ]),
      ),
    ];
  }

  Future<void> _save() async {
    final user = context.read<UserLibrary>();
    final library = context.read<LibraryService>();
    final original = widget.original;
    final existing = _saved ?? widget.remix;
    final details = await showDialog<_Details>(
      context: context,
      builder: (_) => _SaveDialog(
        title: existing?.rawTitle ?? '${original.rawTitle} (${_preset ?? tr('Remix')})',
        artist: existing?.rawArtist ?? original.rawArtist,
        album: existing?.album ?? 'Remixes',
        shown: existing ?? original,
        existing: existing != null,
      ),
    );
    if (details == null || !mounted) return;
    final length = _length;
    // A new copy of a saved remix is another song.
    final id = details.asCopy && existing != null ? Remix.newId() : existing?.id ?? _id;
    final track = Track(
      id: id,
      origin: TrackOrigin.remix,
      title: details.title,
      artist: details.artist,
      album: details.album,
      artUrl: (existing ?? original).artUrl,
      duration: length == Duration.zero ? null : _fx.lengthOf(length),
      // Genres given to a saved remix stay with it.
      genres: existing?.genres ?? original.genres,
      explicit: original.explicit,
      remix: Remix(original.duration == null && length > Duration.zero ? original.copyWith(duration: length) : original, _fx),
    );
    user.saveRemix(track);
    try {
      var picture = details.picture;
      // A picture you gave the song it comes from stays with it.
      final from = existing?.id ?? original.id;
      if (picture == null && id != from) {
        final path = user.coverPath(from);
        if (path != null) picture = await File(path).readAsBytes();
      }
      if (picture != null) await user.setCover(id, picture);
    } catch (error) {
      logError('Could not save the cover', error);
    }
    _saved = track;
    if (!mounted) return;
    // A new remix closes the editor: offer the playlists from the message.
    final above = Navigator.of(context).context;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(tr('Saved “{0}”', [track.title])),
        behavior: SnackBarBehavior.floating,
        persist: false,
        action: SnackBarAction(label: tr('Add to playlist'), onPressed: () => showAddToPlaylist(above, [track])),
      ));
    await _player.endPreview();
    // What is queued gets the changes too.
    _player.refreshTrack(library.resolve(track));
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final current = context.select((PlayerService p) => p.previewing && p.current?.id == _id);
    final playing = context.select((PlayerService p) => p.playing);
    final bypassed = context.select((PlayerService p) => p.audioEffectsBypassed);
    context.select((PlayerService p) => p.sourceDuration);
    final original = widget.original;
    final length = _length;
    final scheme = Theme.of(context).colorScheme;
    final fx = _fx;
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Audio Lab')),
        actions: [
          TextButton(onPressed: fx == const RemixFx() ? null : () {
            _preset = null;
            _set(const RemixFx());
          }, child: Text(tr('Reset all'))),
          Padding(padding: const EdgeInsets.only(right: 12), child: FilledButton(onPressed: _save, child: Text(tr('Save')))),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: ListView(
            padding: const EdgeInsets.only(bottom: 32),
            children: [
              ListTile(
                leading: Artwork(track: widget.remix ?? original, bytes: _draft.artBytes, file: _draft.artPath, url: _draft.artUrl, size: 56, radius: 8),
                title: Text(_draft.title, maxLines: 3, overflow: TextOverflow.ellipsis),
                subtitle: Text(_draft.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
                // A list row greys its buttons; these are the page's controls.
                trailing: IconButtonTheme(
                  data: IconButtonThemeData(style: IconButton.styleFrom(foregroundColor: scheme.onSurface)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                  // Once saved it is a song like any other.
                  if (_saved ?? widget.remix case final saved?) ...[
                    LikeButton(track: saved),
                    IconButton(
                      tooltip: tr('Add to playlist'),
                      icon: const Icon(Icons.playlist_add_rounded),
                      onPressed: () => showAddToPlaylist(context, [saved]),
                    ),
                  ],
                  IconButton.filled(
                    style: IconButton.styleFrom(foregroundColor: scheme.onPrimary),
                    tooltip: current && playing ? tr('Pause') : tr('Play'),
                    icon: Icon(current && playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
                    onPressed: _play,
                  ),
                ]),
                ),
              ),
              if (current) const Padding(padding: EdgeInsets.symmetric(horizontal: 16), child: PlaybackSeekBar(alwaysWaveform: true)),
              if (bypassed)
                ListTile(title: Text(tr('Audio effects couldn’t start. Playback continued without them.'), style: TextStyle(color: scheme.error))),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final (name, preset) in remixPresets())
                    ChoiceChip(
                      label: Text(name),
                      selected: fx == _withPreset(fx, preset),
                      // Picked again, it goes: the song's own sound, cut
                      // and faded as before.
                      onSelected: (on) {
                        _preset = on ? name : null;
                        _set(_withPreset(fx, on ? preset : const RemixFx()));
                      },
                    ),
                ]),
              ),
              _slider(
                label: tr('Speed'),
                shown: '${fx.speed.toStringAsFixed(2)}×',
                value: fx.speed,
                min: RemixFx.minSpeed,
                max: RemixFx.maxSpeed,
                divisions: 30,
                apply: (v) => _fx.copyWith(speed: (v * 100).round() / 100),
                changed: fx.speed != 1,
                reset: () => _fx.copyWith(speed: 1),
              ),
              SwitchListTile(
                title: Text(tr('Preserve pitch')),
                subtitle: Text(tr('Off, the pitch follows the speed')),
                value: fx.preservePitch,
                onChanged: (v) => _set(fx.copyWith(preservePitch: v)),
              ),
              _slider(
                label: tr('Pitch'),
                shown: tr('{0} semitones', [_signed(fx.pitch.round())]),
                value: fx.pitch,
                min: -RemixFx.maxPitch.toDouble(),
                max: RemixFx.maxPitch.toDouble(),
                divisions: RemixFx.maxPitch * 2,
                apply: (v) => _fx.copyWith(pitch: v.roundToDouble()),
                changed: fx.pitch != 0,
                reset: () => _fx.copyWith(pitch: 0),
              ),
              _slider(
                label: tr('Reverb'),
                shown: '${(fx.reverb * 100).round()}%',
                value: fx.reverb,
                min: 0,
                max: 1,
                divisions: 20,
                apply: (v) => _fx.copyWith(reverb: v),
                changed: fx.reverb != 0,
                reset: () => _fx.copyWith(reverb: 0),
              ),
              _slider(
                label: tr('Reverb decay'),
                shown: '${(fx.decay * 100).round()}%',
                value: fx.decay,
                min: 0,
                max: 1,
                divisions: 20,
                apply: (v) => _fx.copyWith(decay: v),
                changed: fx.decay != 0.5,
                reset: () => _fx.copyWith(decay: 0.5),
              ),
              _slider(
                label: tr('Bass'),
                shown: '${_signed(fx.bass)} dB',
                value: fx.bass.toDouble(),
                min: -RemixFx.maxTone.toDouble(),
                max: RemixFx.maxTone.toDouble(),
                divisions: RemixFx.maxTone * 2,
                apply: (v) => _fx.copyWith(bass: v.round()),
                changed: fx.bass != 0,
                reset: () => _fx.copyWith(bass: 0),
              ),
              _slider(
                label: tr('Treble'),
                shown: '${_signed(fx.treble)} dB',
                value: fx.treble.toDouble(),
                min: -RemixFx.maxTone.toDouble(),
                max: RemixFx.maxTone.toDouble(),
                divisions: RemixFx.maxTone * 2,
                apply: (v) => _fx.copyWith(treble: v.round()),
                changed: fx.treble != 0,
                reset: () => _fx.copyWith(treble: 0),
              ),
              ..._trim(length),
              for (final (label, value, apply) in [
                (tr('Fade in'), fx.fadeIn, (Duration d) => _fx.copyWith(fadeIn: d)),
                (tr('Fade out'), fx.fadeOut, (Duration d) => _fx.copyWith(fadeOut: d)),
              ])
                _slider(
                  label: label,
                  shown: tr('{0} s', [value.inSeconds]),
                  value: value.inSeconds.toDouble(),
                  min: 0,
                  max: RemixFx.maxFade.inSeconds.toDouble(),
                  divisions: RemixFx.maxFade.inSeconds,
                  apply: (v) => apply(Duration(seconds: v.round())),
                  changed: value > Duration.zero,
                  reset: () => apply(Duration.zero),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

typedef _Details = ({String title, String artist, String album, Uint8List? picture, bool asCopy});

class _SaveDialog extends StatefulWidget {
  const _SaveDialog({required this.title, required this.artist, required this.album, required this.shown, required this.existing});

  final String title, artist, album;

  /// Whose picture it gets unless another is chosen.
  final Track shown;

  /// Already saved once: it can be changed or copied.
  final bool existing;

  @override
  State<_SaveDialog> createState() => _SaveDialogState();
}

class _SaveDialogState extends State<_SaveDialog> {
  late final _title = TextEditingController(text: widget.title);
  late final _artist = TextEditingController(text: widget.artist);
  late final _album = TextEditingController(text: widget.album);
  Uint8List? _picture;

  @override
  void dispose() {
    _title.dispose();
    _artist.dispose();
    _album.dispose();
    super.dispose();
  }

  void _done({bool asCopy = false}) {
    final title = _title.text.trim(), artist = _artist.text.trim(), album = _album.text.trim();
    if (title.isEmpty) return;
    Navigator.pop<_Details>(context, (
      title: title,
      artist: artist.isEmpty ? 'Unknown artist' : artist,
      album: album.isEmpty ? 'Unknown album' : album,
      picture: _picture,
      asCopy: asCopy,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final shown = context.read<LibraryService>().resolveForDisplay(widget.shown);
    return AlertDialog(
      // Room for three buttons side by side on a phone.
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      title: Text(tr('Save remix')),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ClipRRect(
              borderRadius: coverCorners(context, 8),
              child: _picture != null
                  ? Image.memory(_picture!, width: 120, height: 120, fit: BoxFit.cover)
                  : Artwork(track: shown, bytes: shown.artBytes, file: shown.artPath, url: shown.artUrl, size: 120, radius: 8),
            ),
            TextButton(
              onPressed: () async {
                final bytes = await pickPhoto(context);
                if (bytes != null && mounted) setState(() => _picture = bytes);
              },
              child: Text(tr('Choose photo')),
            ),
            for (final (label, controller) in [(tr('Title'), _title), (tr('Artist'), _artist), (tr('Album'), _album)])
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: TextField(controller: controller, decoration: InputDecoration(labelText: label)),
              ),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
        if (widget.existing) TextButton(onPressed: () => _done(asCopy: true), child: Text(tr('Save as new'))),
        FilledButton(onPressed: _done, child: Text(tr('Save'))),
      ],
    );
  }
}
