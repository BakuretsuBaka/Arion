import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../core/track.dart';

enum ResultKind { track, collection, artist, link }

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
    this.collectionType = 'album',
  });

  /// For collections: 'album', 'playlist' or 'collection' (Archive items).
  final String collectionType;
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

  /// Artist search. Defaults to none.
  Future<List<OnlineResult>> searchArtists(String query) async => const [];

  /// Playlist search. Defaults to none.
  Future<List<OnlineResult>> searchPlaylists(String query) async => const [];

  /// An artist's page: top songs plus albums/playlists.
  Future<ArtistPageData> artist(OnlineResult artist) async => ArtistPageData(const [], const []);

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

class ArtistPageData {
  ArtistPageData(this.topSongs, this.collections, {this.image, this.subtitle});
  final List<Track> topSongs;
  final List<OnlineResult> collections;
  final String? image;
  final String? subtitle;
}
