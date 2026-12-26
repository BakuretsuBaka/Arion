import 'package:flutter/foundation.dart';

import '../sources/source.dart';
import 'player.dart';

/// Which artist a queue was started from: their source's own id, as two can
/// share a name.
String artistQueue(OnlineSource source, OnlineResult artist) => 'artist:${source.id}:${artist.collectionId ?? artist.pageUrl ?? artist.title}';

/// Reads the artist's other songs and mixes them into the queue [player] has
/// now, until [most] have been looked at.
Future<void> mixInArtist(PlayerService player, OnlineSource source, OnlineResult artist, ArtistPageData page,
    {int most = 200}) async {
  final queue = player.queueSerial;
  var seen = 0;
  try {
    await for (final songs in source.moreByArtist(artist, page)) {
      if (player.queueSerial != queue) return;
      player.mixIn(songs.take(most - seen).toList(), queue: queue);
      seen += songs.length;
      if (seen >= most) return;
    }
  } catch (e) {
    // What is playing stays as it is.
    debugPrint('Could not read more of an artist: ${e.runtimeType}');
  }
}
