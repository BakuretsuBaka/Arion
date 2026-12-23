import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/track.dart';
import '../l10n/tr.dart';
import '../services/page_songs.dart';
import '../services/player.dart';
import 'collection_page.dart';

/// A page's own song list, shown like an album's. It opens at once and each
/// song's details appear as its file is read.
class PageListPage extends StatefulWidget {
  const PageListPage({super.key, required this.songs, required this.page});

  final PageSongs songs;
  final String page;

  /// Fills [songs], and keeps songs already queued up to date.
  static Future<void> fill(PageSongs songs, PlayerService player, {void Function()? changed}) => songs.fill(changed: (was, now) {
        was.id == now.id ? player.refreshTrack(now) : player.replaceTrack(was.id, now);
        changed?.call();
      });

  @override
  State<PageListPage> createState() => _PageListPageState();
}

class _PageListPageState extends State<PageListPage> {
  @override
  void initState() {
    super.initState();
    unawaited(PageListPage.fill(widget.songs, context.read<PlayerService>(), changed: () {
      if (mounted) setState(() {});
    }));
  }

  @override
  Widget build(BuildContext context) {
    final tracks = List<Track>.of(widget.songs.tracks);
    return CollectionPage(
      title: widget.songs.list.title,
      subtitle: songCountText(tracks.length),
      tracks: tracks,
      artPath: tracks.first.artPath,
      artUrl: tracks.first.artUrl,
      pageUrl: widget.page,
      playlistKey: widget.page,
      icon: Icons.queue_music_rounded,
    );
  }
}
