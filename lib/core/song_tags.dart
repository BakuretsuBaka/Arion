/// The labels uploaders put on their own songs ("dreampop", "chill"), as the
/// source listed them. Kept for this run.
class SongTags {
  static final _known = <String, List<String>>{};

  /// [values] are strings or lists of them; SoundCloud packs its tags into
  /// one string, quoting those of several words, and others use commas.
  static void remember(String id, Iterable<Object?> values) {
    final tags = <String>[];
    void add(String s) {
      final tag = s.trim().replaceFirst(RegExp(r'^#'), '');
      // "key:value" tags are for machines.
      if (tag.length > 1 && tag.length <= 30 && !tag.contains(':') && !tags.any((t) => t.toLowerCase() == tag.toLowerCase())) tags.add(tag);
    }

    for (final value in values) {
      if (value is List) {
        for (final v in value) {
          if (v is String) add(v);
        }
      } else if (value is String) {
        value.split(',').forEach(add);
      }
    }
    if (tags.isEmpty) return;
    _known.remove(id);
    _known[id] = tags.take(12).toList();
    if (_known.length > 3000) _known.remove(_known.keys.first);
  }

  static List<String> soundCloud(Object? tagList) => tagList is! String
      ? const []
      : [for (final m in RegExp(r'"([^"]+)"|(\S+)').allMatches(tagList)) m[1] ?? m[2]!];

  /// The most common among the songs named, first come first on a tie.
  static List<String> of(Iterable<String> ids, {int most = 8}) {
    final counts = <String, (String, int)>{};
    for (final id in ids) {
      for (final tag in _known[id] ?? const <String>[]) {
        final key = tag.toLowerCase();
        counts[key] = (counts[key]?.$1 ?? tag, (counts[key]?.$2 ?? 0) + 1);
      }
    }
    final sorted = counts.values.toList();
    final order = {for (var i = 0; i < sorted.length; i++) sorted[i].$1: i};
    sorted.sort((a, b) => a.$2 != b.$2 ? b.$2.compareTo(a.$2) : order[a.$1]!.compareTo(order[b.$1]!));
    return [for (final (tag, _) in sorted.take(most)) tag];
  }
}
