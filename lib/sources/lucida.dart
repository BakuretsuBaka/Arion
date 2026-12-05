import 'package:flutter/material.dart';

import 'source.dart';

/// lucida.to sits behind a browser check, so Arion hands the search to the
/// browser, pre-filled for each streaming service Lucida supports.
class LucidaSource extends OnlineSource {
  static const services = {
    'qobuz': 'Qobuz',
    'tidal': 'Tidal',
    'deezer': 'Deezer',
    'amazon': 'Amazon Music',
    'soundcloud': 'SoundCloud',
  };

  @override
  String get id => 'lucida';
  @override
  String get name => 'Lucida';
  @override
  String get description => 'lucida.to — opens the search in your browser';
  @override
  bool get streamable => false;

  @override
  IconData get icon => Icons.open_in_new_rounded;

  @override
  Future<List<OnlineResult>> search(String query) async => [
        for (final e in services.entries)
          OnlineResult(
            title: 'Search “$query” on ${e.value}',
            subtitle: 'lucida.to • opens in browser',
            kind: ResultKind.link,
            pageUrl: Uri.https('lucida.to', '/search', {'service': e.key, 'country': 'auto', 'query': query}).toString(),
          ),
      ];
}
