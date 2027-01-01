import 'dart:async';
import 'dart:io';

import 'package:arion/core/request_cancellation.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/downloads.dart';
import 'package:arion/services/flac_first.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/sources/source.dart';
// The plugin's own seam for tests.
// ignore: depend_on_referenced_packages
import 'package:connectivity_plus_platform_interface/connectivity_plus_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

class _Network extends ConnectivityPlatform {
  var now = [ConnectivityResult.wifi];
  final changes = StreamController<List<ConnectivityResult>>.broadcast();

  @override
  Future<List<ConnectivityResult>> checkConnectivity() async => now;

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged => changes.stream;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late HttpServer server;
  late DownloadService downloads;
  late _Network network;
  var stall = false;
  Track song() => Track(id: 'saavn:1', title: 'Ferry', artist: 'Paper Ferries', duration: const Duration(seconds: 200), origin: TrackOrigin.saavn, uri: 'http://127.0.0.1:${server.port}/own.mp3');

  setUp(() async {
    // Real requests to the server below.
    HttpOverrides.global = null;
    stall = false;
    ConnectivityPlatform.instance = network = _Network();
    dir = await Directory.systemTemp.createTemp('arion-audit');
    server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((request) async {
      request.response.headers.contentType = ContentType('audio', request.uri.path.endsWith('.flac') ? 'flac' : 'mpeg');
      request.response.add([...(request.uri.path.endsWith('.flac') ? 'fLaC' : 'ID3').codeUnits, ...List.filled(2000, 0)]);
      if (stall) {
        await request.response.flush();
        return;
      }
      await request.response.close();
    });
    downloads = DownloadService(StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()));
  });

  tearDown(() async {
    downloads.dispose();
    await server.close(force: true);
    await dir.delete(recursive: true);
  });

  test('a long queue is worked on a few songs at a time', () async {
    var busy = 0, most = 0;
    downloads.completeDetails = (t) async {
      most = ++busy > most ? busy : most;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      busy--;
      return t;
    };
    await Future.wait([
      for (var i = 0; i < 24; i++)
        downloads.download(Track(id: 'saavn:q$i', title: 'Song $i', artist: 'Paper Ferries', origin: TrackOrigin.saavn, uri: 'http://127.0.0.1:${server.port}/$i.mp3'), dir.path),
    ]);
    expect(downloads.failed, isEmpty);
    expect(downloads.jobs.values.where((job) => job.done), hasLength(24));
    expect(most, lessThanOrEqualTo(8));
  });

  test('a failed download goes once its song is no longer wanted', () async {
    var wanted = true;
    downloads.shouldRestore = (_) => wanted;
    Track gone(String id) => Track(id: id, title: id, artist: 'Paper Ferries', origin: TrackOrigin.saavn, uri: 'http://127.0.0.1:1/own.mp3');

    await downloads.download(gone('saavn:2'), dir.path);
    expect(downloads.failed, hasLength(1));
    downloads.forgetUnwanted();
    expect(downloads.failed, hasLength(1), reason: 'still wanted');
    wanted = false;
    downloads.forgetUnwanted();
    expect(downloads.jobs, isEmpty);

    // Unmarked while still being tried.
    await downloads.download(gone('saavn:3'), dir.path);
    expect(downloads.jobs, isEmpty);
  });

  test('a remix’s original is fetched as it is, whatever version you prefer', () async {
    var looked = 0;
    final hifi = Track(id: 'hifi:7', title: 'Ferry', artist: 'Paper Ferries', duration: const Duration(seconds: 200), origin: TrackOrigin.hifi, uri: 'hifi:7');
    downloads.flac = FlacFirst(
      sources: () => [(origin: TrackOrigin.hifi, search: (_) async {
        looked++;
        return [OnlineResult(title: 'Ferry', subtitle: 'Paper Ferries', kind: ResultKind.track, track: hifi)];
      },
      stream: (_) async => ResolvedStream.withExtension('http://127.0.0.1:${server.port}/a.flac', 'flac', lossless: true),
        )]);
    final plain = await downloads.fetchCopy(song(), Directory('${dir.path}/exact'), exact: true);
    expect(looked, 0);
    expect(plain.path, endsWith('.mp3'));
    await downloads.fetchCopy(song(), Directory('${dir.path}/usual'));
    expect(looked, 1);
  });

  test('a stand-in for a remix’s original has to be as long as it', () async {
    final gone = Track(id: 'saavn:2', title: 'Ferry', artist: 'Paper Ferries', duration: const Duration(seconds: 200), origin: TrackOrigin.saavn, uri: 'http://127.0.0.1:1/gone.mp3');
    var length = 205;
    downloads.findReplacements = (_) => Stream.value(song().copyWith(duration: Duration(seconds: length)));
    await expectLater(downloads.fetchCopy(gone, Directory('${dir.path}/other'), exact: true), throwsA(anything));
    expect((await downloads.fetchCopy(gone, Directory('${dir.path}/usual'))).path, endsWith('.mp3'));
    length = 201;
    expect((await downloads.fetchCopy(gone, Directory('${dir.path}/same'), exact: true)).path, endsWith('.mp3'));
  });

  test('only loading ahead can keep to Wi-Fi, and downloads go on', () async {
    downloads.onPhone = true;
    network.now = [ConnectivityResult.mobile];
    expect(await downloads.mayFetchAhead(), isTrue);
    downloads.aheadWifiOnly = true;
    expect((await downloads.mayFetchAhead(), await downloads.mayFetchNow()), (false, true));
    network.now = [ConnectivityResult.wifi];
    expect(await downloads.mayFetchAhead(), isTrue);
    // The switch for downloads covers both.
    downloads
      ..aheadWifiOnly = false
      ..wifiOnly = true;
    network.now = [ConnectivityResult.mobile];
    expect((await downloads.mayFetchAhead(), await downloads.mayFetchNow()), (false, false));
    downloads.wifiOnly = false;

    // Wi-Fi goes while a song is fetched ahead.
    stall = true;
    network.now = [ConnectivityResult.wifi];
    downloads.aheadWifiOnly = true;
    final cancellation = RequestCancellation();
    final ahead = downloads.fetchAhead(song(), await Directory('${dir.path}/ahead').create(), cancellation);
    unawaited(ahead.then<void>((_) {}, onError: (Object _) {}));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(cancellation.isCancelled, isFalse);
    network.changes.add([ConnectivityResult.mobile]);
    await expectLater(ahead.timeout(const Duration(seconds: 5)), throwsA(isNot(isA<TimeoutException>())));
    expect(cancellation.isCancelled, isTrue);
  });

  test('Wi-Fi only stops what is fetched ahead when Wi-Fi goes, or is switched on away from it', () async {
    stall = true;
    downloads.onPhone = true;
    for (final (i, leave) in [
      () {
        downloads.wifiOnly = true;
        network.changes.add([ConnectivityResult.mobile]);
      },
      () {
        network.now = [ConnectivityResult.mobile];
        downloads.wifiOnly = true;
      },
    ].indexed) {
      network.now = [ConnectivityResult.wifi];
      downloads.wifiOnly = i == 0;
      final cancellation = RequestCancellation();
      final ahead = downloads.fetchAhead(song(), await Directory('${dir.path}/$i').create(), cancellation);
      unawaited(ahead.then<void>((_) {}, onError: (Object _) {}));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(cancellation.isCancelled, isFalse);
      leave();
      await expectLater(ahead.timeout(const Duration(seconds: 5)), throwsA(isNot(isA<TimeoutException>())));
      expect(cancellation.isCancelled, isTrue);
    }
  });
}
