import 'dart:convert';

import 'package:arion/core/track.dart';
import 'package:arion/services/listenbrainz.dart';
import 'package:arion/services/settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('a listen that can’t be sent waits and goes with the next', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    var status = 500;
    final sent = <Map<String, dynamic>>[];
    final scrobbler = ListenBrainz(settings, client: MockClient((request) async {
      if (status == 200) sent.add(jsonDecode(request.body) as Map<String, dynamic>);
      return http.Response('{}', status);
    }));
    Track song(String title) => Track(id: title, title: title, artist: 'Lamp Post', origin: TrackOrigin.local);
    await scrobbler.listened(song('Unconnected'), DateTime.utc(2026));
    expect(settings.listenBrainzPending, isEmpty);
    settings.connectListenBrainz('abc-123', 'me');
    await scrobbler.listened(song('Tide'), DateTime.utc(2026));
    expect(settings.listenBrainzPending, hasLength(1));
    status = 200;
    await scrobbler.listened(song('Harbour'), DateTime.utc(2026, 1, 2));
    expect([for (final l in sent.single['payload'] as List) (l as Map)['track_metadata']['track_name']], ['Tide', 'Harbour']);
    expect(settings.listenBrainzPending, isEmpty);
    settings.connectListenBrainz('', '');
    expect(settings.listenBrainzToken, isEmpty);
  });

  test('a long time offline is sent in parts, and a token taken back is told', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance())..connectListenBrainz('abc-123', 'me');
    var status = 401;
    final parts = <int>[];
    final scrobbler = ListenBrainz(settings, client: MockClient((request) async {
      if (status == 200) parts.add(((jsonDecode(request.body) as Map)['payload'] as List).length);
      return http.Response('{}', status);
    }));
    settings.listenBrainzPending = [for (var i = 0; i < 1200; i++) jsonEncode({'listened_at': i})];
    await scrobbler.flush();
    expect(settings.listenBrainzRejected, isTrue);
    expect(settings.listenBrainzPending, hasLength(1200));
    settings.connectListenBrainz('def-456', 'me');
    expect(settings.listenBrainzRejected, isFalse);
    status = 200;
    await scrobbler.flush();
    expect(parts, [500, 500, 200]);
    expect(settings.listenBrainzPending, isEmpty);
  });
}
