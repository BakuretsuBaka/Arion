import 'package:arion/core/track.dart';
import 'package:arion/services/album_match.dart';
import 'package:arion/services/playlist_import.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter/material.dart' show IconData, Icons;
import 'package:flutter_test/flutter_test.dart';

class _Source extends OnlineSource {
  _Source(this.id, this.albums);
  @override
  final String id;
  /// title → (artist, song count)
  final Map<String, (String, int)> albums;
  @override
  String get name => id;
  @override
  String get description => '';
  @override
  IconData get icon => Icons.music_note;
  @override
  Future<List<OnlineResult>> search(String query) async => const [];
  @override
  Future<List<OnlineResult>> searchAlbums(String query) async => [
    for (final MapEntry(:key, :value) in albums.entries)
      OnlineResult(title: key, subtitle: '${value.$1} • 2020', kind: ResultKind.collection, collectionId: key),
  ];
  @override
  Future<List<Track>> expand(OnlineResult result) async => [
    for (var i = 0; i < albums[result.collectionId]!.$2; i++)
      Track(id: '$id:$i', title: 'Song $i', artist: 'Band', origin: TrackOrigin.saavn, uri: 'https://x.invalid/$i'),
  ];
}

void main() {
  ImportedList wanted(String name, int songs) => ImportedList(name, [for (var i = 0; i < songs; i++) ImportedSong('Song $i', 'Band')]);

  test('the same album by the same artist, with the closest song count', () async {
    final tracks = await findAlbum(wanted('Record', 10), [
      _Source('single', {'Record': ('Band', 1)}),
      _Source('other', {'Record': ('Someone Else', 10), 'Another': ('Band', 10)}),
      _Source('deluxe', {'Record (Deluxe)': ('Band', 16)}),
      _Source('exact', {'Record': ('Band', 10)}),
    ]);
    expect((tracks.length, tracks.first.id), (10, 'exact:0'));
  });

  test('nothing found is empty', () async {
    expect(await findAlbum(wanted('Record', 10), [_Source('a', const {})]), isEmpty);
    expect(await findAlbum(wanted('Record', 0), const []), isEmpty);
  });

  test('the artist is taken off Apple page titles', () {
    expect(albumTitle('Record by Band', 'Band'), 'Record');
    expect(albumTitle('Record von Band', 'Band'), 'Record');
    expect(albumTitle('Stand by Me', 'Band'), 'Stand by Me');
  });
}
