import 'package:arion/core/track.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:arion/ui/widgets/playback_position.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import 'dart:io';
import 'dart:typed_data';

import 'package:arion/services/waveform.dart';
import 'package:arion/ui/widgets/waveform_track.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Ten readings a second: quiet for the first half, loud after.
List<Level> levels(int seconds) => [for (var i = 1; i <= seconds * 10; i++) (i / 10, i <= seconds * 5 ? -40.0 : -10.0)];

class _Quiet extends PlatformPlayer {
  _Quiet() : super(configuration: const PlayerConfiguration());
  @override
  Future<void> stop() async {}
  @override
  Future<void> open(Playable playable, {bool play = true}) async {}
}

class _Levels extends ChangeNotifier implements WaveformService {
  @override
  Uint8List? of(String id) => Uint8List.fromList(List.filled(WaveformService.count, 100));
  @override
  dynamic noSuchMethod(Invocation invocation) {}
}

void main() {
  test('ten readings a second from the samples the engine writes', () {
    // Half a second of silence, then half a second at half of full scale.
    final samples = Int16List(8000)..fillRange(4000, 8000, 16384);
    final levels = WaveformService.levelsOf(samples.buffer.asUint8List());
    expect(levels.length, 10);
    expect(levels.first, (0.1, -70.0));
    expect(levels.last.$1, 1.0);
    expect(levels.last.$2, closeTo(-6.02, 0.01));
  });

  test('bars follow the loudness, and too little of a song gives none', () {
    final bars = WaveformService.bars(levels(60), const Duration(seconds: 60))!;
    expect(bars.length, WaveformService.count);
    expect(bars[20], 0);
    expect(bars[180], 255);
    expect(WaveformService.bars(levels(60).sublist(0, 100), const Duration(seconds: 60)), isNull);
    expect(WaveformService.bars([for (var i = 0; i < 600; i++) (i / 10, -70.0)], const Duration(seconds: 60)), isNull);
    // Fewer readings than bars: no holes.
    expect(WaveformService.bars(levels(10), const Duration(seconds: 10))!.sublist(120), everyElement(255));
  });

  test('a song is read once, kept, and only the latest one waits', () async {
    final dir = await Directory.systemTemp.createTemp('arion_waveform');
    addTearDown(() => dir.delete(recursive: true));
    final read = <String>[];
    Future<List<Level>> meter(String path) async {
      read.add(path);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      return levels(20);
    }

    final service = WaveformService(dir, meter: meter);
    for (final id in ['a', 'b', 'c']) {
      service.request(id, '/$id', const Duration(seconds: 20));
    }
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(read, ['/a', '/c']);
    service.request('a', '/a', const Duration(seconds: 20));
    expect(read.length, 2);
    service.save();
    expect(WaveformService(dir, meter: meter).of('a'), service.of('a'));
    service.dispose();
  });

  test('the next song is read after the one on now, and the latest one wins', () async {
    final dir = await Directory.systemTemp.createTemp('arion_waveform');
    addTearDown(() => dir.delete(recursive: true));
    final read = <String>[];
    final s = WaveformService(dir, meter: (path) async {
      read.add(path);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      return [for (var i = 0; i < 200; i++) (i / 10, -20.0 + i % 5)];
    });
    const long = Duration(seconds: 20);
    s.request('now', '/now', long);
    s.prepare('old next', '/old', long);
    s.prepare('next', '/next', long);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(read, ['/now', '/next']);
    expect(s.of('next'), isNotNull);
    s.prepare('next', '/next', long);
    expect(read, hasLength(2));
    s.save();
    s.dispose();
  });

  testWidgets('the waveform track seeks like the slider it replaces', (tester) async {
    double? sought;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 600,
            child: SliderTheme(
              data: SliderThemeData(trackHeight: 40, trackShape: WaveformTrackShape(Uint8List(200)..fillRange(50, 150, 200)), thumbShape: SliderComponentShape.noThumb, overlayShape: SliderComponentShape.noOverlay),
              child: Slider(value: 10, max: 100, onChanged: (_) {}, onChangeEnd: (v) => sought = v),
            ),
          ),
        ),
      ),
    ));
    final box = tester.getRect(find.byType(Slider));
    await tester.tapAt(Offset(box.left + box.width * 0.75, box.center.dy));
    await tester.pump();
    expect(sought, closeTo(75, 1));
    expect(tester.takeException(), isNull);
  });

  test('a song that couldn’t be read is tried again later, or with another file', () async {
    final dir = await Directory.systemTemp.createTemp('arion_waveform');
    addTearDown(() => dir.delete(recursive: true));
    var reads = 0;
    Future<List<Level>> meter(String path) async {
      reads++;
      return const [];
    }

    Future<void> ask(WaveformService s, String path) async {
      s.request('a', path, const Duration(seconds: 60));
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }

    final patient = WaveformService(dir, meter: meter);
    await ask(patient, 'one');
    await ask(patient, 'one');
    expect(reads, 1);
    await ask(patient, 'two');
    expect(reads, 2);
    final eager = WaveformService(dir, meter: meter, retryAfter: Duration.zero);
    await ask(eager, 'one');
    await ask(eager, 'one');
    expect(reads, 4);
  });

  test('only one file is read at a time, and each only once', () async {
    final dir = await Directory.systemTemp.createTemp('arion_waveform');
    addTearDown(() => dir.delete(recursive: true));
    var now = 0, most = 0, reads = 0;
    final s = WaveformService(dir, meter: (path) async {
      reads++;
      now++;
      if (now > most) most = now;
      await Future<void>.delayed(const Duration(milliseconds: 5));
      now--;
      return const [];
    });
    const length = Duration(seconds: 60);
    s.request('a', 'one', length);
    await Future.wait([s.read('a', 'one', length), s.read('b', 'two', length), s.read('c', 'three', length)]);
    expect([most, reads], [1, 3]);
  });

  testWidgets('Audio Lab’s seek bar draws the waveform with the setting off', (tester) async {
    final dir = Directory.systemTemp.createTempSync('arion-lab-wave');
    addTearDown(() => dir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final user = (await tester.runAsync(() => UserLibrary.load(directory: dir)))!;
    final player = PlayerService(user, StreamResolver(MusifySource(), YtDlp(), KhinsiderSource()), player: Player(platformPlayer: _Quiet()));
    final file = File('${dir.path}/a.mp3')..writeAsBytesSync([1]);
    await tester.runAsync(() => player.playQueue([Track(id: 'saavn:a', title: 'Song', artist: 'Band', origin: TrackOrigin.saavn, uri: file.path, openedFile: file.path, duration: const Duration(minutes: 1))]));
    expect(settings.waveformSeekBar, isFalse);
    for (final (always, drawn) in [(false, false), (true, true)]) {
      await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider<PlayerService>.value(value: player),
          ChangeNotifierProvider<WaveformService?>.value(value: _Levels()),
        ],
        child: MaterialApp(home: Scaffold(body: PlaybackSeekBar(alwaysWaveform: always))),
      ));
      expect(SliderTheme.of(tester.element(find.byType(Slider))).trackShape is WaveformTrackShape, drawn);
    }
    await tester.pumpWidget(const SizedBox());
    player.dispose();
  });
}
