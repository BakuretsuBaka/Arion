/// How search results are ordered: plain functions, no widgets, so the
/// order can be tested on its own.
library;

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
    s.toLowerCase().replaceAll(_wordSeparators, ' ').trim();

/// How well [title] (by [by]) matches [query]: higher is better, 0 = barely.
int relevance(String query, String title, String by) {
  final q = _norm(query), t = _norm(title), a = _norm(by);
  if (q.isEmpty) return 0;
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

/// Stable sort by relevance (ties keep their interleaved order).
List<T> rank<T>(
  String query,
  List<T> items,
  (String, String) Function(T) fields,
) {
  final scored = [
    for (var i = 0; i < items.length; i++)
      (items[i], relevance(query, fields(items[i]).$1, fields(items[i]).$2), i),
  ];
  scored.sort((x, y) => x.$2 != y.$2 ? y.$2 - x.$2 : x.$3 - y.$3);
  return [for (final x in scored) x.$1];
}
