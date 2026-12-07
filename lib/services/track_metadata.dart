import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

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

  static Future<void> write(
    String path, {
    required String title,
    required String artist,
    required String album,
  }) async {
    await _edit(path, (copy) {
      updateMetadata(copy, (tags) {
        tags.setTitle(title);
        tags.setArtist(artist);
        tags.setAlbum(album);
      });
      final verified = readMetadata(copy, getImage: false);
      if (verified.title != title ||
          verified.artist != artist ||
          verified.album != album) {
        throw const FileSystemException(
          'Could not write these tags to this file.',
        );
      }
      return true;
    });
  }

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

  /// Adds a JPEG or PNG front cover, keeping any existing embedded artwork.
  static Future<bool> embedCover(
    String path,
    Uint8List bytes, {
    CoverTags? expected,
  }) async {
    final mime = _imageMime(bytes);
    if (!supports(path) || mime == null) return false;
    return _edit(path, (copy) {
      final original = readMetadata(copy, getImage: true);
      if (original.pictures.isNotEmpty ||
          (expected != null && _coverTags(original) != expected)) {
        return false;
      }

      final tags = readAllMetadata(copy, getImage: false);
      tags.setPictures([Picture(bytes, mime, PictureType.coverFront)]);
      if (tags is Mp3Metadata &&
          p.extension(copy.path).toLowerCase() == '.mp3') {
        // ID3v1 and untagged MP3 files need an ID3v2 tag to hold pictures.
        Id3v4Writer().write(copy, tags);
      } else {
        replaceMetadata(copy, tags);
      }

      final verified = readMetadata(copy, getImage: true);
      final fingerprint = sha256.convert(bytes);
      if (!verified.pictures.any(
            (picture) => sha256.convert(picture.bytes) == fingerprint,
          ) ||
          _coverTags(verified) != _coverTags(original)) {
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

  static Future<bool> _edit(String path, bool Function(File) edit) async {
    final absolute = p.normalize(p.absolute(path));
    if (!supports(absolute)) {
      throw const FileSystemException('This audio format cannot be edited.');
    }
    if (!_writing.add(absolute)) {
      throw const FileSystemException('This file is already being edited.');
    }
    try {
      return await Isolate.run(() => _rewrite(absolute, edit));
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
    final before = original.statSync();
    final work = original.parent.createTempSync('.arion-tags-');
    try {
      final copy = original.copySync(p.join(work.path, p.basename(path)));
      if (!edit(copy)) return false;
      final after = original.statSync();
      if (after.type != before.type ||
          after.size != before.size ||
          after.modified != before.modified ||
          after.changed != before.changed ||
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
