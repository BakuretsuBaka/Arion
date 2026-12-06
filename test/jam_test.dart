import 'package:arion/core/track.dart';
import 'package:arion/services/jam.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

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

class FakePlayer extends ChangeNotifier implements JamPlayer {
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
  Future<void> playQueue(List<Track> tracks) async {
    _q
      ..clear()
      ..addAll(tracks);
    index = 0;
    playing = true;
    notifyListeners();
  }

  @override
  void addToQueue(Track t) {
    _q.add(t);
    notifyListeners();
  }

  @override
  void removeAt(int i) {
    _q.removeAt(i);
    notifyListeners();
  }

  @override
  Future<void> next() async {
    if (index < _q.length - 1) index++;
    notifyListeners();
  }
}

Future<void> until(bool Function() ok) async {
  for (var i = 0; i < 100 && !ok(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  expect(ok(), isTrue);
}

void main() {
  test('codes round-trip and forgive typing slips', () {
    final code = encodeJamCode([192, 168, 43, 1], 51234, 0xBEEF);
    expect(RegExp(r'^[0-9A-Z]{4}-[0-9A-Z]{4}-[0-9A-Z]{4}-[0-9A-Z]$').hasMatch(code), isTrue);
    final a = decodeJamCode(code)!;
    expect((a.host, a.port, a.token), ('192.168.43.1', 51234, 0xBEEF));
    expect(decodeJamCode(code.toLowerCase().replaceAll('-', ' '))?.port, 51234);
    expect(decodeJamCode('nope'), isNull);
    expect(decodeJamCode('UUUU-UUUU-UUUU-U'), isNull); // U isn't in the alphabet
    expect(decodeJamCode('ZZZZ-ZZZZ-ZZZZ-Z'), isNull); // more than 64 bits
  });

  test('guests only see titles and covers', () {
    final j = JamTrack.of(song('One')).toJson();
    expect(j.keys.toSet(), {'id', 'title', 'artist', 'art', 'ms'}.intersection({...j.keys}));
    expect(j.containsKey('uri'), isFalse);
    expect(JamTrack.fromJson({'id': 'a', 'title': 'b', 'art': 'file:///etc/passwd'})!.artUrl, isNull);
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
    host.setAllowSkip(false);
    await until(() => !guest.hostAllowsSkip);
    guest.addSong(found.first);
    await until(() => guest.upNext.isNotEmpty);
    guest.skip();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(player.index, 0);
    host.setAllowSkip(true);
    await until(() => guest.hostAllowsSkip);
    guest.skip();
    await until(() => player.index == 1);

    // The host can remove a guest; ending the Jam tells everyone.
    host.kick(host.guests.first.$1);
    await until(() => guest.role == JamRole.off);
    expect(guest.notice, isNotNull);
    expect(host.guests, isEmpty);
  });
}
