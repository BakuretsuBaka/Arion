import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/album_artists.dart';
import '../core/track.dart';
import '../sources/source.dart' show httpClient, userAgent;
import 'archive_upload.dart';
import 'clean_names.dart';
import 'lrc_files.dart';
import 'lyrics.dart';
import 'square_cover.dart';
import 'track_metadata.dart';

/// A song's title, artist and album as Arion shows them; '' for unknown.
({String title, String artist, String album}) _names(Track t) {
  final cleaned = cleanedTags(t);
  final artist = cleaned?.artist ?? t.rawArtist;
  final album = cleaned?.album ?? t.album;
  return (
    title: cleaned?.title ?? t.rawTitle,
    artist: artist == 'Unknown artist' ? '' : artist,
    album: album == 'Unknown album' ? '' : album,
  );
}

String _dashed(String artist, String title) => artist.isEmpty ? title : '$artist - $title';

/// The upload page filled in for [songs]: one song, or the album [album].
ArchiveDetails archiveDraft(List<Track> songs, {String? album}) {
  final names = [for (final t in songs) _names(t)];
  final creator = album == null ? names.first.artist : albumArtists(songs) ?? '';
  final title = _dashed(creator, album ?? names.first.title);
  final year = songs.map((t) => t.year).nonNulls.where((y) => y > 0).firstOrNull;
  final seen = <String>{};
  return ArchiveDetails(
    title: title,
    identifier: ArchiveUpload.identifierFor(title),
    description: album == null
        ? title
        : [title, for (final (i, n) in names.indexed) '${i + 1}. ${n.artist == creator ? n.title : _dashed(n.artist, n.title)}'].join('\n'),
    tags: [
      for (final tag in [
        'music',
        for (final t in songs) ...t.genres,
        if (creator.isNotEmpty) creator,
        for (final n in names)
          if (n.artist.isNotEmpty) Track.primaryArtist(n.artist),
      ])
        if (seen.add(tag.toLowerCase())) tag,
    ],
    creator: creator,
    date: year == null ? '' : '$year',
  );
}

/// The picture Arion shows for [t] as a JPEG, or null.
Future<Uint8List?> archiveCover(Track t, {http.Client? client}) async {
  try {
    Uint8List? bytes;
    if (t.artPath case final path? when File(path).existsSync()) {
      bytes = await File(path).readAsBytes();
    }
    if (bytes == null && t.path != null) {
      final path = t.path!;
      bytes = await Isolate.run(() {
        try {
          return readMetadata(File(path), getImage: true).pictures.firstOrNull?.bytes;
        } catch (_) {
          return null;
        }
      });
    }
    final url = Uri.tryParse(t.artUrl ?? '');
    if (bytes == null && url != null && url.scheme == 'https') {
      final r = await (client ?? httpClient).get(url, headers: {'User-Agent': userAgent}).timeout(const Duration(seconds: 20));
      if (r.statusCode == 200 && r.bodyBytes.length <= 10 * 1000 * 1000) bytes = r.bodyBytes;
    }
    if (bytes == null) return null;
    final picture = bytes;
    return await Isolate.run(() => readPicture(picture)?.jpg);
  } catch (_) {
    return null;
  }
}

/// The lyrics file that goes beside a song's: timed lines as `.lrc`, else the
/// plain words as `.txt`. Null when there are none.
({String extension, String text})? archiveLyrics(Lyrics? found) {
  if (found == null || found.instrumental) return null;
  final lines = found.synced;
  if (lines != null && lines.isNotEmpty) return (extension: '.lrc', text: '${lrcText(lines)}\n');
  final plain = found.plain?.trim() ?? '';
  return plain.isEmpty ? null : (extension: '.txt', text: '$plain\n');
}

List<String> _fileNames(List<Track> songs, String? album) => ArchiveUpload.fileNames([
  for (final (i, t) in songs.indexed)
    (title: _names(t).title, extension: p.extension(t.path!), number: album == null ? null : t.trackNumber ?? i + 1),
]);

/// What tells one upload from another: these files, under these names. Only the
/// very same one goes on in the item an earlier try left behind; else that item
/// would keep a song under its old name too.
String archiveUploadKey(List<Track> songs, {required String auth, String? album, bool lyrics = false}) => [
  for (final (i, name) in _fileNames(songs, album).indexed) '${songs[i].id}\n$name',
  auth,
  '$lyrics',
].join('\n');

/// Uploads [songs] into one item and answers with each file's address. The
/// files sent are copies that carry the names Arion shows and the cover; your
/// own stay as they are. With [lyricsFor], a song's lyrics go along, as a file
/// of the same name and in the copy's tags.
Future<List<String>> uploadToArchive(
  List<Track> songs, {
  required ArchiveDetails details,
  required String auth,
  String? album,
  Future<Lyrics?> Function(Track)? lyricsFor,
  void Function(int done)? onProgress,
  http.Client? client,
  Directory? folder,
}) async {
  final directory = await (folder ?? await getTemporaryDirectory()).createTemp('archive');
  try {
    final names = _fileNames(songs, album);
    Uint8List? cover;
    for (final t in songs) {
      cover ??= await archiveCover(t);
    }
    for (final (i, t) in songs.indexed) {
      final shown = _names(t);
      final name = names[i];
      final copy = await File(t.path!).copy(p.join(directory.path, name));
      ({String extension, String text})? words;
      try {
        words = archiveLyrics(await lyricsFor?.call(t));
      } catch (_) {
        // The song goes without them.
      }
      if (TrackMetadata.editable(copy.path)) {
        // A file whose tags can't be written goes as it is.
        try {
          if (shown.artist.isNotEmpty) {
            final into = album ?? shown.album;
            await TrackMetadata.write(copy.path, title: shown.title, artist: shown.artist, album: into.isEmpty ? null : into);
          }
          await TrackMetadata.tag(copy.path, t, cover: cover);
          if (words != null) await TrackMetadata.addLyrics(copy.path, words.text.trim());
        } catch (_) {}
      }
      // Before the song, so the last song stays the last thing put.
      if (words != null) {
        final file = await File(p.setExtension(copy.path, words.extension)).writeAsString(words.text);
        await ArchiveUpload.put(file, p.basename(file.path), details: details, auth: auth, derive: false, client: client);
      }
      final last = i == songs.length - 1;
      await ArchiveUpload.put(copy, name, details: details, auth: auth, derive: last && cover == null, client: client);
      await copy.delete();
      onProgress?.call(i + 1);
    }
    if (cover != null) {
      final picture = await File(p.join(directory.path, 'cover.jpg')).writeAsBytes(cover);
      await ArchiveUpload.put(picture, 'cover.jpg', details: details, auth: auth, derive: true, client: client);
    }
    return [for (final name in names) ArchiveUpload.fileLink(details.identifier, name)];
  } finally {
    await directory.delete(recursive: true);
  }
}
