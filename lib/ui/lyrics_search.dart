import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/errors.dart';
import '../core/track.dart';
import '../l10n/tr.dart';
import '../services/lyrics.dart';

/// Lyrics to choose from when the ones found are of another song or cut.
class LyricsSearchPage extends StatefulWidget {
  const LyricsSearchPage({super.key, required this.track});
  final Track track;

  @override
  State<LyricsSearchPage> createState() => _LyricsSearchPageState();
}

class _LyricsSearchPageState extends State<LyricsSearchPage> {
  late final _title = TextEditingController(text: LyricsService.cleanTitle(widget.track.rawTitle));
  late final _artist = TextEditingController(text: widget.track.artist == 'Unknown artist' ? '' : Track.primaryArtist(widget.track.rawArtist));
  List<LyricsEntry>? _found;
  Object? _error;
  int _asked = 0;

  @override
  void initState() {
    super.initState();
    _search();
  }

  @override
  void dispose() {
    _title.dispose();
    _artist.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    if (_title.text.trim().isEmpty) return;
    final asked = ++_asked;
    setState(() {
      _found = null;
      _error = null;
    });
    try {
      final found = await context.read<LyricsService>().search(_title.text, _artist.text);
      if (mounted && asked == _asked) setState(() => _found = found);
    } catch (e) {
      if (mounted && asked == _asked) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final lyrics = context.read<LyricsService>();
    final faint = TextStyle(color: scheme.onSurfaceVariant);
    return Scaffold(
      appBar: AppBar(title: Text(tr('Choose lyrics'))),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
          child: Column(children: [
            TextField(
              controller: _title,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(labelText: tr('Title')),
              onSubmitted: (_) => _search(),
            ),
            TextField(
              controller: _artist,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                labelText: tr('Artist'),
                suffixIcon: IconButton(tooltip: tr('Search'), icon: const Icon(Icons.search_rounded), onPressed: _search),
              ),
              onSubmitted: (_) => _search(),
            ),
          ]),
        ),
        if (lyrics.isChosen(widget.track))
          ListTile(
            leading: const Icon(Icons.undo_rounded),
            title: Text(tr('Use the lyrics Arion finds')),
            onTap: () {
              lyrics.unchoose(widget.track).ignore();
              Navigator.pop(context);
            },
          ),
        Expanded(
          child: switch ((_found, _error)) {
            (_, final error?) => Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(friendlyError(error), textAlign: TextAlign.center),
                  const SizedBox(height: 12),
                  OutlinedButton(onPressed: _search, child: Text(tr('Try again'))),
                ]),
              ),
            (null, _) => const Center(child: CircularProgressIndicator()),
            (final found?, _) when found.isEmpty => Center(child: Text(tr('No lyrics found'))),
            (final found?, _) => ListView.builder(
                itemCount: found.length,
                itemBuilder: (context, i) {
                  final entry = found[i];
                  return ListTile(
                    isThreeLine: true,
                    title: Text(entry.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(
                        [
                          entry.artist,
                          if (entry.duration case final length?) formatDuration(length),
                          entry.synced ? tr('Synced') : tr('Not synced'),
                        ].join(' • '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(entry.start, maxLines: 2, overflow: TextOverflow.ellipsis, style: faint),
                    ]),
                    onTap: () {
                      lyrics.choose(widget.track, entry).ignore();
                      Navigator.pop(context);
                    },
                  );
                },
              ),
          },
        ),
      ]),
    );
  }
}

/// Moves the lyrics of a song earlier or later while it plays.
class LyricsTiming extends StatelessWidget {
  const LyricsTiming({super.key, required this.track});
  final Track track;

  @override
  Widget build(BuildContext context) {
    final ms = context.select((LyricsService s) => s.shiftOf(track).inMilliseconds);
    final lyrics = context.read<LyricsService>();
    final seconds = (ms.abs() / 1000).toStringAsFixed(1);
    Widget step(int by) => TextButton(
          style: TextButton.styleFrom(minimumSize: const Size(44, 44), padding: const EdgeInsets.symmetric(horizontal: 6)),
          onPressed: () => lyrics.setShift(track, Duration(milliseconds: ms + by)).ignore(),
          child: Text('${by < 0 ? '−' : '+'}${(by.abs() / 1000).toStringAsFixed(1)}'),
        );
    return FittedBox(fit: BoxFit.scaleDown, child: Row(mainAxisSize: MainAxisSize.min, children: [
      step(-500),
      step(-100),
      TextButton(
        onPressed: ms == 0 ? null : () => lyrics.setShift(track, Duration.zero).ignore(),
        child: Text(ms == 0 ? tr('Lyrics on time') : ms > 0 ? tr('{0} s later', [seconds]) : tr('{0} s earlier', [seconds])),
      ),
      step(100),
      step(500),
    ]));
  }
}
