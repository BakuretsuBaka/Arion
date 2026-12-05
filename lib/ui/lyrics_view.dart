import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/track.dart';
import '../services/lyrics.dart';
import '../services/player.dart';
import '../services/settings.dart';

/// The lyrics of the song that's playing, or null while unknown / missing /
/// switched off. Starts the fetch if needed.
Lyrics? currentLyrics(BuildContext context) {
  final t = context.select<PlayerService, Track?>((p) => p.current);
  final enabled = context.select<SettingsService, bool>((s) => s.lyricsEnabled);
  final service = context.watch<LyricsService>();
  if (t == null || !enabled) return null;
  final l = service.cached(t);
  if (l == null && !service.knownMissing(t) && !service.isLoading(t)) service.get(t);
  return l;
}

/// The lyrics card in the player (accent background): current line bright,
/// sung lines a bit faded, the ones still to come dark.
Color cardLyricColor(ColorScheme scheme, int line, int current) {
  if (line == current) return scheme.onPrimaryContainer;
  if (line < current) return scheme.onPrimaryContainer.withValues(alpha: 0.7);
  return Color.lerp(scheme.primaryContainer, Colors.black, 0.55)!;
}

/// Full-screen lyrics colours, all taken from the song's cover like
/// Spotify: a deep shade of it behind the text, a bright shade for the
/// current line, sung lines white, upcoming ones dark.
class LyricsColors {
  const LyricsColors(this.background, this.current);
  final Color background;
  final Color current;

  static const neutral = LyricsColors(Color(0xFF3A3A3A), Colors.white);

  Color line(int line, int now) {
    if (line == now) return current;
    if (line < now) return Colors.white.withValues(alpha: 0.65);
    return Colors.black.withValues(alpha: 0.55);
  }
}

/// Worked out once per song; grey without a cover.
final Map<String, LyricsColors> _coverColors = {};
final Set<String> _coverPending = {};

LyricsColors lyricsColors(BuildContext context, Track? t) {
  if (t == null) return LyricsColors.neutral;
  final cached = _coverColors[t.id];
  if (cached != null) return cached;
  final ImageProvider? image = t.artBytes != null
      ? MemoryImage(t.artBytes!)
      : t.artUrl != null
          ? NetworkImage(t.artUrl!)
          : null;
  if (image == null) return LyricsColors.neutral;
  if (_coverPending.add(t.id)) {
    final element = context as Element;
    ColorScheme.fromImageProvider(provider: image, brightness: Brightness.dark).then((s) {
      final hsl = HSLColor.fromColor(s.primaryContainer);
      final sat = hsl.saturation;
      _coverColors[t.id] = LyricsColors(
        hsl.withLightness(hsl.lightness.clamp(0.22, 0.32)).withSaturation(sat.clamp(0.0, 0.55)).toColor(),
        // Bright enough to stand out from the white sung lines, unless the
        // cover is almost grey (then plain white reads best).
        sat < 0.12 ? Colors.white : hsl.withLightness(0.78).withSaturation(sat.clamp(0.45, 0.9)).toColor(),
      );
    }).catchError((_) {
      _coverColors[t.id] = LyricsColors.neutral;
    }).whenComplete(() {
      _coverPending.remove(t.id);
      if (element.mounted) element.markNeedsBuild();
    });
  }
  return LyricsColors.neutral;
}

void openLyrics(BuildContext context) =>
    Navigator.of(context).push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => const LyricsPage()));

/// Spotify's lyrics card under the player: a few lines around the current
/// one; tap to open the full lyrics.
class LyricsCard extends StatelessWidget {
  const LyricsCard({super.key, this.maxLines = 6});
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final lyrics = currentLyrics(context);
    if (lyrics == null || lyrics.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final bg = scheme.primaryContainer;
    final fg = scheme.onPrimaryContainer;
    final position = context.select<PlayerService, Duration>((p) => p.position);

    Widget body;
    if (lyrics.instrumental && lyrics.synced == null && (lyrics.plain ?? '').trim().isEmpty) {
      body = Text(
        '♪ Instrumental',
        style: TextStyle(color: fg, fontSize: 18, fontWeight: FontWeight.w700),
      );
    } else if (lyrics.synced != null) {
      final lines = lyrics.synced!;
      final cur = lyrics.lineAt(position);
      final start = (cur - 1).clamp(0, (lines.length - maxLines).clamp(0, lines.length));
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = start; i < (start + maxLines).clamp(0, lines.length); i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Text(
                lines[i].text.isEmpty ? '♪' : lines[i].text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: cardLyricColor(scheme, i, cur)),
              ),
            ),
        ],
      );
    } else {
      body = Text(
        lyrics.plain!.trim(),
        maxLines: maxLines,
        overflow: TextOverflow.fade,
        style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: fg, height: 1.5),
      );
    }

    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => openLyrics(context),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    'Lyrics',
                    style: TextStyle(color: fg, fontWeight: FontWeight.w700, fontSize: 15),
                  ),
                  const Spacer(),
                  Icon(Icons.open_in_full_rounded, size: 18, color: fg),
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
  const LyricsPage({super.key});

  @override
  State<LyricsPage> createState() => _LyricsPageState();
}

class _LyricsPageState extends State<LyricsPage> {
  final _scroll = ScrollController();
  final _keys = <int, GlobalKey>{};
  int _shown = -2;
  String? _trackId;
  DateTime _userScrolledAt = DateTime(2000);

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _follow(int line) {
    if (line == _shown) return;
    // First time (page just opened / new song): jump straight there.
    final first = _shown == -2;
    _shown = line;
    // Let the user read ahead / back for a few seconds before following again.
    if (DateTime.now().difference(_userScrolledAt) < const Duration(seconds: 4)) return;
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
    final player = context.watch<PlayerService>();
    final t = player.current;
    final lyrics = currentLyrics(context);
    final loading = t != null && context.watch<LyricsService>().isLoading(t);
    final colors = lyricsColors(context, t);
    final bg = colors.background;
    const fg = Colors.white;
    if (t?.id != _trackId) {
      _trackId = t?.id;
      _shown = -2;
      _keys.clear();
      if (_scroll.hasClients) _scroll.jumpTo(0);
    }

    Widget content;
    if (t == null) {
      content = const Center(child: Text('Nothing playing'));
    } else if (lyrics == null || lyrics.isEmpty) {
      content = Center(
        child: loading
            ? const CircularProgressIndicator()
            : Text('No lyrics found for this song', style: TextStyle(color: fg)),
      );
    } else if (lyrics.synced != null) {
      final lines = lyrics.synced!;
      final cur = lyrics.lineAt(player.position);
      _follow(cur);
      content = NotificationListener<UserScrollNotification>(
        onNotification: (_) {
          _userScrolledAt = DateTime.now();
          return false;
        },
        // Every line is built (lyrics are short) so the current one can be
        // scrolled to even when it's far down.
        child: SingleChildScrollView(
          controller: _scroll,
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 240),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < lines.length; i++)
                () {
                  final key = _keys.putIfAbsent(i, GlobalKey.new);
                  return InkWell(
                    key: key,
                    borderRadius: BorderRadius.circular(8),
                    onTap: () {
                      _userScrolledAt = DateTime(2000);
                      player.seek(lines[i].time);
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: AnimatedDefaultTextStyle(
                        duration: const Duration(milliseconds: 200),
                        style: TextStyle(
                          fontSize: 26,
                          height: 1.25,
                          fontWeight: FontWeight.w800,
                          color: colors.line(i, cur),
                        ),
                        child: Text(lines[i].text.isEmpty ? '♪' : lines[i].text),
                      ),
                    ),
                  );
                }(),
            ],
          ),
        ),
      );
    } else {
      content = SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 120),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if ((lyrics.plain ?? '').trim().isEmpty)
              Text(
                '♪ Instrumental',
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: fg),
              )
            else
              Text(
                lyrics.plain!.trim(),
                style: TextStyle(
                  fontSize: 22,
                  height: 1.5,
                  fontWeight: FontWeight.w700,
                  color: fg,
                ),
              ),
            const SizedBox(height: 16),
            Text(
              'These lyrics aren’t synced to the song.',
              style: TextStyle(color: fg.withValues(alpha: 0.6)),
            ),
          ],
        ),
      );
    }

    final total = player.duration.inMilliseconds;
    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        backgroundColor: bg,
        foregroundColor: fg,
        leading: IconButton(
          tooltip: 'Close',
          icon: const Icon(Icons.keyboard_arrow_down_rounded),
          onPressed: () => Navigator.pop(context),
        ),
        centerTitle: true,
        title: t == null
            ? null
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    t.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                  ),
                  Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
                ],
              ),
      ),
      body: Column(
        children: [
          Expanded(child: content),
          if (t != null)
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: LinearProgressIndicator(
                        value: total == 0 ? 0 : (player.position.inMilliseconds / total).clamp(0.0, 1.0),
                        minHeight: 3,
                        color: fg,
                        backgroundColor: fg.withValues(alpha: 0.2),
                      ),
                    ),
                    const SizedBox(width: 12),
                    IconButton.filled(
                      tooltip: player.playing ? 'Pause' : 'Play',
                      style: IconButton.styleFrom(
                        backgroundColor: fg,
                        foregroundColor: bg,
                      ),
                      onPressed: player.toggle,
                      icon: Icon(player.playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
