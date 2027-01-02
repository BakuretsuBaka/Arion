import 'dart:convert';

import 'lyrics.dart';
import 'lrc_files.dart';

/// Nullable time lets the editor distinguish an unassigned line from 00:00.
typedef DraftLine = ({String text, Duration? time});

class LyricsDraft {
  LyricsDraft(Lyrics? lyrics, {this.originalWords, this.shift = Duration.zero})
      : lines = lyrics?.synced != null
            ? [for (final l in lyrics!.synced!) (text: l.text, time: l.time)]
            : [for (final l in (lyrics?.plain ?? '').split('\n')) (text: l.trimRight(), time: null)],
        instrumental = lyrics?.instrumental ?? false {
    _original = List.of(lines);
    _originalInstrumental = instrumental;
  }

  final String? originalWords;
  late final List<DraftLine> _original;
  late final bool _originalInstrumental;
  List<DraftLine> lines;
  bool instrumental;
  bool timingEdited = false;

  /// Your earlier or later adjustment of these lyrics, which the times in
  /// [lines] don't include yet. Changing a timestamp makes it part of them all,
  /// since saved timing replaces the adjustment.
  Duration shift;

  Duration _shifted(Duration at) => at + shift < Duration.zero ? Duration.zero : at + shift;

  /// When line [index] is heard.
  Duration? timeOf(int index) => switch (lines[index].time) {
    final at? => _shifted(at),
    null => null,
  };

  /// The line heard at [at]: the last to have started.
  int lineAt(Duration at) {
    var found = -1;
    Duration? latest;
    for (var i = 0; i < lines.length; i++) {
      final time = timeOf(i);
      if (time == null || time > at || lines[i].text.trim().isEmpty) continue;
      if (latest == null || time >= latest) (found, latest) = (i, time);
    }
    return found;
  }

  void _takeShift() {
    if (shift == Duration.zero) return;
    lines = [for (var i = 0; i < lines.length; i++) (text: lines[i].text, time: timeOf(i))];
    shift = Duration.zero;
  }

  String get text => lines.map((l) => l.text).join('\n');
  String get plain => text.trim();
  int get total => lines.where((l) => l.text.trim().isNotEmpty).length;
  int get timed => lines.where((l) => l.text.trim().isNotEmpty && l.time != null).length;
  bool get hasTimes => lines.any((l) => l.time != null);
  bool get complete => total > 0 && total == timed;
  bool get ordered {
    Duration? last;
    for (final l in lines) {
      final at = l.time;
      if (at == null) continue;
      if (at.isNegative || (last != null && at < last)) return false;
      last = at;
    }
    return true;
  }

  bool fits(Duration? length) => length == null || length <= Duration.zero ||
      lines.every((l) => l.time == null || l.time! <= length);

  bool get unchanged => instrumental == _originalInstrumental &&
      lines.length == _original.length &&
      List.generate(lines.length, (i) => lines[i] == _original[i]).every((v) => v);
  bool get losesWords => originalWords != null && !unchanged;
  String? get words => unchanged && !instrumental ? originalWords : null;
  String? get lrc => _lrc((at) => at);

  /// [lrc] with the times as they are heard, for a file or to publish.
  String? get heardLrc => _lrc(_shifted);

  String? _lrc(Duration Function(Duration) time) => !instrumental && complete && ordered
      ? lrcText([for (final l in lines) if (l.time != null) LyricLine(time(l.time!), l.text)], precise: true)
      : null;

  /// Keep exact prefix/suffix matches when a line is inserted or removed,
  /// and keep a corrected line's time for same-length edits. Unmatched new
  /// lines in insertions/replacements are left untimed rather than guessed.
  void replaceText(String text) {
    final newText = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
    final old = lines;
    var start = 0, end = 0;
    while (start < old.length && start < newText.length && old[start].text == newText[start]) {
      start++;
    }
    while (end < old.length - start && end < newText.length - start &&
        old[old.length - end - 1].text == newText[newText.length - end - 1]) {
      end++;
    }
    final sameLength = old.length == newText.length;
    lines = [
      ...old.take(start),
      for (var i = start; i < newText.length - end; i++)
        (text: newText[i], time: sameLength ? old[i].time : null),
      ...old.skip(old.length - end),
    ];
  }

  void importLrc(List<LyricLine> value) {
    lines = [for (final l in value) (text: l.text, time: l.time)];
    instrumental = false;
    timingEdited = true;
    shift = Duration.zero;
  }

  void setTime(int index, Duration? at) {
    _takeShift();
    lines[index] = (text: lines[index].text, time: at);
    timingEdited = true;
  }

  void clearTimes() {
    lines = [for (final l in lines) (text: l.text, time: null)];
    timingEdited = true;
    shift = Duration.zero;
  }

  /// A time earlier than one above it, which keeps the lyrics from syncing.
  bool outOfOrder(int index) {
    final at = lines[index].time;
    return at != null && lines.take(index).any((l) => l.time != null && l.time! > at);
  }

  /// All timestamps earlier or later, for taps that all came late.
  void shiftAll(Duration by, {Duration? length}) {
    _takeShift();
    Duration moved(Duration at) {
      final to = at + by < Duration.zero ? Duration.zero : at + by;
      return length != null && length > Duration.zero && to > length ? length : to;
    }
    lines = [for (final l in lines) (text: l.text, time: l.time == null ? null : moved(l.time!))];
    timingEdited = true;
  }

  /// The timing as it is now, to go back to.
  ({List<DraftLine> lines, Duration shift, bool edited}) get timing =>
      (lines: List.of(lines), shift: shift, edited: timingEdited);
  set timing(({List<DraftLine> lines, Duration shift, bool edited}) was) {
    lines = List.of(was.lines);
    shift = was.shift;
    timingEdited = was.edited;
  }

  /// The edit so far, to go on with another time.
  String encode() => jsonEncode({
    'instrumental': instrumental,
    'shift': shift.inMilliseconds,
    'edited': timingEdited,
    'lines': [for (final l in lines) [l.text, l.time?.inMilliseconds]],
  });

  /// Takes up an edit [encode] kept; false, changing nothing, if it can't.
  bool restore(String kept) {
    try {
      final j = jsonDecode(kept) as Map<String, dynamic>;
      final read = <DraftLine>[
        for (final l in j['lines'] as List)
          (text: (l as List)[0] as String, time: l[1] == null ? null : Duration(milliseconds: l[1] as int)),
      ];
      final was = (lines: read, shift: Duration(milliseconds: j['shift'] as int), edited: j['edited'] as bool);
      instrumental = j['instrumental'] as bool;
      timing = was;
      return true;
    } catch (_) {
      return false;
    }
  }

  int next(int after) {
    for (var i = after + 1; i < lines.length; i++) {
      if (lines[i].text.trim().isNotEmpty) return i;
    }
    return lines.length;
  }
}
