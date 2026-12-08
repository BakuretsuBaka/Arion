import 'dart:convert';
import 'dart:io';

import 'package:arion/core/external_track.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/archive_account.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/sharing.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/khinsider.dart';
import 'package:arion/sources/musify.dart';
import 'package:arion/sources/resolver.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Shared links, backups and the library file can all be written by hand.
/// These tests feed in bad or hostile data and check nothing leaks or breaks.
void main() {
  Map<String, Object?> song(String id, String origin, String? uri, [Map<String, Object?> extra = const {}]) => {
        'id': id,
        'title': 'T',
        'artist': 'A',
        'album': 'B',
        'origin': origin,
        'uri': uri,
        ...extra,
      };

  group('archive.org cookies', () {
    setUp(() => SharedPreferences.setMockInitialValues({
          'archive.cookieUser': 'me%40example.com',
          'archive.cookieSig': 'SIG',
        }));

    Future<StreamResolver> resolver() async => StreamResolver(MusifySource(), YtDlp(), KhinsiderSource(),
        archive: ArchiveAccount(await SharedPreferences.getInstance()));

    test('are sent to archive.org', () async {
      final r = await (await resolver()).resolve(Track(
          id: 'archive:x/a.mp3', title: 'T', artist: 'A', album: 'B',
          origin: TrackOrigin.archive, uri: 'https://archive.org/download/x/a.mp3'));
      expect(r.headers?['Cookie'], contains('logged-in-sig=SIG'));
    });

    test('are never sent to another host, whatever the song claims', () async {
      for (final uri in [
        'https://attacker.example/x.mp3',
        'https://archive.org.attacker.example/x.mp3',
        'http://archive.org/download/x/a.mp3',
        'https://user@archive.org/x.mp3',
      ]) {
        final r = await (await resolver()).resolve(Track(
            id: 'archive:x', title: 'T', artist: 'A', album: 'B', origin: TrackOrigin.archive, uri: uri));
        expect(r.headers?['Cookie'], isNull, reason: uri);
      }
    });
  });

  group('songs from outside', () {
    test('real songs from each source are kept', () {
      for (final s in [
        song('yt:abc', 'youtube', 'ytdlp:https://music.youtube.com/watch?v=abc'),
        song('sc:1', 'soundcloud', 'ytdlp:https://soundcloud.com/a/b'),
        song('archive:x/a.mp3', 'archive', 'https://archive.org/download/x/a.mp3'),
        song('musify:123', 'musify', 'musify:123'),
        song('khinsider:p', 'khinsider', 'khinsider:https://downloads.khinsider.com/game-soundtracks/album/x/1.mp3'),
        song('saavn:1', 'saavn', 'https://aac.saavncdn.com/1_320.mp4'),
        song('radio:u', 'radio', 'http://stream.example/live'),
        song('yt:noplay', 'youtube', null),
      ]) {
        expect(trackFromExternalJson(s), isNotNull, reason: '$s');
      }
    });

    test('forged or local songs are dropped', () {
      for (final s in [
        song('archive:x', 'archive', 'https://attacker.example/x.mp3'),
        song('yt:x', 'youtube', 'ytdlp:https://attacker.example/x'),
        song('yt:x', 'youtube', 'ytdlp:--exec=evil'),
        song('sc:x', 'soundcloud', 'ytdlp:https://music.youtube.com/watch?v=x'),
        song('musify:x', 'musify', 'musify:../../api/admin'),
        song('khinsider:x', 'khinsider', 'khinsider:https://attacker.example/'),
        song('saavn:x', 'saavn', 'file:///etc/passwd'),
        song('local:/a.mp3', 'local', null, {'path': '/a.mp3'}),
        song('yt:x', 'lucida', null),
        song('local:/a.mp3', 'youtube', null), // id from another source
        song('yt:x', 'nonsense', null),
        {'id': 5, 'origin': 'youtube'},
        'not a map',
      ]) {
        expect(trackFromExternalJson(s), isNull, reason: '$s');
      }
    });

    test('unsafe fields are cleaned', () {
      final t = trackFromExternalJson(song('yt:a', 'youtube', null, {
        'path': '/etc/passwd',
        'pageUrl': 'javascript:alert(1)',
        'artUrl': 'file:///etc/passwd',
        'ext': '../../x',
        'durationMs': 'long',
        'year': '1999',
      }))!;
      expect(t.path, isNull);
      expect(t.pageUrl, isNull);
      expect(t.artUrl, isNull);
      expect(t.downloadExtension, isNull);
      expect(t.duration, isNull);
      expect(t.year, isNull);
    });

    test('track and disc numbers come along', () {
      final t = trackFromExternalJson(song('yt:a', 'youtube', null, {'trackNumber': 3, 'discNumber': 2}))!;
      expect(t.trackNumber, 3);
      expect(t.discNumber, 2);
    });

    test('a hand-made playlist link keeps only the real songs', () {
      final packed = gzip.encode(utf8.encode(jsonEncode({
        'n': 'Free music',
        't': [
          song('archive:x', 'archive', 'https://attacker.example/steal.mp3'),
          song('yt:ok', 'youtube', 'ytdlp:https://music.youtube.com/watch?v=ok'),
          song('local:/x', 'local', null, {'path': '/x'}),
        ],
      })));
      final link = 'arion:playlist/${base64Url.encode(packed).replaceAll('=', '')}';
      final shared = PlaylistCode.decode(link)!;
      expect(shared.tracks.map((t) => t.id), ['yt:ok']);
    });

    test('Musify refuses ids that are not plain ids', () async {
      final t = Track(id: 'musify:x', title: 'T', artist: 'A', album: 'B', origin: TrackOrigin.musify, uri: 'musify:../x?');
      await expectLater(MusifySource().stream(t), throwsException);
    });
  });

  group('backup import', () {
    late Directory dir;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      dir = await Directory.systemTemp.createTemp('arion_import');
    });
    tearDown(() => dir.delete(recursive: true));

    test('skips forged songs and keeps the rest', () async {
      final lib = await UserLibrary.load(directory: dir);
      final (liked, _) = await lib.importData({
        'tracks': {
          'yt:ok': song('yt:ok', 'youtube', 'ytdlp:https://music.youtube.com/watch?v=ok'),
          'archive:bad': song('archive:bad', 'archive', 'https://attacker.example/x.mp3'),
          'yt:other': song('yt:mismatch', 'youtube', null),
        },
        'liked': {'yt:ok': 1, 'archive:bad': 1, 'yt:other': 1},
        'stations': [song('yt:ok', 'youtube', null), song('radio:r', 'radio', 'https://s.example/live')],
      });
      expect(liked, 1);
      expect(lib.stored('archive:bad'), isNull);
      expect(lib.stored('yt:other'), isNull);
      expect(lib.stations.map((t) => t.id), ['radio:r']);
      await lib.flush();
    });

    test('settings of the wrong type or range are skipped', () async {
      final s = SettingsService(await SharedPreferences.getInstance());
      s.importPortable({
        'themeMode': 99,
        'autoUpdate': 'yes',
        'fadeSeconds': 500,
        'saavnQuality': 7,
        'eqGains': ['a', 'b'],
        'saavnHost': 'javascript:alert(1)',
        'language': 'xx',
        'pageOrder': 'home',
        'unknownKey': true,
        // Good values still come through.
        'pureBlack': true,
        'eqGains2': null,
        'startPage': 'search',
        'radioCountry': 'de',
      });
      expect(s.themeMode, ThemeMode.dark);
      expect(s.autoUpdate, isTrue);
      expect(s.fadeSeconds, 0);
      expect(s.saavnQuality, 320);
      expect(s.eqGains, List.filled(5, 0));
      expect(s.saavnHost, '');
      expect(s.language, 'system');
      expect(s.pageOrder, SettingsService.pages);
      expect(s.pureBlack, isTrue);
      expect(s.startPage, 'search');
      expect(s.radioCountry, 'DE');
    });

    test('a stored theme out of range falls back instead of crashing', () async {
      SharedPreferences.setMockInitialValues({'themeMode': 42});
      expect(SettingsService(await SharedPreferences.getInstance()).themeMode, ThemeMode.dark);
    });

    test('the theme is saved by name; one saved by number still loads', () async {
      SharedPreferences.setMockInitialValues({'themeMode': ThemeMode.light.index});
      final prefs = await SharedPreferences.getInstance();
      final s = SettingsService(prefs);
      expect(s.themeMode, ThemeMode.light);
      s.themeMode = ThemeMode.system;
      await Future<void>.delayed(Duration.zero);
      expect(prefs.get('theme'), 'system');
      expect(prefs.containsKey('themeMode'), isFalse);
      expect(s.themeMode, ThemeMode.system);
    });
  });

  group('library.json', () {
    late Directory dir;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      dir = await Directory.systemTemp.createTemp('arion_library');
    });
    tearDown(() => dir.delete(recursive: true));

    File file() => File('${dir.path}/library.json');
    List<String> copies() => [
          for (final f in dir.listSync())
            if (f.path.endsWith('.damaged.json')) f.path,
        ];

    test('one damaged entry loses only that entry, and the original is kept', () async {
      final original = jsonEncode({
        'version': 1,
        'tracks': {
          'yt:a': song('yt:a', 'youtube', null),
          'broken': {'title': 'no id'},
          'yt:b': song('yt:b', 'youtube', null),
        },
        'liked': {'yt:a': 1, 'yt:b': 'yesterday'},
        'playlists': [
          {'id': 'p1', 'name': 'Gym', 'created': 1, 'tracks': ['yt:a', 'yt:b']},
          {'id': 'p2'},
        ],
        'offline': ['p1', 3],
      });
      await file().writeAsString(original);
      final lib = await UserLibrary.load(directory: dir);
      expect(lib.stored('yt:a'), isNotNull);
      expect(lib.stored('yt:b'), isNotNull);
      expect(lib.isLiked(lib.stored('yt:a')!), isTrue);
      expect(lib.playlists.map((p) => p.name), ['Gym']);
      expect(copies(), hasLength(1));
      expect(await File(copies().single).readAsString(), original);
    });

    test('an unreadable file is kept aside before anything is saved', () async {
      await file().writeAsString('{"tracks": {');
      final lib = await UserLibrary.load(directory: dir);
      expect(lib.playlists, isEmpty);
      expect(copies(), hasLength(1));
      expect(await File(copies().single).readAsString(), '{"tracks": {');
    });

    test('a file from a newer Arion is kept aside', () async {
      await file().writeAsString(jsonEncode({'version': 99, 'tracks': {}}));
      await UserLibrary.load(directory: dir);
      expect(copies(), hasLength(1));
    });

    test('a healthy file makes no copy', () async {
      await file().writeAsString(jsonEncode({
        'version': 1,
        'tracks': {'yt:a': song('yt:a', 'youtube', null)},
        'liked': {'yt:a': 1},
      }));
      await UserLibrary.load(directory: dir);
      expect(copies(), isEmpty);
    });
  });
}
