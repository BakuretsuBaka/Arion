/// How search results are ordered: plain functions, no widgets, so the
/// order can be tested on its own.
library;

import '../core/fold.dart';

/// Mixes per-source result lists (a1, b1, c1, a2, b2, …) so one source's
/// results never bury the others'.
List<T> interleave<T>(List<List<T>> lists) {
  final out = <T>[];
  for (var i = 0; lists.any((l) => i < l.length); i++) {
    for (final l in lists) {
      if (i < l.length) out.add(l[i]);
    }
  }
  return out;
}

final _wordSeparators = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
String _norm(String s) =>
    foldText(s).replaceAll(_wordSeparators, ' ').trim();

/// How well [title] (by [by]) matches [query]: higher is better, 0 = barely.
int relevance(String query, String title, String by) {
  final q = _norm(query), t = _norm(title), a = _norm(by);
  if (q.isEmpty) return 0;
  // Both the song and who it's by were named: better than a title that only
  // mentions them, like a cover's "Song (Artist)".
  if (a.isNotEmpty && ('$t $a' == q || '$a $t' == q)) return 105;
  if (t == q) return 100;
  if (a == q || a.split(' ').take(q.split(' ').length).join(' ') == q) {
    return 90;
  }
  if ('$t $a'.contains(q) || '$a $t'.contains(q)) return 80;
  if (t.startsWith(q)) return 70;
  if (t.contains(q)) return 60;
  if (a.contains(q)) return 50;
  final words = q.split(' ');
  if (words.every('$t $a'.contains)) return 40;
  return words.any('$t $a'.contains) ? 10 : 0;
}

/// The sources with a catalog of released music, as opposed to those anyone
/// uploads to.
const catalogSources = {'saavn', 'youtube', 'musify', 'hifi', 'netease', 'listenfree'};

/// How far a catalog's result moves up: past an equal or slightly better match
/// among uploads, not past a clearly better one.
const _catalogBonus = 15;

/// Stable sort by relevance (ties keep their interleaved order). Results
/// [catalog] is true for rank a bit higher.
List<T> rank<T>(
  String query,
  List<T> items,
  (String, String) Function(T) fields, {
  bool Function(T)? catalog,
}) {
  int score(T item) {
    final (title, by) = fields(item);
    final match = relevance(query, title, by);
    return match > 0 && (catalog?.call(item) ?? false) ? match + _catalogBonus : match;
  }

  final scored = [
    for (var i = 0; i < items.length; i++) (items[i], score(items[i]), i),
  ];
  scored.sort((x, y) => x.$2 != y.$2 ? y.$2 - x.$2 : x.$3 - y.$3);
  return [for (final x in scored) x.$1];
}
