import 'dart:convert';

import 'api_host_pool.dart';
import 'source.dart';

/// SoundCloud's web API, which the site itself (and yt-dlp) uses: for what
/// yt-dlp can't say or says slowly. It needs the key the site's scripts carry,
/// which is read from them and again when it stops working.
class SoundCloudWeb {
  SoundCloudWeb({Future<String> Function(Uri)? get}) : _get = get ?? getText;

  final Future<String> Function(Uri) _get;
  Future<String>? _key;

  static final _script = RegExp(r'src="(https://a-v2\.sndcdn\.com/assets/[^"]+\.js)"');
  static final _clientId = RegExp(r'client_id:"([A-Za-z0-9]{32})"');

  Future<String> _readKey() async {
    final home = await _get(Uri.https('soundcloud.com', '/'));
    // It is in one of the last scripts.
    for (final m in _script.allMatches(home).toList().reversed) {
      final found = _clientId.firstMatch(await _get(Uri.parse(m[1]!)));
      if (found != null) return found[1]!;
    }
    throw const FormatException('SoundCloud’s key wasn’t found');
  }

  Future<Object?> get(String path, [Map<String, String> query = const {}]) async {
    Future<String>? used;
    Future<Object?> ask() async {
      final key = await (used = _key ??= _readKey());
      return jsonDecode(await _get(Uri.https('api-v2.soundcloud.com', path, {...query, 'client_id': key})));
    }

    try {
      return await ask();
    } catch (error) {
      // Gone, or asked too often: another key changes nothing.
      if (error is SourceHttpException && error.status != 401 && error.status != 403) rethrow;
      // Perhaps the key changed: once more with a fresh one, unless another
      // request has just read it.
      if (identical(_key, used)) _key = null;
      return ask();
    }
  }
}
