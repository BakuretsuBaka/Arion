import 'dart:io';

import 'package:arion/core/external_track.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/album_match.dart';
import 'package:arion/services/links.dart';
import 'package:arion/services/playlist_import.dart';
import 'package:arion/services/songlink.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Albums extends OnlineSource {
  _Albums(this.editions);
  final Map<String, List<String>> editions;

  @override
  String get id => 'fake';
  @override
  String get name => 'Fake';
  @override
  String get description => '';
  @override
  IconData get icon => Icons.album;
  @override
  Future<List<OnlineResult>> search(String query) async => const [];
  @override
  Future<List<OnlineResult>> searchAlbums(String query) async => [
        for (final edition in editions.keys)
          OnlineResult(title: 'Blue Hour', subtitle: 'Nova', kind: ResultKind.collection, collectionType: 'album', collectionId: edition),
      ];
  @override
  Future<List<Track>> expand(OnlineResult result) async => [
        for (final (i, title) in editions[result.collectionId]!.indexed)
          Track(id: 'link:${result.collectionId}$i', title: title, origin: TrackOrigin.link),
      ];
}

void main() {
  test('a FLAC soundtrack song, genres and a station’s other addresses survive sharing', () {
    for (final ending in ['mp3', 'flac']) {
      final song = Track(
        id: 'zophar:/soundfiles/game/pack/01.mp3',
        title: 'One',
        origin: TrackOrigin.zophar,
        uri: 'https://fi.zophar.net/soundfiles/game/pack/01.$ending',
        genres: const ['Chiptune'],
      );
      final back = trackFromExternalJson(song.toPortableJson());
      expect(back?.uri, song.uri);
      expect(back?.genres, ['Chiptune']);
    }
    final station = Track(
      id: 'radio:x',
      title: 'X',
      origin: TrackOrigin.radio,
      uri: 'https://example.com/a',
      alternateUris: const ['https://example.com/b', 'file:///etc/passwd'],
    );
    expect(trackFromExternalJson(station.toJson())?.alternateUris, ['https://example.com/b']);
  });

  test('a sparser copy of a saved song doesn’t take away what was known', () async {
    final dir = await Directory.systemTemp.createTemp('arion');
    addTearDown(() => dir.delete(recursive: true));
    final user = await UserLibrary.load(directory: dir);
    final rich = Track(
      id: 'yt:abc', title: 'Song', artist: 'Nova', album: 'Blue Hour', albumId: 'MPREb_1', year: 2001,
      trackNumber: 3, explicit: true, genres: ['Jazz'], origin: TrackOrigin.youtube,
    );
    final list = user.createPlaylist('a', tracks: [rich]);
    user.addToPlaylist(list, Track(id: 'yt:abc', title: 'Song', artist: 'Nova', album: 'Song', origin: TrackOrigin.youtube));
    final kept = user.stored('yt:abc')!;
    expect((kept.album, kept.albumId, kept.year, kept.trackNumber, kept.explicit), ('Blue Hour', 'MPREb_1', 2001, 3, true));
    expect(kept.genres, ['Jazz']);
    user.applyDetails(rich.copyWith(year: 2002));
    expect(user.stored('yt:abc')!.year, 2002);
  });

  test('one song’s link names the song, not its album', () {
    final archive = Track(id: 'archive:item/disc 1/02 Two.flac', title: 'Two', origin: TrackOrigin.archive, pageUrl: 'https://archive.org/details/item');
    final link = publicSongLink(archive)!;
    expect(MusicLink.parse(link), const MusicLink('archive', LinkKind.song, 'item/disc 1/02 Two.flac'));
    expect(MusicLink.parse('https://archive.org/details/item')!.kind, LinkKind.album);

    const page = 'https://downloads.khinsider.com/game-soundtracks/album/game/01%20One.mp3';
    expect(MusicLink.parse(page), const MusicLink('khinsider', LinkKind.song, page));

    final mail = Track(id: 'mailru:0123456789abcdef0123456789abcdef', title: 'M', origin: TrackOrigin.mailru);
    expect(MusicLink.parse(publicSongLink(mail)!), const MusicLink('mailru', LinkKind.song, '0123456789abcdef0123456789abcdef'));
  });

  test('JioSaavn artist and YouTube Music album links are known for what they are', () {
    expect(MusicLink.parse('https://www.jiosaavn.com/artist/nova-songs/abc_')!.kind, LinkKind.artist);
    expect(MusicLink.parse('https://music.youtube.com/playlist?list=OLAK5uy_abc'),
        const MusicLink('youtube', LinkKind.album, 'VLOLAK5uy_abc'));
    expect(MusicLink.parse('https://music.youtube.com/playlist?list=PLabc')!.kind, LinkKind.playlist);
  });

  test('a ListenFree or Audius album has a link to copy from its songs too', () {
    expect(albumLink([Track(id: 'listenfree:1', title: 'a', albumId: '42', origin: TrackOrigin.listenfree)]),
        'https://listenfree.in/album/42');
    final audius = Track(id: 'audius:1', title: 'a', albumId: 'x1', albumUrl: 'https://audius.co/n/album/blue', origin: TrackOrigin.audius);
    expect(albumLink([Track.fromJson(audius.toJson())]), 'https://audius.co/n/album/blue');
  });

  test('of two editions with as many songs, the one with the same songs is opened', () async {
    final wanted = ImportedList('Blue Hour', [
      for (final title in ['Dawn', 'Noon (Remastered)', 'Dusk']) ImportedSong(title, 'Nova'),
    ]);
    final found = await findAlbumResult(wanted, [
      _Albums({'other': ['Alpha', 'Beta', 'Gamma'], 'right': ['Dawn', 'Noon', 'Dusk']}),
    ]);
    expect(found?.result.collectionId, 'right');
  });
}
