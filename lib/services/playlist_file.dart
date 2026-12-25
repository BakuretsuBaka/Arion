import 'dart:convert';
import 'dart:typed_data';

import '../core/external_track.dart';
import '../core/track.dart';

/// A playlist as a file to hand to someone: like a playlist link, but with no
/// length limit and with the cover picture.
class PlaylistFile {
  const PlaylistFile({required this.name, required this.tracks, this.description, this.by, this.cover, this.coverExt = 'jpg'});

  final String name;
  final String? description;
  final String? by;
  final List<Track> tracks;
  final Uint8List? cover;
  final String coverExt;

  /// Ends in .json so every file picker offers it.
  static const extension = '.arion.json';
  static const maxBytes = 20 * 1024 * 1024;
  static const _maxCover = 8 * 1024 * 1024;
  static const _coverTypes = {'jpg', 'jpeg', 'png', 'webp', 'gif'};

  /// Local files can't be shared and are left out, and so is the picture when
  /// the file would be too large to open again.
  Uint8List encode() {
    final full = _encode(cover);
    return full.length <= maxBytes || cover == null ? full : _encode(null);
  }

  Uint8List _encode(Uint8List? cover) => utf8.encode(jsonEncode({
    'arion': 'playlist',
    'version': 1,
    'name': name,
    if (by != null && by!.trim().isNotEmpty) 'by': by!.trim(),
    if (description != null && description!.isNotEmpty) 'description': description,
    if (cover != null && cover.length <= _maxCover) 'cover': {'type': coverExt, 'data': base64Encode(cover)},
    'tracks': [for (final t in tracks) if (!t.isLocal && !t.fromJamHost && !(t.remix?.source.isLocal ?? false)) t.toPortableJson()],
  }));

  /// Null when [text] isn't one of these files. Anyone can write one, so only
  /// songs that pass the same checks as shared links are kept.
  static PlaylistFile? decode(String text) {
    try {
      final j = jsonDecode(text);
      if (j is! Map || j['arion'] != 'playlist' || j['tracks'] is! List) return null;
      Uint8List? cover;
      var ext = 'jpg';
      if (j['cover'] case {'type': final String type, 'data': final String data} when _coverTypes.contains(type) && data.length <= _maxCover * 4 ~/ 3 + 4) {
        try {
          cover = base64Decode(data);
          ext = type;
        } on FormatException {
          // A damaged picture: the songs still count.
        }
      }
      final name = j['name'];
      final by = j['by'];
      final description = j['description'];
      return PlaylistFile(
        name: name is String && name.trim().isNotEmpty ? name.trim() : 'Shared playlist',
        by: by is String ? by : null,
        description: description is String ? description : null,
        tracks: [for (final t in j['tracks'] as List) ?trackFromExternalJson(t)],
        cover: cover,
        coverExt: ext,
      );
    } on Object {
      return null;
    }
  }

  /// A file name made from the playlist's name that every system accepts.
  static String fileName(String name) {
    var safe = name.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '').trim();
    if (safe.length > 60) safe = String.fromCharCodes(safe.runes.take(60)).trim();
    return '${safe.isEmpty || safe.startsWith('.') ? 'playlist' : safe}$extension';
  }
}
