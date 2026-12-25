import 'package:arion/core/track.dart';
import 'package:arion/services/song_radio.dart';
import 'package:arion/sources/soundcloud.dart';
import 'package:arion/sources/youtube_music.dart';
import 'package:flutter_test/flutter_test.dart';

final asked = <String>[];

class _Yt implements YouTubeMusicSource {
  @override
  Future<List<Track>> radio(String videoId) async {
    asked.add('youtube');
    return const [];
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Sc implements SoundCloudSource {
  @override
  Future<List<Track>> songStation(Track seed) async {
    asked.add('soundcloud');
    return [for (var i = 0; i < 4; i++) Track(id: 'sc:$i', title: 'Song $i', artist: 'Lamp Post', origin: TrackOrigin.soundcloud)];
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  test('a SoundCloud song asks SoundCloud first, a YouTube one YouTube', () async {
    Track seed(String id) => Track(id: id, title: 'Tide', artist: 'Ferries', origin: TrackOrigin.soundcloud);
    expect(await buildSongRadio(seed('sc:9'), [_Yt(), _Sc()]), hasLength(5));
    expect(asked, ['soundcloud']);
    asked.clear();
    expect(await buildSongRadio(seed('yt:9'), [_Yt(), _Sc()]), hasLength(5));
    expect(asked, ['youtube', 'soundcloud']);
    // A SoundCloud artist page's own station goes first, whatever the song.
    asked.clear();
    final own = [for (var i = 0; i < 4; i++) Track(id: 'sc:a$i', title: 'Own $i', artist: 'Ferries', origin: TrackOrigin.soundcloud)];
    final radio = await buildSongRadio(seed('yt:9'), [_Yt(), _Sc()], artist: 'Ferries', station: () async => own);
    expect(radio.map((t) => t.id), ['yt:9', 'sc:a0', 'sc:a1', 'sc:a2', 'sc:a3']);
    expect(asked, isEmpty);
  });
}
