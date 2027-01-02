import 'widgets/reload.dart';
import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/remix.dart';
import '../core/track.dart';
import '../services/jam.dart';
import '../services/lyrics.dart';
import '../services/player.dart';
import '../services/settings.dart';
import '../l10n/tr.dart';
import 'lyrics_search.dart';
import 'lyrics_editor.dart';
import 'widgets/jam_parts.dart';
import 'widgets/playback_position.dart';
import 'widgets/tab_shell.dart';

/// A remix is sung to its original's words.
Track songOfLyrics(PlayerService player, Track t) => t.remix == null ? t : player.user.sourceOf(t);

/// The lyrics of the song that's playing, or null while unknown / missing /
/// switched off. Starts the fetch if needed.
Lyrics? currentLyrics(BuildContext context) => _lyricsOf(context, _onNow(context, false)?.song);

/// The song whose lyrics are shown, in [song] as they are looked up, with
/// what it is called. Of a Jam it is the one the host's device plays.
typedef _OnNow = ({Object id, Track song, String title, String artist, bool playing});

_OnNow? _onNow(BuildContext context, bool jam) {
  if (jam) {
    return context.select<JamService, _OnNow?>((jam) {
      final now = jam.role == JamRole.guest ? jam.nowPlaying : null;
      final song = now == null ? null : jamSongOfLyrics(now);
      return song == null ? null : (id: now!.id, song: song, title: now.title, artist: now.artist, playing: jam.playing);
    });
  }
  final t = context.select<PlayerService, Track?>((p) => p.current);
  final playing = context.select<PlayerService, bool>((p) => p.playing);
  return t == null ? null : (id: t.id, song: songOfLyrics(context.read<PlayerService>(), t), title: t.title, artist: t.artist, playing: playing);
}

/// A Jam's song as lyrics are looked up for it: a remix's original, and a file
/// of the host's by its name. Null for a station.
Track? jamSongOfLyrics(JamTrack now) {
  final from = now.original ?? now;
  final sent = now.original == null ? now.track : null;
  if (now.kind == 'radio' || from.kind == 'radio' || (sent?.isRadio ?? false)) return null;
  if (sent != null && sent.remix == null) return sent;
  // Nothing is sung to a podcast Arion knows only the name of.
  if (from.kind == 'podcast') return null;
  return Track(
    id: from.file ? 'link:jam/${from.artist}/${from.title}' : from.id,
    title: from.title,
    artist: from.artist,
    origin: TrackOrigin.link,
    duration: from.durationMs == null ? null : Duration(milliseconds: from.durationMs!),
  );
}

/// Where the lyrics are: a remix's are in its original's time.
Duration _jamAt(JamService jam, Duration at) => switch (jam.nowPlaying?.fx) { final fx? => RemixFx.fromJson(fx).toSource(at), _ => at };

/// [PlaybackPosition] for lyrics, in the song's own time, also for a Jam's.
class _SungPosition<T> extends StatelessWidget {
  const _SungPosition({required this.jam, required this.project, required this.builder});
  final bool jam;
  final T Function(Duration at) project;
  final Widget Function(BuildContext context, T value) builder;

  @override
  Widget build(BuildContext context) => jam
      ? _JamSung<T>(project: project, builder: builder)
      : PlaybackPosition<T>(project: (at) => project(context.read<PlayerService>().sourcePosition(at)), builder: builder);
}

class _JamSung<T> extends StatefulWidget {
  const _JamSung({required this.project, required this.builder});
  final T Function(Duration at) project;
  final Widget Function(BuildContext context, T value) builder;

  @override
  State<_JamSung<T>> createState() => _JamSungState<T>();
}

class _JamSungState<T> extends State<_JamSung<T>> {
  Timer? _timer;
  late T _value;

  T _now() {
    final jam = context.read<JamService>();
    return widget.project(_jamAt(jam, jam.position));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final moves = context.select<JamService, bool>((jam) => jam.playing && !jam.reconnecting) && TickerMode.valuesOf(context).enabled;
    // The host went to another place in the song.
    context.select<JamService, int>((jam) => jam.position.inSeconds);
    _value = _now();
    if (moves != (_timer != null)) {
      _timer?.cancel();
      _timer = !moves ? null : Timer.periodic(const Duration(milliseconds: 200), (_) {
        final value = _now();
        if (value != _value) setState(() => _value = value);
      });
    }
    return RepaintBoundary(child: widget.builder(context, _value));
  }
}

Lyrics? _lyricsOf(BuildContext context, Track? t) {
  final enabled = context.select<SettingsService, bool>((s) => s.lyricsEnabled);
  if (t == null || !enabled || t.isRadio) return null;
  // An episode has its transcript here.
  if (t.isPodcast && !context.select<SettingsService, bool>((s) => s.podcastExtras)) return null;
  final (l, missing, loading, failed) = context.select(
    (LyricsService s) => (s.cached(t), s.knownMissing(t), s.isLoading(t), s.justFailed(t)),
  );
  if (l == null && !missing && !loading && !failed) context.read<LyricsService>().get(t);
  return l;
}

/// Lyrics colours, used by the full-screen view (on the app background) and
/// the card in the player (on a slightly lighter grey): the current line in
/// the accent colour, sung lines in the text colour, upcoming ones faded.
Color lyricColor(ColorScheme scheme, int line, int now, {Color? background}) {
  if (line == now) {
    // Exactly your accent colour. Only one that would all but vanish on the
    // background (e.g. a near-black accent in dark mode) is lightened.
    final a = scheme.primary;
    final l1 = a.computeLuminance(),
        l2 = (background ?? scheme.surface).computeLuminance();
    final contrast = (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05);
    return contrast < 1.5 ? Color.lerp(a, scheme.onSurface, 0.45)! : a;
  }
  if (line < now) return scheme.onSurface.withValues(alpha: 0.85);
  return scheme.onSurface.withValues(alpha: 0.35);
}

void openLyrics(BuildContext context, {bool jam = false}) => wholeScreen(context).push(
  MaterialPageRoute(fullscreenDialog: true, builder: (_) => LyricsPage(jam: jam)),
);

/// Spotify's lyrics card under the player: a few lines around the current
/// one; tap to open the full lyrics. Where its height is limited it shows as
/// many lines as fit, and nothing at all if not even one does.
class LyricsCard extends StatelessWidget {
  const LyricsCard({super.key, this.maxLines = 6, this.jam = false, this.padding = EdgeInsets.zero});

  /// Around the card; without one it takes no room at all.
  final EdgeInsets padding;

  /// For the song of the Jam this device is a guest of.
  final bool jam;
  final int maxLines;

  static const _syncedStyle = TextStyle(fontSize: 19, fontWeight: FontWeight.w700);
  static const _plainStyle = TextStyle(fontSize: 17, fontWeight: FontWeight.w600, height: 1.5);
  static const _titleStyle = TextStyle(fontWeight: FontWeight.w700, fontSize: 15);
  static const _icon = 18.0;

  @override
  Widget build(BuildContext context) {
    final on = _onNow(context, jam);
    final lyrics = _lyricsOf(context, on?.song);
    if (lyrics == null || lyrics.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: padding,
      child: LayoutBuilder(builder: (context, room) => _card(context, lyrics, room, podcast: on!.song.isPodcast)),
    );
  }

  /// The height of [text] as a [Text] of this style would draw it.
  static double _height(BuildContext context, String text, TextStyle style, double width, int lines) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: DefaultTextStyle.of(context).style.merge(style)),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: lines,
    )..layout(maxWidth: width);
    final height = painter.height;
    painter.dispose();
    return height;
  }

  Widget _card(BuildContext context, Lyrics lyrics, BoxConstraints room, {required bool podcast}) {
    final scheme = Theme.of(context).colorScheme;
    final width = max(0.0, room.maxWidth - 32);
    // What is left for the words: less the padding, the heading and its gap.
    final title = tr(podcast ? 'Transcript' : 'Lyrics');
    final space = room.maxHeight - 36 - max(_icon, _height(context, title, _titleStyle, width, 1));
    // Same colours as the full-screen lyrics, on a grey that stands out a
    // little from the player's background.
    final bg = scheme.surfaceContainerHigh;
    final fg = scheme.onSurface;

    Widget body;
    if (lyrics.instrumental &&
        lyrics.synced == null &&
        (lyrics.plain ?? '').trim().isEmpty) {
      if (space < _height(context, tr('♪ Instrumental'), _syncedStyle, width, 1)) {
        return const SizedBox.shrink();
      }
      body = Text(
        tr('♪ Instrumental'),
        style: TextStyle(color: fg, fontSize: 18, fontWeight: FontWeight.w700),
      );
    } else if (lyrics.synced != null) {
      final lines = lyrics.synced!;
      // Not even two wrapped rows: no card.
      if (space < 6 + _height(context, ' \n ', _syncedStyle, width, 2)) return const SizedBox.shrink();
      body = _SungPosition<int>(
        jam: jam,
        project: lyrics.lineAt,
        builder: (context, cur) {
          int first(int count) => (cur - 1).clamp(0, (lines.length - count).clamp(0, lines.length));
          // Lines wrap, so they are measured: as many as there is room for.
          var shown = maxLines;
          if (space.isFinite) {
            for (; shown > 0; shown--) {
              var height = 0.0;
              for (var i = first(shown); i < min(first(shown) + shown, lines.length); i++) {
                height += 6 + _height(context, lines[i].text.isEmpty ? '♪' : lines[i].text, _syncedStyle, width, 2);
              }
              if (height <= space) break;
            }
          }
          final start = first(shown);
          // Where the card can be any height, as under a phone's player, each
          // line shows whole.
          final rows = space.isFinite ? 2 : null;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (
                var i = start;
                i < (start + shown).clamp(0, lines.length);
                i++
              )
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: i == cur && lines[i].words.isNotEmpty
                      ? _SungWords(jam: jam, line: lines[i], style: _syncedStyle, background: bg, maxLines: rows)
                      : Text(
                          lines[i].text.isEmpty ? '♪' : lines[i].text,
                          maxLines: rows,
                          overflow: rows == null ? null : TextOverflow.ellipsis,
                          style: _syncedStyle.copyWith(color: lyricColor(scheme, i, cur, background: bg)),
                        ),
                ),
            ],
          );
        },
      );
    } else {
      var shown = maxLines;
      if (space.isFinite) shown = min(shown, space ~/ _height(context, ' ', _plainStyle, width, 1));
      if (shown < 1) return const SizedBox.shrink();
      body = Text(
        lyrics.plain!.trim(),
        maxLines: shown,
        overflow: TextOverflow.fade,
        style: _plainStyle.copyWith(color: fg),
      );
    }

    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => openLyrics(context, jam: jam),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(title, style: _titleStyle.copyWith(color: fg)),
                  const Spacer(),
                  Icon(Icons.open_in_full_rounded, size: _icon, color: fg),
                ],
              ),
              const SizedBox(height: 8),
              body,
            ],
          ),
        ),
      ),
    );
  }
}

/// Full-screen lyrics that follow the song; tap a line to jump there.
class LyricsPage extends StatefulWidget {
  const LyricsPage({super.key, this.jam = false});

  /// For the song of the Jam this device is a guest of.
  final bool jam;

  @override
  State<LyricsPage> createState() => _LyricsPageState();
}

class _LyricsPageState extends State<LyricsPage> {
  final _scroll = ScrollController();
  final _keys = <int, GlobalKey>{};
  final _activeLine = ValueNotifier(-1);
  int _shown = -2;
  Object? _trackId;
  bool _timing = false;
  DateTime _userScrolledAt = DateTime(2000);

  @override
  void dispose() {
    _scroll.dispose();
    _activeLine.dispose();
    super.dispose();
  }

  void _edit(Track song) => wholeScreen(context).push(MaterialPageRoute<void>(builder: (_) => LyricsEditorPage(track: song)));

  void _choose(Track song) => wholeScreen(context).push(MaterialPageRoute<void>(builder: (_) => LyricsSearchPage(track: song)));

  void _follow(int line) {
    if (line == _shown) return;
    // First time (page just opened / new song): jump straight there.
    final first = _shown == -2;
    _shown = line;
    // Let the user read ahead / back for a few seconds before following again.
    if (DateTime.now().difference(_userScrolledAt) < const Duration(seconds: 4)) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _keys[line < 0 ? 0 : line]?.currentContext;
      if (ctx != null && ctx.mounted) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.35,
          duration: first ? Duration.zero : const Duration(milliseconds: 350),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerService>();
    final jam = widget.jam ? context.read<JamService>() : null;
    // Whether this device may go to another place in the song, or pause it.
    final controls = jam == null || context.select((JamService jam) => jam.canControl);
    final on = _onNow(context, widget.jam);
    final playing = on?.playing ?? false;
    final t = on?.song;
    final editEnabled = context.select<SettingsService, bool>((s) => s.lyricsEnabled && s.lyricsEditor);
    final canEdit = editEnabled && jam == null && t != null && !t.isRadio && !t.isPodcast;
    final lyrics = _lyricsOf(context, t);
    final loading =
        t != null && context.select((LyricsService s) => s.isLoading(t));
    final scheme = Theme.of(context).colorScheme;
    final bg = scheme.surface;
    final fg = scheme.onSurface;
    if (on?.id != _trackId) {
      _trackId = on?.id;
      _shown = -2;
      _keys.clear();
      if (_scroll.hasClients) _scroll.jumpTo(0);
    }

    Widget content;
    if (t == null) {
      content = Center(child: Text(tr('Nothing playing')));
    } else if (lyrics == null || lyrics.isEmpty) {
      content = Center(
        child: loading
            ? const CircularProgressIndicator()
            : Column(mainAxisSize: MainAxisSize.min, children: [
                Text(
                  tr(t.isPodcast ? 'This episode has no transcript' : 'No lyrics found for this song'),
                  style: TextStyle(color: fg),
                ),
                if (!t.isRadio && !t.isPodcast) ...[
                  const SizedBox(height: 16),
                  Wrap(spacing: 12, alignment: WrapAlignment.center, children: [
                    OutlinedButton(
                      onPressed: () => context.read<LyricsService>().retry(t).ignore(),
                      child: Text(tr('Try again')),
                    ),
                    OutlinedButton(onPressed: () => _choose(t), child: Text(tr('Choose lyrics'))),
                    if (canEdit) OutlinedButton(onPressed: () => _edit(t), child: Text(tr('Add lyrics'))),
                  ]),
                ],
              ]),
      );
    } else if (lyrics.synced != null) {
      final lines = lyrics.synced!;
      content = Stack(
        fit: StackFit.expand,
        children: [
          ChangeNotifierProvider<ValueNotifier<int>>.value(
            value: _activeLine,
            child: NotificationListener<UserScrollNotification>(
              onNotification: (_) {
                _userScrolledAt = DateTime.now();
                return false;
              },
              child: SingleChildScrollView(
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(24, 24, 24, 240),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (i, line) in lines.indexed)
                      InkWell(
                        key: _keys.putIfAbsent(i, GlobalKey.new),
                        borderRadius: BorderRadius.circular(8),
                        onTap: !controls ? null : () {
                          _userScrolledAt = DateTime(2000);
                          if (jam == null) return player.seek(player.fromSourcePosition(line.time)).ignore();
                          final fx = jam.nowPlaying?.fx;
                          jam.seek(fx == null ? line.time : RemixFx.fromJson(fx).fromSource(line.time));
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: _LyricText(jam: widget.jam, index: i, line: line, size: t.isPodcast ? 20 : 26),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          Align(
            child: _SungPosition<int>(
              jam: widget.jam,
              project: lyrics.lineAt,
              builder: (_, line) {
                _follow(line);
                if (_activeLine.value != line) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) _activeLine.value = line;
                  });
                }
                return const SizedBox.shrink();
              },
            ),
          ),
        ],
      );
    } else {
      content = SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 120),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if ((lyrics.plain ?? '').trim().isEmpty)
              Text(
                tr('♪ Instrumental'),
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  color: fg,
                ),
              )
            else
              SelectableText(
                lyrics.plain!.trim(),
                style: TextStyle(
                  fontSize: t.isPodcast ? 18 : 22,
                  height: 1.5,
                  fontWeight: t.isPodcast ? FontWeight.w500 : FontWeight.w700,
                  color: fg,
                ),
              ),
            const SizedBox(height: 16),
            if (!t.isPodcast) Text(
              tr('These lyrics aren’t synced to the song.'),
              style: TextStyle(color: fg.withValues(alpha: 0.6)),
            ),
          ],
        ),
      );
    }

    return Reloadable(onReload: () {
      if (t != null) context.read<LyricsService>().retry(t).ignore();
      if (jam != null) return;
      final player = context.read<PlayerService>();
      player.refreshArtwork();
      player.reload();
    }, child: Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        backgroundColor: bg,
        foregroundColor: fg,
        leading: IconButton(
          tooltip: tr('Close'),
          icon: const Icon(Icons.keyboard_arrow_down_rounded),
          onPressed: () => Navigator.pop(context),
        ),
        centerTitle: true,
        actions: [
          if (t != null && !t.isRadio && !t.isPodcast) ...[
            if (canEdit)
              IconButton(
                tooltip: tr('Edit lyrics'),
                icon: const Icon(Icons.edit_outlined),
                onPressed: () => _edit(t),
              ),
            if (lyrics?.synced != null)
              IconButton(
                tooltip: tr('Lyrics timing'),
                isSelected: _timing,
                icon: const Icon(Icons.timer_outlined),
                selectedIcon: Icon(Icons.timer_rounded, color: scheme.primary),
                onPressed: () => setState(() => _timing = !_timing),
              ),
            if (lyrics != null && !lyrics.isEmpty)
              IconButton(
                tooltip: tr('Choose lyrics'),
                icon: const Icon(Icons.manage_search_rounded),
                onPressed: () => _choose(t),
              ),
          ],
        ],
        title: on == null
            ? null
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    on.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    on.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
              ),
      ),
      body: Column(
        children: [
          Expanded(child: content),
          if (_timing && t != null && lyrics?.synced != null) LyricsTiming(track: t),
          if (on != null)
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Row(
                  children: [
                    // Click or drag to jump, like the player's own bar.
                    Expanded(
                      child: SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          activeTrackColor: fg,
                          thumbColor: fg,
                          inactiveTrackColor: fg.withValues(alpha: 0.2),
                        ),
                        child: jam == null ? PlaybackSeekBar(key: ValueKey(on.id), compact: true) : JamSeekBar(key: ValueKey(on.id)),
                      ),
                    ),
                    if (controls) const SizedBox(width: 12),
                    if (controls) IconButton.filled(
                      tooltip: playing ? tr('Pause') : tr('Play'),
                      style: IconButton.styleFrom(
                        backgroundColor: fg,
                        foregroundColor: bg,
                      ),
                      onPressed: jam == null ? player.toggle : jam.toggle,
                      icon: Icon(
                        playing
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    ));
  }
}

/// The line being sung, its words filling in one by one.
class _SungWords extends StatelessWidget {
  const _SungWords({required this.jam, required this.line, this.style, this.background, this.maxLines});
  final bool jam;
  final LyricLine line;
  final TextStyle? style;
  final Color? background;
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return _SungPosition<int>(
      jam: jam,
      project: line.wordAt,
      builder: (context, sung) => Text.rich(
        TextSpan(children: [
          for (final (i, word) in line.words.indexed)
            TextSpan(
              text: word.text,
              style: TextStyle(color: i <= sung ? lyricColor(scheme, 0, 0, background: background) : scheme.onSurface.withValues(alpha: 0.5)),
            ),
        ]),
        style: style,
        maxLines: maxLines,
        overflow: maxLines == null ? null : TextOverflow.ellipsis,
      ),
    );
  }
}

class _LyricText extends StatelessWidget {
  const _LyricText({required this.jam, required this.index, required this.line, this.size = 26});
  final bool jam;
  final double size;
  final int index;
  final LyricLine line;

  @override
  Widget build(BuildContext context) {
    final relative = context.select(
      (ValueNotifier<int> active) => index.compareTo(active.value),
    );
    return AnimatedDefaultTextStyle(
      duration: const Duration(milliseconds: 200),
      style: TextStyle(
        fontSize: size,
        height: 1.25,
        fontWeight: FontWeight.w800,
        color: lyricColor(Theme.of(context).colorScheme, relative, 0),
      ),
      child: relative == 0 && line.words.isNotEmpty ? _SungWords(jam: jam, line: line) : Text(line.text.isEmpty ? '♪' : line.text),
    );
  }
}
