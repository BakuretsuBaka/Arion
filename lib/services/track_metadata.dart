import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../core/genres.dart';
import '../core/track.dart';
import 'lyrics_tag.dart';
import 'mp4_tag_box.dart';

typedef CoverTags = ({
  String? title,
  String? artist,
  String? album,
  Duration? duration,
  int? trackNumber,
  int? discNumber,
});

/// Writes common tags using a temporary copy in the same directory. The
/// original remains available until the edited copy can be read back.
class TrackMetadata {
  static const extensions = {'.mp3', '.m4a', '.mp4', '.flac'};
  static final _writing = <String>{};

  static bool supports(String path) =>
      extensions.contains(p.extension(path).toLowerCase());

  /// Whether title, artist and album can be written into this file. WAV takes
  /// those, but no cover, so it isn't among [extensions].
  static bool editable(String path) => supports(path) || p.extension(path).toLowerCase() == '.wav';

  static Future<void> write(
    String path, {
    required String title,
    required String artist,
    String? album,
    List<String>? genres,
  }) async {
    final wanted = genres == null ? null : cleanGenres(genres);
    await _edit(path, (copy) {
      final tags = readAllMetadata(copy, getImage: true);
      tags.setTitle(title);
      tags.setArtist(artist);
      if (album != null) tags.setAlbum(album);
      if (wanted != null) {
        // MP4 and WAV files hold one genre text: "Pop; Rock", read back as two.
        final joined = wanted.isEmpty ? null : wanted.join('; ');
        if (tags is Mp4Metadata) {
          tags.genre = joined;
        } else if (tags is RiffMetadata) {
          tags.genre = joined;
        } else {
          tags.setGenres(wanted);
          // An ID3 tag keeps its old genre text unless this is cleared too.
          if (tags is Mp3Metadata) tags.contentType = null;
        }
      }
      _store(copy, tags);
      final verified = readMetadata(copy, getImage: false);
      if (verified.title != title ||
          _artistIn(copy) != artist ||
          (album != null && verified.album != album) ||
          (wanted != null && !listEquals(genresIn(copy), wanted))) {
        throw const FileSystemException(
          'Could not write these tags to this file.',
        );
      }
      return true;
    });
  }

  /// The genres a file's tags name, cleaned; none for a format that has no
  /// such tag.
  static List<String> genresIn(File file) {
    try {
      return cleanGenres(switch (readAllMetadata(file, getImage: false)) {
        Mp3Metadata a => a.genres,
        VorbisMetadata a => a.genres,
        Mp4Metadata a => [a.genre],
        RiffMetadata a => [a.genre],
        ApeMetadata a => a.genres,
      });
    } catch (_) {
      return const [];
    }
  }

  /// Fills in what the file doesn't say about itself from what Arion knows
  /// about [track]: title, artist, album, year, track and disc number and the
  /// cover. The file's own tags stay. Returns false when nothing was missing.
  ///
  /// [genres] are written only into a file that names no genre itself.
  static Future<bool> tag(String path, Track track, {Uint8List? cover, List<String> genres = const []}) async {
    if (!supports(path)) return false;
    String? known(String value, [String unknown = '']) =>
        value.trim().isEmpty || value == unknown ? null : value.trim();
    final wanted = (
      title: known(track.rawTitle, 'Unknown'),
      artist: known(track.rawArtist, 'Unknown artist'),
      album: known(track.album, 'Unknown album'),
      year: track.year,
      trackNumber: track.trackNumber,
      discNumber: track.discNumber,
      genres: cleanGenres(genres),
    );
    return _edit(path, _tagger(wanted, cover));
  }

  /// Writes [genres] into a file that names none; false when it already does
  /// (its own are never replaced) or there is nothing to write.
  static Future<bool> addGenres(String path, List<String> genres) => _edit(
    path,
    _tagger((title: null, artist: null, album: null, year: null, trackNumber: null, discNumber: null, genres: cleanGenres(genres)), null),
  );

  /// The lyrics a file's tags carry, or null.
  static String? lyricsIn(File file) {
    try {
      final text = switch (readAllMetadata(file, getImage: false)) {
        Mp3Metadata a => a.lyric,
        Mp4Metadata a => a.lyrics,
        VorbisMetadata a => a.lyric,
        ApeMetadata a => a.lyric,
        _ => null,
      };
      return text == null || text.trim().isEmpty ? null : text;
    } catch (_) {
      return null;
    }
  }

  /// Those of [paths] with no lyrics in their [tags], or no `.lrc` beside them.
  static Future<Set<String>> withoutLyrics(List<String> paths, {required bool tags, required bool lrc}) async {
    if (paths.isEmpty || !tags && !lrc) return const {};
    return Isolate.run(() => {
      for (final path in paths)
        if (lrc && !File(p.setExtension(path, '.lrc')).existsSync() || tags && supports(path) && lyricsIn(File(path)) == null) path,
    });
  }

  /// Writes [text] into a file that has no lyrics; false when it has some or
  /// can't take them. The file's own are never replaced.
  static Future<bool> addLyrics(String path, String text) async {
    if (!supports(path) || text.trim().isEmpty) return false;
    // Looked at first, so a file that has some isn't copied for nothing.
    if (await Isolate.run(() => !File(path).existsSync() || lyricsIn(File(path)) != null)) return false;
    return _edit(path, _lyricsAdder(text));
  }

  static bool Function(File) _lyricsAdder(String text) => (copy) {
    final original = readMetadata(copy, getImage: false);
    final extension = p.extension(copy.path).toLowerCase();
    if (extension == '.m4a' || extension == '.mp4') {
      final tags = readAllMetadata(copy, getImage: true);
      tags.setLyrics(text);
      _store(copy, tags);
    } else if (!putLyrics(copy, text)) {
      // An older kind of ID3 tag: rewritten first, then it takes them.
      _store(copy, readAllMetadata(copy, getImage: true));
      if (!putLyrics(copy, text)) return false;
    }
    if (lyricsIn(copy)?.trim() != text.trim() || _words(readMetadata(copy, getImage: false)) != _words(original)) {
      throw const FileSystemException('Could not write lyrics to this file.');
    }
    return true;
  };

  // Its own function, so the closure sent to the isolate holds only these.
  static bool Function(File) _tagger(
    ({String? title, String? artist, String? album, int? year, int? trackNumber, int? discNumber, List<String> genres}) wanted,
    Uint8List? cover,
  ) => (copy) {
    final original = readMetadata(copy, getImage: true);
    bool take(Object? value, Object? present) =>
        value != null && (present == null || present == '' || _cutShort(present, value));
    final title = take(wanted.title, original.title) ? wanted.title : null;
    final artist = take(wanted.artist, _artistIn(copy)) ? wanted.artist : null;
    final album = take(wanted.album, original.album) ? wanted.album : null;
    final year = take(wanted.year, original.year?.year == 0 ? null : original.year) ? wanted.year : null;
    final number = take(wanted.trackNumber, original.trackNumber) ? wanted.trackNumber : null;
    final disc = take(wanted.discNumber, original.discNumber) ? wanted.discNumber : null;
    final picture = cover == null || original.pictures.isNotEmpty ? null : _writable(cover);
    final mime = picture == null ? null : _imageMime(picture);
    final genres = wanted.genres.isEmpty || genresIn(copy).isNotEmpty ? const <String>[] : wanted.genres;
    if (title == null && artist == null && album == null && year == null && number == null && disc == null && mime == null && genres.isEmpty) {
      return false;
    }

    final tags = readAllMetadata(copy, getImage: true);
    if (title != null) tags.setTitle(title);
    if (artist != null) tags.setArtist(artist);
    if (album != null) tags.setAlbum(album);
    if (year != null) tags.setYear(DateTime(year));
    if (number != null) tags.setTrackNumber(number);
    if (disc != null) tags.setCD(disc, null);
    if (genres.isNotEmpty) {
      // MP4 and WAV files hold one genre text: "Pop; Rock", read back as two.
      if (tags is Mp4Metadata) {
        tags.genre = genres.join('; ');
      } else if (tags is RiffMetadata) {
        tags.genre = genres.join('; ');
      } else {
        tags.setGenres(genres);
        if (tags is Mp3Metadata) tags.contentType = null;
      }
    }
    if (mime != null) tags.setPictures([Picture(picture!, mime, PictureType.coverFront)]);
    _store(copy, tags);

    final verified = readMetadata(copy, getImage: false);
    if ((title != null && verified.title != title) ||
        (artist != null && _artistIn(copy) != artist) ||
        (album != null && verified.album != album) ||
        (genres.isNotEmpty && !listEquals(genresIn(copy), genres))) {
      throw const FileSystemException('Could not write these tags to this file.');
    }
    return true;
  };

  static void _store(File copy, dynamic tags) {
    // The writers for MP3 and FLAC drop lyrics: put them back afterwards.
    final lyrics = tags is Mp3Metadata || tags is VorbisMetadata ? lyricsIn(copy) : null;
    _write(copy, tags);
    if (lyrics != null) putLyrics(copy, lyrics);
  }

  static void _write(File copy, dynamic tags) {
    if (tags is Mp3Metadata && p.extension(copy.path).toLowerCase() == '.mp3') {
      // Untagged and ID3v1 files need an ID3v2 tag to hold all of this.
      Id3v4Writer().write(copy, tags);
    } else {
      final extension = p.extension(copy.path).toLowerCase();
      if (extension == '.m4a' || extension == '.mp4') ensureMp4TagBox(copy);
      if (extension == '.wav') _ensureWavInfo(copy);
      replaceMetadata(copy, tags);
    }
  }

  /// The tag writer only fills a list of tags that is already there, and
  /// silently drops them from a WAV file without one: add an empty list.
  static void _ensureWavInfo(File file) {
    final bytes = file.readAsBytesSync();
    final view = ByteData.sublistView(bytes);
    String name(int at) => String.fromCharCodes(bytes, at, at + 4);
    if (bytes.length < 12 || name(0) != 'RIFF' || name(8) != 'WAVE') return;
    var at = 12;
    while (at + 8 <= bytes.length) {
      final size = view.getUint32(at + 4, Endian.little);
      if (name(at) == 'LIST' && at + 12 <= bytes.length && name(at + 8) == 'INFO') return;
      at += 8 + size + (size & 1);
    }
    final out = BytesBuilder()
      ..add(bytes)
      // A last part of odd length is missing its padding byte.
      ..add([if (bytes.length.isOdd) 0])
      ..add('LIST'.codeUnits)
      ..add([4, 0, 0, 0])
      ..add('INFO'.codeUnits);
    final result = out.takeBytes();
    ByteData.sublistView(result).setUint32(4, result.length - 8, Endian.little);
    file.writeAsBytesSync(result);
  }

  /// The performer. For MP3 the library's summary prefers the album artist
  /// over it, which is not what was written.
  static String? _artistIn(File file) {
    final all = readAllMetadata(file, getImage: false);
    return all is Mp3Metadata ? all.leadPerformer : readMetadata(file, getImage: false).artist;
  }

  static (String?, String?, String?, int?, int?) _words(AudioMetadata m) =>
      (m.title, m.artist, m.album, m.trackNumber, m.discNumber);

  /// Old MP3 tags hold 30 characters: a name cut off there counts as missing.
  static bool _cutShort(Object present, Object full) =>
      present is String && full is String && present.length >= 28 && present.length <= 30 && full.length > present.length && full.startsWith(present);

  static CoverTags _coverTags(AudioMetadata metadata) => (
    title: metadata.title,
    artist: metadata.artist,
    album: metadata.album,
    duration: metadata.duration,
    trackNumber: metadata.trackNumber,
    discNumber: metadata.discNumber,
  );

  /// Returns actual file tags only when the file contains no embedded picture.
  static Future<CoverTags?> missingCoverTags(String path) async {
    if (!supports(path)) return null;
    return Isolate.run(() {
      if (FileSystemEntity.typeSync(path, followLinks: false) !=
          FileSystemEntityType.file) {
        return null;
      }
      final metadata = readMetadata(File(path), getImage: true);
      return metadata.pictures.isEmpty ? _coverTags(metadata) : null;
    });
  }

  /// [bytes] as a picture files take, JPEG or PNG: WebP, GIF and the like are
  /// turned into JPEG. Null when it can't be read.
  static Uint8List? _writable(Uint8List bytes) {
    if (_imageMime(bytes) != null) return bytes;
    try {
      final picture = img.decodeImage(bytes);
      return picture == null ? null : img.encodeJpg(picture, quality: 92);
    } catch (_) {
      return null;
    }
  }

  /// Adds a front cover, keeping any existing embedded artwork.
  static Future<bool> embedCover(
    String path,
    Uint8List bytes, {
    CoverTags? expected,
  }) async {
    if (!supports(path)) return false;
    final picture = _imageMime(bytes) != null ? bytes : await Isolate.run(() => _writable(bytes));
    final mime = picture == null ? null : _imageMime(picture);
    if (picture == null || mime == null) return false;
    return _edit(path, (copy) {
      final original = readMetadata(copy, getImage: true);
      if (original.pictures.isNotEmpty ||
          (expected != null && _coverTags(original) != expected)) {
        return false;
      }

      final tags = readAllMetadata(copy, getImage: false);
      tags.setPictures([Picture(picture, mime, PictureType.coverFront)]);
      _store(copy, tags);

      final verified = readMetadata(copy, getImage: true);
      final fingerprint = sha256.convert(picture);
      if (!verified.pictures.any(
            (picture) => sha256.convert(picture.bytes) == fingerprint,
          ) ||
          // Not the length: for MP3 it is estimated from the file's size.
          _words(verified) != _words(original)) {
        throw const FileSystemException(
          'Could not embed artwork in this file.',
        );
      }
      return true;
    });
  }

  static String? _imageMime(Uint8List bytes) {
    if (bytes.length >= 8 &&
        ByteData.sublistView(bytes).getUint64(0) == 0x89504e470d0a1a0a) {
      return 'image/png';
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xff &&
        bytes[1] == 0xd8 &&
        bytes[2] == 0xff) {
      return 'image/jpeg';
    }
    return null;
  }

  /// Told before Arion writes into a file; returns what to call once it has.
  static void Function() Function(String path)? aboutToEdit;

  static Future<bool> _edit(String path, bool Function(File) edit) async {
    final absolute = p.normalize(p.absolute(path));
    if (!editable(absolute)) {
      throw const FileSystemException('This audio format cannot be edited.');
    }
    if (!_writing.add(absolute)) {
      throw const FileSystemException('This file is already being edited.');
    }
    try {
      final written = aboutToEdit?.call(path);
      final changed = await Isolate.run(() => _rewrite(absolute, edit));
      if (changed) written?.call();
      return changed;
    } finally {
      _writing.remove(absolute);
    }
  }

  static bool _rewrite(String path, bool Function(File) edit) {
    final original = File(path);
    if (FileSystemEntity.typeSync(path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw const FileSystemException(
        'The audio file is missing or is a link.',
      );
    }
    // Only size and modification time tell that the audio changed. The change
    // time also moves when a sync tool (Dropbox, iCloud) marks or fetches a
    // file, which made editing files in their folders fail.
    final before = original.statSync();
    final work = original.parent.createTempSync('.arion-tags-');
    try {
      final copy = original.copySync(p.join(work.path, p.basename(path)));
      if (!edit(copy)) return false;
      final after = original.statSync();
      if (after.type != before.type ||
          after.size != before.size ||
          after.modified != before.modified ||
          FileSystemEntity.typeSync(path, followLinks: false) !=
              FileSystemEntityType.file) {
        throw const FileSystemException(
          'The audio file changed while it was being edited.',
        );
      }
      copy.setLastModifiedSync(before.modified);
      copy.renameSync(path);
      return true;
    } finally {
      work.deleteSync(recursive: true);
    }
  }
}
