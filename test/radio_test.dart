import 'dart:convert';

import 'package:arion/core/track.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/sources/radio_browser.dart';
import 'package:arion/ui/search_request.dart';
import 'package:arion/ui/widgets/artwork.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> station(String uuid, {String name = 'Station', String url = 'https://s.example/live.mp3'}) => {
      'stationuuid': uuid,
      'name': name,
      'url': url,
      'url_resolved': url,
      'favicon': 'https://s.example/logo.png',
      'homepage': 'https://s.example/',
      'country': 'Germany',
      'tags': 'pop,rock,news,talk',
    };

void main() {
  test('turns a Radio Browser station into a playable radio track', () {
    final t = RadioBrowser.stationFromJson(station('abc', name: ' SWR3 '))!;
    expect(t.id, 'radio:abc');
    expect(t.title, 'SWR3');
    expect(t.isRadio, isTrue);
    expect(t.isPlayable, isTrue);
    expect(t.isDownloadable, isFalse);
    expect(t.uri, 'https://s.example/live.mp3');
    expect(t.artist, 'Germany • Pop, Rock, News');
    expect(t.pageUrl, 'https://s.example/');
    expect(RadioBrowser.uuidOf(t), 'abc');
    // Survives saving (Your stations, the queue).
    final back = Track.fromJson(t.toJson());
    expect(back.isRadio, isTrue);
    expect(back.uri, t.uri);
  });

  test('skips stations without a stream and ignores bad logos', () {
    expect(RadioBrowser.stationFromJson({...station('x'), 'url': '', 'url_resolved': ''}), isNull);
    final t = RadioBrowser.stationFromJson({...station('y'), 'favicon': 'data:image/png;base64,xx', 'tags': ''})!;
    expect(t.artUrl, isNull);
    expect(t.artist, 'Germany');
  });

  test('retains the second stream and refreshes the same station after both attempts', () async {
    final saved = Track.fromJson(RadioBrowser.stationFromJson({
      ...station('abc', url: 'https://s.example/primary'),
      'url': 'https://s.example/secondary',
    })!.toJson());
    var lookups = 0;
    final radio = RadioBrowser(client: MockClient((request) async {
      if (request.url.path == '/json/servers') return http.Response('[]', 200);
      lookups++;
      expect(request.url.path, '/json/stations/byuuid');
      expect(request.url.queryParameters['uuids'], 'abc');
      return http.Response(jsonEncode([
        station('different', url: 'https://s.example/different'),
        station('abc', url: 'https://s.example/fresh'),
      ]), 200);
    }));
    expect(saved.alternateUris, ['https://s.example/secondary']);
    expect((await radio.alternatives(saved).first).uri, saved.alternateUris.single);
    expect(lookups, 0);
    final alternates = await radio.alternatives(saved).toList();
    expect(alternates.map((t) => t.uri), ['https://s.example/secondary', 'https://s.example/fresh']);
    expect(alternates.map((t) => t.id), everyElement(saved.id));
    expect(lookups, 1);
  });

  test('asks the next server when one is down, and drops duplicate streams', () async {
    final hosts = <String>[];
    final client = MockClient((r) async {
      if (r.url.host == 'all.api.radio-browser.info') {
        return http.Response(jsonEncode([
          {'name': 'a.example'},
          {'name': 'b.example'},
        ]), 200);
      }
      hosts.add(r.url.host);
      if (hosts.length == 1) return http.Response('down', 503);
      expect(r.url.path, '/json/stations/search');
      expect(r.url.queryParameters['countrycode'], 'DE');
      expect(r.url.queryParameters['hidebroken'], 'true');
      expect(r.headers['User-Agent'], contains('Arion'));
      return http.Response(jsonEncode([station('1'), station('2'), station('3', url: 'https://other/')]), 200);
    });
    final list = await RadioBrowser(client: client).popular('DE');
    expect(hosts.toSet().length, 2);
    expect(list.map((t) => t.id), ['radio:1', 'radio:3']);
  });

  test('a genre with few local stations is topped up from worldwide', () async {
    final client = MockClient((r) async {
      if (r.url.host == 'all.api.radio-browser.info') return http.Response('[]', 200);
      final local = r.url.queryParameters['countrycode'] != null;
      expect(r.url.queryParameters['tag'], 'jazz');
      return http.Response(
          jsonEncode(local
              ? [station('l1', url: 'https://l1/')]
              : [station('l1', url: 'https://l1/'), station('w1', url: 'https://w1/')]),
          200);
    });
    final list = await RadioBrowser(client: client).genre('jazz', countryCode: 'DE');
    expect(list.map((t) => t.id), ['radio:l1', 'radio:w1']);
  });

  test('country from the system locale', () {
    expect(SettingsService.localeCountry('de_DE'), 'DE');
    expect(SettingsService.localeCountry('en-GB.UTF-8'), 'GB');
    expect(SettingsService.localeCountry('es_419'), 'US');
    expect(SettingsService.localeCountry('fr'), 'US');
  });

  test('bar pages: every page is in the phone bar and the desktop sidebar by default', () async {
    SharedPreferences.setMockInitialValues({});
    final s = SettingsService(await SharedPreferences.getInstance());
    expect(s.barPages(wide: false), ['home', 'search', 'radio', 'library']);
    expect(s.barPages(wide: true), SettingsService.pages);
    s.setInBar('radio', true, wide: false);
    expect(s.barPages(wide: false), ['home', 'search', 'radio', 'library']);
    expect(s.barPages(wide: true), SettingsService.pages);
    for (final p in SettingsService.pages) {
      s.setInBar(p, false, wide: true);
    }
    expect(s.barPages(wide: true), ['library']); // the last one stays
    // Pages left out stay in the menu unless that is switched off.
    expect(s.pagesInMenu, isTrue);
    s.pagesInMenu = false;
    expect(s.pagesInMenu, isFalse);
    expect(s.exportPortable()['pagesInMenu'], isFalse);
  });

  test('start page carries over the old tab number', () async {
    SharedPreferences.setMockInitialValues({'startTab': 3});
    final s = SettingsService(await SharedPreferences.getInstance());
    expect(s.startPage, 'library');
    s.startPage = 'radio';
    expect(s.startPage, 'radio');
  });

  test('old Discover navigation is folded into Home', () async {
    SharedPreferences.setMockInitialValues({
      'startPage': 'discover',
      'pageOrder': ['search', 'discover', 'library'],
      'barPagesPhone': ['discover'],
      'barPagesDesktop': ['discover', 'home', 'library'],
    });
    final prefs = await SharedPreferences.getInstance();
    final s = SettingsService(prefs);
    expect(s.startPage, 'home');
    expect(s.pageOrder, ['search', 'home', 'library', 'radio']);
    expect(s.barPages(wide: false), ['home']);
    expect(s.barPages(wide: true), ['home', 'library']);
    await prefs.remove('startPage');
    await prefs.setInt('startTab', 1);
    expect(s.startPage, 'home');
    await prefs.setInt('startTab', 2);
    expect(s.startPage, 'search');
  });

  test('searching for the song on air cleans it and fires every time', () async {
    final requests = SearchRequests();
    final got = <String>[];
    final sub = requests.asked.listen(got.add);
    requests.searchFor('  Daft Punk - One More Time [radio-xyz.de] ');
    requests.searchFor('Daft Punk - One More Time');
    requests.searchFor('   ');
    await Future<void>.delayed(Duration.zero);
    await sub.cancel();
    requests.dispose();
    expect(got, ['Daft Punk - One More Time', 'Daft Punk - One More Time']);
  });

  test('stations without a logo get a name tile', () {
    expect(NameTile.initials('Best Of Rock.FM Alternative Rock'), 'BO');
    expect(NameTile.initials('RADIO BOB - Power Metal'), 'RB');
    expect(NameTile.initials('1LIVE'), '1');
    // Same name, same colour.
    expect(NameTile.colorFor('SWR3'), NameTile.colorFor('swr3'));
  });

  test('the order of the pages can be changed and is used by the bar', () async {
    SharedPreferences.setMockInitialValues({});
    final s = SettingsService(await SharedPreferences.getInstance());
    expect(s.pageOrder, SettingsService.pages);
    s.movePage(3, 0); // Your Library to the top
    expect(s.pageOrder, ['library', 'home', 'search', 'radio']);
    expect(s.barPages(wide: false), ['library', 'home', 'search', 'radio']);
    s.movePage(0, 2); // dropped after Home, like ReorderableListView reports
    expect(s.pageOrder, ['home', 'library', 'search', 'radio']);
    s.setInBar('radio', true, wide: false);
    expect(s.barPages(wide: false), ['home', 'library', 'search', 'radio']);
  });

  test('an old or partial saved order still lists every page once', () async {
    SharedPreferences.setMockInitialValues({'pageOrder': ['search', 'bogus', 'search', 'home']});
    final s = SettingsService(await SharedPreferences.getInstance());
    expect(s.pageOrder, ['search', 'home', 'radio', 'library']);
  });
}
