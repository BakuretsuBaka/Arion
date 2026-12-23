import 'dart:convert';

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
      for (var i = 0; i < 20; i++) ...[0xFF, 0xFB, 0x90, 0x00, ...List.filled(413, 0)]];
    final client = MockClient((request) async => request.url.path.endsWith('a.mp3')
        ? http.Response.bytes(mp3, 200, headers: {'content-type': 'audio/mpeg'})
        : http.Response('gone', 404));
    final list = PagePlaylist.parse('<script>new jPlayerPlaylist({}, [{title:"one", mp3:"a.mp3"}, {title:"two", artist:"Page Band", mp3:"b.mp3"}])</script>', page)!;
    final songs = await list.withFileTags(client: client);
    expect([for (final s in songs) (s.track.title, s.track.artist, s.track.album)], [
      ('Real Title', 'Real Band', 'Real Album'),
      ('two', 'Page Band', 'Unknown album'),
    ]);
  });

  test('other pages are left alone', () {
    expect(PagePlaylist.parse('<script>var a = {mp3: "a.mp3"}</script>', page), isNull);
    expect(PagePlaylist.parse('<script src="jplayer.js"></script><p>No list here</p>', page), isNull);
  });
}
