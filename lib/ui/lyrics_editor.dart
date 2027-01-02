import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import '../core/track.dart';
import '../l10n/tr.dart';
import '../services/lyrics.dart';
import '../services/lyrics_draft.dart';
import '../services/lyrics_publish.dart';
import '../services/player.dart';
import '../services/save_as.dart';
import '../services/settings.dart';
import 'lyrics_view.dart';
import 'widgets/playback_position.dart';

/// Edits the original recording, even when opened from a remix.
class LyricsEditorPage extends StatefulWidget {
  const LyricsEditorPage({super.key, required this.track});
  final Track track;

  @override
  State<LyricsEditorPage> createState() => _LyricsEditorPageState();
}

String _stamp(Duration at) => '${at.inMinutes.toString().padLeft(2, '0')}:${(at.inSeconds % 60).toString().padLeft(2, '0')}.${(at.inMilliseconds % 1000).toString().padLeft(3, '0')}';

Duration? _parseTime(String text) {
  final fields = text.trim().replaceAll(',', '.').split(':');
  if (fields.length > 2) return null;
  final minutes = fields.length == 2 ? int.tryParse(fields.first) : 0;
  final seconds = double.tryParse(fields.last);
  if (minutes == null || minutes < 0 || seconds == null || !seconds.isFinite || seconds < 0 ||
      (fields.length == 2 && seconds >= 60) || minutes * 60 + seconds > 60000) {
    return null;
  }
  return Duration(milliseconds: ((minutes * 60 + seconds) * 1000).round());
}

enum _View { text, sync, preview }

class _LyricsEditorPageState extends State<LyricsEditorPage> {
  final _text = TextEditingController();
  final _scroll = ScrollController();
  final _syncFocus = FocusNode();
  LyricsDraft? _draft;
  Object? _loadError;
  _View _view = _View.text;
  final _previewKeys = <int, GlobalKey>{};
  /// The line the preview has scrolled to, and when you last scrolled it.
  int _previewed = -2;
  DateTime _scrolledAt = DateTime(2000);
  bool _busy = false, _asking = false;
  int _selected = 0;
  ({Lyrics? lyrics, String? words})? _source;
  /// Timing before each change, and the line that was chosen then.
  final _undo = <(({List<DraftLine> lines, Duration shift, bool edited}), int)>[];
  /// Slower playback while syncing; 1 is your own speed.
  double _speed = 1;
  PlayerService? _player;
  int _followed = -1;
  /// A line tapped is played from a little before it, to hear it come.
  static const _leadIn = Duration(seconds: 2);
  Track get _track => widget.track;
  bool get _dirty => _draft != null && !_draft!.unchanged;
  bool get _compact => MediaQuery.sizeOf(context).width < 600;
  double get _rowHeight => _compact
      ? 76.0 * (MediaQuery.textScalerOf(context).scale(16) / 16).clamp(1.0, double.infinity)
      : 68.0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _player = context.read<PlayerService>();
  }

  /// Every change is kept until it is saved or discarded, so leaving, or the
  /// app closing, loses nothing.
  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    final draft = _draft;
    if (draft != null) context.read<SettingsService>().keepLyricsDraft(_track.id, draft.unchanged ? null : draft.encode());
  }

  LyricsDraft _fresh() => LyricsDraft(_source!.lyrics, originalWords: _source!.words,
      shift: context.read<LyricsService>().shiftOf(_track));

  void _discardKept() {
    if (!mounted) return;
    setState(() {
      _draft = _fresh();
      _text.text = _draft!.text;
      _selected = _first(_draft!);
      _undo.clear();
    });
  }

  Future<void> _load() async {
    try {
      final source = await context.read<LyricsService>().forEditing(_track);
      if (!mounted) return;
      _source = source;
      final draft = _fresh();
      final kept = context.read<SettingsService>().lyricsDraft(_track.id);
      final restored = kept != null && draft.restore(kept) && !draft.unchanged;
      setState(() {
        _draft = draft;
        _text.text = draft.text;
        _selected = _first(draft);
        _loadError = null;
      });
      if (restored) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('Your unfinished edit is back.')),
          persist: false,
          action: SnackBarAction(label: tr('Discard'), onPressed: _discardKept),
        ));
      }
    } catch (e) {
      if (mounted) setState(() => _loadError = e);
    }
  }

  int _first(LyricsDraft draft) {
    final missing = draft.lines.indexWhere((l) => l.text.trim().isNotEmpty && l.time == null);
    return missing >= 0 ? missing : 0;
  }

  @override
  void dispose() {
    if (_speed != 1) unawaited(_player?.practiseAt(null));
    _text.dispose();
    _scroll.dispose();
    _syncFocus.dispose();
    super.dispose();
  }

  bool _sameRecording(PlayerService player) {
    final t = player.current;
    if (t == null || t.isRadio || t.isPodcast) return false;
    return (t.remix == null ? t : player.user.sourceOf(t)).id == _track.id;
  }

  bool _canCapture(PlayerService player) {
    if (!_sameRecording(player) || player.duration <= Duration.zero || player.buffering) return false;
    final fx = player.current?.remix?.fx;
    // A cut does not contain all of the original recording.
    return fx == null || (fx.trimStart == Duration.zero && fx.trimEnd == null);
  }

  Duration? _duration(PlayerService player) {
    if (_canCapture(player)) return player.sourcePosition(player.duration);
    return _track.duration;
  }

  void _say(String message) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<bool> _confirm(String title, String message, String action) async {
    if (!mounted) return false;
    return await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title), content: Text(message),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(action)),
        ],
      ),
    ) ?? false;
  }

  Future<void> _leave() async {
    if (_busy || _asking) return;
    if (!_dirty) {
      Navigator.pop(context);
      return;
    }
    _asking = true;
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('Unsaved changes')),
        content: Text(tr('Keep them to go on later, or discard them.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
          TextButton(onPressed: () => Navigator.pop(context, true), child: Text(tr('Discard'))),
          FilledButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Keep for later'))),
        ],
      ),
    );
    _asking = false;
    if (discard == null || !mounted) return;
    if (discard) context.read<SettingsService>().keepLyricsDraft(_track.id, null);
    Navigator.pop(context);
  }

  void _changeText(String value) {
    final draft = _draft!;
    setState(() {
      draft.replaceText(value);
      _selected = _first(draft);
      // Lines may have moved: old timing no longer fits them.
      _undo.clear();
    });
  }

  void _show(_View view) {
    FocusScope.of(context).unfocus();
    setState(() {
      _view = view;
      _previewed = -2;
      if (view == _View.sync && _selected >= _draft!.lines.length) _selected = _first(_draft!);
    });
    if (view == _View.sync) _scrollToSelected();
    if (view != _View.text) {
      WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted && _view != _View.text) _syncFocus.requestFocus(); });
    }
  }

  /// From the preview to the line that sounds wrong there.
  void _fix(int line) {
    setState(() => _selected = line < 0 ? 0 : line);
    _show(_View.sync);
    _select(_selected);
  }

  void _scrollToSelected() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final target = (_selected * _rowHeight - _scroll.position.viewportDimension * .3)
          .clamp(0.0, _scroll.position.maxScrollExtent).toDouble();
      _scroll.animateTo(target, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
    });
  }

  void _select(int i) {
    setState(() => _selected = i);
    final at = _draft!.timeOf(i);
    final player = context.read<PlayerService>();
    if (at == null || !_canCapture(player)) return;
    final from = at > _leadIn ? at - _leadIn : Duration.zero;
    player.seek(player.fromSourcePosition(from)).ignore();
  }

  void _capture() {
    final draft = _draft;
    final player = context.read<PlayerService>();
    if (_busy || draft == null || draft.instrumental || !_canCapture(player) || _selected >= draft.lines.length) return;
    setState(() {
      _mark();
      draft.setTime(_selected, player.sourcePosition(player.position));
      _selected = draft.next(_selected);
    });
    _scrollToSelected();
  }

  void _nudge(int milliseconds) {
    final draft = _draft;
    if (_busy || draft == null || _selected >= draft.lines.length) return;
    final at = draft.timeOf(_selected);
    if (at == null) return;
    final duration = _duration(context.read<PlayerService>());
    var next = at + Duration(milliseconds: milliseconds);
    if (next.isNegative) next = Duration.zero;
    if (duration != null && duration > Duration.zero && next > duration) next = duration;
    if (next != at) {
      setState(() {
        _mark();
        draft.setTime(_selected, next);
      });
    }
  }

  /// Before a timing change, for Undo.
  void _mark() {
    _undo.add((_draft!.timing, _selected));
    if (_undo.length > 200) _undo.removeAt(0);
  }

  void _undoLast() {
    if (_busy || _undo.isEmpty) return;
    final (timing, selected) = _undo.removeLast();
    // Hear the line again before tapping it anew.
    final retake = _draft!.timeOf(selected);
    setState(() {
      _draft!.timing = timing;
      _selected = selected;
    });
    final player = context.read<PlayerService>();
    final from = retake ?? (selected > 0 && selected <= _draft!.lines.length ? _draft!.timeOf(selected - 1) : null);
    if (from != null && _canCapture(player)) {
      player.seek(player.fromSourcePosition(from > _leadIn ? from - _leadIn : Duration.zero)).ignore();
    }
    _scrollToSelected();
  }

  void _slower() {
    final speed = _speed == 1 ? 0.75 : _speed == 0.75 ? 0.5 : 1.0;
    setState(() => _speed = speed);
    unawaited(_player?.practiseAt(speed == 1 ? null : speed));
  }

  Future<void> _shiftAll() async {
    final draft = _draft!;
    final by = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(tr('Shift all timestamps')),
        children: [
          for (final ms in const [-500, -200, -100, 100, 200, 500])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, ms),
              child: Text(tr(ms < 0 ? '{0} s earlier' : '{0} s later', [ms.abs() / 1000])),
            ),
        ],
      ),
    );
    if (!mounted || by == null) return;
    final length = _duration(context.read<PlayerService>());
    setState(() {
      _mark();
      draft.shiftAll(Duration(milliseconds: by), length: length);
    });
  }

  /// With every line tapped, the list goes along with the song, as a preview.
  void _follow(int line) {
    if (line == _followed) return;
    _followed = line;
    if (line < 0 || _selected < _draft!.lines.length) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final target = (line * _rowHeight - _scroll.position.viewportDimension * .3)
          .clamp(0.0, _scroll.position.maxScrollExtent).toDouble();
      _scroll.animateTo(target, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
    });
  }

  Future<void> _editTime(int i) async {
    final draft = _draft!;
    final compact = _compact;
    final result = await showDialog<({Duration? time})>(
      context: context,
      builder: (_) => _LineTimestampDialog(time: draft.timeOf(i), compact: compact),
    );
    if (mounted && result != null) {
      setState(() {
        _mark();
        draft.setTime(i, result.time);
      });
    }
  }

  Future<void> _import() async {
    try {
      final picked = await FilePicker.pickFile(type: FileType.any, dialogTitle: tr('Import lyrics'));
      if (picked == null || !mounted) return;
      final length = await picked.length();
      if (!const ['.lrc', '.txt'].contains(p.extension(picked.name).toLowerCase()) ||
          (length != null && length > 1024 * 1024)) {
        _say(tr('Choose an .lrc or .txt file up to 1 MB.'));
        return;
      }
      final bytes = await picked.readAsBytes();
      if (bytes.length > 1024 * 1024) {
        _say(tr('Choose an .lrc or .txt file up to 1 MB.'));
        return;
      }
      final text = utf8.decode(bytes, allowMalformed: true).replaceFirst('\uFEFF', '');
      if (!mounted) return;
      if (text.length >= 500000) {
        _say(tr('Lyrics are too long.'));
        return;
      }
      final parsed = Lyrics.parseLrc(text);
      if (p.extension(picked.name).toLowerCase() == '.lrc' && parsed.isEmpty) {
        _say(tr('No timestamps found in this LRC file.'));
        return;
      }
      final draft = _draft!;
      if (draft.plain.isNotEmpty && !await _confirm(tr('Replace lyrics?'), tr('Importing replaces the current draft.'), tr('Replace'))) return;
      if (!mounted) return;
      setState(() {
        if (parsed.isNotEmpty) {
          draft.importLrc(parsed);
        } else {
          draft.clearTimes();
          draft.replaceText(text);
          draft.instrumental = false;
        }
        _text.text = draft.text;
        _selected = _first(draft);
        _undo.clear();
      });
    } catch (_) {
      _say(tr('Could not import lyrics.'));
    }
  }

  Future<void> _export() async {
    final draft = _draft!;
    final lrc = draft.heardLrc;
    if (draft.instrumental || draft.plain.isEmpty) return;
    final format = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(tr('Export lyrics')),
        children: [
          SimpleDialogOption(onPressed: () => Navigator.pop(context, 'txt'), child: const Text('TXT')),
          if (lrc != null) SimpleDialogOption(onPressed: () => Navigator.pop(context, 'lrc'), child: const Text('LRC')),
        ],
      ),
    );
    if (!mounted || format == null) return;
    Directory? temp;
    try {
      temp = await (await getTemporaryDirectory()).createTemp('arion-lyrics-');
      var name = _track.title.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();
      if (name.isEmpty) name = 'lyrics';
      if (name.length > 150) name = name.substring(0, 150);
      final file = File(p.join(temp.path, '$name.$format'));
      await file.writeAsString(format == 'lrc' ? lrc! : draft.plain);
      if (await saveFileAs(file.path, name: p.basename(file.path))) _say(tr('Lyrics exported.'));
    } catch (_) {
      _say(tr('Could not export lyrics.'));
    } finally {
      if (temp != null) {
        try { await temp.delete(recursive: true); } catch (_) {}
      }
    }
  }

  bool _validContent(LyricsDraft draft) => draft.instrumental || (draft.plain.isNotEmpty && draft.plain.length < 500000);

  Future<void> _save() async {
    final draft = _draft!;
    if (_busy || !_validContent(draft)) return;
    final duration = _duration(context.read<PlayerService>());
    final synced = draft.instrumental || !draft.fits(duration) ? null : draft.lrc;
    if (draft.losesWords && !await _confirm(tr('Word-by-word timing'), tr('This edit will replace the old word timing with line timing.'), tr('Continue'))) return;
    if (!mounted) return;
    if (!draft.instrumental && draft.hasTimes && synced == null &&
        !await _confirm(tr('Save plain lyrics?'), tr('Some timestamps are missing, out of order or outside the recording. Only the text will be saved; your timing is kept for when you go on.'), tr('Save plain lyrics'))) {
      return;
    }
    if (!mounted) return;
    setState(() => _busy = true);
    final settings = context.read<SettingsService>();
    // Timing that couldn't be saved with the text isn't thrown away.
    final unfinished = !draft.instrumental && draft.hasTimes && synced == null ? draft.encode() : null;
    try {
      await context.read<LyricsService>().saveCustom(_track,
        plain: draft.instrumental ? '' : draft.plain,
        lrc: synced, words: synced == null ? null : draft.words,
        instrumental: draft.instrumental, resetShift: draft.timingEdited);
      settings.keepLyricsDraft(_track.id, unfinished);
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(() => _busy = false);
        _say(tr('Could not save lyrics.'));
      }
    }
  }

  Future<void> _publish() async {
    final draft = _draft!;
    final service = context.read<LyricsService>();
    if (service.offline || !_validContent(draft)) return;
    final duration = _duration(context.read<PlayerService>());
    final success = await showDialog<bool>(
      context: context, barrierDismissible: false,
      builder: (_) => _PublishLyricsDialog(track: _track, duration: duration,
        plain: draft.plain, synced: draft.fits(duration) ? draft.heardLrc : null,
        instrumental: draft.instrumental, hadWordTiming: draft.originalWords != null),
    );
    if (success == true) _say(tr('Lyrics published to LRCLIB.'));
  }

  /// Puts this song back on, in the queue it is in if it still is.
  void _play(PlayerService player) {
    final at = player.queue.indexWhere((t) => t.id == _track.id && t.remix == null);
    unawaited(at >= 0 ? player.jumpTo(at) : player.playOne(_track));
  }

  Widget _heard(bool heard) => heard
      ? Icon(Icons.graphic_eq_rounded, size: 20, color: Theme.of(context).colorScheme.primary, semanticLabel: tr('Playing'))
      : const SizedBox(width: 20);

  Widget _textEditor(LyricsDraft draft) => Column(children: [
    Expanded(child: Padding(
      padding: const EdgeInsets.all(16),
      child: TextField(
        controller: _text, enabled: !draft.instrumental && !_busy,
        onChanged: _changeText, maxLines: null, expands: true,
        textAlignVertical: TextAlignVertical.top,
        decoration: InputDecoration(border: const OutlineInputBorder(), hintText: tr('Enter or paste lyrics')),
      ),
    )),
    Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Text(tr('{0} of {1} lines synchronized', [draft.timed, draft.total])),
        TextButton.icon(onPressed: _busy ? null : _import, icon: const Icon(Icons.file_upload_outlined), label: Text(tr('Import lyrics'))),
      ]),
    ),
    CheckboxListTile(
      value: draft.instrumental, title: Text(tr('Mark as instrumental')),
      onChanged: _busy ? null : (v) => setState(() => draft.instrumental = v ?? false),
    ),
  ]);

  Widget _compactLine(DraftLine line, Duration? time, int index, bool selected, bool heard) {
    final wrong = _draft!.outOfOrder(index);
    final scheme = Theme.of(context).colorScheme;
    return Semantics(selected: selected, child: Material(
      color: selected ? scheme.surfaceContainerHigh : Colors.transparent,
      child: InkWell(
        onTap: _busy ? null : () => _select(index),
        child: Row(children: [
          Container(width: 3, color: selected ? scheme.primary : Colors.transparent),
          Expanded(child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(line.text.isEmpty ? '♪' : line.text,
                maxLines: 2, overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  color: scheme.onSurface, fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                )),
              const SizedBox(height: 2),
              Text(time == null ? '—' : _stamp(time),
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: wrong ? scheme.error : scheme.onSurfaceVariant, fontFeatures: const [FontFeature.tabularFigures()],
                )),
            ]),
          )),
          _heard(heard),
          const SizedBox(width: 8),
        ]),
      ),
    ));
  }

  Widget _compactTiming(LyricsDraft draft) {
    final selected = _selected < draft.lines.length;
    final at = selected ? draft.timeOf(_selected) : null;
    final style = TextButton.styleFrom(
      foregroundColor: Theme.of(context).colorScheme.onSurface,
      minimumSize: const Size(0, 48), padding: const EdgeInsets.symmetric(horizontal: 4),
    );
    Widget adjust(String text, String tooltip, int milliseconds) => Expanded(child: Tooltip(
      message: tooltip,
      child: TextButton(
        style: style,
        onPressed: !_busy && at != null ? () => _nudge(milliseconds) : null,
        child: Text(text),
      ),
    ));
    return Row(children: [
      adjust('−100 ms', tr('Move timestamp earlier by 100 ms'), -100),
      Expanded(flex: 2, child: Tooltip(
        message: tr('Line timestamp'),
        child: TextButton.icon(
          style: style,
          onPressed: !_busy && selected ? () => _editTime(_selected) : null,
          icon: const Icon(Icons.edit_outlined, size: 18),
          label: Text(at == null ? '—' : _stamp(at),
            style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()])),
        ),
      )),
      adjust('+100 ms', tr('Move timestamp later by 100 ms'), 100),
    ]);
  }

  List<Widget> _notPlaying(PlayerService player) => [
    Padding(padding: const EdgeInsets.all(12), child: Text(tr('Play the full original recording to synchronize its lyrics.'))),
    // Not while it is only loading: then it is on its way.
    if (!_sameRecording(player) || player.current?.remix != null)
      TextButton.icon(onPressed: _busy ? null : () => _play(player), icon: const Icon(Icons.play_arrow_rounded), label: Text(tr('Play this song'))),
  ];

  Widget _transport(PlayerService player) => Row(children: [
    IconButton(tooltip: tr('Rewind 5 seconds'), onPressed: () => player.seek(player.position - const Duration(seconds: 5)), icon: const Icon(Icons.replay_5_rounded)),
    const Expanded(child: PlaybackSeekBar(compact: true)),
    IconButton(tooltip: tr('Forward 5 seconds'), onPressed: () => player.seek(player.position + const Duration(seconds: 5)), icon: const Icon(Icons.forward_5_rounded)),
    IconButton.filled(tooltip: player.playing ? tr('Pause') : tr('Play'), onPressed: player.toggle, icon: Icon(player.playing ? Icons.pause_rounded : Icons.play_arrow_rounded)),
  ]);

  Widget _speedButton(bool canCapture) => Tooltip(
    message: tr('Slower while you sync'),
    child: TextButton.icon(onPressed: canCapture ? _slower : null,
        icon: const Icon(Icons.speed_rounded), label: Text('${_speed == 1 ? 1 : _speed}×')),
  );

  void _followPreview(int line) {
    if (line == _previewed) return;
    final first = _previewed == -2;
    _previewed = line;
    // Time to look back or ahead before it follows again.
    if (!first && DateTime.now().difference(_scrolledAt) < const Duration(seconds: 4)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final at = _previewKeys[line < 0 ? 0 : line]?.currentContext;
      if (at != null && at.mounted) {
        Scrollable.ensureVisible(at, alignment: .35, duration: Duration(milliseconds: first ? 0 : 300), curve: Curves.easeOut);
      }
    });
  }

  /// The lyrics as the lyrics screen will show them, with the song.
  Widget _preview(LyricsDraft draft, PlayerService player) {
    final canCapture = _canCapture(player);
    final scheme = Theme.of(context).colorScheme;
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.space): () { if (canCapture) player.toggle(); }},
      child: Focus(focusNode: _syncFocus, autofocus: true, child: PlaybackPosition<int>(
        project: (at) => canCapture ? draft.lineAt(player.sourcePosition(at)) : -1,
        builder: (context, heard) {
          _followPreview(heard);
          return Column(children: [
            if (!canCapture) ..._notPlaying(player),
            if (draft.lrc == null)
              Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text(
                tr('Not every line is timed and in order yet, so saving would keep only the text.'),
                style: TextStyle(color: scheme.error))),
            Expanded(child: NotificationListener<UserScrollNotification>(
              onNotification: (_) {
                _scrolledAt = DateTime.now();
                return false;
              },
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  for (var i = 0; i < draft.lines.length; i++)
                    if (draft.lines[i].text.trim().isNotEmpty || draft.lines[i].time != null)
                      InkWell(
                        key: _previewKeys[i] ??= GlobalKey(),
                        onTap: !canCapture || draft.timeOf(i) == null ? null : () {
                          _scrolledAt = DateTime(2000);
                          player.seek(player.fromSourcePosition(draft.timeOf(i)!)).ignore();
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Text(
                            draft.lines[i].text.isEmpty ? '♪' : draft.lines[i].text,
                            style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800,
                              color: draft.timeOf(i) == null ? scheme.onSurface.withValues(alpha: .25) : lyricColor(scheme, i, heard)),
                          ),
                        ),
                      ),
                ]),
              ),
            )),
            SafeArea(top: false, child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(children: [
                if (canCapture) _transport(player),
                Row(children: [
                  TextButton.icon(onPressed: canCapture ? () {
                    _scrolledAt = DateTime(2000);
                    player.seek(Duration.zero).ignore();
                    if (!player.playing) player.toggle();
                  } : null, icon: const Icon(Icons.restart_alt_rounded), label: Text(tr('From the start'))),
                  const Spacer(),
                  _speedButton(canCapture),
                ]),
                SizedBox(width: double.infinity, child: OutlinedButton.icon(
                  onPressed: _busy ? null : () => _fix(heard),
                  icon: const Icon(Icons.timer_outlined), label: Text(tr('Fix this line')),
                )),
              ]),
            )),
          ]);
        },
      )),
    );
  }

  Widget _syncEditor(LyricsDraft draft, PlayerService player) {
    final canCapture = _canCapture(player);
    final compact = _compact;
    final scheme = Theme.of(context).colorScheme;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter): _capture,
        const SingleActivator(LogicalKeyboardKey.backspace): _undoLast,
        const SingleActivator(LogicalKeyboardKey.space): () { if (canCapture) player.toggle(); },
      },
      child: Focus(focusNode: _syncFocus, autofocus: true, child: Column(children: [
        if (!canCapture) ..._notPlaying(player),
        if (context.read<LyricsService>().shiftOf(_track) != Duration.zero)
          Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text(tr('Changing timestamps replaces the previous timing adjustment.'))),
        if (draft.total == 0)
          Expanded(child: Center(child: Text(tr('Add the lyrics under Text first.'))))
        else
        Expanded(child: PlaybackPosition<int>(
          project: (at) => canCapture ? draft.lineAt(player.sourcePosition(at)) : -1,
          builder: (context, heard) {
            _follow(heard);
            return ListView.builder(
          controller: _scroll, itemExtent: _rowHeight, itemCount: draft.lines.length,
          itemBuilder: (context, i) {
            final line = draft.lines[i], selected = i == _selected, time = draft.timeOf(i);
            if (compact) return _compactLine(line, time, i, selected, i == heard);
            return ListTile(
              selected: selected, selectedTileColor: scheme.surfaceContainerHigh, selectedColor: scheme.onSurface,
              onTap: _busy ? null : () => _select(i),
              leading: SizedBox(width: 80, child: Text(time == null ? '—' : _stamp(time),
                  style: TextStyle(color: draft.outOfOrder(i) ? scheme.error : null, fontFeatures: const [FontFeature.tabularFigures()]))),
              title: Text(line.text.isEmpty ? '♪' : line.text, maxLines: 2, overflow: TextOverflow.ellipsis),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                _heard(i == heard),
                IconButton(tooltip: tr('Line timestamp'), icon: const Icon(Icons.edit_outlined), onPressed: _busy ? null : () => _editTime(i)),
              ]),
            );
          },
        );
          },
        )),
        SafeArea(top: false, child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(children: [
            if (canCapture) _transport(player),
            if (compact) _compactTiming(draft),
            const SizedBox(height: 8),
            SizedBox(width: double.infinity, height: 52, child: FilledButton.icon(
              onPressed: !_busy && canCapture && !draft.instrumental && _selected < draft.lines.length ? _capture : null,
              icon: const Icon(Icons.timer_outlined), label: Text(tr('Set timestamp & next')),
            )),
            Row(children: [
              TextButton.icon(onPressed: !_busy && _undo.isNotEmpty ? _undoLast : null,
                  icon: const Icon(Icons.undo_rounded), label: Text(tr('Undo'))),
              Expanded(child: Text(tr('{0} of {1} lines synchronized', [draft.timed, draft.total]), textAlign: TextAlign.center)),
              _speedButton(canCapture),
            ]),
          ]),
        )),
      ])),
    );
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final settings = context.watch<SettingsService>();
    final offline = context.select((LyricsService s) => s.offline);
    final draft = _draft;
    final enabled = settings.lyricsEnabled && settings.lyricsEditor;
    return PopScope(
      canPop: !_dirty && !_busy,
      onPopInvokedWithResult: (popped, _) { if (!popped) _leave(); },
      child: Scaffold(
        resizeToAvoidBottomInset: _view == _View.text,
        appBar: AppBar(
          title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tr('Edit lyrics')),
            Text('${_track.title} · ${_track.artist}', maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall),
          ]),
          actions: [
            if (enabled && draft != null) ...[
              TextButton(onPressed: !_busy && _validContent(draft) ? _save : null, child: Text(tr('Save'))),
              PopupMenuButton<String>(
                enabled: !_busy,
                onSelected: (action) async {
                  if (action == 'export') await _export();
                  if (action == 'publish') await _publish();
                  if (action == 'shift') await _shiftAll();
                  if (action == 'clear' && await _confirm(tr('Clear timestamps?'), tr('The text will be kept.'), tr('Clear')) && mounted) {
                    setState(() { _mark(); draft.clearTimes(); _selected = _first(draft); });
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(value: 'export', enabled: !draft.instrumental && draft.plain.isNotEmpty, child: Text(tr('Export lyrics'))),
                  PopupMenuItem(value: 'shift', enabled: draft.hasTimes, child: Text(tr('Shift all timestamps'))),
                  PopupMenuItem(value: 'clear', enabled: draft.hasTimes, child: Text(tr('Clear timestamps'))),
                  PopupMenuItem(value: 'publish', enabled: !offline && _validContent(draft), child: Text(tr('Publish to LRCLIB'))),
                ],
              ),
            ],
          ],
        ),
        body: !enabled ? Center(child: Text(tr('Lyrics editor is disabled.'))) : draft == null
            ? Center(child: _loadError == null ? const CircularProgressIndicator() : TextButton(onPressed: () { setState(() => _loadError = null); _load(); }, child: Text(tr('Try again'))))
            : Center(child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 800),
                child: Column(children: [
                  Padding(padding: const EdgeInsets.all(8), child: SegmentedButton<_View>(
                    segments: [
                      ButtonSegment(value: _View.text, label: Text(tr('Text')), icon: const Icon(Icons.notes_rounded)),
                      ButtonSegment(value: _View.sync, enabled: !draft.instrumental, label: Text(tr('Sync')), icon: const Icon(Icons.timer_outlined)),
                      ButtonSegment(value: _View.preview, enabled: !draft.instrumental && draft.hasTimes, label: Text(tr('Preview')), icon: const Icon(Icons.visibility_outlined)),
                    ],
                    // No tick: three don't fit a phone with it.
                    showSelectedIcon: false,
                    selected: {draft.instrumental ? _View.text : _view}, onSelectionChanged: _busy ? null : (value) => _show(value.first),
                  )),
                  if (_busy) const LinearProgressIndicator(),
                  Expanded(child: switch (draft.instrumental ? _View.text : _view) {
                    _View.text => _textEditor(draft),
                    _View.sync => _syncEditor(draft, player),
                    _View.preview => _preview(draft, player),
                  }),
                ]),
              )),
      ),
    );
  }
}

/// The precise input is optional on mobile: use a decimal seconds keyboard
/// that can enter any timestamp, without requiring the unavailable colon key.
class _LineTimestampDialog extends StatefulWidget {
  const _LineTimestampDialog({required this.time, required this.compact});
  final Duration? time;
  final bool compact;

  @override
  State<_LineTimestampDialog> createState() => _LineTimestampDialogState();
}

class _LineTimestampDialogState extends State<_LineTimestampDialog> {
  late final _controller = TextEditingController(text: widget.time == null ? '' :
      widget.compact ? (widget.time!.inMilliseconds / 1000).toStringAsFixed(3) : _stamp(widget.time!));

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final parsed = _parseTime(_controller.text);
    return AlertDialog(
      title: Text(tr('Line timestamp')),
      content: TextField(
        controller: _controller, autofocus: true,
        keyboardType: widget.compact ? const TextInputType.numberWithOptions(decimal: true) : TextInputType.text,
        decoration: InputDecoration(labelText: tr(widget.compact ? 'Timestamp (seconds)' : 'Minutes:seconds.milliseconds')),
        onChanged: (_) => setState(() {}),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
        TextButton(onPressed: () => Navigator.pop<({Duration? time})>(context, (time: null)), child: Text(tr('Clear'))),
        FilledButton(onPressed: parsed == null ? null : () {
          // A tap can arrive before the frame scheduled by onChanged. Read
          // the live value rather than the previous build's parsed timestamp.
          final current = _parseTime(_controller.text);
          if (current != null) Navigator.pop<({Duration? time})>(context, (time: current));
        }, child: Text(tr('Save'))),
      ],
    );
  }
}

class _PublishLyricsDialog extends StatefulWidget {
  const _PublishLyricsDialog({required this.track, required this.duration, required this.plain, required this.synced,
    required this.instrumental, required this.hadWordTiming});
  final Track track;
  final Duration? duration;
  final String plain;
  final String? synced;
  final bool instrumental, hadWordTiming;

  @override
  State<_PublishLyricsDialog> createState() => _PublishLyricsDialogState();
}

class _PublishLyricsDialogState extends State<_PublishLyricsDialog> {
  late final _title = TextEditingController(text: widget.track.rawTitle);
  late final _artist = TextEditingController(text: widget.track.rawArtist == 'Unknown artist' ? '' : widget.track.rawArtist);
  late final _album = TextEditingController(text: widget.track.album == 'Unknown album' ? '' : widget.track.album);
  late final _seconds = TextEditingController(text: widget.duration != null && widget.duration! > Duration.zero ? (widget.duration!.inMilliseconds / 1000).toString() : '');
  late bool _includeSync = widget.synced != null && !widget.instrumental;
  bool _reviewed = false, _busy = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose(); _artist.dispose(); _album.dispose(); _seconds.dispose();
    super.dispose();
  }

  LyricsSubmission get _entry {
    final seconds = double.tryParse(_seconds.text);
    final duration = seconds != null && seconds.isFinite && seconds > 0 && seconds <= 60000
        ? Duration(milliseconds: (seconds * 1000).round()) : Duration.zero;
    return LyricsSubmission(title: _title.text, artist: _artist.text, album: _album.text,
      duration: duration, plain: widget.plain, synced: _includeSync ? widget.synced : null, instrumental: widget.instrumental);
  }

  Future<void> _submit() async {
    final entry = _entry;
    final service = context.read<LyricsService>();
    final settings = context.read<SettingsService>();
    bool maySend() => mounted && !service.offline && settings.lyricsEditor && settings.lyricsEnabled;
    if (!_reviewed || _busy || !entry.valid || !maySend()) return;
    setState(() { _busy = true; _error = null; });
    final publisher = LyricsPublisher();
    try {
      final existing = await publisher.existing(entry);
      if (!mounted) return;
      if (existing.exists || widget.hadWordTiming) {
        final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
          title: Text(tr(existing.exists ? 'Replace published lyrics?' : 'Publish line-level lyrics?')),
          content: Text(tr(existing.wordSynced || widget.hadWordTiming
            ? 'Word timing will not be included in this submission. Existing word-synchronized lyrics may be replaced.'
            : 'LRCLIB already has lyrics for this recording. Publishing creates a new revision.')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(tr('Publish'))),
          ],
        ));
        if (confirmed != true) return;
      }
      if (!maySend()) return;
      await publisher.publish(entry, maySend: maySend);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _error = tr('Could not publish lyrics: {0}', [e is HttpException ? e.message : e.runtimeType]));
    } finally {
      publisher.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget field(TextEditingController c, String label, {bool number = false}) => TextField(
      controller: c, enabled: !_busy, keyboardType: number ? const TextInputType.numberWithOptions(decimal: true) : TextInputType.text,
      decoration: InputDecoration(labelText: tr(label)),
      onChanged: (_) => setState(() {}),
    );
    final offline = context.select((LyricsService s) => s.offline);
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: Text(tr('Publish to LRCLIB')),
        content: SizedBox(width: 440, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          field(_title, 'Title'), field(_artist, 'Artist'), field(_album, 'Album'), field(_seconds, 'Duration (seconds)', number: true),
          if (!widget.instrumental) CheckboxListTile(
            contentPadding: EdgeInsets.zero, title: Text(tr('Include synchronized lyrics')),
            subtitle: widget.synced == null ? Text(tr('Every line needs a timestamp, in order, within the recording.')) : null,
            value: _includeSync, onChanged: !_busy && widget.synced != null ? (v) => setState(() => _includeSync = v ?? false) : null,
          ) else Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text(tr('Mark as instrumental'))),
          Text(tr('This contribution is public. Verify the recording and lyrics, and only publish material you have permission to share.')),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero, value: _reviewed, title: Text(tr('I have reviewed this contribution.')),
            onChanged: _busy ? null : (v) => setState(() => _reviewed = v ?? false),
          ),
          if (_busy) ...[const LinearProgressIndicator(), Text(tr('Preparing and publishing the contribution…'))],
          if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ]))),
        actions: [
          TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: Text(tr('Cancel'))),
          FilledButton(onPressed: _busy || !_reviewed || !_entry.valid || offline ? null : _submit, child: Text(tr('Publish'))),
        ],
      ),
    );
  }
}
