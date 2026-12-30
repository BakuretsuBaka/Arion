import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../core/featured.dart';
import '../core/track.dart';
import '../sources/source.dart';
import 'sharing.dart' show songLink;
import 'song_match.dart';

/// Puts one of your own files online so it has a link: on catbox.moe to stay,
/// or on its litterbox for a while.
class LocalUpload {
  /// How long a link may last, in hours, in the settings' order: -1 is for
  /// good.
  static const choices = [1, 12, 24, 72, -1];

  static String host(int hours) => hours < 0 ? 'catbox.moe' : 'litterbox.catbox.moe';

  /// The largest file each takes, in bytes.
  static int limit(int hours) => (hours < 0 ? 200 : 1000) * 1000 * 1000;

  /// The song of [file] on one of [sources], with a page to link to; null when
  /// none has it. A file that is found online isn't uploaded.
  static Future<Track?> findOnline(Track file, Iterable<OnlineSource> sources) async {
    if (file.artist == 'Unknown artist' || file.rawTitle.trim().isEmpty) return null;
    final mine = librarySongLookup([file], hasFile: (_) => true, isLiked: (_) => false);
    final query = '${bareTitle(file.rawTitle)} ${Track.primaryArtist(file.rawArtist)}';
    final found = await Future.wait([
      for (final source in sources)
        Future.sync(() => source.search(query)).timeout(const Duration(seconds: 12)).catchError((Object _) => const <OnlineResult>[]),
    ]);
    for (final results in found) {
      for (final result in results) {
        final t = result.track;
        if (t == null || t.duration == null || songLink(t) == null) continue;
        if (mine.ofTrack(t) != null) return t;
      }
    }
    return null;
  }

  static final _link = RegExp(r'^https://(files|litter)\.catbox\.moe/[\w.\-]+$');

  /// Whether [url] is a link [upload] could have answered with.
  static bool isLink(String? url) => url != null && _link.hasMatch(url);

  /// Uploads [file] and answers with its link.
  static Future<String> upload(File file, int hours, {http.Client? client}) async {
    // The app's own client gives up on an answer that takes as long as an
    // upload does.
    final sender = client ?? http.Client();
    try {
      final request = http.MultipartRequest('POST',
          Uri.parse(hours < 0 ? 'https://catbox.moe/user/api.php' : 'https://litterbox.catbox.moe/resources/internals/api.php'))
        ..headers['User-Agent'] = userAgent
        ..fields['reqtype'] = 'fileupload'
        // The file's own name stays here; the site gives it another anyway.
        ..files.add(await http.MultipartFile.fromPath('fileToUpload', file.path, filename: 'song${p.extension(file.path).toLowerCase()}'));
      if (hours > 0) request.fields['time'] = '${hours}h';
      final response = await http.Response.fromStream(await sender.send(request).timeout(const Duration(minutes: 30)));
      final link = response.body.trim();
      if (response.statusCode != 200 || !_link.hasMatch(link)) {
        throw HttpException('${host(hours)} answered ${response.statusCode}');
      }
      return link;
    } finally {
      if (client == null) sender.close();
    }
  }
}
