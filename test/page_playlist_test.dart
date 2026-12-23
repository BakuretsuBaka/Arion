import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/page_songs.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/sources/page_playlist.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  final page = Uri.parse('https://example.com/music/');

  test('an MP3-jPlayer list with its addresses in base64', () {
    String hidden(String url) => base64.encode(utf8.encode(url));
    final list = PagePlaylist.parse('''
<title>My &amp; Songs</title><script>
MP3jPLAYLISTS.MI_0 = [
{ name: "Coolsong", formats: ["mp3"], mp3: "${hidden('https://files.example.com/a.mp3')}", counterpart:"", artist: "", image: "https://example.com/a.png", imgurl: "" },
{ name: "Band - Lovesong", formats: ["mp3"], mp3: "${hidden('https://files.example.com/b b.mp3')}", artist: "", image: "" },
{ name: "It's {sad}", formats: ["mp3"], mp3: "${hidden('/c.mp3')}", artist: "Someone" }
];</script>''', page)!;
    expect(list.title, 'My & Songs');
    expect([for (final t in list.tracks) (t.title, t.artist, t.uri)], [
      ('Coolsong', 'Unknown artist', 'https://files.example.com/a.mp3'),
      ('Lovesong', 'Band', 'https://files.example.com/b%20b.mp3'),
      ('It\'s {sad}', 'Someone', 'https://example.com/c.mp3'),
    ]);
    expect(list.tracks.first.artUrl, 'https://example.com/a.png');
  });

  test('a jPlayer playlist, loaded from its page', () async {
    final client = MockClient((_) async => http.Response(r'''
<script>new jPlayerPlaylist({jPlayer: "#p"}, [
  { title:"Tempered", artist:"Miaow", mp3:"http:\/\/example.com\/t.mp3", oga:"http://example.com/t.ogg", poster: "p.jpg" },
  { title:'Hidden', m4a:'song.m4a' },
  { title:"Router", mp3:"http://192.168.1.1/x.mp3" }
]);</script>''', 200, headers: {'content-type': 'text/html; charset=utf-8'}));
    final list = (await PagePlaylist.load('$page', client: client))!;
    expect([for (final t in list.tracks) t.uri], ['http://example.com/t.mp3', 'https://example.com/music/song.m4a']);
    expect(list.tracks.first.artUrl, 'https://example.com/music/p.jpg');
    expect(list.tracks.last.downloadExtension, 'm4a');
  });

  test('a file’s own tags go before what the page calls it', () async {
    List<int> frame(String id, String value) => [...ascii.encode(id), 0, 0, 0, value.length + 1, 0, 0, 0, ...ascii.encode(value)];
    final frames = [...frame('TIT2', 'Real Title'), ...frame('TPE1', 'Real Band'), ...frame('TALB', 'Real Album')];
    final mp3 = [...ascii.encode('ID3'), 3, 0, 0, 0, 0, 0, frames.length, ...frames,
      for (var i = 0; i < 200; i++) ...[0xFF, 0xFB, 0x90, 0x00, ...List.filled(413, 0)]];
    final client = MockClient((request) async => request.url.path.endsWith('a.mp3')
        ? http.Response.bytes(mp3, 200, headers: {'content-type': 'audio/mpeg'})
        : http.Response('gone', 404));
    final list = PagePlaylist.parse('<script>new jPlayerPlaylist({}, [{title:"one", mp3:"a.mp3"}, {title:"two", artist:"Page Band", mp3:"b.mp3"}])</script>', page)!;
    final songs = List.of(list.tracks);
    await list.readFileTags((i, track, _) async => songs[i] = track, client: client, waits: const []);
    expect([for (final t in songs) (t.title, t.artist, t.album)], [
      ('Real Title', 'Real Band', 'Real Album'),
      ('two', 'Page Band', 'Unknown album'),
    ]);

    // A site that turns a file away once is asked again, and your own copy
    // of a song takes its place.
    var asked = 0;
    final busy = MockClient((request) async => ++asked == 1
        ? http.Response('slow down', 429)
        : http.Response.bytes(mp3, 206, headers: {'content-type': 'audio/mpeg', 'content-range': 'bytes 0-${mp3.length - 1}/3200000'}));
    final folder = await Directory.systemTemp.createTemp('arion-page-songs');
    addTearDown(() => folder.delete(recursive: true));
    final user = await UserLibrary.load(directory: folder);
    final one = PagePlaylist('Page', [list.tracks.first]);
    final read = <Track>[];
    await one.readFileTags((i, track, _) async => read.add(track), client: busy, waits: const [Duration.zero]);
    expect((read.single.title, asked), ('Real Title', 2));
    final own = Track(id: 'mine', title: 'Real Title', artist: 'Real Band', origin: TrackOrigin.local, uri: '/a.mp3', duration: read.single.duration);
    final mine = PageSongs(one, user, ownFiles: [own]);
    await mine.fill(changed: (_, _) {}, client: busy, waits: const []);
    expect(mine.tracks.single.id, 'mine');

    // One that couldn't be read while opening is read when it plays.
    final page1 = list.tracks.first;
    expect(PagePlaylist.unread(page1), isTrue);
    final later = (await PageSongs.readAgain(page1, user, const [], client: busy))!;
    expect((later.title, later.artist), ('Real Title', 'Real Band'));
    expect(PagePlaylist.unread(later), isFalse);
    expect(await PageSongs.readAgain(later, user, const [], client: busy), isNull);
    expect(user.ownLink('mine'), 'https://example.com/music/a.mp3');

    // A liked page song stays itself when the list is opened again.
    user.like(read.single);
    final again = PageSongs(one, user, ownFiles: [own]);
    await again.fill(changed: (_, _) {}, client: busy, waits: const []);
    expect(again.tracks.single.id, read.single.id);
    expect(user.isLiked(again.tracks.single), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 600));
  });

  test('other pages are left alone', () {
    expect(PagePlaylist.parse('<script>var a = {mp3: "a.mp3"}</script>', page), isNull);
    expect(PagePlaylist.parse('<script src="jplayer.js"></script><p>No list here</p>', page), isNull);
  });
}
