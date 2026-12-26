import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/clean_names.dart';
import 'package:arion/services/track_metadata.dart';
import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Track file(String title, String artist, [String album = 'Unknown album']) =>
      Track(id: 'local:/m/a.m4a', title: title, artist: artist, album: album, origin: TrackOrigin.local, path: '/m/a.m4a');

  test('cleaned tags are those Arion shows, and nothing when they match', () async {
    addTearDown(() => Track.featured = 'off');
    expect(cleanedTags(file('Lanterns', 'Paper Ferries')), isNull);
    expect(cleanedTags(file('Paper Ferries - Lanterns', 'Paper Ferries', 'Paper Ferries - Lanterns')),
        (title: 'Lanterns', artist: 'Paper Ferries', album: 'Lanterns'));
    // A dash that isn't the file's own artist is part of the title.
    expect(cleanedTags(file('Harbour - Lanterns', 'Paper Ferries')), isNull);
    expect(cleanedTags(file('Lanterns (feat. Night Owl)', 'Paper Ferries')), isNull);
    Track.featured = 'move';
    final tags = cleanedTags(file('Lanterns (feat. Night Owl)', 'Paper Ferries', 'Harbour Lights'))!;
    expect(tags, (title: 'Lanterns', artist: 'Paper Ferries, Night Owl', album: null));

    // Written into a file, it has nothing left to clean; an album it doesn't name stays.
    final dir = Directory.systemTemp.createTempSync('arion-clean');
    addTearDown(() => dir.deleteSync(recursive: true));
    final audio = await File('test/fixtures/cover_backfill.m4a').copy('${dir.path}/a.m4a');
    final before = readMetadata(audio).album;
    await TrackMetadata.write(audio.path, title: tags.title, artist: tags.artist, album: tags.album);
    final read = readMetadata(audio);
    expect((read.title, read.artist, read.album), ('Lanterns', 'Paper Ferries, Night Owl', before));
    expect(cleanedTags(file(read.title!, read.artist!, read.album ?? 'Unknown album')), isNull);
  });
}
