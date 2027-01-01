import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../sources/source.dart' show httpClient, userAgent;
import 'app_shutdown.dart';
import 'checksums.dart';
import '../core/errors.dart';

class AppRelease {
  AppRelease(this.version, this.notes, this.pageUrl, this.assetName, this.assetUrl, {this.assetSha256, this.assetSize});
  final String version;

  /// From GitHub's release API: the installer is only run if it matches.
  final String? assetSha256;
  final int? assetSize;
  final String notes;
  final String pageUrl;
  final String? assetName;
  final String? assetUrl;
}

enum UpdateState { idle, checking, upToDate, available, downloading, installing, failed }

/// Checks GitHub Releases for a newer Arion and installs it. When GitHub
/// can't be reached, the copies of the releases on GitLab are checked.
class UpdateService extends ChangeNotifier {
  UpdateService({Future<http.Response> Function(Uri uri, Map<String, String> headers)? get, Future<http.StreamedResponse> Function(http.Request request)? send})
      : _get = get ?? _request,
        _send = send ?? httpClient.send;

  final Future<http.StreamedResponse> Function(http.Request request) _send;

  static const repo = 'BakuretsuBaka/Arion';
  static const gitlabProject = 'bakuretsubaka/Arion';

  final Future<http.Response> Function(Uri uri, Map<String, String> headers) _get;

  static Future<http.Response> _request(Uri uri, Map<String, String> headers) =>
      httpClient.bufferedRequest('GET', uri, headers: headers);

  Future<http.Response> _fetch(Uri uri, [Map<String, String> headers = const {}]) =>
      _get(uri, {'User-Agent': userAgent, ...headers}).timeout(const Duration(seconds: 20));

  UpdateState state = UpdateState.idle;
  String currentVersion = '';
  AppRelease? latest;
  double progress = 0;
  String? error;

  /// Installers to look for, best first. On Android that is the APK built
  /// for the chip this copy of Arion runs on (about a third of the universal
  /// one). Each chip build has a higher Android version code than the
  /// universal APK, so universal → chip build installs, while chip build →
  /// universal would be refused as a downgrade.
  static List<String> get assetsForPlatform {
    if (Platform.isAndroid) return [?androidAbiAsset(Abi.current()), 'Arion-android-universal.apk'];
    if (Platform.isMacOS) return ['Arion-macos-universal.dmg'];
    if (Platform.isWindows) return ['Arion-windows-x64-setup.exe'];
    if (Platform.isLinux) return ['Arion-linux-x64.tar.gz'];
    return const [];
  }

  static String? androidAbiAsset(Abi abi) => switch (abi) {
        Abi.androidArm64 => 'Arion-android-arm64-v8a.apk',
        Abi.androidArm => 'Arion-android-armeabi-v7a.apk',
        Abi.androidX64 => 'Arion-android-x86_64.apk',
        _ => null,
      };

  /// The first wanted installer the release has.
  static Map<String, dynamic>? pickAsset(List<Map<String, dynamic>> assets, List<String> wanted) {
    for (final name in wanted) {
      final a = assets.where((a) => a['name'] == name).firstOrNull;
      if (a != null) return a;
    }
    return null;
  }

  /// Compares dotted versions like `1.2.10` > `1.2.9`.
  static bool isNewer(String candidate, String current) {
    List<int> parts(String v) =>
        v.replaceFirst(RegExp(r'^v'), '').split('+').first.split('.').map((s) => int.tryParse(s) ?? 0).toList();
    final a = parts(candidate), b = parts(current);
    for (var i = 0; i < 3; i++) {
      final x = i < a.length ? a[i] : 0, y = i < b.length ? b[i] : 0;
      if (x != y) return x > y;
    }
    return false;
  }

  bool offline = false;

  /// Fills in [currentVersion], also where no update is ever looked for.
  Future<void> readVersion() async {
    if (currentVersion.isNotEmpty) return;
    currentVersion = (await PackageInfo.fromPlatform()).version;
    notifyListeners();
  }

  Future<void> check() async {
    // Not over a download or an install that is under way.
    if (offline || _installing) return;
    state = UpdateState.checking;
    error = null;
    notifyListeners();
    try {
      await readVersion();
      AppRelease? found;
      Object? failure;
      try {
        found = await _fromGitHub();
      } catch (e) {
        failure = e;
      }
      // No answer, or no release there at all (as for a closed account).
      if (found == null) {
        try {
          final other = await _fromGitLab();
          if (other != null && isNewer(other.version, currentVersion)) found = other;
        } catch (e) {
          // GitHub's own failure is the one to tell of, if it had one.
          failure ??= e;
        }
        if (found == null) {
          if (failure != null) throw failure;
          state = UpdateState.upToDate;
          return;
        }
      }
      latest = found;
      state = isNewer(found.version, currentVersion) ? UpdateState.available : UpdateState.upToDate;
    } catch (e) {
      error = friendlyError(e);
      state = UpdateState.failed;
    } finally {
      notifyListeners();
    }
  }

  /// GitHub's latest release, null when it has none.
  Future<AppRelease?> _fromGitHub() async {
    final res = await _fetch(Uri.parse('https://api.github.com/repos/$repo/releases/latest'), {'Accept': 'application/vnd.github+json'});
    if (res.statusCode == 404) return null;
    if (res.statusCode != 200) throw Exception('GitHub returned HTTP ${res.statusCode}');
    final json = jsonDecode(res.body) as Map<String, dynamic>;
    final tag = json['tag_name'] as String? ?? '';
    final asset = pickAsset(((json['assets'] as List?) ?? const []).cast<Map<String, dynamic>>(), assetsForPlatform);
    return AppRelease(
      tag.replaceFirst(RegExp(r'^v'), ''),
      plainNotes(json['body'] as String? ?? ''),
      json['html_url'] as String? ?? 'https://github.com/$repo/releases',
      asset?['name'] as String?,
      asset?['browser_download_url'] as String?,
      assetSha256: sha256FromGitHubDigest(asset?['digest']),
      assetSize: asset?['size'] is int ? asset!['size'] as int : null,
    );
  }

  /// GitLab's latest release, or the one of [version] among its recent ones.
  Future<AppRelease?> _fromGitLab({String? version}) async {
    final res = await _fetch(Uri.parse(
        'https://gitlab.com/api/v4/projects/${Uri.encodeComponent(gitlabProject)}/releases?per_page=20'));
    if (res.statusCode != 200) throw Exception('GitLab returned HTTP ${res.statusCode}');
    final json = (jsonDecode(utf8.decode(res.bodyBytes)) as List)
        .whereType<Map<String, dynamic>>()
        .where((r) => r['upcoming_release'] != true)
        .where((r) => version == null || '${r['tag_name']}'.replaceFirst(RegExp(r'^v'), '') == version)
        .firstOrNull;
    if (json == null) return null;
    final tag = json['tag_name'] as String? ?? '';
    // Only files GitLab itself holds.
    final links = [
      for (final link in ((json['assets'] as Map?)?['links'] as List? ?? const []).whereType<Map<String, dynamic>>())
        if ('${link['url']}'.startsWith('https://gitlab.com/')) link,
    ];
    final asset = pickAsset(links, assetsForPlatform);
    // GitLab says no checksums itself: the release carries a list of them.
    String? sha256;
    final sums = pickAsset(links, const ['SHA256SUMS']);
    if (asset != null && sums != null) {
      try {
        final list = await _fetch(Uri.parse(sums['url'] as String));
        if (list.statusCode == 200) sha256 = sha256FromList(list.body, asset['name'] as String);
      } catch (_) {
        // The release still shows; without a sum it isn't installed.
      }
    }
    return AppRelease(
      tag.replaceFirst(RegExp(r'^v'), ''),
      plainNotes(json['description'] as String? ?? ''),
      'https://gitlab.com/$gitlabProject/-/releases/$tag',
      asset?['name'] as String?,
      asset?['url'] as String?,
      assetSha256: sha256,
    );
  }

  /// The same release's file on GitLab, for when GitHub's can't be had.
  /// Checked against GitHub's own sum where it gave one.
  Future<AppRelease?> _sameOnGitLab(AppRelease rel) async {
    if (rel.assetUrl?.startsWith('https://gitlab.com/') ?? false) return null;
    try {
      final other = await _fromGitLab(version: rel.version);
      if (other == null || other.assetUrl == null) return null;
      // GitHub's sum and size are of its file: another one has its own.
      final same = other.assetName == rel.assetName;
      final sha256 = same ? rel.assetSha256 ?? other.assetSha256 : other.assetSha256;
      if (sha256 == null) return null;
      return AppRelease(rel.version, rel.notes, rel.pageUrl, other.assetName, other.assetUrl, assetSha256: sha256, assetSize: same ? rel.assetSize : null);
    } catch (_) {
      return null;
    }
  }

  Future<File> _download(AppRelease rel) async {
    final dir = await _workDir();
    final file = File(p.join(dir.path, rel.assetName!));
    try {
      final res = await _send(http.Request('GET', Uri.parse(rel.assetUrl!))..headers['User-Agent'] = userAgent);
      if (res.statusCode != 200) throw Exception('Download failed: HTTP ${res.statusCode}');
      final total = res.contentLength ?? 0;
      final sink = file.openWrite();
      var got = 0;
      var shown = 0.0;
      try {
        // A connection that goes quiet after its first bytes ends the update
        // instead of hanging on it.
        await for (final chunk in res.stream.timeout(const Duration(seconds: 60))) {
          sink.add(chunk);
          got += chunk.length;
          // Redraw every 1% rather than for every chunk.
          if (total > 0 && got / total - shown >= 0.01) {
            progress = shown = got / total;
            notifyListeners();
          }
        }
      } finally {
        await sink.close();
      }
      await verifyDownload(file, expectedBytes: rel.assetSize, expectedSha256: rel.assetSha256!);
      return file;
    } catch (_) {
      // Not a whole download: don't leave it behind.
      try {
        file.deleteSync();
      } on FileSystemException {
        // Overwritten next time.
      }
      rethrow;
    }
  }

  bool _installing = false;

  Future<void> install() async {
    if (offline || _installing || latest == null) return;
    // Taken before anything is waited for: a second press does nothing.
    _installing = true;
    try {
      await _install(latest!);
    } finally {
      _installing = false;
    }
  }

  Future<void> _install(AppRelease rel) async {
    state = UpdateState.downloading;
    progress = 0;
    error = null;
    notifyListeners();
    if (rel.assetUrl == null || rel.assetSha256 == null) {
      // Without a checksum to check against, send the user to the release
      // page instead of running an unverified installer.
      final other = await _sameOnGitLab(rel);
      if (other == null) {
        state = UpdateState.available;
        notifyListeners();
        await launchUrl(Uri.parse(rel.pageUrl), mode: LaunchMode.externalApplication);
        return;
      }
      rel = other;
    }
    try {
      File file;
      try {
        file = await _download(rel);
      } catch (_) {
        final other = await _sameOnGitLab(rel);
        if (other == null) rethrow;
        progress = 0;
        notifyListeners();
        file = await _download(other);
      }
      state = UpdateState.installing;
      notifyListeners();
      await _apply(file);
      // Still here: the installer was handed to the system (or the update
      // page opened) and Arion goes on. Say so, and allow trying again.
      state = UpdateState.available;
      notifyListeners();
    } catch (e) {
      error = friendlyError(e);
      state = UpdateState.failed;
      notifyListeners();
    }
  }

  Future<void> _apply(File file) async {
    if (Platform.isAndroid) {
      final r = await OpenFilex.open(file.path, type: 'application/vnd.android.package-archive');
      if (r.type != ResultType.done) throw Exception(r.message);
      return;
    }
    if (Platform.isWindows) {
      // Per-user Inno Setup installer: replaces the app and relaunches it.
      await Process.start(file.path, ['/SILENT', '/SUPPRESSMSGBOXES', '/NORESTART'], mode: ProcessStartMode.detached);
      await AppShutdown.quit();
    }
    final exe = Platform.resolvedExecutable;
    if (Platform.isMacOS) {
      final app = p.dirname(p.dirname(p.dirname(exe))); // …/Arion.app
      if (!app.endsWith('.app') || !_writable(p.dirname(app))) {
        await Process.run('open', [file.path]);
        return;
      }
      await _runDetachedScript('''
while kill -0 $pid 2>/dev/null; do sleep 0.5; done
MNT=\$(mktemp -d) || exit 1
cleanup() {
  local result=\$?
  hdiutil detach -quiet "\$MNT"
  rmdir "\$MNT"
  if [ "\$result" -ne 0 ] && [ -d ${_q(app)} ]; then open ${_q(app)}; fi
}
trap cleanup EXIT
hdiutil attach -nobrowse -quiet -mountpoint "\$MNT" ${_q(file.path)} || exit 1
STAGE=\$(mktemp -d ${_q(p.join(p.dirname(app), '.arion-update.XXXXXX'))}) || exit 1
cp -R "\$MNT/Arion.app" "\$STAGE/new.app" || exit 1
test -x "\$STAGE/new.app/Contents/MacOS/Arion" || exit 1
mv ${_q(app)} "\$STAGE/previous.app" || exit 1
if ! mv "\$STAGE/new.app" ${_q(app)}; then
  mv "\$STAGE/previous.app" ${_q(app)}
  exit 1
fi
rm -rf "\$STAGE"
xattr -cr ${_q(app)} 2>/dev/null
open ${_q(app)}
''');
      await AppShutdown.quit();
    }
    if (Platform.isLinux) {
      final dir = p.dirname(exe);
      // The whole folder is swapped and the old one deleted: only when it
      // holds nothing but Arion's own files, never a shared folder.
      if (!_writable(dir) || !isOwnFolder(dir, p.basename(exe))) {
        await launchUrl(Uri.parse(latest!.pageUrl), mode: LaunchMode.externalApplication);
        return;
      }
      // Unpack next to the install, check it, then swap whole folders so a
      // failure never leaves a mix of old and new files. The old folder is
      // put back, and Arion restarted, if anything goes wrong.
      final parent = p.dirname(dir);
      // Replacing the folder takes a writable folder above it. Copying over
      // a running install, file by file, could leave a mix of old and new
      // if it stopped halfway, so then the user installs it by hand.
      if (!_writable(parent)) {
        await launchUrl(Uri.parse(latest!.pageUrl), mode: LaunchMode.externalApplication);
        return;
      }
      await _runDetachedScript('''
while kill -0 $pid 2>/dev/null; do sleep 0.5; done
relaunch() { nohup ${_q(exe)} >/dev/null 2>&1 & }
STAGE=\$(mktemp -d ${_q(p.join(parent, '.arion-update.XXXXXX'))}) || { relaunch; exit 1; }
fail() { rm -rf "\$STAGE"; relaunch; exit 1; }
tar -xzf ${_q(file.path)} -C "\$STAGE" || fail
test -x "\$STAGE/Arion/${p.basename(exe)}" || fail
mv ${_q(dir)} "\$STAGE/previous" || fail
if ! mv "\$STAGE/Arion" ${_q(dir)}; then
  # If even the old folder can't go back, keep it in the staging folder.
  mv "\$STAGE/previous" ${_q(dir)} || exit 1
  fail
fi
rm -rf "\$STAGE"
relaunch
''');
      await AppShutdown.quit();
    }
  }

  /// Whether [dir] is a folder of Arion's own: its program, `lib` and `data`
  /// and the icon and launcher that come with it, and nothing else.
  static bool isOwnFolder(String dir, String exeName) {
    try {
      final names = {for (final e in Directory(dir).listSync(followLinks: false)) p.basename(e.path)};
      const parts = {'lib', 'data', 'arion.png', 'arion.desktop'};
      return names.contains(exeName) &&
          names.contains('lib') &&
          names.contains('data') &&
          names.every((n) => n == exeName || parts.contains(n));
    } catch (_) {
      return false;
    }
  }

  static String _q(String s) => "'${s.replaceAll("'", r"'\''")}'";

  static bool _writable(String dir) {
    try {
      // A name of its own, made only if new: never a file that is there.
      final probe = File(p.join(dir, '.arion-write-test-$pid-${DateTime.now().microsecondsSinceEpoch}'));
      probe.createSync(exclusive: true);
      probe.deleteSync();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// A folder for the update download. The platform cache folder may not
  /// exist yet (e.g. the app's ~/Library/Caches folder on a fresh Mac install).
  static Future<Directory> _workDir() async {
    // Android: the app's own cache. A file outside the app's own folders makes
    // Android 11+ ask for "all files access", which many phones can't grant.
    final base = await getTemporaryDirectory();
    final dir = Directory(p.join(base.path, 'arion-update'));
    await dir.create(recursive: true);
    return dir;
  }

  /// GitHub release notes are markdown; show them as plain text.
  static String plainNotes(String md) => md
      .replaceAll(RegExp(r'\*\*|__'), '')
      .replaceAll(RegExp(r'^#+\s*', multiLine: true), '')
      .replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]+\)'), (m) => m[1]!)
      .trim();

  static Future<void> _runDetachedScript(String body) async {
    final script = File(p.join((await _workDir()).path, 'arion-update.sh'));
    await script.writeAsString('#!/bin/bash\n$body');
    await Process.run('chmod', ['+x', script.path]);
    await Process.start('/bin/bash', [script.path], mode: ProcessStartMode.detached);
  }
}
