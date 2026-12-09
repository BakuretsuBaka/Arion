import 'package:arion/core/track.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('explicit survives saving and sharing, and is off by default', () {
    final t = Track(id: 'yt:abc', title: 'x', origin: TrackOrigin.youtube, explicit: true);
    expect(Track.fromJson(t.toJson()).explicit, isTrue);
    expect(t.copyWith(title: 'y').explicit, isTrue);
    final plain = Track(id: 'yt:def', title: 'x', origin: TrackOrigin.youtube);
    expect(plain.toJson().containsKey('explicit'), isFalse);
    expect(Track.fromJson(plain.toJson()).explicit, isFalse);
  });

  test('json round trip keeps online metadata', () {
    final t = Track(
      id: 'saavn:abc',
      title: 'Believer',
      artist: 'Imagine Dragons',
      album: 'Evolve',
      origin: TrackOrigin.saavn,
      artUrl: 'https://x/y.jpg',
      duration: const Duration(seconds: 204),
      uri: 'https://cdn/x_320.mp4',
      albumId: 'gvCWqZLfVbs_',
      downloadExtension: 'm4a',
    );
    final r = Track.fromJson(t.toJson());
    expect(r.id, t.id);
    expect(r.origin, TrackOrigin.saavn);
    expect(r.duration, t.duration);
    expect(r.albumId, 'gvCWqZLfVbs_');
    expect(r.uri, t.uri);
  });

  test('songs of the same album group together across sources', () {
    final local = Track(id: 'local:/m/1.mp3', title: 'Thunder', artist: 'Imagine Dragons', album: 'Evolve', origin: TrackOrigin.local);
    final online = Track(id: 'saavn:2', title: 'Believer', artist: 'Imagine Dragons, Lil Wayne', album: 'Evolve', origin: TrackOrigin.saavn);
    final deluxe = Track(id: 'saavn:3', title: 'Walking', artist: 'imagine dragons', album: 'Evolve (Deluxe)', origin: TrackOrigin.saavn);
    expect(local.albumKey, online.albumKey);
    expect(local.albumKey, deluxe.albumKey);
  });
}
