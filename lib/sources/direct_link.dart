import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../core/track.dart';
import '../l10n/tr.dart';
import 'source.dart' show httpClient, userAgent;

/// A song found from a link straight to an audio file, with its cover if the
/// file carries one.
typedef LinkedSong = ({Track track, Uint8List? cover});

/// Songs from a pasted link to an audio file on any website
/// (`https://example.com/music/song.mp3`). What the file says about itself
/// (title, artist, album, cover) is read from its start; without tags the
/// file name is used.
class DirectLink {
  static const extensions = {'.mp3', '.m4a', '.aac', '.ogg', '.oga', '.opus', '.flac', '.wav'};

  /// How much of the start of a file is read for its tags.
  static const maxHead = 2 * 1024 * 1024;

  /// The address in [text] when it is a link to an audio file, else null.
  static Uri? parse(String text) {
    final t = text.trim();
    if (t.isEmpty || t.contains(RegExp(r'\s'))) return null;
    final u = Uri.tryParse(t);
    if (u == null || (u.scheme != 'http' && u.scheme != 'https') || u.host.isEmpty || u.userInfo.isNotEmpty) {
      return null;
    }
    final name = u.pathSegments.isEmpty ? '' : u.pathSegments.last.toLowerCase();
    return extensions.contains(p.extension(name)) ? u.removeFragment() : null;
  }

  static bool isAudio(String text) => parse(text) != null;

  /// No host, this computer or a home network: its names (also one without a
  /// dot, such as "router") and its addresses, IPv4 and IPv6.
  static final ownNetwork = RegExp(
      r'^($|[^.:]+\.?$|.*\.(local|localhost|localdomain|lan|home|internal|home\.arpa)\.?$'
      r'|(0|10|127)\.|192\.168\.|169\.254\.|172\.(1[6-9]|2\d|3[01])\.|100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.'
      r'|::|f[cd][0-9a-f]{2}:|fe[89ab][0-9a-f]:)');

  /// The `https` address worth trying for an `http` link, or null. Home
  /// network servers and unusual ports hardly ever have one.
  static Uri? secured(Uri link) =>
      link.scheme != 'http' || link.hasPort || ownNetwork.hasMatch(link.host) ? null : link.replace(scheme: 'https');

  /// The song id for [link]: the same link is the same song everywhere.
  static String idOf(Uri link) => 'link:$link';

  /// The song behind [text]; throws a readable error when the link does not
  /// answer or is not audio.
  ///
  /// An `http` link is taken over `https` when that serves the audio too. Not
  /// for one already saved ([known]), which would otherwise appear twice.
  static Future<LinkedSong> load(String text, {http.Client? client, bool Function(String id)? known}) async {
    final pasted = parse(text);
    if (pasted == null) throw Exception(tr('That isn’t a link to an audio file'));
    var link = pasted;
    (Uint8List, int?)? start;
    final secure = secured(link);
    if (secure != null && !(known?.call(idOf(link)) ?? false)) {
      try {
        start = await _head(secure, client ?? httpClient, answerIn: const Duration(seconds: 3), audioOnly: true);
        link = secure;
      } catch (_) {
        // No https there: the link as it was pasted.
      }
    }
    final (head, size) = start ?? await _head(link, client ?? httpClient);
    final tags = await _tags(head, size, p.extension(link.pathSegments.last).toLowerCase());
    final named = _fromName(link);
    String? pick(String? tag) => tag == null || tag.trim().isEmpty ? null : cleanTag(tag);
    return (
      track: Track(
        id: idOf(link),
        title: pick(tags?.title) ?? named.title,
        artist: pick(tags?.artist) ?? named.artist ?? 'Unknown artist',
        album: pick(tags?.album) ?? 'Unknown album',
        origin: TrackOrigin.link,
        uri: link.toString(),
        pageUrl: link.toString(),
        duration: tags?.duration,
        year: tags?.year,
        trackNumber: tags?.trackNumber,
        downloadExtension: p.extension(link.pathSegments.last).toLowerCase().substring(1),
      ),
      cover: tags?.cover,
    );
  }

  /// What the file at [link] says about itself, from its start; null when it
  /// can't be read.
  static Future<LinkedTags?> tagsOf(Uri link, {http.Client? client}) async {
    try {
      final (head, size) = await _head(link, client ?? httpClient);
      return await _tags(head, size, p.extension(link.path).toLowerCase());
    } catch (_) {
      return null;
    }
  }

  /// A title (and artist, for "Artist - Title") from the file name.
  static ({String title, String? artist}) _fromName(Uri link) {
    var name = link.pathSegments.last;
    try {
      name = Uri.decodeComponent(name);
    } on FormatException {
      // Keep the name as it is written.
    }
    name = p.basenameWithoutExtension(name).replaceAll('_', ' ').trim();
    final parts = name.split(' - ');
    if (parts.length >= 2 && parts.first.trim().isNotEmpty) {
      return (title: parts.sublist(1).join(' - ').trim(), artist: parts.first.trim());
    }
    return (title: name.isEmpty ? link.host : name, artist: null);
  }

  /// The start of the file: the whole ID3 tag (and some audio after it) for
  /// MP3, [maxHead] bytes of anything else. Only that much is downloaded.
  static Future<(Uint8List, int?)> _head(Uri link, http.Client client, {Duration answerIn = const Duration(seconds: 12), bool audioOnly = false}) async {
    final done = Completer<void>();
    try {
      final request = http.AbortableRequest('GET', link, abortTrigger: done.future)
        ..headers['Range'] = 'bytes=0-${maxHead - 1}'
        ..headers['User-Agent'] = userAgent;
      final response = await client.send(request).timeout(answerIn);
      if (response.statusCode != 200 && response.statusCode != 206) {
        throw Exception(tr('The server answered {0} for that link', ['${response.statusCode}']));
      }
      final type = (response.headers['content-type'] ?? '').toLowerCase();
      // Over https, unasked: only what clearly is the file.
      final audio = RegExp(r'^(audio/|video/|application/(ogg|octet-stream))').hasMatch(type);
      if (type.startsWith('text/') || type.contains('html') || type.contains('json') || (audioOnly && !audio)) {
        throw Exception(tr('That isn’t a link to an audio file'));
      }
      // The whole file's size, which the length of a song is worked out from.
      final range = RegExp(r'/(\d+)\s*$').firstMatch(response.headers['content-range'] ?? '');
      final size = int.tryParse(range?.group(1) ?? '') ?? (response.statusCode == 200 ? response.contentLength : null);
      final bytes = BytesBuilder();
      var wanted = maxHead;
      var known = false;
      await for (final chunk in response.stream.timeout(const Duration(seconds: 8))) {
        final room = maxHead - bytes.length;
        bytes.add(chunk.length <= room ? chunk : chunk.sublist(0, room));
        if (!known && bytes.length >= 10) {
          known = true;
          final h = bytes.toBytes();
          if (h[0] == 0x49 && h[1] == 0x44 && h[2] == 0x33 && !h.sublist(6, 10).any((b) => b > 127)) {
            final tag = 10 + h.sublist(6, 10).fold<int>(0, (n, b) => (n << 7) + b);
            // The first audio frames follow the tag; the reader wants a few.
            wanted = (tag + 64 * 1024).clamp(0, maxHead);
          }
        }
        if (bytes.length >= wanted) break;
      }
      return (bytes.takeBytes(), size);
    } finally {
      done.complete();
    }
  }

  /// Files above this are not stretched out to their real size below.
  static const maxStretch = 1024 * 1024 * 1024;

  static Future<LinkedTags?> _tags(Uint8List head, int? size, String extension) async {
    if (head.isEmpty) return null;
    final work = await Directory.systemTemp.createTemp('arion-link-');
    try {
      final file = File(p.join(work.path, 'song$extension'));
      await file.writeAsBytes(head);
      // How long an MP3 without a length in its header is depends on how big
      // the whole file is, so the copy of its start is stretched to that size
      // (empty space, nothing more is downloaded). Formats that can't be read
      // this way are read as they are, without a length.
      if (size != null && size > head.length && size <= maxStretch) {
        final stretched = File(p.join(work.path, 'stretched$extension'));
        await file.copy(stretched.path);
        final open = await stretched.open(mode: FileMode.append);
        try {
          await open.truncate(size);
        } finally {
          await open.close();
        }
        final tags = await Isolate.run(() => _read(stretched.path));
        if (tags != null) return tags;
      }
      final tags = await Isolate.run(() => _read(file.path));
      return tags == null ? null : (title: tags.title, artist: tags.artist, album: tags.album, year: tags.year, trackNumber: tags.trackNumber, cover: tags.cover, duration: null);
    } catch (_) {
      return null;
    } finally {
      try {
        await work.delete(recursive: true);
      } on FileSystemException {
        // A temporary file is not needed once read.
      }
    }
  }
}

/// The details in a linked file's own tags.
typedef LinkedTags = ({String? title, String? artist, String? album, int? year, int? trackNumber, Uint8List? cover, Duration? duration});

LinkedTags? _read(String path) {
  try {
    final m = readMetadata(File(path), getImage: true);
    final length = m.duration;
    final cover = m.pictures.where((x) => x.pictureType == PictureType.coverFront).firstOrNull ?? m.pictures.firstOrNull;
    return (
      title: m.title,
      artist: m.artist,
      album: m.album,
      year: m.year?.year,
      trackNumber: m.trackNumber,
      cover: cover?.bytes,
      duration: length != null && length >= const Duration(seconds: 1) && length < const Duration(hours: 24) ? length : null,
    );
  } catch (_) {
    return null;
  }
}
