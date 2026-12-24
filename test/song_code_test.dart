import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:arion/core/track.dart';
import 'package:arion/services/links.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/sharing.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/song_code.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/ui/song_code_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zxing2/qrcode.dart';

class _User extends ChangeNotifier implements UserLibrary {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Player extends ChangeNotifier implements PlayerService {
  List<Track>? queued;
  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #playQueue) {
      queued = invocation.positionalArguments.first as List<Track>;
      // Stops before the player page, which this test has no use for.
      return Future<void>.error(StateError('enough'));
    }
    return super.noSuchMethod(invocation);
  }
}

class _Source implements OnlineSource {
  final asked = <String>[];
  @override
  String get id => 'saavn';
  @override
  Future<List<OnlineResult>> search(String query) async {
    asked.add(query);
    return [
      OnlineResult(
        title: 'Paper Lanterns',
        subtitle: '',
        kind: ResultKind.track,
        track: Track(id: 'saavn:1', title: 'Paper Lanterns', artist: 'The Night Ferries', origin: TrackOrigin.saavn, uri: 'https://example.com/a'),
      ),
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// What a camera would read in [png].
Future<String> _scan(Uint8List png) async {
  final image = (await (await ui.instantiateImageCodec(png)).getNextFrame()).image;
  final rgba = (await image.toByteData())!;
  final pixels = Int32List(image.width * image.height);
  for (var i = 0; i < pixels.length; i++) {
    // Over black, as the card's round corners are see-through.
    final a = rgba.getUint8(i * 4 + 3) / 255;
    int channel(int c) => (rgba.getUint8(i * 4 + c) * a).round();
    pixels[i] = 0xFF000000 | channel(0) << 16 | channel(1) << 8 | channel(2);
  }
  return QRCodeReader().decode(BinaryBitmap(HybridBinarizer(RGBLuminanceSource(image.width, image.height, pixels)))).text;
}

void main() {
  test('a song goes into a code and comes out again', () {
    const song = SongCode(title: 'Rock & Roll #1 + more', artist: 'Ünïcode Фонари', duration: Duration(seconds: 214), link: 'https://music.youtube.com/watch?v=abc&x=1');
    final link = song.encode();
    expect(link, startsWith(SongCode.prefix));
    for (final text in [link, 'listen to this: $link', 'arion:song/${link.substring(SongCode.prefix.length)}']) {
      final read = SongCode.decode(text)!;
      expect((read.title, read.artist, read.duration, read.link), (song.title, song.artist, song.duration, song.link), reason: text);
      expect(pastedLink(link), link);
    }
  });

  test('a code stays short enough to scan, and takes nothing but a web address', () {
    final long = SongCode(title: 'Песня ' * 40, artist: 'Ансамбль ' * 30, link: 'https://example.com/${'a' * 400}').encode();
    final read = SongCode.decode(long)!;
    expect(read.title.runes.length, lessThanOrEqualTo(60));
    expect(read.link, isNull, reason: 'left out when the code would get too fine');
    for (final bad in ['file:///etc/passwd', 'arion:song/t=x', 'javascript:alert(1)']) {
      expect(SongCode.decode(SongCode(title: 't', artist: 'a', link: bad).encode())!.link, isNull, reason: bad);
    }
    for (final damaged in ['${SongCode.prefix}a=nobody', '${SongCode.prefix}t=%E0%', SongCode.prefix, 'https://example.com/']) {
      expect(SongCode.decode(damaged), isNull, reason: damaged);
    }
  });

  testWidgets('the card scans in every accent colour, with long names too', (tester) async {
    await tester.runAsync(() async {
      final logo = await SongCodeLogo.load();
      final codes = [
        const SongCode(title: 'Paper Lanterns', artist: 'The Night Ferries', duration: Duration(seconds: 214), link: 'https://music.youtube.com/watch?v=abc123XYZ00').encode(),
        SongCode(title: 'Песня о далёких огнях ' * 3, artist: 'Ансамбль ночных паромов', link: 'https://example.com/${'a' * 300}').encode(),
      ];
      for (final accent in [...SettingsService.accents, Colors.white, Colors.black]) {
        for (final code in codes) {
          final png = await SongCodePainter(code: code, title: 'Paper Lanterns', artist: 'The Night Ferries', accent: accent, label: 'SCAN', logo: logo).png();
          expect(await _scan(png), code, reason: '$accent ${code.length}');
        }
      }
    });
  });

  testWidgets('a scanned code plays the song, by name when its link fails', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    for (final link in [null, 'https://music.youtube.com/watch?v=gone']) {
      final player = _Player(), source = _Source();
      late BuildContext context;
      await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider<PlayerService>.value(value: player),
          ChangeNotifierProvider<SettingsService>.value(value: settings),
          Provider<List<OnlineSource>>.value(value: [source]),
        ],
        child: MaterialApp(home: Scaffold(body: Builder(builder: (c) {
          context = c;
          return const SizedBox();
        }))),
      ));
      final code = SongCode(title: 'Paper Lanterns', artist: 'The Night Ferries', link: link).encode();
      // The search for it waits on real time.
      await tester.runAsync(() => openMusicLink(context, code));
      // Lets the message about it come and go.
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      expect(player.queued?.single.id, 'saavn:1', reason: '$link');
      expect(source.asked.first, contains('Paper Lanterns'));
    }
  });

  testWidgets('copying a song link gives the code’s link only when asked to', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    late BuildContext context;
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<UserLibrary>.value(value: _User()),
        ChangeNotifierProvider<SettingsService>.value(value: settings),
      ],
      child: MaterialApp(home: Scaffold(body: Builder(builder: (c) {
        context = c;
        return const SizedBox();
      }))),
    ));
    final song = Track(id: 'yt:abc', title: 'Paper Lanterns', artist: 'The Night Ferries', origin: TrackOrigin.youtube, pageUrl: 'https://music.youtube.com/watch?v=abc');
    await shareSong(context, song);
    expect(copied, songLink(song));
    settings.shareArionLinks = true;
    await shareSong(context, song);
    expect(SongCode.decode(copied!)!.link, songLink(song));
    expect(copied, startsWith(SongCode.prefix));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
  });
}
