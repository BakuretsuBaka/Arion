import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../sources/source.dart' show httpClient;

/// Where Arion's links lead: GitHub Pages, or arion.feliko.de, which also
/// makes short links for them (server/ in the repo). Links to either open,
/// whichever is chosen.
class ArionServer {
  static const github = 'https://bakuretsubaka.github.io/Arion';
  static const felikode = 'https://arion.feliko.de';

  /// Asks nothing in Offline mode.
  @visibleForTesting
  static http.Client client = httpClient;

  /// Set by the "Link server" setting.
  static bool useFelikode = false;

  static String get base => useFelikode ? felikode : github;

  static final _short = RegExp(r'https://arion\.feliko\.de/(?:track|album|playlist|artist|show)/[a-z0-9]{6}(?![A-Za-z0-9])');

  /// The short link in [text] (e.g. a forwarded message), else null.
  static String? shortLink(String text) => _short.firstMatch(text)?[0];

  /// The short link for one of arion.feliko.de's own long ones. Anything
  /// else, and any link the server can't be asked about, stays as it is.
  static Future<String> shorten(String link, {http.Client? client}) async {
    if (!useFelikode || !(link.startsWith('$felikode/p/#') || link.startsWith('$felikode/s/#'))) return link;
    final c = client ?? ArionServer.client;
    try {
      final answer = await c.post(Uri.parse('$felikode/shorten'), headers: const {'content-type': 'text/plain', 'x-arion': '1'}, body: link)
          .timeout(const Duration(seconds: 5));
      final short = answer.body.trim();
      return answer.statusCode == 200 && shortLink(short) == short ? short : link;
    } catch (_) {
      return link;
    }
  }

  /// The long link [short] stands for; null when there is none (any more).
  /// Throws when the server can't be reached.
  static Future<String?> expand(String short, {http.Client? client}) async {
    final answer = await (client ?? ArionServer.client).get(Uri.parse('$short?raw')).timeout(const Duration(seconds: 10));
    if (answer.statusCode == 404) return null;
    if (answer.statusCode != 200) throw http.ClientException('${answer.statusCode}', Uri.parse(short));
    final long = answer.body.trim();
    // Only Arion's own pages, so a link can't stand for something else.
    return long.startsWith('$felikode/p/#') || long.startsWith('$felikode/s/#') ? long : null;
  }
}
