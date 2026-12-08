import 'package:arion/core/names.dart';
import 'package:arion/core/track.dart';
import 'package:flutter_test/flutter_test.dart';

Track t(String id, {int? disc, int? no}) =>
    Track(id: 'local:$id', title: id, origin: TrackOrigin.local, discNumber: disc, trackNumber: no);

void main() {
  test('artists in any script compare by whole words', () {
    expect(sameArtist('Кино', 'кино'), isTrue);
    expect(sameArtist('Кино', 'Кино & Виктор Цой'), isTrue);
    expect(sameArtist('अरिजीत सिंह', 'Arijit Singh'), isFalse);
    expect(sameArtist('अरिजीत सिंह', 'अरिजीत सिंह, Shreya'), isTrue);
    expect(sameArtist('Al', 'Alan Walker'), isFalse); // used to match
    expect(sameArtist('', 'Anyone'), isFalse);
  });

  test('multi-disc albums play disc 1 before disc 2', () {
    final songs = [t('2-1', disc: 2, no: 1), t('1-2', disc: 1, no: 2), t('1-1', disc: 1, no: 1), t('x', no: 3)]
      ..sort(Track.compareAlbumOrder);
    expect([for (final s in songs) s.title], ['1-1', '1-2', 'x', '2-1']);
  });

  test('copyWith keeps every field it isn’t given', () {
    final a = Track(
        id: 'saavn:1', title: 'T', origin: TrackOrigin.saavn, artUrl: 'https://a.invalid/c.jpg',
        duration: const Duration(seconds: 3), pageUrl: 'https://a.invalid/p', discNumber: 2, trackNumber: 4);
    final b = a.copyWith(title: 'U');
    expect((b.title, b.artUrl, b.duration, b.pageUrl, b.discNumber, b.trackNumber),
        ('U', a.artUrl, a.duration, a.pageUrl, 2, 4));
    expect(Track.fromJson(a.toJson()).discNumber, 2);
  });
}
