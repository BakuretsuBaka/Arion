import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../core/track.dart';

enum ResultKind { track, collection, link }

class OnlineResult {
  OnlineResult({
    required this.title,
    required this.subtitle,
    required this.kind,
    this.artUrl,
    this.duration,
    this.track,
    this.collectionId,
    this.pageUrl,
  });

  final String title;
  final String subtitle;
  final ResultKind kind;
  final String? artUrl;
  final Duration? duration;
  final Track? track;
  final String? collectionId;
  final String? pageUrl;
}

abstract class OnlineSource {
  String get id;
  String get name;
  String get description;
  IconData get icon;

  Future<List<OnlineResult>> search(String query);

  /// Album / collection search. Defaults to none.
  Future<List<OnlineResult>> searchAlbums(String query) async => const [];

  /// Whether results play inside Arion (vs. opening the source's website).
  bool get streamable => true;

  /// Expand a [ResultKind.collection] result into playable tracks.
  Future<List<Track>> expand(OnlineResult result) async => const [];
}

const userAgent =
    'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36';

final httpClient = http.Client();

Future<String> getText(Uri uri) async {
  final res = await httpClient.get(uri, headers: {'User-Agent': userAgent});
  if (res.statusCode != 200) {
    throw Exception('${uri.host} returned HTTP ${res.statusCode}');
  }
  return res.body;
}
