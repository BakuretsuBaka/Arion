import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/track.dart';
import '../l10n/tr.dart';
import '../services/genre_lookup.dart';
import '../services/library.dart';
import '../services/listening_history.dart';
import '../services/player.dart';
import '../services/recap_playlist.dart';
import '../services/recap_season.dart';
import '../services/settings.dart';
import '../services/user_library.dart';
import '../services/waveform.dart';
import '../services/year_recap.dart';
import 'playlist_page.dart';
import 'widgets/artwork.dart';

/// Your year in music, a few slides at a time, like Spotify's Wrapped.
class RecapPage extends StatefulWidget {
  const RecapPage({super.key});

  /// The slides in the order they are shown: some years lack albums or genres.
  static List<int> slideIds(YearRecap r) => [0, 1, 2, 3, 4, if (r.topAlbums.isNotEmpty) 5, if (r.topGenres.isNotEmpty) 8, 6, 7];

  /// A song for each slide that fits what it shows, no song twice while there
  /// are others. Those [can] turns down are left out.
  static Map<int, Track> soundtrack(YearRecap r, {bool Function(Track)? can}) {
    List<Track> fit(List<Track> songs) => can == null ? songs : [for (final t in songs) if (can(t)) t];
    final top = fit([for (final s in r.topSongs) s.track]);
    final slides = slideIds(r);
    // The slides about one thing, with the songs that belong to it.
    final own = <int, List<Track>>{
      2: fit(r.artistSongs.firstOrNull ?? const []),
      5: fit(r.albumSongs),
      8: fit(r.genreSongs),
      // The other artists on the list, the second one first.
      4: fit(r.artistSongs.length > 1 ? [for (final songs in r.artistSongs.skip(1)) ...songs] : r.artistSongs.firstOrNull ?? const []),
      6: fit(r.monthSongs),
    }..removeWhere((slide, songs) => songs.isEmpty || !slides.contains(slide));
    final used = <String>{};
    final chosen = <int, Track>{};
    void choose(int slide, List<Track> songs) {
      final song = songs.where((t) => !used.contains(t.id)).firstOrNull ?? songs.firstOrNull;
      if (song == null) return;
      used.add(song.id);
      chosen[slide] = song;
    }

    // It opens with your most played song, unless a slide has no other.
    final first = top.firstOrNull;
    if (first != null && !own.values.any((songs) => songs.every((t) => t.id == first.id))) choose(0, [first]);
    // Those with the fewest to choose from go first.
    for (final slide in own.keys.toList()..sort((a, b) => own[a]!.length.compareTo(own[b]!.length))) {
      choose(slide, own[slide]!);
    }
    for (final slide in [0, 3, 1, 7, ...slides]) {
      if (slides.contains(slide) && !chosen.containsKey(slide)) choose(slide, top);
    }
    return chosen;
  }

  static Track? musicFor(YearRecap r, int slide) => soundtrack(r)[slide];

  @override
  State<RecapPage> createState() => _RecapPageState();
}

class _RecapPageState extends State<RecapPage> {
  final _pages = PageController();
  final _focus = FocusNode();
  int? _year;
  int _page = 0;

  /// Music behind the slides, in place of yours until you leave: on unless you
  /// turn it off here.
  bool _music = true;
  String? _musicKey;

  /// The recap's music has played. When it then isn't any more, you started
  /// something from here, which the next slide leaves alone.
  bool _took = false;

  /// What you had picked when the music last became the recap's to choose.
  late int _since;

  /// You have picked something of your own since, which stays.
  bool get _picked => _player.playRequests != _since && !_player.previewing;
  int? _readYear;

  /// The song last asked for, and those that wouldn't play.
  String? _asked;
  final _failed = <String>{};
  late final WaveformService? _waveforms = context.read<WaveformService?>();
  late final PlayerService _player = context.read<PlayerService>();

  @override
  void initState() {
    super.initState();
    _since = _player.playRequests;
    _player.addListener(_onPlayer);
  }

  /// A song that won't play makes way for another that fits the slide.
  void _onPlayer() {
    if (!mounted || !_player.previewing || _player.lastError == null) return;
    if (_asked == null || _player.current?.id != _asked || _failed.length >= 8 || !_failed.add(_asked!)) return;
    setState(() => _musicKey = null);
  }

  Map<int, Track> _songs(YearRecap recap) => RecapPage.soundtrack(recap, can: (t) {
    final song = _player.user.resolveForDisplay(t);
    return !_failed.contains(t.id) && song.isPlayable && _player.canPlay(song);
  });

  void _syncMusic(YearRecap? recap, int year) {
    final key = '$year|$_page|$_music|${recap == null}';
    if (key == _musicKey) return;
    _musicKey = key;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ids = recap == null ? const <int>[] : RecapPage.slideIds(recap);
      final song = recap == null ? null : _songs(recap)[ids[_page.clamp(0, ids.length - 1)]];
      if (song == null) {
        _took = false;
        _since = _player.playRequests;
        _player.endPreview().ignore();
      } else if (!_music) {
        // Silence; your own music comes back when you leave.
        if (_player.previewing) _player.pause().ignore();
      } else if (_player.previewing || (!_took && !_picked)) {
        _readAhead(recap!).ignore();
        _play(song, key).ignore();
      }
    });
  }

  /// Plays [song] from its highlight.
  Future<void> _play(Track song, String key) async {
    final total = song.duration;
    Duration? at;
    if (total != null) {
      final file = _player.user.playableFile(song);
      // Only songs that are files here can be listened through beforehand.
      final bars = file == null
          ? null
          : await _waveforms?.read(song.id, file, total).timeout(const Duration(seconds: 3), onTimeout: () => null);
      at = WaveformService.highlight(bars, total);
    }
    // You may have moved on while it was read.
    if (!mounted || key != _musicKey || _picked) return;
    _asked = song.id;
    await _player.preview(song, at: at);
    _took = _player.previewing;
  }

  /// Reads the other slides' songs, so each starts without a wait.
  Future<void> _readAhead(YearRecap recap) async {
    if (_waveforms == null || _readYear == recap.year) return;
    _readYear = recap.year;
    for (final song in _songs(recap).values) {
      if (!mounted) return;
      final total = song.duration;
      final file = _player.user.playableFile(song);
      if (file != null && total != null) await _waveforms.read(song.id, file, total);
    }
  }

  @override
  void dispose() {
    _player.removeListener(_onPlayer);
    _player.endPreview().ignore();
    _pages.dispose();
    _focus.dispose();
    super.dispose();
  }

  static bool _upward(BuildContext context) => Theme.of(context).platform == TargetPlatform.android;

  /// How far the current pull has gone past a tall slide's end.
  double _pulled = 0;

  void _go(int page, int count) {
    if (page < 0 || page >= count) return;
    _pages.animateToPage(page, duration: const Duration(milliseconds: 280), curve: Curves.easeOut);
  }

  @override
  Widget build(BuildContext context) {
    final history = context.watch<ListeningHistory>();
    // Remade when genres were found for songs.
    context.watch<LibraryService?>();
    final years = history.years;
    final now = DateTime.now();
    final year = years.contains(_year) ? _year! : (years.contains(now.year) ? now.year : (years.isEmpty ? now.year : years.first));
    final recap = history.recap(year);
    final shown = recap != null && recap.isWorthShowing ? recap : null;
    if (shown != null) GenreLookup.shared?.want(shown.needGenres);
    final slides = shown == null ? const <Widget>[] : _slides(context, shown);
    _syncMusic(shown, year);
    final dark = Theme.of(context).copyWith(brightness: Brightness.dark);
    // On Android the pages follow one another from the bottom, as in TikTok.
    final upward = _upward(context);
    return Theme(
      data: dark,
      child: Scaffold(
        extendBodyBehindAppBar: true,
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          elevation: 0,
          foregroundColor: Colors.white,
          title: Text(tr('Yearly Recap')),
          actions: [
            if (shown != null)
              IconButton(
                tooltip: _music ? tr('Turn the music off') : tr('Turn the music on'),
                onPressed: () => setState(() {
                  _music = !_music;
                  _took = false;
                  _since = _player.playRequests;
                }),
                icon: Icon(_music ? Icons.volume_up_rounded : Icons.volume_off_rounded),
              ),
            if (years.length > 1)
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: DropdownButton<int>(
                  value: year,
                  underline: const SizedBox.shrink(),
                  dropdownColor: Colors.grey.shade900,
                  items: [for (final y in years) DropdownMenuItem(value: y, child: Text('$y'))],
                  onChanged: (y) => setState(() {
                    _year = y;
                    _page = 0;
                    if (_pages.hasClients) _pages.jumpToPage(0);
                  }),
                ),
              ),
          ],
        ),
        body: shown == null
            ? _Empty(recorded: context.watch<SettingsService>().recordHistory, hasPlays: recap != null)
            : Focus(
                focusNode: _focus,
                autofocus: true,
                onKeyEvent: (_, event) {
                  if (event is! KeyDownEvent) return KeyEventResult.ignored;
                  // Only the plain arrows are the slides': Tab moves on, and
                  // with ⌘ or Ctrl they stay the app's own shortcuts.
                  final keys = HardwareKeyboard.instance;
                  if (keys.isMetaPressed || keys.isControlPressed || keys.isAltPressed) return KeyEventResult.ignored;
                  final step = switch (event.logicalKey) {
                    LogicalKeyboardKey.arrowRight => 1,
                    LogicalKeyboardKey.arrowLeft => -1,
                    _ => 0,
                  };
                  if (step == 0) return KeyEventResult.ignored;
                  _go(_page + step, slides.length);
                  return KeyEventResult.handled;
                },
                child: Stack(children: [
                  // A slide too tall for the screen scrolls first; pulled past
                  // its end, it turns the page.
                  NotificationListener<ScrollNotification>(
                    onNotification: (n) {
                      if (!upward || n.depth == 0) return false;
                      if (n is ScrollStartNotification) _pulled = 0;
                      if (n is OverscrollNotification && n.dragDetails != null && !_pulled.isNaN) {
                        _pulled += n.overscroll;
                        if (_pulled.abs() > 48) {
                          _go(_page + (_pulled > 0 ? 1 : -1), slides.length);
                          // One page for each pull.
                          _pulled = double.nan;
                        }
                      }
                      return false;
                    },
                    child: PageView(
                      controller: _pages,
                      scrollDirection: upward ? Axis.vertical : Axis.horizontal,
                      onPageChanged: (i) {
                        setState(() => _page = i);
                        if (i == slides.length - 1) context.read<RecapSeason?>()?.finish(year);
                      },
                      children: slides,
                    ),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 12,
                    child: SafeArea(
                      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                        IconButton(
                          tooltip: tr('Back'),
                          color: Colors.white,
                          onPressed: _page == 0 ? null : () => _go(_page - 1, slides.length),
                          icon: Icon(upward ? Icons.keyboard_arrow_up_rounded : Icons.chevron_left_rounded),
                        ),
                        for (var i = 0; i < slides.length; i++)
                          Container(
                            width: i == _page ? 18 : 7,
                            height: 7,
                            margin: const EdgeInsets.symmetric(horizontal: 3),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: i == _page ? 0.95 : 0.4),
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                        IconButton(
                          tooltip: tr('Next'),
                          color: Colors.white,
                          onPressed: _page == slides.length - 1 ? null : () => _go(_page + 1, slides.length),
                          icon: Icon(upward ? Icons.keyboard_arrow_down_rounded : Icons.chevron_right_rounded),
                        ),
                      ]),
                    ),
                  ),
                ]),
              ),
      ),
    );
  }

  List<Widget> _slides(BuildContext context, YearRecap r) {
    final l = MaterialLocalizations.of(context);
    String month(int m) => l.formatMonthYear(DateTime(r.year, m)).replaceAll('${r.year}', '').trim();
    final minutes = r.listened.inMinutes;
    final top = r.topArtists.first;
    return [
      _Slide(0, children: [
        _Big(tr('Your {0} recap', ['${r.year}'])),
        const SizedBox(height: 16),
        _Small(tr('Your year in music, from what you played in Arion.')),
      ]),
      _Slide(1, children: [
        _Small(tr('You listened for')),
        _Big('$minutes'),
        _Small(tr('minutes')),
        const SizedBox(height: 20),
        _Small(tr('{0} plays • {1} songs • {2} artists', ['${r.plays}', '${r.songs}', '${r.artists}'])),
      ]),
      _Slide(2, children: [
        _Small(tr('Your top artist')),
        const SizedBox(height: 16),
        _ArtistPicture(top, 190),
        const SizedBox(height: 16),
        _Big(top.name, size: 40),
        const SizedBox(height: 8),
        _Small(_plays(top.plays)),
      ]),
      _Slide(3, children: [
        _Small(tr('Your top songs')),
        const SizedBox(height: 12),
        for (final (i, s) in r.topSongs.take(5).indexed) _Row(i + 1, s.track, s.name, s.track.artist, _plays(s.plays)),
      ]),
      _Slide(4, children: [
        _Small(tr('Your top artists')),
        const SizedBox(height: 12),
        for (final (i, a) in r.topArtists.indexed) _Row(i + 1, a.track, a.name, '', _plays(a.plays), picture: _ArtistPicture(a, 52)),
      ]),
      if (r.topAlbums.isNotEmpty)
        _Slide(5, children: [
          _Small(tr('Your top albums')),
          const SizedBox(height: 12),
          for (final (i, a) in r.topAlbums.indexed) _Row(i + 1, a.track, a.name, a.track.artist, _plays(a.plays)),
        ]),
      if (r.topGenres.isNotEmpty)
        _Slide(8, children: [
          _Small(tr('Your top genres')),
          const SizedBox(height: 12),
          for (final (i, g) in r.topGenres.indexed) _GenreRow(i + 1, g.name, _plays(g.plays)),
          if (r.genrePlays * 10 < r.plays * 9) ...[
            const SizedBox(height: 16),
            Text(
              tr('Based on the {0}% of your plays that have a known genre.', ['${(r.genrePlays * 100 / r.plays).round()}']),
              style: const TextStyle(color: Colors.white60, fontSize: 12),
            ),
          ],
        ]),
      _Slide(6, children: [
        _Small(tr('Your habits')),
        const SizedBox(height: 16),
        _Fact(tr('Busiest month'), month(r.busiestMonth)),
        _Fact(tr('Busiest day'), '${l.formatMediumDate(r.busiestDay)} • ${_plays(r.busiestDayPlays)}'),
        _Fact(tr('Longest streak'), tr('{0} days in a row', ['${r.longestStreak}'])),
        _Fact(tr('Days you listened'), '${r.days}'),
      ]),
      _Slide(7, children: [_Playlist(r)]),
    ];
  }

  static String _plays(int n) => n == 1 ? tr('1 play') : tr('{0} plays', ['$n']);
}

class _Empty extends StatelessWidget {
  const _Empty({required this.recorded, required this.hasPlays});
  final bool recorded, hasPlays;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Icon(Icons.celebration_outlined, size: 56, color: Colors.white70),
        const SizedBox(height: 16),
        Text(
          hasPlays
              ? tr('Play a few more songs and your recap will show up here.')
              : recorded
                  ? tr('Nothing to recap yet. Play some music and your recap will show up here.')
                  : tr('Turn on Listening history in Settings, and your recap will show up here.'),
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.white70, fontSize: 16),
        ),
      ]),
    ),
  );
}

const _palette = [
  [Color(0xFF4B2A8C), Color(0xFF9B5CF6)],
  [Color(0xFF0B6E5B), Color(0xFF34D399)],
  [Color(0xFFB4236B), Color(0xFFF97316)],
  [Color(0xFF1D4ED8), Color(0xFF22D3EE)],
  [Color(0xFF7C2D12), Color(0xFFF59E0B)],
  [Color(0xFF831843), Color(0xFFA78BFA)],
  [Color(0xFF14532D), Color(0xFFA3E635)],
  [Color(0xFF4B2A8C), Color(0xFFEC4899)],
];

class _Slide extends StatelessWidget {
  const _Slide(this.index, {required this.children});
  final int index;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colors = _palette[index % _palette.length];
    return Container(
      decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: colors)),
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(28, 64, 28, 72),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: children),
            ),
          ),
        ),
      ),
    );
  }
}

class _Big extends StatelessWidget {
  const _Big(this.text, {this.size = 56});
  final String text;
  final double size;

  @override
  Widget build(BuildContext context) => FittedBox(
    fit: BoxFit.scaleDown,
    alignment: Alignment.centerLeft,
    // Large letters carry blank space on their left that small ones hardly do:
    // taken back, so this starts where the covers and the small text do.
    child: Transform.translate(
      offset: Offset(-size * 0.04, 0),
      child: Text(text, style: TextStyle(color: Colors.white, fontSize: size, fontWeight: FontWeight.w900, height: 1.05)),
    ),
  );
}

class _Small extends StatelessWidget {
  const _Small(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Text(text, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600));
}

class _Cover extends StatelessWidget {
  const _Cover(this.track, this.size);
  final Track track;
  final double size;

  @override
  Widget build(BuildContext context) =>
      Artwork(track: track, url: track.artUrl, file: track.artPath, bytes: track.artBytes, size: size, radius: 14);
}

/// The artist's own picture, as elsewhere in the app; a cover only when there
/// is none.
class _ArtistPicture extends StatelessWidget {
  const _ArtistPicture(this.artist, this.size);
  final Counted artist;
  final double size;

  @override
  Widget build(BuildContext context) => ArtistArtwork(name: artist.name, tracks: [artist.track], size: size);
}

class _Row extends StatelessWidget {
  const _Row(this.rank, this.track, this.title, this.subtitle, this.plays, {this.picture});
  final Widget? picture;
  final int rank;
  final Track track;
  final String title, subtitle, plays;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(children: [
      SizedBox(width: 28, child: Text('$rank', style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w900))),
      picture ?? _Cover(track, 52),
      const SizedBox(width: 12),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w700)),
          if (subtitle.isNotEmpty)
            Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 14)),
        ]),
      ),
      const SizedBox(width: 8),
      Text(plays, style: const TextStyle(color: Colors.white70, fontSize: 14)),
    ]),
  );
}

class _GenreRow extends StatelessWidget {
  const _GenreRow(this.rank, this.name, this.plays);
  final int rank;
  final String name, plays;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(children: [
      SizedBox(width: 28, child: Text('$rank', style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w900))),
      Expanded(child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w700))),
      const SizedBox(width: 8),
      Text(plays, style: const TextStyle(color: Colors.white70, fontSize: 14)),
    ]),
  );
}

class _Fact extends StatelessWidget {
  const _Fact(this.label, this.value);
  final String label, value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 18),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: const TextStyle(color: Colors.white70, fontSize: 15)),
      _Big(value, size: 30),
    ]),
  );
}

/// The last slide: the playlist of your 100 most played songs.
class _Playlist extends StatelessWidget {
  const _Playlist(this.recap);
  final YearRecap recap;

  @override
  Widget build(BuildContext context) {
    final history = context.watch<ListeningHistory>();
    final user = context.watch<UserLibrary>();
    final playlist = RecapPlaylist.existing(user, history, recap.year);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _Big(tr('Your Top Songs {0}', ['${recap.year}']), size: 38),
      const SizedBox(height: 8),
      _Small(tr('Your {0} most played songs.', ['${recap.topSongs.length}'])),
      const SizedBox(height: 20),
      Wrap(spacing: 8, runSpacing: 8, children: [for (final s in recap.topSongs.take(4)) _Cover(s.track, 84)]),
      const SizedBox(height: 24),
      if (playlist != null)
        FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: Colors.white, foregroundColor: Colors.black),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => PlaylistPage(playlist: playlist))),
          icon: const Icon(Icons.queue_music_rounded),
          label: Text(tr('Open playlist')),
        ),
      const SizedBox(height: 10),
      OutlinedButton.icon(
        style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Colors.white70)),
        onPressed: () => context.read<PlayerService>().playQueue([for (final s in recap.topSongs) s.track]),
        icon: const Icon(Icons.play_arrow_rounded),
        label: Text(tr('Play top songs')),
      ),
    ]);
  }
}
