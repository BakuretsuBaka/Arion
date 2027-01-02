import 'lyrics.dart';
import 'lrc_files.dart';

/// Nullable time lets the editor distinguish an unassigned line from 00:00.
typedef DraftLine = ({String text, Duration? time});

class LyricsDraft {
  LyricsDraft(Lyrics? lyrics, {this.originalWords})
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
  String? get lrc => !instrumental && complete && ordered
      ? lrcText([for (final l in lines) if (l.time != null) LyricLine(l.time!, l.text)], precise: true)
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
  }

  void setTime(int index, Duration? at) {
    lines[index] = (text: lines[index].text, time: at);
    timingEdited = true;
  }

  void clearTimes() {
    lines = [for (final l in lines) (text: l.text, time: null)];
    timingEdited = true;
  }

  int next(int after) {
    for (var i = after + 1; i < lines.length; i++) {
      if (lines[i].text.trim().isNotEmpty) return i;
    }
    return lines.length;
  }
}
