import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:arion/services/ytdlp.dart';
import 'package:arion/core/remix.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/arion_server.dart';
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
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zxing2/qrcode.dart';

class _User extends ChangeNotifier implements UserLibrary {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Player extends ChangeNotifier implements PlayerService {
  @override
  bool isOn(Object? context) => false;
  List<Track>? queued;
  @override
  int playRequests = 0;
  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #playQueue) {
      queued = invocation.positionalArguments.first as List<Track>;
      // Stops before the player page, which this test has no use for.
      playRequests++;
      return Future<void>.error(StateError('enough'));
    }
    return super.noSuchMethod(invocation);
  }
}

class _Source implements OnlineSource {
  final asked = <String>[];

  /// Holds the answers back until false.
  bool slow = false;
  @override
  String get id => 'saavn';
  @override
  Future<List<OnlineResult>> search(String query) async {
    asked.add(query);
    while (slow) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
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

/// yt-dlp knowing one made-up site.
class _YtDlp implements YtDlp {
  final asked = <(String, bool)>[];
  @override
  Future<Map<String, dynamic>> info(String url, {bool onlyKnownSites = false, bool anyPage = false}) async {
    asked.add((url, anyPage));
    if (!url.startsWith('https://known.example/')) throw YtDlpException('ERROR: Unsupported URL: $url');
    return {'id': 'k1', 'title': 'Paper Lanterns', 'uploader': 'The Night Ferries', 'webpage_url': url, 'extractor_key': 'Known'};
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

  test('a remix’s code carries its effects and name, and leads to the original', () async {
    final original = Track(id: 'saavn:1', title: 'Paper Lanterns', artist: 'The Night Ferries', origin: TrackOrigin.saavn, duration: const Duration(seconds: 200));
    const fx = RemixFx(speed: 1.25, preservePitch: false, pitch: -2, reverb: 0.4, decay: 0.7, bass: 3, treble: -2,
        trimStart: Duration(seconds: 1), trimEnd: Duration(seconds: 90), fadeIn: Duration(seconds: 2), fadeOut: Duration(seconds: 3));
    final remix = Track(id: 'remix:abc', title: 'Lanterns, slower', artist: 'The Night Ferries', origin: TrackOrigin.remix, remix: Remix(original, fx));
    expect(hasSongCode(remix), isTrue);
    // With "Copy Arion links" off too: no other link plays a remix.
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    expect((settings.shareArionLinks, copiesSongCode(remix, settings), copiesSongCode(original, settings)), (false, true, false));
    final code = SongCode.decode(songCode(remix, 'https://example.com/song'))!;
    expect((code.title, code.duration, code.link), ('Paper Lanterns', original.duration, 'https://example.com/song'));
    expect((code.fx, code.remixTitle, code.remixArtist), (fx, 'Lanterns, slower', null));
    // Nothing turned is still a remix; a song's code is none.
    expect(SongCode.decode(songCode(remix.copyWith(), null))!.fx, fx);
    expect(SongCode.decode(songCode(original, null))!.fx, isNull);
    expect(SongCode.decode('${songCode(original, null)}&x=s99_zz_p')!.fx!.speed, RemixFx.maxSpeed);
  });

  test('a code stays short enough to scan, and takes nothing but a web address', () {
    final long = SongCode(title: 'Песня ' * 40, artist: 'Ансамбль ' * 30, link: 'https://example.com/${'a' * 400}').encode();
    final read = SongCode.decode(long)!;
    expect(long.length, lessThanOrEqualTo(750));
    expect(read.title.runes.length, lessThanOrEqualTo(100));
    expect(read.link, isNull, reason: 'left out when the code would get too fine');
    const symphony = 'Symphony No. 9 in D minor, Op. 125 Choral: IV. Presto - Allegro assai vivace';
    expect(SongCode.decode(const SongCode(title: symphony, artist: 'Orchestra').encode())!.title, symphony);
    for (final bad in ['file:///etc/passwd', 'arion:song/t=x', 'javascript:alert(1)']) {
      expect(SongCode.decode(SongCode(title: 't', artist: 'a', link: bad).encode())!.link, isNull, reason: bad);
    }
    for (final damaged in ['${SongCode.prefix}a=nobody', '${SongCode.prefix}t=%E0%', SongCode.prefix, 'https://example.com/']) {
      expect(SongCode.decode(damaged), isNull, reason: damaged);
    }
  });

  test('a code in a sentence, or through song.link, reads right', () {
    for (final artist in ['The Night Ferries', 'Dinosaur Jr.', 'Who?', 'Sunn O)))']) {
      final link = SongCode(title: 'A', artist: artist).encode();
      for (final text in ['see ($link).', '"$link"!', link]) {
        expect(SongCode.decode(text)!.artist, artist, reason: text);
      }
    }
    const page = 'https://music.youtube.com/watch?v=abc';
    final code = const SongCode(title: 't', artist: 'a', link: 'https://song.link/$page').encode();
    expect(SongCode.decode(code)!.link, page);
  });

  test('chosen pictures and the Discord switch are in a backup', () async {
    final from = await Directory.systemTemp.createTemp('arion_from'), to = await Directory.systemTemp.createTemp('arion_to');
    final old = await UserLibrary.load(directory: from), fresh = await UserLibrary.load(directory: to);
    addTearDown(() async {
      old.dispose();
      fresh.dispose();
      await Future<void>.delayed(const Duration(seconds: 1));
      await from.delete(recursive: true);
      await to.delete(recursive: true);
    });
    final song = Track(id: 'saavn:1', title: 't', artist: 'a', album: 'al', origin: TrackOrigin.saavn, uri: 'https://a.invalid/1');
    old.toggleLike(song);
    await old.setCover(song.id, Uint8List.fromList([1, 2, 3]));
    await old.setAlbumCover([song.id], Uint8List.fromList([4, 5, 6]));
    await old.setCover(genreCoverKey('Rock'), Uint8List.fromList([7]));
    await fresh.importData(jsonDecode(jsonEncode(await old.exportData())) as Map<String, dynamic>);
    expect(File(fresh.coverPath(song.id)!).readAsBytesSync(), [1, 2, 3]);
    expect(File(fresh.albumCoverPath(song.id)!).readAsBytesSync(), [4, 5, 6]);
    expect(File(fresh.coverPath(genreCoverKey('Rock'))!).readAsBytesSync(), [7]);

    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance())..discordPresence = false;
    expect(settings.exportPortable()['discordPresence'], false);
  });

  testWidgets('the card scans in every accent colour, with long names too', (tester) async {
    await tester.runAsync(() async {
      final logo = await SongCodeLogo.load();
      final codes = [
        const SongCode(title: 'Paper Lanterns', artist: 'The Night Ferries', duration: Duration(seconds: 214), link: 'https://music.youtube.com/watch?v=abc123XYZ00').encode(),
        SongCode(title: 'Песня о далёких огнях ' * 3, artist: 'Ансамбль ночных паромов', link: 'https://example.com/${'a' * 300}').encode(),
        // The longest a code gets.
        SongCode(title: 'Песня ' * 40, artist: 'Ансамбль ' * 30).encode(),
      ];
      for (final accent in [...SettingsService.accents, Colors.white, Colors.black]) {
        for (final code in codes) {
          final png = await SongCodePainter(code: code, title: 'Paper Lanterns', artist: 'The Night Ferries', accent: accent, label: 'SCAN', logo: logo).png();
          expect(await _scan(png), code, reason: '$accent ${code.length}');
        }
      }
      // A long title wraps, and the card grows to hold it.
      SongCodePainter card(String title) =>
          SongCodePainter(code: codes.first, title: title, artist: 'The Night Ferries', accent: Colors.white, label: 'SCAN', logo: logo);
      expect(card('Lanterns').size, songCodeSize);
      final long = card('Paper Lanterns ' * 12);
      expect(long.size.height, greaterThan(songCodeSize.height + 40));
      expect(await _scan(await long.png()), codes.first);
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

  testWidgets('a scanned remix code plays the original with the effects', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final player = _Player();
    final source = _Source();
    late BuildContext context;
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<SettingsService>.value(value: settings),
        ChangeNotifierProvider<PlayerService>.value(value: player),
        ChangeNotifierProvider<UserLibrary>.value(value: _User()),
        Provider<List<OnlineSource>>.value(value: [source]),
      ],
      child: MaterialApp(home: Scaffold(body: Builder(builder: (c) {
        context = c;
        return const SizedBox();
      }))),
    ));
    final original = Track(id: 'saavn:1', title: 'Paper Lanterns', artist: 'The Night Ferries', origin: TrackOrigin.saavn);
    final code = songCode(Track(id: 'remix:abc', title: 'Lanterns, slower', artist: 'The Night Ferries', origin: TrackOrigin.remix, remix: Remix(original, const RemixFx(speed: 0.8))), null);
    await tester.runAsync(() => openMusicLink(context, code));
    await tester.pump();
    final played = player.queued!.single;
    expect((played.title, played.origin, played.remix!.fx.speed, played.remix!.source.id), ('Lanterns, slower', TrackOrigin.remix, 0.8, 'saavn:1'));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  });

  testWidgets('offline, a code that isn’t downloaded asks nothing of the network', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance())..offlineMode = true;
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
    final code = const SongCode(title: 'Paper Lanterns', artist: 'The Night Ferries', link: 'https://music.youtube.com/watch?v=abc').encode();
    expect(offlineLink(context, code), isFalse);
    await openMusicLink(context, code);
    await tester.pump();
    expect(find.text('That song isn’t downloaded.'), findsOneWidget);
    expect(source.asked, isEmpty);
    expect(player.queued, isNull);
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
  });

  testWidgets('a code opens a known site’s page, and never adds to the pages you trust', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    for (final generic in [false, true]) {
      settings.genericLinks = generic;
      for (final host in ['known.example', 'other.example']) {
        final player = _Player(), source = _Source(), ytdlp = _YtDlp();
        late BuildContext context;
        await tester.pumpWidget(MultiProvider(
          key: UniqueKey(),
          providers: [
            ChangeNotifierProvider<PlayerService>.value(value: player),
            ChangeNotifierProvider<SettingsService>.value(value: settings),
            Provider<List<OnlineSource>>.value(value: [source]),
            InheritedProvider<YtDlp?>.value(value: ytdlp),
          ],
          child: MaterialApp(home: Scaffold(body: Builder(builder: (c) {
            context = c;
            return const SizedBox();
          }))),
        ));
        final code = SongCode(title: 'Paper Lanterns', artist: 'The Night Ferries', link: 'https://$host/v/1').encode();
        await tester.runAsync(() => openMusicLink(context, code));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 10));
        await tester.pumpAndSettle();
        expect(ytdlp.asked, [('https://$host/v/1', false)]);
        expect(player.queued?.single.id == 'saavn:1', host == 'other.example');
        expect(settings.genericPages, isEmpty);
      }
    }
  });

  test('a file of yours that you uploaded has that link in its code', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final dir = Directory.systemTemp.createTempSync('arion-code-upload');
    addTearDown(() => dir.deleteSync(recursive: true));
    final user = await UserLibrary.load(directory: dir);
    final file = File('${dir.path}/song.mp3')..writeAsBytesSync([1, 2, 3]);
    final song = Track(id: 'local:${file.path}', title: 'Paper Lanterns', artist: 'The Night Ferries', origin: TrackOrigin.local, path: file.path, uri: file.path);
    const upload = 'https://files.catbox.moe/abc123.mp3';
    user.noteUpload(song.id, upload, expires: null, size: 3);
    settings.localLinkHours = 0;
    expect(codeLink(song, user, settings), isNull, reason: 'uploads are off');
    settings.localLinkHours = -1;
    expect(codeLink(song, user, settings), upload);
    expect(SongCode.decode(songCode(song, codeLink(song, user, settings)))!.link, upload);
    // A link found online is the better one.
    user.noteOwnLink(song.id, 'https://music.youtube.com/watch?v=abc');
    expect(codeLink(song, user, settings), 'https://music.youtube.com/watch?v=abc');
    await user.flush();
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

  testWidgets('a slow link does not replace what you picked meanwhile', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final player = _Player(), source = _Source()..slow = true;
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
    final mine = Track(id: 'mine', title: 'Mine', artist: 'x', origin: TrackOrigin.saavn);
    await tester.runAsync(() async {
      final opening = openMusicLink(context, const SongCode(title: 'Paper Lanterns', artist: 'The Night Ferries').encode());
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(source.asked, isNotEmpty);
      player.playQueue([mine]).ignore();
      source.slow = false;
      await opening;
    });
    expect(player.queued, [mine]);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing, reason: '“Opening link…” is taken down');
  });

  testWidgets('a slow short link does not replace what you picked meanwhile', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    addTearDown(() => ArionServer.client = httpClient);
    final song = const SongCode(title: 'Paper Lanterns', artist: 'The Night Ferries').encode().replaceFirst(ArionServer.github, ArionServer.felikode);
    final list = PlaylistCode.encode('Mix', [Track(id: 'yt:abc', title: 'Two', artist: 'x', origin: TrackOrigin.youtube)]).replaceFirst(ArionServer.github, ArionServer.felikode);
    final mine = Track(id: 'mine', title: 'Mine', artist: 'x', origin: TrackOrigin.saavn);
    // The way of a pasted or incoming link, and Search's for a playlist.
    for (final open in [openMusicLink, openPlaylistCode]) {
      for (final (long, picks) in [(song, true), (list, true), (null, true), (song, false), (list, false)]) {
        final player = _Player(), source = _Source();
        late BuildContext context;
        await tester.pumpWidget(MultiProvider(
          key: UniqueKey(),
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
        await tester.runAsync(() async {
          final answer = Completer<http.Response>();
          ArionServer.client = MockClient((_) => answer.future);
          final opening = open(context, 'https://arion.feliko.de/track/abc123');
          await Future<void>.delayed(const Duration(milliseconds: 20));
          if (picks) player.playQueue([mine]).ignore();
          answer.complete(long == null ? http.Response('', 404) : http.Response(long, 200));
          // An asked question waits for its answer.
          await Future.any([opening, if (long == list) Future<void>.delayed(const Duration(milliseconds: 300))]);
        });
        await tester.pump();
        final reason = '$long, picks: $picks';
        if (picks) {
          expect(player.queued, [mine], reason: reason);
          expect(find.byType(AlertDialog), findsNothing, reason: reason);
          expect(find.byType(SnackBar), findsNothing, reason: reason);
        } else {
          expect(find.byType(AlertDialog), long == list ? findsOneWidget : findsNothing, reason: reason);
          if (long == song) expect(player.queued?.single.title, 'Paper Lanterns', reason: reason);
        }
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 10));
        await tester.pumpWidget(const SizedBox());
      }
    }
  });
}
