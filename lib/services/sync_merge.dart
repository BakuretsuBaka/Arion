import 'dart:convert';

/// A device's library as flat entries ("like:id", "plsong:list|id", …), so two
/// of them can be merged entry by entry.
typedef SyncState = Map<String, Object?>;

final _fileId = RegExp(r'file:([a-f0-9]{64})');

bool _same(Object? a, Object? b) => jsonEncode(a) == jsonEncode(b);

/// Merges what two devices have, given what both had after their last sync:
/// whatever one side changed, added or removed since then wins. Where both
/// changed the same entry, the newer one does, and a change beats a removal.
SyncState merge3(SyncState base, SyncState mine, SyncState theirs) {
  final out = SyncState();
  for (final key in {...base.keys, ...mine.keys, ...theirs.keys}) {
    final was = base[key];
    var a = mine[key], b = theirs[key];
    // Chosen lyrics and rejected suggestions are never removed (a choice taken
    // back stays as an empty one): a side without one doesn't know of it, such
    // as an older Arion.
    if (key.startsWith('lyrics:') || key.startsWith('smartno:')) {
      a ??= was ?? b;
      b ??= was ?? a;
    }
    final Object? result;
    if (_same(a, b)) {
      result = a;
    } else if (_same(a, was)) {
      result = b;
    } else if (_same(b, was)) {
      result = a;
    } else if (a is Map && b is Map && a['at'] == null && (was == null || was is Map)) {
      // A record of fields (a playlist: name, pin, folder…): each field is
      // merged on its own, so a rename here and a pin there both stay.
      result = _fields(was as Map?, a, b);
    } else if (a case {'at': final int x}) {
      result = b is Map && b['at'] is int && b['at'] as int > x ? b : a;
    } else {
      result = a ?? b;
    }
    if (result != null) out[key] = result;
  }
  return out;
}

Map<String, Object?> _fields(Map? was, Map a, Map b) {
  final out = <String, Object?>{};
  for (final key in {...?was?.keys, ...a.keys, ...b.keys}) {
    final before = was?[key], x = a[key], y = b[key];
    // What one side changed wins; if both did, this side's.
    final value = _same(x, y) ? x : (_same(x, before) ? y : x);
    out['$key'] = value;
  }
  return out;
}

/// Entries about songs this device doesn't have the file for (or didn't at the
/// last sync) stay as they were: not having them is not removing them.
///
/// A file that an online song stands in for here is in the sets as
/// “link:” and the file: it can be liked and listed, but its tags and links aren't
/// this device's to change. That song's own id is there as “behind:” and the id, as
/// what is said of the song itself is missing here meanwhile.
SyncState keepMissing(SyncState state, SyncState base, Set<String> has, Set<String> had) {
  final anyBehind = has.followedBy(had).any((x) => x.startsWith('behind:'));
  bool behind(String id) => has.contains('behind:$id') || had.contains('behind:$id');
  bool missing(String id) {
    final match = _fileId.firstMatch(id);
    if (match == null) {
      return anyBehind && (behind(id) || behind(id.substring(id.indexOf(':') + 1)) || behind(id.substring(id.indexOf('|') + 1)));
    }
    final file = match[1]!;
    final whole = id.startsWith('links:') || id.startsWith('filetags:');
    bool known(Set<String> files) => files.contains(file) || !whole && files.contains('link:$file');
    return !known(has) || !known(had);
  }

  final out = SyncState.of(state);
  for (final MapEntry(:key, :value) in base.entries) {
    if (missing(key)) {
      out[key] = value;
    } else if (value is List) {
      // A song order: put the missing songs back where they were.
      if (!value.any((id) => id is String && missing(id))) continue;
      final list = [...(out[key] as List? ?? const [])];
      final at = <Object?, int>{};
      for (var i = 0; i < list.length; i++) {
        at.putIfAbsent(list[i], () => i);
      }
      // Where each missing song goes: after the song before it that is here.
      final inserts = <int, List<Object?>>{};
      var after = 0;
      for (final id in value) {
        final i = at[id];
        if (i != null) {
          after = i + 1;
        } else if (id is String && missing(id)) {
          (inserts[after] ??= []).add(id);
        }
      }
      final merged = [
        for (var i = 0; i <= list.length; i++) ...[...?inserts[i], if (i < list.length) list[i]],
      ];
      if (merged.isNotEmpty) out[key] = merged;
    } else if (value case {'at': final int at}) {
      // Same play, seen with fewer files.
      if (out[key] case {'at': final int now} when now == at) out[key] = value;
    }
  }
  return out;
}
