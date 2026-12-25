import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../core/link_text.dart';
import '../core/track.dart';
import '../core/upload_title.dart';
import 'direct_link.dart';
import 'source.dart';

/// The songs a page hands to its jPlayer (or MP3-jPlayer, the WordPress
/// plugin), when the list is written into the page itself.
class PagePlaylist {
  const PagePlaylist(this.title, this.tracks);

  final String title;
  final List<Track> tracks;

  /// Pages past this size are not read further.
  static const maxPage = 3 * 1024 * 1024;

  /// The list on the page at [text], or null when there is none to be read.
  static Future<PagePlaylist?> load(String text, {http.Client? client}) async {
    final link = Uri.tryParse(text.trim());
    if (link == null || (link.scheme != 'http' && link.scheme != 'https') || link.host.isEmpty) return null;
    final done = Completer<void>();
    try {
      final request = http.AbortableRequest('GET', link, abortTrigger: done.future)..headers['User-Agent'] = userAgent;
      final response = await (client ?? httpClient).send(request).timeout(const Duration(seconds: 10));
      if (response.statusCode != 200 || !(response.headers['content-type'] ?? '').toLowerCase().contains('html')) return null;
      final bytes = <int>[];
      await for (final chunk in response.stream.timeout(const Duration(seconds: 8))) {
        bytes.addAll(chunk);
        if (bytes.length >= maxPage) break;
      }
      final html = utf8.decode(bytes, allowMalformed: true);
      final found = _songs(html);
      if (found.isEmpty) return null;
      await UploadTitle.check([for (final s in found) s['title'] ?? s['name'] ?? '']);
      // Addresses on the page count from where it was found, after redirects.
      return parse(html, response is http.BaseResponseWithUrl ? (response as http.BaseResponseWithUrl).url : link);
    } catch (_) {
      // Left to whatever else can open the link.
      return null;
    } finally {
      done.complete();
    }
  }

  static final _script = RegExp(r'<script\b[^>]*>(.*?)</script>', caseSensitive: false, dotAll: true);
  static const _string = r""""(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'""";
  static final _object = RegExp('\\{(?:[^{}"\']|$_string)*\\}');
  static final _field = RegExp('(?<![\\w\$])(["\']?)(title|name|artist|mp3|m4a|oga|flac|wav|poster|image)\\1\\s*:\\s*($_string)');

  /// Whether what [t]'s file says about it has yet to be read.
  static bool unread(Track t) => t.origin == TrackOrigin.link && t.duration == null && t.album == 'Unknown album' && t.uri != null;

  /// [t] as its file describes it, and the file's cover; null when the file
  /// can't be read.
  static Future<({Track track, Uint8List? cover})?> readTags(Track t, {http.Client? client}) async {
    final tags = await DirectLink.tagsOf(Uri.parse(t.uri!), client: client);
    if (tags == null) return null;
    String? text(String? v) => v == null || v.trim().isEmpty ? null : cleanTag(v);
    return (
      track: t.copyWith(
        title: text(tags.title),
        artist: text(tags.artist),
        album: text(tags.album),
        year: tags.year,
        trackNumber: tags.trackNumber,
        duration: tags.duration,
      ),
      cover: tags.cover,
    );
  }

  /// Reads what each song's file says about itself, which goes before what the
  /// page calls it, and hands the song and its cover to [found]. Only two
  /// files are asked for at once, as small sites turn away more, and those
  /// that fail are asked for again after each of [waits].
  Future<void> readFileTags(
    Future<void> Function(int index, Track track, Uint8List? cover) found, {
    http.Client? client,
    List<Duration> waits = const [Duration(seconds: 2), Duration(seconds: 8), Duration(seconds: 20)],
  }) async {
    var left = [for (var i = 0; i < tracks.length; i++) i];
    for (var round = 0; left.isNotEmpty && round <= waits.length; round++) {
      if (round > 0) await Future<void>.delayed(waits[round - 1]);
      final failed = <int>[];
      var next = 0;
      Future<void> reader() async {
        while (next < left.length) {
          final i = left[next++];
          final t = tracks[i];
          final read = await readTags(t, client: client);
          if (read == null) {
            failed.add(i);
            continue;
          }
          await found(i, read.track, read.cover);
        }
      }

      await Future.wait([reader(), reader()]);
      left = failed;
    }
  }

  /// The fields of every object in the page's scripts that names an audio file.
  static List<Map<String, String>> _songs(String html) {
    if (!RegExp('jplay(er|list)', caseSensitive: false).hasMatch(html)) return const [];
    return [
      for (final script in _script.allMatches(html))
        for (final object in _object.allMatches(script[1]!))
          {for (final f in _field.allMatches(object[0]!)) if (_text(f[3]!) case final v when v.isNotEmpty) f[2]!: v},
    ].where((s) => _files.any(s.containsKey)).toList();
  }

  static const _files = ['mp3', 'm4a', 'flac', 'oga', 'wav'];

  /// What a quoted JavaScript string says.
  static String _text(String quoted) => quoted
      .substring(1, quoted.length - 1)
      .replaceAllMapped(RegExp(r'\\(u[0-9a-fA-F]{4}|.)'), (m) => m[1]!.length > 1 ? String.fromCharCode(int.parse(m[1]!.substring(1), radix: 16)) : m[1]!)
      .trim();

  static String _plain(String s) => s
      .replaceAll(RegExp(r'<[^>]*>'), '')
      .replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
        final code = int.tryParse(m[1]!);
        return code == null || code > 0x10FFFF ? m[0]! : String.fromCharCode(code);
      })
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&amp;', '&')
      .trim();

  /// MP3-jPlayer can write its addresses in base64.
  static String _decoded(String value) {
    if (value.length % 4 != 0 || !RegExp(r'^[A-Za-z0-9+/]+={0,2}$').hasMatch(value)) return value;
    try {
      final text = utf8.decode(base64.decode(value));
      return text.startsWith('http') || DirectLink.extensions.contains(p.extension(text.split('?').first).toLowerCase()) ? text : value;
    } on FormatException {
      return value;
    }
  }

  static PagePlaylist? parse(String html, Uri page) {
    final heading = RegExp(r'<title[^>]*>(.*?)</title>', caseSensitive: false, dotAll: true).firstMatch(html);
    final title = _plain(heading?[1] ?? '');
    final name = title.isEmpty ? page.host : title;

    // An address on the page, as long as a public page doesn't send Arion
    // into the home network.
    Uri? address(String? value) {
      if (value == null) return null;
      try {
        final u = page.resolve(value);
        final local = DirectLink.ownNetwork.hasMatch(u.host) && !DirectLink.ownNetwork.hasMatch(page.host);
        return (u.scheme == 'http' || u.scheme == 'https') && !local && u.userInfo.isEmpty ? u : null;
      } on FormatException {
        return null;
      }
    }

    final tracks = <String, Track>{};
    for (final song in _songs(html)) {
      final key = _files.firstWhere(song.containsKey);
      final file = address(_decoded(song[key]!));
      if (file == null || file.path.length < 2) continue;
      final extension = p.extension(file.path).toLowerCase();
      var called = _plain(song['title'] ?? song['name'] ?? '');
      if (called.isEmpty) called = p.basenameWithoutExtension(lastPart(file));
      final (artist, track) = UploadTitle.of(called, given: _plain(song['artist'] ?? ''));
      final id = DirectLink.idOf(file);
      tracks[id] = Track(
        id: id,
        title: track,
        artist: artist,
        album: 'Unknown album',
        origin: TrackOrigin.link,
        uri: file.toString(),
        pageUrl: file.toString(),
        artUrl: address(song['image'] ?? song['poster'])?.toString(),
        downloadExtension: DirectLink.extensions.contains(extension) ? extension.substring(1) : (key == 'oga' ? 'ogg' : key),
      );
    }
    return tracks.isEmpty ? null : PagePlaylist(name, tracks.values.toList());
  }
}
