import 'package:arion/services/links.dart';
import 'package:arion/sources/archive.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  List<(String, String, String)> names(Map<String, dynamic> meta, List<Map<String, dynamic>> files) => [
    for (final t in ArchiveSource.tracksOf('item', meta, files, fallbackTitle: 'item'))
      (t.artist, t.title, t.downloadExtension!),
  ];

  test('a video item is one song, named from the item', () {
    final meta = {'title': 'Some Band - A Song (music video)', 'creator': 'Some Band'};
    expect(names(meta, [
      {'name': 'clip.mp4', 'format': 'MPEG4', 'source': 'original'},
      {'name': 'clip.ia.mp4', 'format': 'h.264', 'source': 'derivative', 'original': 'clip.mp4'},
      {'name': 'thumb.jpg', 'format': 'Thumbnail'},
    ]), [('Some Band', 'A Song', 'mp4')]);
    expect(names({'title': 'Some Band - A Song'}, [{'name': 'clip.mp4'}]), [('Some Band', 'A Song', 'mp4')]);
  });

  test('MP3s that carry their own names keep them, and win over video', () {
    expect(names({'title': 'Other - Thing', 'creator': 'Uploader'}, [
      {'name': '01 - x.mp3', 'format': 'VBR MP3', 'title': 'Real - Title', 'artist': 'Real Artist'},
      {'name': '02 - y.mp3', 'format': 'VBR MP3', 'title': 'Second'},
      {'name': 'clip.mp4'},
    ]), [('Real Artist', 'Real - Title', 'mp3'), ('Uploader', 'Second', 'mp3')]);
    expect(names({'title': 'A Tape'}, [{'name': '01 - Song.mp3'}, {'name': '02 - More.mp3'}]),
        [('Unknown artist', '01 - Song', 'mp3'), ('Unknown artist', '02 - More', 'mp3')]);
  });

  test('a link to a video file goes by its item, one to audio is read as it is', () {
    expect(MusicLink.parse('https://archive.org/download/item/Some%20Song.mp4'),
        const MusicLink('archive', LinkKind.song, 'item/Some Song.mp4'));
    expect(MusicLink.parse('https://archive.org/download/item/song.mp3'), isNull);
    expect(MusicLink.parse('https://archive.org/details/item'), const MusicLink('archive', LinkKind.album, 'item'));
  });
}
