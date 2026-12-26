import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/local_upload.dart';
import 'package:arion/services/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:arion/services/sharing.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _Source extends Fake implements OnlineSource {
  _Source(this.tracks);
  final List<Track> tracks;

  @override
  Future<List<OnlineResult>> search(String query) async =>
      [for (final t in tracks) OnlineResult(title: t.title, subtitle: t.artist, kind: ResultKind.track, track: t)];
}

void main() {
  late Directory folder;
  setUp(() async => folder = await Directory.systemTemp.createTemp('arion-upload'));
  tearDown(() => folder.delete(recursive: true));

  test('a file goes to litterbox for a while or catbox for good', () async {
    final file = File('${folder.path}/My Private Name.mp3')..writeAsBytesSync([1, 2, 3]);
    final sent = <(String, String)>[];
    final client = MockClient((request) async {
      sent.add((request.url.host, request.body));
      return http.Response('https://litter.catbox.moe/abc123.mp3\n', 200);
    });
    expect(await LocalUpload.upload(file, 12, client: client), 'https://litter.catbox.moe/abc123.mp3');
    await LocalUpload.upload(file, -1, client: client);
    expect([for (final s in sent) s.$1], ['litterbox.catbox.moe', 'catbox.moe']);
    expect(sent.first.$2, allOf(contains('12h'), contains('song.mp3'), isNot(contains('Private'))));
    expect(sent.last.$2, isNot(contains('name="time"')));
    // Anything but a link of theirs is a failure.
    final bad = MockClient((_) async => http.Response('No file', 200));
    await expectLater(LocalUpload.upload(file, 1, client: bad), throwsA(isA<HttpException>()));
  });

  test('a song found online isn’t one to upload', () async {
    final file = Track(id: '/m/a.mp3', title: 'Song', artist: 'Band', origin: TrackOrigin.local, uri: '/m/a.mp3', duration: const Duration(seconds: 100));
    Track online(String id, int seconds) =>
        Track(id: id, title: 'Song', artist: 'Band', origin: TrackOrigin.saavn, pageUrl: 'https://a.invalid/$id', duration: Duration(seconds: seconds));
    expect((await LocalUpload.findOnline(file, [_Source([online('long', 200), online('same', 101)])]))?.id, 'same');
    expect(await LocalUpload.findOnline(file, [_Source([online('long', 200)])]), isNull);
    expect(await LocalUpload.findOnline(file.copyWith(artist: 'Unknown artist'), [_Source([online('same', 100)])]), isNull);
  });

  test('the switch turns links on, never expiring unless you choose', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    expect(settings.localLinkHours, 0);
    settings.localLinks = true;
    expect(settings.localLinkHours, -1);
    settings.localLinkHours = 12;
    settings.localLinks = false;
    expect(settings.localLinkHours, 0);
    settings.localLinks = true;
    expect(settings.localLinkHours, 12);
    // A duration picked before there was a switch leaves it on.
    SharedPreferences.setMockInitialValues({'localLinkHours': 24});
    final earlier = SettingsService(await SharedPreferences.getInstance());
    expect((earlier.localLinks, earlier.localLinkHours), (true, 24));
  });

  test('a shared playlist carries an uploaded file as its link', () async {
    final user = await UserLibrary.load(directory: folder);
    final file = Track(id: '/m/a.mp3', title: 'Mine', artist: 'Me', origin: TrackOrigin.local, uri: '/m/a.mp3', path: '/m/a.mp3');
    expect(user.sharedCopy(file, uploads: true), isNull);
    user.noteUpload(file.id, 'https://files.catbox.moe/abc.mp3', expires: null, size: 3);
    expect(user.sharedCopy(file, uploads: false), isNull);
    final sent = user.sharedCopy(file, uploads: true)!;
    final received = PlaylistCode.decode(PlaylistCode.encode('Mix', [sent]))!.tracks.single;
    expect((received.title, received.uri), ('Mine', 'https://files.catbox.moe/abc.mp3'));
    await Future<void>.delayed(const Duration(milliseconds: 700));
  });

  test('a changed file does not hand out the old upload', () async {
    final user = await UserLibrary.load(directory: folder);
    final file = File('${folder.path}/mine.mp3')..writeAsStringSync('first');
    final id = 'local:${file.path}';
    user.noteUpload(id, 'https://files.catbox.moe/abc.mp3', expires: null, size: 5);
    expect(user.uploadLink(id), isNotNull);
    // The same size, written later.
    file.writeAsStringSync('other');
    file.setLastModifiedSync(DateTime.now().add(const Duration(minutes: 1)));
    expect(user.uploadLink(id), isNull);
    file.writeAsStringSync('a longer song');
    expect(user.uploadLink(id), isNull);
    // Arion's own tag edit is the same song: the link stays.
    user.noteUpload(id, 'https://files.catbox.moe/abc.mp3', expires: null, size: 13);
    final written = user.aboutToEdit(file.path);
    file.writeAsStringSync('a longer song with new tags');
    written();
    expect(user.uploadLink(id, size: file.lengthSync()), isNotNull);
    // A file that is gone keeps its link: that is still the song.
    file.deleteSync();
    expect(user.uploadLink(id), isNotNull);
    await user.flush();
  });

  test('an uploaded link is kept while it works', () async {
    final user = await UserLibrary.load(directory: folder);
    final now = DateTime(2026, 1, 1);
    user.noteUpload('a', 'temp', expires: now.add(const Duration(hours: 1)), size: 3);
    expect(user.uploadLink('a', size: 3, now: now), 'temp');
    expect(user.uploadLink('a', size: 3, lifetime: -1, now: now), isNull);
    expect(user.uploadLink('a', size: 4, now: now), isNull);
    expect(user.uploadLink('a', size: 3, now: now.add(const Duration(hours: 1))), isNull);
    user.noteUpload('a', 'kept', expires: null, size: 3);
    await Future<void>.delayed(const Duration(milliseconds: 700));
    final again = await UserLibrary.load(directory: folder);
    expect(again.uploadLink('a', size: 3, lifetime: -1), 'kept');
    expect(again.uploadLink('a', size: 3, lifetime: 1), isNull);
    // It is not the file's link: nothing else hands it out.
    expect(again.ownLink('a'), isNull);
    await Future<void>.delayed(const Duration(milliseconds: 700));
  });

  test('a link made to last differently than now asked isn’t handed out', () async {
    final dir = await Directory.systemTemp.createTemp('arion_lifetime');
    addTearDown(() => dir.delete(recursive: true));
    final user = await UserLibrary.load(directory: dir);
    final now = DateTime(2026, 1, 1);
    user.noteUpload('a', 'long', expires: now.add(const Duration(hours: 72)), size: 3, hours: 72);
    expect(user.uploadLink('a', size: 3, lifetime: 72, now: now), 'long');
    expect(user.uploadLink('a', size: 3, lifetime: 1, now: now), isNull);
    expect(user.uploadLink('a', size: 3, lifetime: -1, now: now), isNull);
    await user.flush();
    final again = await UserLibrary.load(directory: dir);
    expect(again.uploadLink('a', size: 3, lifetime: 72, now: now), 'long');
    again.noteUpload('a', 'kept', expires: null, size: 3);
    expect(again.uploadLink('a', size: 3, lifetime: 1, now: now), isNull);
    expect(again.uploadLink('a', size: 3, now: now), 'kept');
  });
}
