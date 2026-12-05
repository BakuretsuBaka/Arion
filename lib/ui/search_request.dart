import 'package:flutter/foundation.dart';

import '../core/track.dart' show cleanTag;

/// Asks the app to open Search with a query, from anywhere (e.g. the song a
/// radio station is playing). The home screen listens and shows Search.
final searchRequest = ValueNotifier<String?>(null);

void searchFor(String query) {
  final q = cleanTag(query.trim());
  if (q.isEmpty) return;
  searchRequest.value = null; // so the same query twice still notifies
  searchRequest.value = q;
}
