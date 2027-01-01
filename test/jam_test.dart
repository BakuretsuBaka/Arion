import 'package:arion/services/profile_picture.dart';
import 'package:image/image.dart' as img;
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:arion/core/remix.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/jam.dart';
import 'package:arion/services/player.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/sources/source.dart';
import 'package:arion/ui/jam_page.dart';
import 'package:arion/ui/jam_qr.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:zxing2/qrcode.dart' hide BarcodeFormat;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';


Track song(String title, {String artist = 'A'}) =>
    Track(id: 'x:$title', title: title, artist: artist, album: 'Al', origin: TrackOrigin.saavn, uri: 'http://x/$title', artUrl: 'http://x/$title.jpg');

class FakeSource extends OnlineSource {
  FakeSource(this.tracks);
  final List<Track> tracks;
  @override
  String get id => 'youtube';
  @override
  String get name => 'Fake';
  @override
  String get description => '';
  @override
  IconData get icon => Icons.circle;
  @override
  Future<List<OnlineResult>> search(String query) async => [
        for (final t in tracks.where((t) => t.title.contains(query)))
          OnlineResult(title: t.title, subtitle: t.artist, kind: ResultKind.track, track: t)
      ];
}

/// Finds the same songs whatever it is asked.
class AnySource extends FakeSource {
  AnySource(super.tracks);
  @override
  Future<List<OnlineResult>> search(String query) async => [
        for (final t in tracks) OnlineResult(title: t.title, subtitle: t.artist, kind: ResultKind.track, track: t)
      ];
}

class NamedSource extends AnySource {
  NamedSource(this.id, super.tracks);
  @override
  final String id;
  int calls = 0;
  @override
  Future<List<OnlineResult>> search(String query) {
    calls++;
    return super.search(query);
  }
}

/// Waits to answer until [gate] is completed, as a slow source does.
class GateSource extends AnySource {
  GateSource(super.tracks, this.gate);
  final Completer<void> gate;
  @override
  Future<List<OnlineResult>> search(String query) async {
    await gate.future;
    return super.search(query);
  }
}

/// Finds a song only when the search names it.
class ContainsSource extends FakeSource {
  ContainsSource(super.tracks);
  @override
  Future<List<OnlineResult>> search(String query) async => [
        for (final t in tracks.where((t) => query.contains(t.title)))
          OnlineResult(title: t.title, subtitle: t.artist, kind: ResultKind.track, track: t)
      ];
}

class FakePlayer extends ChangeNotifier implements JamPlayer {
  @override
  String? liveTitle;
  final List<Track> _q = [];
  @override
  int index = -1;
  @override
  bool playing = false;
  @override
  Track? get current => index >= 0 && index < _q.length ? _q[index] : null;
  @override
  int get queueLength => _q.length;
  @override
  List<Track> get queue => List.unmodifiable(_q);
  @override
  List<Track> get upNext => index < 0 ? const [] : _q.sublist(index + 1);
  @override
  Future<void> playQueue(List<Track> tracks, {bool alone = false}) async {
    _q
      ..clear()
      ..addAll(tracks);
    index = 0;
    playing = true;
    notifyListeners();
  }

  @override
  void addToQueue(Track t, {bool next = false}) {
    if (next && index >= 0) {
      _q.insert(index + 1, t);
    } else {
      _q.add(t);
    }
    notifyListeners();
  }

  @override
  void removeAt(int i) {
    _q.removeAt(i);
    notifyListeners();
  }

  @override
  void move(int from, int to) {
    _q.insert(to, _q.removeAt(from));
    notifyListeners();
  }

  @override
  Future<void> next({bool picked = true}) async {
    if (index < _q.length - 1) index++;
    notifyListeners();
  }

  @override
  Future<void> previous() async {
    if (index > 0) index--;
    notifyListeners();
  }

  @override
  Duration position = Duration.zero;
  @override
  double clockRate = 1;
  @override
  Future<void> followJam(double? rate) async {}
  @override
  bool takeSleep() => false;
  @override
  Future<void> seek(Duration to) async => position = to;
  @override
  Future<void> pause() async {
    playing = false;
    notifyListeners();
  }

  @override
  Future<void> play() async {
    playing = true;
    notifyListeners();
  }
}

Future<void> until(bool Function() ok) async {
  for (var i = 0; i < 100 && !ok(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  expect(ok(), isTrue);
}

class _IdlePlayer extends ChangeNotifier implements PlayerService {
  @override
  bool isOn(Object? context) => false;
  @override
  Track? get current => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _JamForm extends JamService {
  _JamForm() : super(FakePlayer(), const []);

  (String, String)? joinedWith;

  @override
  String? get code => address == null ? null : encodeJamCode(address!.ip, 51234, 0xBEEF);

  @override
  Future<String?> join(String codeText, String name, {bool listen = false}) async {
    joinedWith = (codeText, name);
    return null;
  }
}

CameraImageData _frameShowing(String text) {
  final matrix = Encoder.encode(text, ErrorCorrectionLevel.l).matrix!;
  const scale = 8, width = 480, height = 360;
  final bytes = Uint8List(width * height)..fillRange(0, width * height, 230);
  final left = (width - matrix.width * scale) ~/ 2, top = (height - matrix.height * scale) ~/ 2;
  for (var y = 0; y < matrix.height * scale; y++) {
    for (var x = 0; x < matrix.width * scale; x++) {
      if (matrix.get(x ~/ scale, y ~/ scale) == 1) bytes[(top + y) * width + left + x] = 20;
    }
  }
  return CameraImageData(
    format: const CameraImageFormat(ImageFormatGroup.yuv420, raw: 35),
    width: width,
    height: height,
    planes: [CameraImagePlane(bytes: bytes, bytesPerRow: width)],
  );
}

class _AndroidCamera extends CameraPlatform {
  final frames = StreamController<CameraImageData>();
  bool released = false;

  @override
  Future<List<CameraDescription>> availableCameras() async =>
      const [CameraDescription(name: '0', lensDirection: CameraLensDirection.back, sensorOrientation: 90)];
  @override
  Future<int> createCameraWithSettings(CameraDescription description, MediaSettings settings) async => 1;
  @override
  Future<void> initializeCamera(int cameraId, {ImageFormatGroup imageFormatGroup = ImageFormatGroup.unknown}) async {}
  @override
  Stream<CameraInitializedEvent> onCameraInitialized(int cameraId) =>
      Stream.value(const CameraInitializedEvent(1, 480, 360, ExposureMode.auto, false, FocusMode.auto, false));
  @override
  Stream<DeviceOrientationChangedEvent> onDeviceOrientationChanged() => StreamController<DeviceOrientationChangedEvent>().stream;
  @override
  Stream<CameraErrorEvent> onCameraError(int cameraId) => StreamController<CameraErrorEvent>().stream;
  @override
  Stream<CameraClosingEvent> onCameraClosing(int cameraId) => StreamController<CameraClosingEvent>().stream;
  @override
  bool supportsImageStreaming() => true;
  @override
  Stream<CameraImageData> onStreamedFrameAvailable(int cameraId, {CameraImageStreamOptions? options}) => frames.stream;
  @override
  Widget buildPreview(int cameraId) => const SizedBox();
  @override
  Future<void> dispose(int cameraId) async => released = true;
}

class _JamCamera extends MobileScannerPlatform {
  final captures = StreamController<BarcodeCapture?>.broadcast();
  bool released = false;

  @override
  Stream<BarcodeCapture?> get barcodesStream => captures.stream;
  @override
  Stream<TorchState> get torchStateStream => const Stream.empty();
  @override
  Stream<double> get zoomScaleStateStream => const Stream.empty();
  @override
  Widget buildCameraView() => const SizedBox.expand();
  @override
  Future<MobileScannerViewAttributes> start(StartOptions startOptions) async =>
      const MobileScannerViewAttributes(
        cameraDirection: CameraFacing.back,
        currentTorchMode: TorchState.unavailable,
        size: Size(640, 480),
      );
  @override
  Future<void> updateScanWindow(Rect? window) async {}
  @override
  Future<void> stop() async => released = true;
  @override
  Future<void> dispose() async => released = true;
}

Future<void> _showJam(WidgetTester tester, JamService jam, {String name = ''}) async {
  final player = _IdlePlayer();
  addTearDown(player.dispose);
  SharedPreferences.setMockInitialValues({'shareName': name});
  final settings = SettingsService(await SharedPreferences.getInstance());
  await tester.pumpWidget(MultiProvider(
    providers: [
      ChangeNotifierProvider<PlayerService>.value(value: player),
      ChangeNotifierProvider<JamService>.value(value: jam),
      ChangeNotifierProvider<SettingsService>.value(value: settings),
    ],
    child: const MaterialApp(home: JamPage()),
  ));
}

void main() {
  testWidgets('joining a Jam starts with your name from Settings', (tester) async {
    final jam = _JamForm();
    addTearDown(jam.dispose);
    await _showJam(tester, jam, name: 'A name that is much longer than a Jam takes');
    final field = tester.widget<TextField>(find.byType(TextField).at(1));
    expect(field.controller!.text, 'A name that is much long');
  });

  testWidgets('the host QR follows the same code when switching networks', (tester) async {
    final jam = _JamForm()
      ..role = JamRole.host
      ..addresses = [
        const LocalAddress('Wi-Fi', [192, 168, 1, 10]),
        const LocalAddress('Hotspot', [192, 168, 43, 1]),
      ];
    jam.address = jam.addresses.first;
    addTearDown(jam.dispose);
    await _showJam(tester, jam);

    expect(tester.widget<JamQrCode>(find.byType(JamQrCode)).code, jam.code);
    expect(find.text('Copy'), findsOneWidget);
    expect(find.text('Share'), findsOneWidget);
    final original = jam.code;
    await tester.tap(find.text('Hotspot · 192.168.43.1'));
    await tester.pumpAndSettle();
    expect(jam.code, isNot(original));
    expect(tester.widget<JamQrCode>(find.byType(JamQrCode)).code, jam.code);
    expect(find.text(jam.code!), findsOneWidget);
  });

  testWidgets('scanning a Jam QR fills the code and still requires Join', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final platform = MobileScannerPlatform.instance;
    final camera = _JamCamera();
    MobileScannerPlatform.instance = camera;
    final jam = _JamForm();
    addTearDown(() async {
      debugDefaultTargetPlatformOverride = null;
      MobileScannerPlatform.instance = platform;
      await camera.captures.close();
      jam.dispose();
    });
    await _showJam(tester, jam);
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'typed');
    await tester.enterText(fields.at(1), 'Sam');
    await tester.ensureVisible(find.text('Scan QR code'));
    await tester.pump();
    await tester.tap(find.text('Scan QR code'));
    await tester.pumpAndSettle();
    expect(MobileScannerController.platformSessionOwner?.value.isRunning, isTrue);

    final code = encodeJamCode([192, 168, 43, 1], 51234, 0xBEEF);
    camera.captures.add(BarcodeCapture(barcodes: [
      const Barcode(format: BarcodeFormat.qrCode, rawValue: 'https://example.org'),
      Barcode(format: BarcodeFormat.code128, rawValue: code),
    ]));
    await tester.pumpAndSettle();
    expect(find.byType(MobileScanner), findsOneWidget);

    camera.captures.add(BarcodeCapture(
      barcodes: [Barcode(format: BarcodeFormat.qrCode, rawValue: code)],
    ));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.byType(MobileScanner, skipOffstage: false), findsNothing);
    await tester.pump();
    expect(camera.released, isTrue);
    expect(tester.widget<TextField>(fields.at(0)).controller!.text, code);
    expect(tester.widget<TextField>(fields.at(1)).controller!.text, 'Sam');
    expect(jam.joinedWith, isNull);

    await tester.ensureVisible(find.text('Join'));
    await tester.pump();
    await tester.tap(find.text('Join'));
    await tester.pumpAndSettle();
    expect(jam.joinedWith, (code, 'Sam'));
  });

  testWidgets('on Android, a code in the camera’s picture fills the form', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final platform = CameraPlatform.instance;
    final camera = _AndroidCamera();
    CameraPlatform.instance = camera;
    final jam = _JamForm();
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      CameraPlatform.instance = platform;
      jam.dispose();
    });
    await _showJam(tester, jam);
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(1), 'Sam');
    await tester.ensureVisible(find.text('Scan QR code'));
    await tester.pump();
    await tester.tap(find.text('Scan QR code'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(camera.frames.hasListener, isTrue);

    final code = encodeJamCode([192, 168, 43, 1], 51234, 0xBEEF);
    camera.frames.add(_frameShowing(code));
    // It is read on another isolate, which needs real time.
    for (var i = 0; i < 50 && find.text('Point your camera at the host’s Jam QR code.').evaluate().isNotEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump(const Duration(milliseconds: 400));
    }
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(fields.at(0)).controller!.text, code);
    expect(camera.released, isTrue);
    expect(jam.joinedWith, isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  test('codes round-trip and forgive typing slips', () {
    final code = encodeJamCode([192, 168, 43, 1], 51234, 0xBEEF);
    expect(RegExp(r'^[0-9A-Z]{4}-[0-9A-Z]{4}-[0-9A-Z]{4}-[0-9A-Z]$').hasMatch(code), isTrue);
    final a = decodeJamCode(code)!;
    expect((a.host, a.port, a.token), ('192.168.43.1', 51234, 0xBEEF));
    expect(decodeJamCode(code.toLowerCase().replaceAll('-', ' '))?.port, 51234);
    expect(decodeJamCode('nope'), isNull);
    expect(decodeJamCode('UUUU-UUUU-UUUU-U'), isNull); // U isn't in the alphabet
    expect(decodeJamCode('ZZZZ-ZZZZ-ZZZZ-Z'), isNull); // more than 64 bits
    // In the message it is shared with.
    expect(jamCodeIn('Join my Arion Jam with this code: $code'), code);
    expect(jamCodeIn('„${code.toLowerCase()}“.'), code);
    expect(decodeJamCode('Join my Arion Jam with this code: $code')?.port, 51234);
    for (final other in ['some words', 'x$code', '$code-1', 'https://a.invalid/$code-and-more', 'UUUU-UUUU-UUUU-U']) {
      expect(jamCodeIn(other), isNull, reason: other);
    }
  });

  test('guests only see titles and covers', () {
    final j = JamTrack.of(song('One')).toJson();
    expect(j.keys.toSet(), {'id', 'title', 'artist', 'art', 'ms'}.intersection({...j.keys}));
    expect(j.containsKey('uri'), isFalse);
    expect(JamTrack.fromJson({'id': 'a', 'title': 'b', 'art': 'file:///etc/passwd'})!.artUrl, isNull);
  });

  test('Jam uses enabled sources, including other catalogs, and prefers exact IDs', () async {
    final player = FakePlayer();
    final disabled = NamedSource('youtube', [song('Wrong')]);
    final wanted = Track(id: 'bandcamp:17', title: 'Song', artist: 'Band', origin: TrackOrigin.bandcamp, uri: 'bandcamp:https://example.invalid');
    final bandcamp = NamedSource('bandcamp', [wanted]);
    final host = JamService(player, [disabled, bandcamp],
        findAddresses: () async => [const LocalAddress('lo', [127, 0, 0, 1])])
      ..sourceOn = (id) => id == 'bandcamp';
    final guest = JamService(FakePlayer(), const []);
    addTearDown(() async {
      await guest.stop();
      await host.stop();
    });
    expect(await host.startHosting(), isNull);
    expect(await guest.join(host.code!, 'Sam'), isNull);
    expect((await guest.searchSongs('Song')).single.id, wanted.id);
    expect(await guest.addFromAnywhere(wanted), isTrue);
    await until(() => player.current?.id == wanted.id);
    expect(disabled.calls, 0);
    expect(bandcamp.calls, greaterThan(0));
  });

  test('host and guest over a real socket', () async {
    final player = FakePlayer();
    final host = JamService(player, [FakeSource([song('Alpha'), song('Beta')])],
        findAddresses: () async => [const LocalAddress('lo', [127, 0, 0, 1])]);
    final guest = JamService(FakePlayer(), const []);
    final late = JamService(FakePlayer(), const []);
    addTearDown(() async {
      await guest.stop();
      await late.stop();
      await host.stop();
    });

    expect(await host.startHosting(), isNull);
    final code = host.code!;

    // A wrong secret is refused.
    final bad = decodeJamCode(code)!;
    expect(await late.join(encodeJamCode([127, 0, 0, 1], bad.port, (bad.token + 1) & 0xFFFF), 'x'), isNotNull);
    expect(await late.join('AAAA-AAAA-AAAA-A', 'x'), isNotNull);

    expect(await guest.join(code, '  Sam  '), isNull);
    expect(guest.role, JamRole.guest);
    await until(() => host.guestNames.contains('Sam'));

    final found = await guest.searchSongs('Alpha');
    expect(found.map((t) => t.title), ['Alpha']);

    // Nothing playing: adding starts the song on the host.
    guest.addSong(found.first);
    await until(() => player.current?.title == 'Alpha');
    await until(() => guest.nowPlaying?.title == 'Alpha');

    // A song the host's search never returned can't be added.
    guest.addSong(const JamTrack(id: 'x:Secret', title: 'Secret', artist: ''));
    guest.addSong((await guest.searchSongs('Beta')).first);
    await until(() => guest.upNext.map((t) => t.title).toList().contains('Beta'));
    expect(player.queue.map((t) => t.title), ['Alpha', 'Beta']);

    // Guests can remove their own songs, and skip when allowed.
    guest.removeSong(guest.upNext.first);
    await until(() => player.queue.length == 1);
    host.setAllowControl(false);
    await until(() => !guest.hostAllowsControl);
    guest.addSong(found.first);
    await until(() => guest.upNext.isNotEmpty);
    guest.skip();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(player.index, 0);
    host.setAllowControl(true);
    await until(() => guest.hostAllowsControl);
    guest.skip();
    await until(() => player.index == 1);

    // The host can remove a guest; ending the Jam tells everyone.
    host.kick(host.guests.first.$1);
    await until(() => guest.role == JamRole.off);
    expect(guest.notice, isNotNull);
    expect(host.guests, isEmpty);
  });

  test('the connection to a Jam you left can’t end the one you are in now', () async {
    // A host that is slow to notice you left.
    final slow = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    late WebSocket old;
    slow.listen((request) async {
      old = await WebSocketTransformer.upgrade(request);
      old.add(jsonEncode({'t': 'state', 'playing': false}));
    });
    final host = JamService(FakePlayer(), const [],
        findAddresses: () async => [const LocalAddress('lo', [127, 0, 0, 1])]);
    final guest = JamService(FakePlayer(), const []);
    addTearDown(() async {
      await guest.stop();
      await host.stop();
      await slow.close(force: true);
    });
    expect(await host.startHosting(), isNull);
    expect(await guest.join(encodeJamCode([127, 0, 0, 1], slow.port, 1), 'Sam'), isNull);
    await guest.stop();
    expect(await guest.join(host.code!, 'Sam'), isNull);

    old.add(jsonEncode({'t': 'closed'}));
    await old.close();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(guest.role, JamRole.guest);
    expect(guest.notice, isNull);
    expect(host.guestNames, ['Sam']);
  });

  test('a guest can put any song into the Jam, to play last or next, and the host finds it itself', () async {
    final player = FakePlayer();
    final host = JamService(player, [AnySource([song('Alpha', artist: 'Band'), song('Gamma', artist: 'Other')])],
        findAddresses: () async => [const LocalAddress('lo', [127, 0, 0, 1])]);
    final guest = JamService(FakePlayer(), const []);
    final notices = <String>[];
    guest.onNotice = notices.add;
    addTearDown(() async {
      await guest.stop();
      await host.stop();
    });
    expect(await host.startHosting(), isNull);
    expect(await guest.join(host.code!, 'Sam'), isNull);

    Track other(String title, String artist) => Track(id: 'else:$title', title: title, artist: artist, origin: TrackOrigin.youtube, uri: 'https://a.invalid/$title');
    expect(await guest.addFromAnywhere(other('Alpha', 'Band')), isTrue);
    await until(() => player.current?.title == 'Alpha');
    expect(await guest.addFromAnywhere(other('Gamma', 'Other')), isTrue);
    expect(player.queue.map((t) => t.title), ['Alpha', 'Gamma']);
    // Play next goes right after the song playing, not to the end.
    expect(await guest.addFromAnywhere(other('Alpha', 'Band'), next: true), isTrue);
    expect(player.queue.map((t) => t.title), ['Alpha', 'Alpha', 'Gamma']);
    // A song the host can't find isn't added; the guest is told.
    await guest.addAllFromAnywhere([other('Nothing like it', 'Nobody')]);
    expect(player.queue.length, 3);
    expect(notices, hasLength(1));
  });

  test('a song with an id the host knows is added as exactly that song, not searched for', () async {
    final player = FakePlayer();
    final host = JamService(player, [AnySource([song('Alpha', artist: 'Band')])],
        findAddresses: () async => [const LocalAddress('lo', [127, 0, 0, 1])]);
    final guest = JamService(FakePlayer(), const []);
    addTearDown(() async {
      await guest.stop();
      await host.stop();
    });
    expect(await host.startHosting(), isNull);
    expect(await guest.join(host.code!, 'Sam'), isNull);

    Track online(String id, String title, {String? page}) =>
        Track(id: id, title: title, artist: 'Nobody', origin: TrackOrigin.youtube, uri: 'https://a.invalid/x', pageUrl: page);
    // Nothing like this is found by searching, but its id is enough.
    expect(await guest.addFromAnywhere(online('yt:abcdefghijk', 'Unfindable')), isTrue);
    await until(() => player.current?.title == 'Unfindable');
    expect(player.current!.id, 'yt:abcdefghijk');
    expect(player.current!.uri, 'ytdlp:https://music.youtube.com/watch?v=abcdefghijk');
    expect(await guest.addFromAnywhere(online('musify:12345', 'Also unfindable')), isFalse);
    // An id that isn't the source's own format is never opened; it falls back to searching.
    expect(await guest.addFromAnywhere(online('yt:../../etc', 'Nothing like it')), isFalse);
    expect(await guest.addFromAnywhere(online('yt:abcdefghijk&x=1', 'Nothing like it')), isFalse);
    expect(player.queue.length, 1);
  });

  test('everyone in a Jam sees the pictures the others picked', () async {
    String picture(int red) => makeProfilePicture(img.encodePng(img.fill(img.Image(width: 300, height: 300), color: img.ColorRgb8(red, 0, 0))))!;
    var mine = picture(250);
    final host = JamService(FakePlayer(), const [], findAddresses: () async => [const LocalAddress('lo', [127, 0, 0, 1])])
      ..myName = (() => 'Kim')
      ..myPicture = () => picture(10);
    final sam = JamService(FakePlayer(), const [])..myPicture = () => mine;
    final other = JamService(FakePlayer(), const [])..myPicture = () => 'not a picture';
    addTearDown(() async {
      await sam.stop();
      await other.stop();
      await host.stop();
    });
    expect(await host.startHosting(), isNull);
    expect(await sam.join(host.code!, 'Sam'), isNull);
    expect(await other.join(host.code!, ''), isNull);
    for (final jam in [host, sam, other]) {
      await until(() => jam.people.length == 3 && jam.people[0].picture != null && jam.people[1].picture != null);
      expect(jam.people[0].picture, readProfilePicture(picture(10)));
      expect(jam.people[1].picture, readProfilePicture(mine));
      expect(jam.people[2].picture, isNull);
      // "Guest 2" is not a name of theirs, so its letter isn't shown.
      expect(jam.people.map((p) => p.named), [true, true, false]);
    }
    mine = '';
    sam.introduce();
    await until(() => host.people[1].picture == null && other.people[1].picture == null);
  });

  test('a picture is made small, and loses where it was taken', () {
    final photo = img.Image(width: 1000, height: 1000);
    for (final p in photo) {
      p.setRgb((p.x * 7919 + p.y * 104729) % 256, (p.x * p.y) % 256, (p.x ^ p.y) % 256);
    }
    photo.exif.imageIfd['Make'] = 'SecretCam';
    final jpg = img.encodeJpg(photo);
    expect(latin1.decode(jpg), contains('SecretCam'));
    final text = makeProfilePicture(jpg)!;
    expect(text.length, lessThanOrEqualTo(profilePictureLength));
    final read = readProfilePicture(text)!;
    expect(latin1.decode(read), isNot(contains('SecretCam')));
    expect(img.decodeJpg(read)!.width, 128);
    // One of another size or kind isn't taken.
    expect(readProfilePicture(base64Encode(img.encodeJpg(img.Image(width: 4000, height: 10)))), isNull);
    expect(readProfilePicture(base64Encode(img.encodePng(img.Image(width: 9, height: 9)))), isNull);
  });

  test('a song of any source goes into the Jam as it is, though no search finds it', () async {
    final player = FakePlayer();
    final host = JamService(player, [for (final id in ['khinsider', 'zophar', 'archive', 'bandcamp', 'soundcloud', 'saavn']) NamedSource(id, const [])],
        findAddresses: () async => [const LocalAddress('lo', [127, 0, 0, 1])])
      ..myName = () => 'Kim';
    final guest = JamService(FakePlayer(), const []);
    addTearDown(() async {
      await guest.stop();
      await host.stop();
    });
    expect(await host.startHosting(), isNull);
    expect(await guest.join(host.code!, 'Sam'), isNull);
    expect(guest.people.map((p) => p.name), ['Kim', 'Sam']);
    expect(guest.inviteCode, host.code);

    const page = 'https://downloads.khinsider.com/game-soundtracks/album/some-kart-racing-game-original-soundtrack-2014/1-01.%2520Main%2520Theme%2520of%2520the%2520Game.mp3';
    final songs = [
      Track(id: 'khinsider:$page', title: 'Main Theme', origin: TrackOrigin.khinsider, uri: 'khinsider:$page', pageUrl: page, artUrl: 'https://a.example/c.jpg'),
      Track(id: 'zophar:/soundfiles/snes/game/a.mp3', title: 'Z', origin: TrackOrigin.zophar, uri: 'https://fi.zophar.net/soundfiles/snes/game/a.mp3'),
      Track(id: 'archive:item/a.mp3', title: 'I', origin: TrackOrigin.archive, uri: 'https://archive.org/download/item/a.mp3'),
      Track(id: 'bandcamp:1', title: 'B', origin: TrackOrigin.bandcamp, uri: 'bandcamp:https://x.bandcamp.com/track/b'),
      Track(id: 'link:https://music.example.com/a.mp3', title: 'L', origin: TrackOrigin.link, uri: 'https://music.example.com/a.mp3'),
      Track(id: 'site:vimeo:1', title: 'V', origin: TrackOrigin.site, uri: 'ytdlp:https://vimeo.com/1'),
      Track(id: 'pod:1', title: 'Episode', origin: TrackOrigin.podcast, uri: 'https://cast.example.com/1.mp3'),
      Track(id: 'radio:1', title: 'Station', origin: TrackOrigin.radio, uri: 'http://radio.example.com:8000/live'),
      Track(id: 'remix:abcdef', title: 'R', origin: TrackOrigin.remix, remix: Remix(Track(id: 'saavn:r', title: 'R', origin: TrackOrigin.saavn, uri: 'https://aac.example.com/r.mp4'), const RemixFx(speed: 1.2))),
    ];
    for (final t in songs) {
      expect(await guest.addFromAnywhere(t), isTrue, reason: t.id);
    }
    expect(player.queue.map((t) => (t.id, t.uri)), songs.map((t) => (t.id, t.uri)));
    expect(player.queue.last.remix!.fx.speed, 1.2);
    // The song that is on comes with where it plays from, for listening along.
    await until(() => guest.nowPlaying?.track?.uri == 'khinsider:$page');
    await until(() => guest.upNext.length == songs.length - 1);
    expect(guest.upNext.first.addedBy, 'Sam');
  });

  test('guests are told the song a station has on, as it changes', () async {
    final player = FakePlayer();
    final host = JamService(player, const [], findAddresses: () async => [const LocalAddress('lo', [127, 0, 0, 1])]);
    final guest = JamService(FakePlayer(), const []);
    addTearDown(() async {
      await guest.stop();
      await host.stop();
    });
    final station = Track(id: 'radio:1', title: 'Waves FM', origin: TrackOrigin.radio, uri: 'https://radio.example.com/live');
    await player.playQueue([station, Track(id: 'saavn:a', title: 'A', origin: TrackOrigin.saavn, uri: 'https://aac.example.com/a.mp4')]);
    player.liveTitle = 'Band - Tide';
    expect(await host.startHosting(), isNull);
    expect(await guest.join(host.code!, 'Sam'), isNull);
    await until(() => guest.onAir == 'Band - Tide');
    player
      ..liveTitle = 'Band - Shore'
      ..notifyListeners();
    await until(() => guest.onAir == 'Band - Shore');
    // A song has none, even while the station's is still known.
    await player.next();
    await until(() => guest.nowPlaying?.id == 'saavn:a');
    expect(guest.onAir, isNull);
  });

  test('a guest can’t send the host to an address on its own network, or to a source that is off', () async {
    final player = FakePlayer();
    final host = JamService(player, [NamedSource('khinsider', const [])], findAddresses: () async => [const LocalAddress('lo', [127, 0, 0, 1])])
      ..sourceOn = (id) => id != 'khinsider';
    final guest = JamService(FakePlayer(), const []);
    addTearDown(() async {
      await guest.stop();
      await host.stop();
    });
    expect(await host.startHosting(), isNull);
    expect(await guest.join(host.code!, 'Sam'), isNull);
    for (final uri in ['http://192.168.1.1/a.mp3', 'http://router/a.mp3', 'http://127.0.0.1/a.mp3', 'http://0x7f.1/a.mp3', 'http://[::1]/a.mp3', 'http://010.0.0.1/a.mp3', 'http://2130706433/a.mp3']) {
      expect(await guest.addFromAnywhere(Track(id: 'link:$uri', title: 'T', origin: TrackOrigin.link, uri: uri)), isFalse, reason: uri);
    }
    const page = 'https://downloads.khinsider.com/game-soundtracks/album/a/b.mp3';
    expect(await guest.addFromAnywhere(Track(id: 'khinsider:$page', title: 'T', origin: TrackOrigin.khinsider, uri: 'khinsider:$page', pageUrl: page)), isFalse);
    // A paid feed's address holds its listener's key: it isn't handed on.
    expect(await guest.addFromAnywhere(Track(id: 'pod:2', title: 'T', origin: TrackOrigin.podcast, uri: 'https://cast.example.com/1.mp3?token=abc')), isFalse);
    expect(player.queue, isEmpty);
  });

  test('a guest pauses, seeks and goes back, only while the host allows it', () async {
    final player = FakePlayer();
    final host = JamService(player, const [], findAddresses: () async => [const LocalAddress('lo', [127, 0, 0, 1])]);
    final guest = JamService(FakePlayer(), const []);
    addTearDown(() async {
      await guest.stop();
      await host.stop();
    });
    await player.playQueue([song('One'), song('Two')]);
    expect(await host.startHosting(), isNull);
    expect(await guest.join(host.code!, 'Sam'), isNull);
    expect(guest.canControl, isTrue);
    guest.toggle();
    expect(guest.playing, isFalse);
    await until(() => !player.playing);
    guest.toggle();
    await until(() => player.playing);
    guest.seek(const Duration(seconds: 42));
    expect(guest.position.inSeconds, 42);
    await until(() => player.position.inSeconds == 42);
    guest.skip();
    await until(() => guest.nowPlaying?.title == 'Two');
    guest.previous();
    await until(() => guest.nowPlaying?.title == 'One');

    host.setAllowControl(false);
    await until(() => !guest.canControl);
    guest.toggle();
    guest.seek(Duration.zero);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect((player.playing, player.position.inSeconds), (true, 42));
  });

  test('guests can play a song now, move and remove songs only when the host allows it', () async {
    final player = FakePlayer();
    final host = JamService(player, [AnySource([song('Alpha', artist: 'Band')])],
        findAddresses: () async => [const LocalAddress('lo', [127, 0, 0, 1])]);
    final guest = JamService(FakePlayer(), const []);
    addTearDown(() async {
      await guest.stop();
      await host.stop();
    });
    expect(await host.startHosting(), isNull);
    await player.playQueue([song('One'), song('Two'), song('Three')]);
    expect(await guest.join(host.code!, 'Sam'), isNull);
    await until(() => guest.upNext.length == 2);

    Track other(String title) => Track(id: 'else:$title', title: title, artist: 'Band', origin: TrackOrigin.youtube, uri: 'https://a.invalid/$title');
    // Allowed (the default): a tapped song plays now and the rest stays behind it.
    expect(guest.hostAllowsControl, isTrue);
    await guest.playFromAnywhere(other('Alpha'));
    await until(() => player.current?.title == 'Alpha');
    expect(player.upNext.map((t) => t.title), ['Two', 'Three']);

    await until(() => guest.upNext.length == 2);
    guest.moveSong(guest.upNext[1], 0);
    await until(() => player.upNext.first.title == 'Three');
    await until(() => guest.upNext.first.title == 'Three');
    guest.removeSong(guest.upNext.first);
    await until(() => player.upNext.length == 1);
    await until(() => guest.upNext.length == 1);
    guest.playNow(guest.upNext.first);
    await until(() => player.current?.title == 'Two');

    // Not allowed: the song only goes to the end, with a notice, and nothing else moves.
    final notices = <String>[];
    guest.onNotice = notices.add;
    host.setAllowControl(false);
    await until(() => !guest.hostAllowsControl);
    await player.playQueue([song('One'), song('Two'), song('Three')]);
    await until(() => guest.upNext.length == 2);
    await guest.playFromAnywhere(other('Alpha'));
    await until(() => player.queue.length == 4);
    expect(player.current?.title, 'One');
    expect(player.queue.last.title, 'Alpha');
    expect(notices, hasLength(1));
    guest.moveSong(guest.upNext[1], 0);
    guest.removeSong(guest.upNext.first);
    guest.playNow(guest.upNext.last);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(player.queue.map((t) => t.title), ['One', 'Two', 'Three', 'Alpha']);
  });

  test('a guest who listens on their own device plays the host’s song at the host’s place, and stops when leaving', () async {
    final hostPlayer = FakePlayer();
    final host = JamService(hostPlayer, const [], findAddresses: () async => [const LocalAddress('lo', [127, 0, 0, 1])]);
    final own = FakePlayer();
    final guest = JamService(own, [AnySource([song('One', artist: 'Band'), song('Two', artist: 'Band')])]);
    addTearDown(() async {
      await guest.stop();
      await host.stop();
    });
    expect(await host.startHosting(), isNull);
    await hostPlayer.playQueue([song('One', artist: 'Band'), song('Two', artist: 'Band')]);
    hostPlayer.playing = true;
    hostPlayer.position = const Duration(seconds: 4);
    expect(await guest.join(host.code!, 'Sam', listen: true), isNull);
    expect(guest.listenHere, isTrue);
    await until(() => own.current?.title == 'One' && own.position.inSeconds >= 4);
    expect(own.playing, isTrue);

    // The host skips; this device follows.
    hostPlayer.position = Duration.zero;
    await hostPlayer.next();
    await until(() => own.current?.title == 'Two');

    // Switched off, this device goes quiet and the host carries on.
    guest.setListenHere(false);
    await until(() => !own.playing);
    expect(guest.listenHere, isFalse);
    expect(hostPlayer.current?.title, 'Two');
  });

  test('moving a song in the host’s queue reaches the guests, though nothing else changed', () async {
    final player = FakePlayer();
    final host = JamService(player, const [], findAddresses: () async => [const LocalAddress('lo', [127, 0, 0, 1])]);
    final guest = JamService(FakePlayer(), const []);
    addTearDown(() async {
      await guest.stop();
      await host.stop();
    });
    expect(await host.startHosting(), isNull);
    await player.playQueue([song('One'), song('Two'), song('Three'), song('Four')]);
    expect(await guest.join(host.code!, 'Sam'), isNull);
    await until(() => guest.upNext.length == 3);
    // The first change after a guest joins is always sent; get that one out of the way.
    await player.pause();
    await player.play();
    await Future<void>.delayed(const Duration(milliseconds: 600));
    player.move(3, 1);
    await until(() => guest.upNext.first.title == 'Four');
    expect(guest.upNext.map((t) => t.title), ['Four', 'Two', 'Three']);
  });

  test('the same song added by two guests has two owners, and each can take back their own', () async {
    final player = FakePlayer();
    final host = JamService(player, [AnySource([song('Alpha', artist: 'Band')])],
        findAddresses: () async => [const LocalAddress('lo', [127, 0, 0, 1])]);
    final a = JamService(FakePlayer(), const []), b = JamService(FakePlayer(), const []);
    addTearDown(() async {
      await a.stop();
      await b.stop();
      await host.stop();
    });
    expect(await host.startHosting(), isNull);
    await player.playQueue([song('One')]);
    expect(await a.join(host.code!, 'A'), isNull);
    expect(await b.join(host.code!, 'B'), isNull);
    final alpha = Track(id: 'else:Alpha', title: 'Alpha', artist: 'Band', origin: TrackOrigin.youtube, uri: 'https://a.invalid/Alpha');
    await a.addFromAnywhere(alpha);
    await b.addFromAnywhere(alpha);
    await until(() => player.upNext.length == 2 && a.mine.isNotEmpty && b.mine.isNotEmpty);
    // Guests may not remove anyone else's, so this is about ownership alone.
    host.setAllowControl(false);
    await until(() => !a.hostAllowsControl && !b.hostAllowsControl);
    a.removeSong(a.upNext.first);
    await until(() => player.upNext.length == 1);
    await until(() => a.mine.isEmpty && b.upNext.length == 1);
    expect(b.mine, isNotEmpty);
    // A has none left to take back; B's stays.
    a.removeSong(b.upNext.first);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(player.upNext.length, 1);
    b.removeSong(b.upNext.first);
    await until(() => player.upNext.isEmpty);
  });

  test('the “can’t play here” notice goes when the host moves to a song that plays', () async {
    final hostPlayer = FakePlayer();
    final host = JamService(hostPlayer, const [], findAddresses: () async => [const LocalAddress('lo', [127, 0, 0, 1])]);
    final own = FakePlayer();
    final guest = JamService(own, [ContainsSource([song('Two', artist: 'Band')])]);
    addTearDown(() async {
      await guest.stop();
      await host.stop();
    });
    expect(await host.startHosting(), isNull);
    await hostPlayer.playQueue([song('One', artist: 'Band'), song('Two', artist: 'Band')]);
    expect(await guest.join(host.code!, 'Sam', listen: true), isNull);
    await until(() => guest.cantPlay?.title == 'One');
    await hostPlayer.next();
    await until(() => own.current?.title == 'Two');
    expect(guest.cantPlay, isNull);
  });

  test('turning on listening starts at where the host is now, not where it was at the last full update', () async {
    final hostPlayer = FakePlayer();
    final host = JamService(hostPlayer, const [], findAddresses: () async => [const LocalAddress('lo', [127, 0, 0, 1])]);
    final own = FakePlayer();
    final guest = JamService(own, [AnySource([song('One', artist: 'Band')])]);
    addTearDown(() async {
      await guest.stop();
      await host.stop();
    });
    expect(await host.startHosting(), isNull);
    await hostPlayer.playQueue([song('One', artist: 'Band')]);
    hostPlayer.position = const Duration(seconds: 10);
    expect(await guest.join(host.code!, 'Sam'), isNull);
    await until(() => guest.nowPlaying != null);
    // The host moves on; guests only hear of it through the regular place updates.
    hostPlayer.position = const Duration(seconds: 100);
    await Future<void>.delayed(const Duration(milliseconds: 3600));
    guest.setListenHere(true);
    await until(() => own.current != null && own.position > Duration.zero);
    // The very first place it starts at, not one corrected later.
    expect(own.position.inSeconds, greaterThanOrEqualTo(90));
  });

  for (final ending in ['kicked', 'the Jam ending']) {
    test('a song still being looked up when the guest is gone, or $ending, is not queued', () async {
      final player = FakePlayer();
      final gate = Completer<void>();
      final host = JamService(player, [GateSource([song('Alpha', artist: 'Band')], gate)],
          findAddresses: () async => [const LocalAddress('lo', [127, 0, 0, 1])]);
      final guest = JamService(FakePlayer(), const []);
      addTearDown(() async {
        if (!gate.isCompleted) gate.complete();
        await guest.stop();
        await host.stop();
      });
      expect(await host.startHosting(), isNull);
      await player.playQueue([song('One')]);
      expect(await guest.join(host.code!, 'Sam'), isNull);
      final alpha = Track(id: 'else:Alpha', title: 'Alpha', artist: 'Band', origin: TrackOrigin.youtube, uri: 'https://a.invalid/Alpha');
      final asked = guest.addFromAnywhere(alpha);
      // The host is now waiting on its source.
      await Future<void>.delayed(const Duration(milliseconds: 300));
      if (ending == 'kicked') {
        host.kick(host.guests.single.$1);
      } else {
        await host.stop();
      }
      gate.complete();
      await asked.timeout(const Duration(seconds: 5), onTimeout: () => false);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(player.upNext, isEmpty);
    });
  }
}
