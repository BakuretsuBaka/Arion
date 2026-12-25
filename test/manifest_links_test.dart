import 'dart:io';

import 'package:arion/services/songlink.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('every song.link service Android offers to open is one Arion reads', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    final hosts = [
      for (final m in RegExp(r'android:host="([^"]+)"').allMatches(manifest))
        if (RegExp(r'amazon|napster|pandora|yandex|song\.link|album\.link|odesli').hasMatch(m[1]!)) m[1]!,
    ];
    for (final service in ['amazon', 'napster', 'pandora', 'yandex', 'song.link', 'album.link', 'odesli']) {
      expect(hosts.any((h) => h.contains(service)), isTrue, reason: service);
    }
    for (final host in hosts) {
      final path = host.contains('amazon')
          ? '/albums/B000000000'
          : host.contains('pandora')
              ? '/artist/a/b/TR1abc'
              : '/album/123';
      expect(SongLink.page('https://${host.replaceFirst('*', 'web')}$path'), isNotNull, reason: host);
    }
  });
}
