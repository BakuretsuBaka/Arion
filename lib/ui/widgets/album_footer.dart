import 'package:flutter/material.dart';

import '../../core/track.dart';
import '../../services/album_details.dart';

/// Release date, label and copyright under an album's songs, as far as known.
class AlbumFooter extends StatefulWidget {
  const AlbumFooter({super.key, required this.album, required this.tracks});
  final String album;
  final List<Track> tracks;

  @override
  State<AlbumFooter> createState() => _AlbumFooterState();
}

class _AlbumFooterState extends State<AlbumFooter> {
  late Future<AlbumFacts> _facts = AlbumDetails.shared.of(widget.album, widget.tracks);

  @override
  void didUpdateWidget(AlbumFooter old) {
    super.didUpdateWidget(old);
    if (old.album != widget.album || old.tracks.firstOrNull?.id != widget.tracks.firstOrNull?.id) {
      _facts = AlbumDetails.shared.of(widget.album, widget.tracks);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<AlbumFacts>(
    future: _facts,
    builder: (context, snapshot) {
      final facts = snapshot.data ?? AlbumDetails.none;
      if (facts == AlbumDetails.none) return const SizedBox.shrink();
      final style = TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 12);
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (facts.released case final date?) Text(MaterialLocalizations.of(context).formatShortDate(date), style: style.copyWith(fontSize: 14)),
          if (facts.label case final label?) Text(label, style: style),
          if (facts.copyright case final copyright?) Text(copyright, style: style),
        ]),
      );
    },
  );
}
