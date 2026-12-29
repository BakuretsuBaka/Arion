import 'dart:convert';

import 'package:arion/services/hifi_servers.dart';
import 'package:arion/sources/api_host_pool.dart';
import 'package:arion/sources/hifi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

String _list(List<Object?> sources) => jsonEncode({'sources': sources, 'candidates': [{'type': 'hifi-api', 'base': 'https://down.example'}]});
Map<String, String> _hifi(String base) => {'type': 'hifi-api', 'base': base};

void main() {
  late SharedPreferences prefs;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  test('only working HiFi servers with a secure address are taken from the list', () {
    expect(
      HifiServers.parse(_list([
        {'type': 'monochrome', 'base': 'https://other.example'},
        _hifi('https://new.example/'), _hifi('https://new.example'),
        _hifi('http://open.example'), _hifi('https://user:pass@odd.example'), _hifi('nonsense'),
        {'type': 'hifi-api'}, null,
      ])),
      ['https://new.example'],
    );
    expect(HifiServers.parse(_list([for (var i = 0; i < 50; i++) _hifi('https://s$i.example')])), hasLength(5));
  });

  test('the list is read once a day, and kept while it can’t be reached', () async {
    var now = DateTime(2027), asked = 0;
    var answer = _list([_hifi('https://new.example')]);
    HifiServers servers() => HifiServers(prefs, now: () => now, fetch: (_) async {
      asked++;
      return answer.isEmpty ? throw SourceHttpException(Uri.parse('https://list.example'), 503) : answer;
    });
    var mine = servers();
    expect(mine(), isEmpty);
    await pumpEventQueue();
    expect(mine(), ['https://new.example']);
    // Also after a restart.
    mine = servers();
    now = now.add(const Duration(hours: 23));
    expect(mine(), ['https://new.example']);
    await pumpEventQueue();
    expect(asked, 1);

    answer = '';
    now = now.add(const Duration(hours: 2));
    mine();
    await pumpEventQueue();
    mine();
    await pumpEventQueue();
    expect(asked, 2);
    expect(mine(), ['https://new.example']);

    // Tried again an hour later; one that stopped working is gone.
    answer = _list([]);
    now = now.add(const Duration(hours: 1));
    mine();
    await pumpEventQueue();
    expect(asked, 3);
    expect(mine(), isEmpty);
  });

  test('turned off, the list isn’t read and its servers aren’t used', () async {
    await prefs.setStringList('hifiServers', ['https://new.example']);
    var on = false, asked = 0;
    final servers = HifiServers(prefs, enabled: () => on, fetch: (_) async {
      asked++;
      return _list([_hifi('https://new.example')]);
    });
    expect(servers(), isEmpty);
    await pumpEventQueue();
    expect(asked, 0);
    on = true;
    expect(servers(), ['https://new.example']);
    await pumpEventQueue();
    expect(asked, 1);
  });

  test('a listed server is asked after Arion’s own', () async {
    final asked = <String>[];
    final source = HifiSource(
      mirrors: ['https://own.example', 'https://both.example'],
      moreMirrors: () => ['https://both.example', 'https://new.example'],
      fetch: (uri) async {
        asked.add(uri.host);
        if (uri.host != 'new.example') throw SourceHttpException(uri, 503);
        return jsonEncode({'data': {'items': [{'id': 1, 'title': 'A song'}]}});
      },
    );
    expect((await source.search('a song')).single.title, 'A song');
    expect(asked, ['own.example', 'both.example', 'new.example']);
  });
}
