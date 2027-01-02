import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';


import '../../core/track.dart';
import '../../services/lyrics.dart';
import '../../services/year_lookup.dart';
import '../../core/track_query.dart';
import '../../core/play_context.dart';
import '../../services/library.dart';
import '../../services/genre_lookup.dart';
import '../../services/player.dart';
import '../../services/settings.dart';
import '../../services/user_library.dart';
import '../collection_page.dart';
import '../widgets/artwork.dart';
import '../widgets/card_menu.dart';
import '../widgets/open_once.dart';
import '../widgets/track_actions.dart' show openArtistNamed;
import 'empty_library.dart';
import '../../l10n/tr.dart';

class AlbumsTab extends StatelessWidget {
  const AlbumsTab({super.key, required this.onGoOnline, this.artists = false, this.query = ''});
  final VoidCallback onGoOnline;
  final bool artists;
  final String query;

  static List<Artist> _withFollowed(List<Artist> own, String followed) {
    if (followed.isEmpty) return own;
    final here = {for (final a in own) UserLibrary.followKey(a.name)};
    final more = [for (final name in followed.split('\n')) if (!here.contains(UserLibrary.followKey(name))) Artist(name, const [])];
    return more.isEmpty ? own : ([...own, ...more]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase())));
  }

  @override
  Widget build(BuildContext context) {
    final lib = context.watch<LibraryService>();
    final player = context.read<PlayerService>();
    final scheme = Theme.of(context).colorScheme;
    // Those you follow are listed, songs or not.
    final followed = artists ? context.select((UserLibrary u) => u.followedArtists.join('\n')) : '';
    if (lib.tracks.isEmpty && followed.isEmpty) return EmptyLibrary(onGoOnline: onGoOnline);

    final q = query.trim().toLowerCase();
    final fields = FieldQuery(query);
    bool matches(String a, String b) => q.isEmpty || a.toLowerCase().contains(q) || b.toLowerCase().contains(q);
    // What only a song can answer keeps those with a song that does.
    if (fields.years.isNotEmpty) YearLookup.shared?.want(lib.tracks);
    if (fields.genres.isNotEmpty) GenreLookup.shared?.want(lib.tracks);
    if (fields.lyrics.isNotEmpty) context.select((LyricsService? l) => l?.searchRevision);
    bool hasSong(List<Track> songs) => !fields.songOnly && fields.consoles.isEmpty || songs.any((t) => fields.track(t, yearOf: YearLookup.yearFor, genresOf: GenreLookup.genresOf));
    bool artistShown(String name, List<Track> songs) => fields.isEmpty ? matches(name, '') : fields.albums.isEmpty && fields.artist(name) && hasSong(songs);
    bool albumShown(String name, String artist, List<Track> songs) =>
        fields.isEmpty ? matches(name, artist) : fields.album(name) && fields.artist(artist) && hasSong(songs);
    final addedOnly = !artists && context.select<SettingsService, bool>((s) => s.albumsAddedOnly);
    final followedOnly = artists && context.select<SettingsService, bool>((s) => s.artistsFollowedOnly);
    final user = addedOnly || followedOnly ? context.watch<UserLibrary>() : null;
    final artistItems = artists
        ? [for (final a in _withFollowed(lib.artists, followed)) if (artistShown(a.name, a.tracks) && (!followedOnly || user!.isFollowing(a.name))) a]
        : const <Artist>[];
    final albumItems = artists
        ? const <Album>[]
        : [
            for (final a in lib.albums)
              if (albumShown(a.name, a.artist, a.tracks) && (user == null || user.savedAlbum(UserLibrary.albumSaveKey(a.tracks.first)) != null)) a,
          ];
    if (!artists && albumItems.isEmpty && (addedOnly || q.isNotEmpty)) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            tr(addedOnly && q.isEmpty ? 'No albums added yet. Tap the heart on an album to add it.' : 'No albums found'),
            textAlign: TextAlign.center,
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
        ),
      );
    }

    if (artists && artistItems.isEmpty && (followedOnly || q.isNotEmpty)) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            tr(followedOnly && q.isEmpty ? 'No followed artists yet. You can follow an artist from the ⋯ menu of their page.' : 'No artists found'),
            textAlign: TextAlign.center,
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
        ),
      );
    }

    return GridView.builder(
      padding: const EdgeInsets.all(16),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 210, mainAxisSpacing: 16, crossAxisSpacing: 16, childAspectRatio: 0.78),
      itemCount: artists ? artistItems.length : albumItems.length,
      itemBuilder: (context, i) {
        final artist = artists ? artistItems[i] : null;
        final album = artists ? null : albumItems[i];
        final name = artist?.name ?? album!.name;
        final tracks = artist?.tracks ?? album!.tracks;
        final sub = artists ? (tracks.isEmpty ? tr('Following') : songCountText(tracks.length)) : album!.artist;
        final art = artist?.artBytes ?? album?.artBytes;
        final url = artist?.artUrl ?? album?.artUrl;
        final file = artist?.artPath ?? album?.artPath;
        void menu([Offset? at]) => artists
            ? showArtistCardMenu(context, name, at: at, tracks: tracks,
                leading: SizedBox(width: 48, child: ArtistArtwork(name: name, file: file, bytes: art, url: url, tracks: tracks, size: 48)))
            : CardCollection(title: name, subtitle: sub, isAlbum: true, tracks: tracks,
                leading: Artwork(file: file, bytes: art, url: url, size: 48, radius: 6, icon: Icons.album_rounded)).showMenu(context, at: at);
        return InkWell(
          borderRadius: BorderRadius.circular(20),
          onLongPress: menu,
          onSecondaryTapUp: (d) => menu(d.globalPosition),
          onTap: () => tracks.isEmpty ? openArtistNamed(context, name) : openOnce(
                Navigator.of(context),
                artists ? artistPageKey(name) : albumPageKey(tracks.first.albumKey),
                (_) => CollectionPage(
                    title: name, subtitle: sub, tracks: tracks, artBytes: art, artUrl: url, artPath: file, isAlbum: !artists,
                    artistName: artists ? name : null,
                    icon: artists ? Icons.person_rounded : Icons.album_rounded),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Stack(children: [
              if (artists)
                ArtistArtwork(name: name, file: file, bytes: art, url: url, tracks: tracks)
              else
                Artwork(file: file, bytes: art, url: url, radius: 20, icon: Icons.album_rounded),
              if (tracks.isNotEmpty) Positioned(
                left: 8,
                bottom: 8,
                child: Builder(builder: (context) {
                  final list = artists
                      ? null
                      : PlayContext.collection(title: name, subtitle: sub, isAlbum: true, tracks: tracks, artUrl: url);
                  final owner = pageOwner(name, artist: name);
                  final (here, heard) = context.select<PlayerService, (bool, bool)>((p) => p.isOn(list ?? owner) ? (true, p.playingOrStarting) : (false, false));
                  return IconButton.filled(
                    tooltip: here && heard ? tr('Pause') : tr('Play'),
                    style: IconButton.styleFrom(backgroundColor: Colors.black54, foregroundColor: Colors.white),
                    // The same "Playing from" and Recently played as the page.
                    onPressed: () {
                      if (here) return unawaited(player.toggle());
                      void play() => player.playQueue(tracks, shuffled: artists ? null : false, from: name, context: list);
                      artists ? player.playOwned(owner, play) : play();
                    },
                    icon: Icon(here && heard ? Icons.pause_rounded : Icons.play_arrow_rounded),
                  );
                }),
              ),
            ]),
            const SizedBox(height: 8),
            Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
            Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
          ]),
        );
      },
    );
  }
}
