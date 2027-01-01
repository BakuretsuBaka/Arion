import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../core/errors.dart';
import '../core/request_cancellation.dart';
import '../services/ytdlp.dart';
import 'api_host_pool.dart';
import 'soundcloud_web.dart';
import 'source.dart';

/// Asks YouTube and SoundCloud for a song's sound without yt-dlp, which is
/// faster (above all on iPhone, where Python has to load first). yt-dlp is
/// asked whenever this gives nothing.
class DirectStreams {
  DirectStreams({
    required this.join,
    SoundCloudWeb? soundcloud,
    Future<Map<String, dynamic>> Function(String videoId)? youtube,
    DateTime Function()? now,
  }) : _soundcloud = soundcloud ?? SoundCloudWeb(),
       _youtube = youtube ?? _askYouTube,
       _now = now ?? DateTime.now;

  /// Makes one file of an HLS playlist, see [YtDlp.joined].
  final Future<String> Function(String playlist) join;
  final SoundCloudWeb _soundcloud;
  final Future<Map<String, dynamic>> Function(String videoId) _youtube;
  final DateTime Function() _now;

  /// What a format found here is called, so a failed one is told apart from
  /// yt-dlp's.
  static const _prefix = 'direct-';
  static bool isDirect(String? formatId) => formatId?.startsWith(_prefix) ?? false;

  /// yt-dlp still needs its time after this gave up.
  static const _patience = Duration(seconds: 4);

  /// After this many failures in a row a site isn't asked for [_rest].
  static const _enough = 3;
  static const _rest = Duration(minutes: 30);
  final _sites = {for (final site in _Site.values) site: _Health()};

  static (_Site, String)? _read(String page) {
    final u = Uri.tryParse(page);
    if (u == null) return null;
    final host = u.host.replaceFirst(RegExp(r'^(www|m|music)\.'), '');
    if (host == 'youtube.com' || host == 'youtu.be') {
      final id = host == 'youtu.be' ? u.pathSegments.firstOrNull : u.path == '/watch' ? u.queryParameters['v'] : null;
      return id != null && RegExp(r'^[\w-]{11}$').hasMatch(id) ? (_Site.youtube, id) : null;
    }
    // An account or a set has no sound of its own; yt-dlp says so.
    if (host == 'soundcloud.com' && u.pathSegments.length >= 2 && u.pathSegments[1] != 'sets') return (_Site.soundcloud, page);
    return null;
  }

  /// The sound of [page], or null when yt-dlp should be asked.
  Future<YtStream?> find(String page) async {
    final (site, id) = _read(page) ?? (null, '');
    if (site == null) return null;
    final health = _sites[site]!;
    if (health.restsUntil case final until? when _now().isBefore(until)) return null;
    final cancellation = RequestCancellation.current;
    try {
      final found = await switch (site) {
        _Site.youtube => _youtube(id).timeout(_patience).then(youtubeStream),
        _Site.soundcloud => _fromSoundCloud(id),
      };
      if (found != null) health.found();
      return found;
    } catch (error) {
      // You went on to another song: nothing is wrong with the site.
      if (cancellation?.isCancelled ?? false) rethrow;
      logError('${site.name} gave no sound directly, asking yt-dlp', error);
      // Nor when this one song is gone, or you have no connection.
      if (error is SourceHttpException && error.status == 404) return null;
      if (error is! SocketException && error is! http.ClientException) _failed(health);
      return null;
    }
  }

  /// The link found for [page] didn't play.
  void didNotPlay(String page) {
    if (_read(page) case (final site, _)) _failed(_sites[site]!);
  }

  void _failed(_Health health) {
    health.lastPlayed = false;
    if (++health.failures < _enough) return;
    health
      ..failures = 0
      ..restsUntil = _now().add(_rest);
  }

  // ---------- YouTube ----------

  /// As yt-dlp asks: the one kind of player whose links work without running
  /// YouTube's JavaScript.
  static const _agent =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15';

  static Future<Map<String, dynamic>> _askYouTube(String videoId) async {
    final res = await httpClient.bufferedRequest(
      'POST',
      Uri.parse('https://www.youtube.com/youtubei/v1/player?prettyPrint=false'),
      headers: {
        'Content-Type': 'application/json',
        'User-Agent': _agent,
        'Origin': 'https://www.youtube.com',
        'X-YouTube-Client-Name': '101',
        'X-YouTube-Client-Version': '1.02',
      },
      body: jsonEncode({
        'context': {
          'client': {
            'clientName': 'VISIONOS',
            'clientVersion': '1.02',
            'deviceMake': 'Apple',
            'deviceModel': 'RealityDevice17,1',
            'userAgent': _agent,
            'osName': 'visionOS',
            'osVersion': '26.5.23O471',
            'hl': 'en',
          },
        },
        'videoId': videoId,
        'contentCheckOk': true,
        'racyCheckOk': true,
      }),
      timeout: _patience,
    );
    if (res.statusCode != 200) throw Exception('YouTube returned HTTP ${res.statusCode}');
    return parseJsonMap(utf8.decode(res.bodyBytes));
  }

  /// The best AAC sound in YouTube's answer. Null for a video it doesn't give
  /// this way (private, age-restricted, live), where yt-dlp knows more.
  static YtStream? youtubeStream(Map<String, dynamic> answer) {
    final playable = answer['playabilityStatus'];
    if (playable is! Map) throw const FormatException('No answer to read');
    if (playable['status'] != 'OK') {
      if ('${playable['reason']}'.contains('bot')) throw Exception('YouTube asks to sign in');
      return null;
    }
    final details = answer['videoDetails'];
    if (details is Map && details['isLive'] == true) return null;
    final data = answer['streamingData'];
    final formats = [
      if (data is Map && data['adaptiveFormats'] is List)
        for (final f in data['adaptiveFormats'] as List)
          if (f is Map && '${f['mimeType']}'.startsWith('audio/mp4') && f['url'] is String && f['drmFamilies'] == null && f['isDrc'] != true) f,
    ];
    if (formats.isEmpty) throw const FormatException('No sound in the answer');
    // A dubbed video has a sound for each language.
    bool original(Map f) => '${(f['audioTrack'] as Map?)?['displayName']}'.contains('original');
    final dubbed = formats.any((f) => f['audioTrack'] != null);
    final own = dubbed ? formats.where(original).toList() : formats;
    if (own.isEmpty) return null;
    int bitrate(Map f) => (f['bitrate'] as num?)?.toInt() ?? 0;
    final best = own.reduce((a, b) => bitrate(b) > bitrate(a) ? b : a);
    return YtStream(best['url'] as String, const {'User-Agent': _agent}, 'm4a', formatId: '$_prefix${best['itag']}');
  }

  // ---------- SoundCloud ----------

  Future<YtStream?> _fromSoundCloud(String page) async {
    final answer = await _soundcloud.get('/resolve', {'url': page}).timeout(_patience);
    if (answer is! Map || answer['kind'] != 'track') return null;
    final formats = soundcloudFormats(answer);
    final authorization = answer['track_authorization'];
    if (formats.isEmpty || authorization is! String) return null;
    final best = formats.first;
    final link = await _soundcloud.get(best.path, {'track_authorization': authorization}).timeout(_patience);
    final url = link is Map ? link['url'] : null;
    if (url is! String) throw const FormatException('No link in SoundCloud’s answer');
    final id = '$_prefix${best.preset}';
    return best.hls ? YtStream(await join(url), null, best.extension, formatId: id) : YtStream(url, null, best.extension, formatId: id);
  }

  /// The formats of a [track] that play here, best first: AAC, then MP3. None
  /// for one that is protected or only a preview.
  static List<({String path, String preset, String extension, bool hls})> soundcloudFormats(Map track) {
    final media = track['media'];
    final found = <({String path, String preset, String extension, bool hls})>[];
    for (final t in media is Map && media['transcodings'] is List ? media['transcodings'] as List : const []) {
      if (t is! Map || t['snipped'] == true) continue;
      final url = Uri.tryParse('${t['url']}');
      final preset = '${t['preset']}';
      final format = t['format'];
      final protocol = format is Map ? format['protocol'] : null;
      final extension = preset.startsWith('aac') ? 'm4a' : preset.startsWith('mp3') ? 'mp3' : null;
      // Any other protocol is encrypted.
      if (url == null || url.host != 'api-v2.soundcloud.com' || url.path.contains('/preview') || extension == null || (protocol != 'hls' && protocol != 'progressive')) continue;
      found.add((path: url.path, preset: preset, extension: extension, hls: protocol == 'hls'));
    }
    int rank(({String path, String preset, String extension, bool hls}) f) =>
        (f.extension == 'm4a' ? 1000 : 0) + (int.tryParse(RegExp(r'(\d+)k$').firstMatch(f.preset)?.group(1) ?? '') ?? 0) * 2 + (f.hls ? 0 : 1);
    return found..sort((a, b) => rank(b) - rank(a));
  }
}

enum _Site { youtube, soundcloud }

class _Health {
  int failures = 0;
  DateTime? restsUntil;

  /// Whether the last link found was played, as far as is known.
  bool lastPlayed = true;

  void found() {
    // The one before wasn't reported, so it played.
    if (lastPlayed) failures = 0;
    lastPlayed = true;
  }
}
