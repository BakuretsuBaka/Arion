import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../sources/source.dart' show httpClient, userAgent;
import 'local_upload.dart';
import 'playlist_file.dart';
import 'settings.dart';

/// A playlist of your own as a file on catbox.moe: a link short enough to hand
/// out or put in an Arion code, whatever the playlist's length.
class PlaylistUpload {
  static bool isLink(String text) => LocalUpload.isLink(text.trim()) && text.trim().toLowerCase().endsWith('.json');

  /// The link of this very file, when it was uploaded before, still works and
  /// lasts as long as links are now set to.
  static String? known(SettingsService settings, List<int> bytes) =>
      settings.playlistLink('${sha256.convert(bytes)}', lifetime: settings.linkHours);

  static Future<String> upload(SettingsService settings, List<int> bytes, {http.Client? client, Directory? folder}) async {
    final directory = await (folder ?? await getTemporaryDirectory()).createTemp('playlist');
    try {
      final file = await File(p.join(directory.path, 'playlist.json')).writeAsBytes(bytes);
      final hours = settings.linkHours;
      // Counted from before the upload, so a link is never thought to last longer.
      final expires = hours < 0 ? null : DateTime.now().add(Duration(hours: hours));
      final link = await LocalUpload.upload(file, hours, client: client);
      settings.notePlaylistLink('${sha256.convert(bytes)}', link, expires: expires, hours: hours);
      return link;
    } finally {
      await directory.delete(recursive: true);
    }
  }

  /// The playlist behind [link]; null when it isn't one.
  static Future<PlaylistFile?> read(String link, {http.Client? client}) async {
    if (!isLink(link)) return null;
    final request = http.Request('GET', Uri.parse(link.trim()))
      ..followRedirects = false
      ..headers['User-Agent'] = userAgent;
    final response = await (client ?? httpClient).send(request).timeout(const Duration(seconds: 30));
    if (response.statusCode != 200) {
      await response.stream.listen(null).cancel();
      throw HttpException('catbox.moe answered ${response.statusCode}');
    }
    final bytes = <int>[];
    await for (final chunk in response.stream.timeout(const Duration(seconds: 30))) {
      bytes.addAll(chunk);
      // Anyone can put a file there: no more than a playlist file is read.
      if (bytes.length > PlaylistFile.maxBytes) return null;
    }
    return PlaylistFile.decode(utf8.decode(bytes, allowMalformed: true));
  }
}
