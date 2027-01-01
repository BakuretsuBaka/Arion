import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'hls.dart';
import 'checksums.dart';
import '../core/request_cancellation.dart';
import '../core/errors.dart';
import '../l10n/tr.dart';
import '../sources/source.dart' show httpClient;

/// Runs yt-dlp (https://github.com/yt-dlp/yt-dlp), used for YouTube Music and
/// SoundCloud streams and downloads.
///
/// * Desktop: the official "onedir" build is downloaded once into the app's
///   support folder and replaced when yt-dlp publishes a new release.
/// * Android: the youtubedl-android library bundles Python + yt-dlp; we talk to
///   it over a method channel (see AppActivity.kt).
/// * iOS: the same channel, to a Python carried in the app (AppDelegate.swift).
class YtDlp extends ChangeNotifier {
  YtDlp({Future<Directory> Function()? supportDir, bool? startEarly})
    : _supportDir = supportDir ?? getApplicationSupportDirectory,
      _startEarly = startEarly ?? Platform.isIOS;
  final Future<Directory> Function() _supportDir;

  /// The iPhone's Python takes seconds to load, which the first song would
  /// otherwise wait for.
  final bool _startEarly;

  static int _nextSearchProcess = DateTime.now().microsecondsSinceEpoch;
  static const _channel = MethodChannel('arion/ytdlp');
  static const _releaseApi =
      'https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest';

  /// Human-readable state for Settings ("Downloading yt-dlp…", "2026.11.23").
  String status = 'Not installed yet';
  String? version;
  bool busy = false;
  bool offline = false;

  Future<void>? _ready;
  HlsFlattener? _hls;

  /// Makes sure yt-dlp is installed (downloads it on first use).
  Future<void> ensureReady() => _ready ??= _install().catchError((Object e) {
    _ready = null;
    status = 'Setup failed: $e';
    busy = false;
    notifyListeners();
    throw e;
  });

  /// Phones can't start a program of their own: there yt-dlp runs inside the
  /// app (AppActivity.kt on Android, AppDelegate.swift on iOS).
  static bool get _inProcess => Platform.isAndroid || Platform.isIOS;

  // The method channel's native exceptions must enter the same retry and
  // fallback paths as a nonzero exit from the desktop executable.
  @visibleForTesting
  static Future<T?> invokeAndroid<T>(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on PlatformException catch (error) {
      throw YtDlpException(error.message ?? 'yt-dlp $method failed');
    } on MissingPluginException {
      throw YtDlpException('The yt-dlp bridge is unavailable');
    }
  }

  /// Runs yt-dlp with [args] and returns its stdout.
  Future<String> run(List<String> args) async {
    if (offline) throw YtDlpException('Offline mode');
    final cancellation = RequestCancellation.current;
    await ensureReady();
    if (cancellation?.isCancelled ?? false) {
      throw YtDlpException('Request cancelled');
    }
    if (offline) throw YtDlpException('Offline mode');
    if (_inProcess) {
      final processId = cancellation == null
          ? null
          : '99${(_nextSearchProcess++).toString().padLeft(18, '0')}';
      var running = true;
      final output = invokeAndroid<String>('run', {
        'args': args,
        'processId': ?processId,
      });
      if (cancellation != null && processId != null) {
        unawaited(
          cancellation.signal.then((_) async {
            if (!running) return;
            try {
              await _channel.invokeMethod<void>('cancel', {
                'processId': processId,
              });
            } on PlatformException {
              // Search already ignores this request's result.
            }
          }),
        );
      }
      try {
        return await output ?? '';
      } finally {
        running = false;
      }
    }
    final executable = await _binary();
    final process = await Process.start(executable, ['--encoding', 'utf-8', ...args]);
    var running = true;
    if (cancellation != null) {
      unawaited(
        cancellation.signal.then((_) {
          if (running) process.kill();
        }),
      );
    }
    final (out, err, exitCode) = await (
      // Windows writes some messages in its own encoding.
      process.stdout.transform(const Utf8Decoder(allowMalformed: true)).join(),
      process.stderr.transform(const Utf8Decoder(allowMalformed: true)).join(),
      process.exitCode.then((code) {
        running = false;
        return code;
      }),
    ).wait;
    final res = ProcessResult(process.pid, exitCode, out, err);
    if (res.exitCode != 0) {
      final err = (res.stderr as String)
          .trim()
          .split('\n')
          .where((l) => l.startsWith('ERROR'))
          .join('\n');
      throw YtDlpException(err.isEmpty ? (res.stderr as String).trim() : err);
    }
    return res.stdout as String;
  }

  /// Checks for a newer yt-dlp and installs it (at most once a day unless [force]).
  Future<void> update({bool force = false}) async {
    if (_startEarly) unawaited(ensureReady().catchError((Object _) {}));
    if (offline) return;
    final prefs = await SharedPreferences.getInstance();
    final last = DateTime.tryParse(prefs.getString('ytdlp.checked') ?? '');
    if (!force &&
        last != null &&
        DateTime.now().difference(last) < const Duration(days: 1)) {
      return;
    }
    try {
      await ensureReady();
      if (_inProcess) {
        _set(busy: true, status: 'Checking for updates…');
        final v = await invokeAndroid<String>('update');
        version = v;
        _set(busy: false, status: v ?? 'Installed');
      } else {
        final tag = await _latestTag();
        if (tag != version) await _download(tag);
      }
      await prefs.setString('ytdlp.checked', DateTime.now().toIso8601String());
    } catch (e) {
      _set(busy: false, status: tr('Update failed: {0}', [friendlyError(e)]));
    }
  }

  void _set({required bool busy, required String status}) {
    this.busy = busy;
    this.status = status;
    notifyListeners();
  }

  // ---------- install ----------

  Future<void> _install() async {
    if (_inProcess) {
      _set(busy: true, status: 'Preparing yt-dlp…');
      version = await invokeAndroid<String>('init');
      _set(busy: false, status: version ?? 'Installed');
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    version = prefs.getString('ytdlp.version');
    await _recoverFolder(await _dir());
    if (version != null && File(await _binary()).existsSync()) {
      _set(busy: false, status: version!);
      return;
    }
    await _download(await _latestTag());
  }

  Future<Directory> _dir() async =>
      Directory(p.join((await _supportDir()).path, 'yt-dlp'));

  static String get _asset {
    if (Platform.isMacOS) return 'yt-dlp_macos.zip';
    if (Platform.isWindows) return 'yt-dlp_win.zip';
    final arm =
        (Platform.version.contains('arm64') ||
        Platform.version.contains('aarch64'));
    return arm ? 'yt-dlp_linux_aarch64.zip' : 'yt-dlp_linux.zip';
  }

  static String get _exe {
    if (Platform.isMacOS) return 'yt-dlp_macos';
    if (Platform.isWindows) return 'yt-dlp.exe';
    return 'yt-dlp_linux';
  }

  Future<String> _binary() async => p.join((await _dir()).path, _exe);

  Future<String> _latestTag() async {
    final res = await httpClient.bufferedRequest('GET', Uri.parse(_releaseApi),
        headers: {'Accept': 'application/vnd.github+json'});
    if (res.statusCode != 200) {
      throw YtDlpException('GitHub returned HTTP ${res.statusCode}');
    }
    return (jsonDecode(res.body) as Map<String, dynamic>)['tag_name'] as String;
  }

  /// Beside the interface, which would stand still meanwhile.
  static Future<void> _unpack(String zip, String to) => Isolate.run(() => extractFileToDisk(zip, to));

  Future<void> _download(String tag) async {
    _set(busy: true, status: 'Downloading yt-dlp $tag…');
    final dir = await _dir();
    final tmp = Directory('${dir.path}.new');
    final zip = File('${dir.path}.zip');
    try {
      final url =
          'https://github.com/yt-dlp/yt-dlp/releases/download/$tag/$_asset';
      // yt-dlp publishes the SHA-256 of every file it releases; Arion runs
      // this program, so it is only installed if it matches.
      final sums = await httpClient.bufferedRequest(
          'GET', Uri.parse('https://github.com/yt-dlp/yt-dlp/releases/download/$tag/SHA2-256SUMS'));
      final expected = sums.statusCode == 200 ? sha256From(sums.body, _asset) : null;
      if (expected == null) {
        throw YtDlpException('could not get the checksum for $_asset');
      }
      final res = await httpClient.send(http.Request('GET', Uri.parse(url)));
      if (res.statusCode != 200) {
        throw YtDlpException('download returned HTTP ${res.statusCode}');
      }
      await saveBody(res.stream, zip);
      try {
        await verifyDownload(zip, expectedBytes: res.contentLength, expectedSha256: expected);
      } on ChecksumException catch (e) {
        throw YtDlpException('$e');
      }
      if (tmp.existsSync()) await tmp.delete(recursive: true);
      await _unpack(zip.path, tmp.path);
      final exe = File(p.join(tmp.path, _exe));
      if (!exe.existsSync()) throw YtDlpException('$_exe missing from $_asset');
      if (!Platform.isWindows) {
        final chmod = await Process.run('chmod', ['+x', exe.path]);
        if (chmod.exitCode != 0) throw YtDlpException('Could not make yt-dlp executable');
      }
      await replaceFolder(dir, tmp);
      version = tag;
      (await SharedPreferences.getInstance()).setString('ytdlp.version', tag);
      _set(busy: false, status: tag);
    } finally {
      if (zip.existsSync()) await zip.delete();
      if (tmp.existsSync()) await tmp.delete(recursive: true);
    }
  }

  /// An interrupted update may have moved the working install aside but
  /// not yet published its replacement. Restore it before using/updating it.
  static Future<void> _recoverFolder(Directory dir) async {
    final old = Directory('${dir.path}.old');
    if (!dir.existsSync() && old.existsSync()) await old.rename(dir.path);
  }

  /// Puts [fresh] where [dir] is. The old one is moved aside first: Windows
  /// won't touch a program that is running, and deleting it file by file would
  /// leave half of it.
  @visibleForTesting
  static Future<void> replaceFolder(Directory dir, Directory fresh) async {
    await _recoverFolder(dir);
    final old = Directory('${dir.path}.old');
    if (old.existsSync()) await old.delete(recursive: true);
    final had = dir.existsSync();
    if (had) await dir.rename(old.path);
    try {
      await fresh.rename(dir.path);
    } catch (_) {
      if (had) await old.rename(dir.path);
      rethrow;
    }
    try {
      if (had) await old.delete(recursive: true);
    } on FileSystemException {
      // Still in use: the next update clears it away.
    }
  }

  // ---------- high-level helpers ----------

  static const audioFormat = 'ba[ext=m4a]/ba[ext=mp3]/ba[protocol^=http]/ba';

  /// With [onlyKnownSites], yt-dlp only uses the extractors written for a
  /// particular site. An address none of them knows fails at once, instead
  /// of yt-dlp opening it and searching the page for media (its "generic"
  /// fallback), which is what makes links from other people safe to try.
  static List<String> _scope(bool onlyKnownSites) =>
      onlyKnownSites ? const ['--use-extractors', 'default,-generic'] : const [];

  /// [anyPage] turns that fallback back on, for an address the user pasted
  /// themselves; the format choice stays as for [onlyKnownSites].
  ///
  /// [run] for [onlyKnownSites]: an old yt-dlp without that option says so.
  Future<String> _runScoped(List<String> args, bool onlyKnownSites) async {
    try {
      return await run(args);
    } on YtDlpException catch (error) {
      if (onlyKnownSites && error.message.contains('no such option')) {
        throw YtDlpException('This yt-dlp is too old for links from other sites. It updates itself; try again tomorrow.');
      }
      rethrow;
    }
  }

  /// The one YouTube client that gives audio without the player's JavaScript.
  /// A phone can run that JavaScript, so yt-dlp would ask a second client that
  /// needs it too, which costs seconds there and adds no audio.
  static const _quickYouTube = ['--extractor-args', 'youtube:player_client=visionos;skip=hls,dash,translated_subs'];

  static bool _isYouTube(String url) {
    final host = Uri.tryParse(url)?.host ?? '';
    return const ['youtube.com', 'youtu.be'].any((h) => host == h || host.endsWith('.$h'));
  }

  /// [work] the quick way first where that helps, then as yt-dlp would.
  Future<T> _quickFirst<T>(String url, Future<T> Function(List<String> extra) work) async {
    if (!_startEarly || !_isYouTube(url)) return work(const []);
    final cancellation = RequestCancellation.current;
    try {
      return await work(_quickYouTube);
    } on YtDlpException {
      if (offline || (cancellation?.isCancelled ?? false)) rethrow;
      return work(const []);
    }
  }

  /// Resolves [url] to a direct audio stream plus the headers it needs.
  Future<YtStream> stream(String url, {String? excludeFormat, bool onlyKnownSites = false, bool anyPage = false}) async {
    final exclude =
        excludeFormat != null &&
        RegExp(r'^[A-Za-z0-9_.-]+$').hasMatch(excludeFormat);
    // Video sites mostly have one file with sound and picture together, no
    // audio-only one: "b" (best) is the fallback there, whose sound is played.
    final selector = exclude
        ? [
            'ba[protocol^=http]',
            'ba',
            if (onlyKnownSites) 'b',
          ].map((part) => '$part[format_id!=$excludeFormat]').join('/')
        : onlyKnownSites
        ? '$audioFormat/b'
        : audioFormat;
    final String out;
    try {
      out = await _quickFirst(url, (extra) => _runScoped([
        '-q',
        '--no-warnings',
        '--no-playlist',
        ...extra,
        ..._scope(onlyKnownSites && !anyPage),
        '-f',
        selector,
        '-j',
        // Ends the options: a link starting with '-' can't become one.
        '--',
        url,
      ], onlyKnownSites));
    } on YtDlpException catch (error) {
      // If the source only offers one usable format, refresh its signed URL.
      if (exclude &&
          error.message.toLowerCase().contains(
            'requested format is not available',
          )) {
        return stream(url, onlyKnownSites: onlyKnownSites, anyPage: anyPage);
      }
      rethrow;
    }
    final j = jsonDecode(out.trim().split('\n').last) as Map<String, dynamic>;
    final headers = (j['http_headers'] as Map?)?.map(
      (k, v) => MapEntry('$k', '$v'),
    );
    final link = j['url'] as String;
    // SoundCloud only offers HLS now, which the bundled audio-only libmpv can't open.
    if (HlsFlattener.isHls(link, protocol: j['protocol'] as String?)) {
      final file = await joined(link, headers: headers);
      return YtStream(file, null, 'm4a', formatId: j['format_id'] as String?);
    }
    return YtStream(
      link,
      headers,
      j['ext'] as String?,
      formatId: j['format_id'] as String?,
    );
  }

  /// One file with all the parts the HLS [playlist] lists.
  Future<String> joined(String playlist, {Map<String, String>? headers}) async =>
      (_hls ??= HlsFlattener(await hlsCacheDirectory())).flatten(playlist, headers: headers);

  /// Downloads the audio of [url] into [folder] as `name.ext` and returns the path.
  Future<String> download(String url, String folder, String name, {bool onlyKnownSites = false, bool anyPage = false}) async {
    final out = await _quickFirst(url, (extra) => _runScoped([
      '-q',
      '--no-warnings',
      '--no-playlist',
      ...extra,
      ..._scope(onlyKnownSites && !anyPage),
      '--no-mtime',
      '--part',
      '--continue',
      '-f',
      onlyKnownSites ? '$audioFormat/b' : audioFormat,
      '-o',
      p.join(folder, '$name.%(ext)s'),
      '--print',
      'after_move:filepath',
      // Ends the options: a link starting with '-' can't become one.
      '--',
      url,
    ], onlyKnownSites));
    final path = out
        .trim()
        .split('\n')
        .lastWhere((l) => l.trim().isNotEmpty, orElse: () => '')
        .trim();
    if (path.isEmpty || !File(path).existsSync()) {
      throw YtDlpException('yt-dlp did not produce a file');
    }
    return path;
  }

  /// Title, uploader, duration… of one page (no download).
  Future<Map<String, dynamic>> info(String url, {bool onlyKnownSites = false, bool anyPage = false}) async {
    final out = await _runScoped([
      '-q',
      '--no-warnings',
      '--no-playlist',
      ..._scope(onlyKnownSites && !anyPage),
      '--skip-download',
      '-J',
      // Ends the options: a link starting with '-' can't become one.
      '--',
      url,
    ], onlyKnownSites);
    return jsonDecode(out) as Map<String, dynamic>;
  }

  /// Runs a flat search such as `scsearch20:query` and returns the entries.
  Future<List<Map<String, dynamic>>> flatSearch(
    String query, {
    int? limit,
  }) async {
    final out = await run([
      '-q',
      '--no-warnings',
      '--flat-playlist',
      if (limit != null) ...['--playlist-end', '$limit'],
      '-J',
      // Ends the options: a link starting with '-' can't become one.
      '--',
      query,
    ]);
    final j = jsonDecode(out) as Map<String, dynamic>;
    return [
      for (final e in (j['entries'] as List? ?? const []))
        e as Map<String, dynamic>,
    ];
  }
}

class YtStream {
  YtStream(this.url, this.headers, this.ext, {this.formatId});
  final String? formatId;
  final String url;
  final Map<String, String>? headers;
  final String? ext;
}

class YtDlpException implements Exception {
  YtDlpException(this.message);
  final String message;
  @override
  String toString() => message.replaceFirst(RegExp(r'^ERROR:\s*'), '');
}

/// Writes [body] into [file], and gives up with a [TimeoutException] when
/// nothing arrives for [idle]: a server that sends its headers and then
/// stalls must not hold an update forever. The file is closed either way.
Future<void> saveBody(Stream<List<int>> body, File file, {Duration idle = const Duration(seconds: 45)}) async {
  final sink = file.openWrite();
  var done = false;
  try {
    await sink.addStream(body.timeout(idle));
    done = true;
  } finally {
    try {
      await sink.close();
    } catch (_) {
      // A failed transfer reports its own error, not this one.
      if (done) rethrow;
    }
  }
}
