import 'package:crypto/crypto.dart';
import 'dart:convert';
import 'dart:io';

import 'package:arion/services/page_share.dart';
import 'package:arion/services/playlist_upload.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/song_code.dart';
import 'package:arion/sources/source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('a page’s code says what it is and keeps its link', () {
    const album = 'https://music.youtube.com/browse/MPREb_abc';
    final read = SongCode.decode(pageCode(CodeKind.album, title: 'Lanterns', subtitle: 'Ferries', link: album)!)!;
    expect((read.kind, read.title, read.artist, read.link), (CodeKind.album, 'Lanterns', 'Ferries', album));
    expect(SongCode.decode(const SongCode(title: 't', artist: 'a').encode())!.kind, isNull);
    // What can't be opened gets no code; an artist is found by name.
    expect(pageCode(CodeKind.album, title: 'x', link: 'https://example.com/a'), isNull);
    expect(pageCode(CodeKind.playlist, title: 'x'), isNull);
    final artist = SongCode.decode(pageCode(CodeKind.artist, title: 'Ferries')!)!;
    expect((artist.kind, artist.link), (CodeKind.artist, null));
    expect(SongCode.decode(pageCode(CodeKind.playlist, title: 'Mine', link: 'https://files.catbox.moe/abc123.json')!)!.link, isNotNull);
  });

  test('an artist’s page address comes from their source', () {
    final artist = OnlineResult(title: 'F', subtitle: '', kind: ResultKind.artist, collectionId: 'UCabc');
    expect(artistLink(artist, 'youtube'), 'https://music.youtube.com/channel/UCabc');
    expect(artistLink(artist, 'somewhere'), isNull);
  });

  test('an uploaded playlist is remembered and read back', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final folder = await Directory.systemTemp.createTemp('arion_upload');
    addTearDown(() => folder.delete(recursive: true));
    final bytes = utf8.encode(jsonEncode({'arion': 'playlist', 'version': 1, 'name': 'Mine', 'tracks': <Object>[]}));
    expect(PlaylistUpload.known(settings, bytes), isNull);
    final site = MockClient((request) async => request.method == 'POST'
        ? http.Response('https://files.catbox.moe/abc123.json', 200)
        : http.Response.bytes(bytes, 200));
    final link = await PlaylistUpload.upload(settings, bytes, client: site, folder: folder);
    expect(PlaylistUpload.known(settings, bytes), link);
    expect((await PlaylistUpload.read(link, client: site))!.name, 'Mine');
    expect(PlaylistUpload.isLink('https://files.catbox.moe/abc123.mp3'), isFalse);
    expect(await PlaylistUpload.read('https://example.com/a.json', client: site), isNull);
    expect(folder.listSync(), isEmpty);
  });

  test('playlist links last as long as the slider says', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    // The slider counts for playlists with links for your own files off, and
    // moving it doesn't switch those on.
    settings.linkHours = 12;
    expect((settings.localLinks, settings.linkHours), (false, 12));
    final folder = Directory.systemTemp.createTempSync('arion_playlist_link');
    addTearDown(() => folder.deleteSync(recursive: true));
    var sent = '';
    final site = MockClient.streaming((request, body) async {
      sent = '${request.url} ${String.fromCharCodes(await body.toBytes())}';
      return http.StreamedResponse(Stream.value('https://litter.catbox.moe/temp1.json'.codeUnits), 200);
    });
    final bytes = [1, 2, 3];
    final link = await PlaylistUpload.upload(settings, bytes, client: site, folder: folder);
    expect(sent, allOf(startsWith('https://litterbox.catbox.moe/'), contains('12h')));
    expect(PlaylistUpload.isLink(link), isTrue);
    expect(PlaylistUpload.known(settings, bytes), link);
    // Gone once it has ended, and not enough when you want one that stays.
    final hash = '${sha256.convert(bytes)}';
    expect(settings.playlistLink(hash, lifetime: settings.linkHours, now: DateTime.now().add(const Duration(hours: 13))), isNull);
    settings.linkHours = -1;
    expect(PlaylistUpload.known(settings, bytes), isNull);
  });

  test('a remembered playlist link must last as long as links are set to', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final now = DateTime(2026, 1, 1);
    settings.notePlaylistLink('h', 'long', expires: now.add(const Duration(hours: 72)), hours: 72);
    expect(settings.playlistLink('h', lifetime: 72, now: now), 'long');
    expect(settings.playlistLink('h', lifetime: 1, now: now), isNull);
    expect(settings.playlistLink('h', lifetime: -1, now: now), isNull);
    settings.notePlaylistLink('h', 'kept');
    expect(settings.playlistLink('h', lifetime: -1, now: now), 'kept');
    expect(settings.playlistLink('h', lifetime: 12, now: now), isNull);
  });
}
