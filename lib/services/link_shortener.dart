import 'dart:convert';

import 'package:http/http.dart' as http;

import '../sources/source.dart';

/// Short playlist links through spoo.me (open source, no account), for those
/// who switch it on in Settings. The service keeps what the long link holds.
class LinkShortener {
  static const host = 'spoo.me';
  static const _api = 'https://spoo.me/api/v1/shorten';

  /// spoo.me refuses longer links (about a hundred songs).
  static const maxLength = 8192;

  static final _short = RegExp(r'https://spoo\.me/[A-Za-z0-9_\-]{1,64}(?![A-Za-z0-9_\-/.])');

  /// The spoo.me link in [text], if there is one.
  static String? find(String text) => _short.firstMatch(text)?.group(0);

  /// A short link for [link]; null when it can't be made.
  static Future<String?> shorten(String link) async {
    if (link.length > maxLength) return null;
    try {
      final res = await httpClient.bufferedRequest(
        'POST',
        Uri.parse(_api),
        headers: {'Content-Type': 'application/json', 'User-Agent': userAgent},
        body: jsonEncode({'long_url': link}),
        timeout: const Duration(seconds: 12),
      );
      return res.statusCode == 200 || res.statusCode == 201 ? parse(res.body) : null;
    } on Object {
      return null;
    }
  }

  /// The short link in the service's answer, only if it really is one of its.
  static String? parse(String body) {
    try {
      final json = jsonDecode(body);
      final url = json is Map ? json['short_url'] : null;
      return url is String && find(url) == url ? url : null;
    } on FormatException {
      return null;
    }
  }

  /// Where a short link leads, without going there.
  static Future<String?> expand(String short) async {
    try {
      final request = http.Request('GET', Uri.parse(short))
        ..followRedirects = false
        ..headers['User-Agent'] = userAgent;
      final res = await httpClient.send(request).timeout(const Duration(seconds: 12));
      // Only the header matters: drop whatever else comes.
      await res.stream.listen(null).cancel();
      return res.headers['location'];
    } on Object {
      return null;
    }
  }
}
