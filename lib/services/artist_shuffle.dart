import 'package:flutter/foundation.dart';

import '../sources/source.dart';
import 'player.dart';

/// Reads the artist's other songs and mixes them into what [player] is playing
/// since the pick numbered [request], until [most] have been looked at.
Future<void> mixInArtist(PlayerService player, OnlineSource source, OnlineResult artist, ArtistPageData page,
    {required int request, int most = 200}) async {
  var seen = 0;
  try {
    await for (final songs in source.moreByArtist(artist, page)) {
      if (player.playRequests != request) return;
      player.mixIn(songs.take(most - seen).toList(), request: request);
      seen += songs.length;
      if (seen >= most) return;
    }
  } catch (e) {
    // What is playing stays as it is.
    debugPrint('Could not read more of an artist: ${e.runtimeType}');
  }
}
