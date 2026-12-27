// Regressions for the audit of dfa71b0.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:arion/core/track.dart';
import 'package:arion/services/audio_digest.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/ios_container.dart';
import 'package:arion/services/snapshot_writer.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('arion_audit_1227'));
  tearDown(() async {
    movedPaths = null;
    await dir.delete(recursive: true);
  });

  test('a WAV’s sound includes how it is to be played, not its tags', () async {
    List<int> chunk(String name, List<int> data) => [...name.codeUnits, ...(ByteData(4)..setUint32(0, data.length, Endian.little)).buffer.asUint8List(), ...data, if (data.length.isOdd) 0];
    Future<String?> digest(int rate, String tag) {
      final format = ByteData(16)..setUint32(4, rate, Endian.little);
      final file = File(p.join(dir.path, '$rate$tag.wav'))
        ..writeAsBytesSync(['RIFF'.codeUnits, [0, 0, 0, 0], 'WAVE'.codeUnits, chunk('fmt ', format.buffer.asUint8List()), chunk('LIST', tag.codeUnits), chunk('data', List.filled(200, 7))].expand((b) => b).toList());
      return audioDigest(file);
    }

    final slow = await digest(22050, 'a');
    expect(slow, isNotNull);
    expect(await digest(22050, 'bcd'), slow);
    expect(await digest(44100, 'a'), isNot(slow));
  });

  test('a retry doesn’t fetch a song another copy has served meanwhile', () async {
    var served = false, fetched = 0;
    final downloads = DownloadService(StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), downloadedPath: (_) => served ? '/somewhere.mp3' : null, retryDelay: const Duration(milliseconds: 50))
      ..completeDetails = (t) async {
        fetched++;
        return t;
      };
    addTearDown(downloads.dispose);
    final gone = Track(id: 'saavn:9', title: 'Ferry', artist: 'Paper Ferries', origin: TrackOrigin.saavn, uri: 'http://127.0.0.1:1/gone.mp3');
    // A real request, to a port nothing listens on.
    HttpOverrides.global = null;
    await downloads.download(gone, dir.path);
    expect(downloads.jobs[gone.id]!.retryScheduled, isTrue);
    final before = fetched;
    served = true;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(downloads.jobs, isEmpty);
    expect(fetched, before);
  });

  test('a moved iPhone folder is followed in likes and playlists too, when it can’t be written', () async {
    const apps = '/var/mobile/Containers/Data/Application';
    SharedPreferences.setMockInitialValues({'ios.home': ''});
    final prefs = await SharedPreferences.getInstance();
    Track song(String path) => Track(id: 'local:$path', title: 'Ferry', artist: 'Paper Ferries', origin: TrackOrigin.local, path: path);
    final full = song('$apps/OLD/Documents/a.mp3'), bare = song('./Documents/b.mp3');
    File(p.join(dir.path, 'library.json')).writeAsStringSync(jsonEncode({
      'tracks': {full.id: full.toJson(), bare.id: bare.toJson()},
      'liked': {full.id: 1, bare.id: 2},
    }));
    // In the way of the rewrite, as a full disk would be.
    Directory(p.join(dir.path, 'library.json.moving')).createSync();

    movedPaths = await followIosContainer(home: '$apps/NEW', support: dir, prefs: prefs);
    final user = await UserLibrary.load(directory: dir);
    expect(user.likedIds.toSet(), {'local:$apps/NEW/Documents/a.mp3', 'local:$apps/NEW/Documents/b.mp3'});
  });

  test('an iPhone’s yt-dlp update leaves the version in use where it is', () async {
    const script = r'''
import os, sys, tempfile
sys.path.insert(0, 'ios/python/app')
import arion_ytdlp as a
out = sys.__stdout__
support = tempfile.mkdtemp()
os.mkdir(os.path.join(support, '2026.1.1'))
a._running = '2026.1.1'
a._version = lambda: '2026.1.1'
def wheel(package, version, folder):
    os.makedirs(folder, exist_ok=True)
    return {'info': {}}
a._wheel = wheel
for latest in ('2026.1.2', '2026.1.3'):
    a._json = lambda url, v=latest: {'info': {'version': v}}
    out.write(a._update(support)['value'] + ' ' + ','.join(sorted(os.listdir(support))) + '\n')
''';
    final ran = await Process.run('python3', ['-B', '-c', script]);
    expect(ran.exitCode, 0, reason: '${ran.stderr}');
    expect('${ran.stdout}'.trim().split('\n'), ['2026.1.1 2026.1.1,2026.1.2,current', '2026.1.1 2026.1.1,2026.1.3,current']);
  }, skip: Platform.isWindows);
}
