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

class _LyricsEditorPageState extends State<LyricsEditorPage> {
  final _text = TextEditingController();
  final _scroll = ScrollController();
  final _syncFocus = FocusNode();
  LyricsDraft? _draft;
  Object? _loadError;
  bool _sync = false, _busy = false, _asking = false;
  int _selected = 0;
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

  Future<void> _load() async {
    try {
      final source = await context.read<LyricsService>().forEditing(_track);
      if (!mounted) return;
      final draft = LyricsDraft(source.lyrics, originalWords: source.words);
      setState(() {
        _draft = draft;
        _text.text = draft.text;
        _selected = _first(draft);
        _loadError = null;
      });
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
    final discard = await _confirm(tr('Discard changes?'), tr('Your unsaved lyrics will be lost.'), tr('Discard'));
    _asking = false;
    if (discard && mounted) Navigator.pop(context);
  }

  void _changeText(String value) {
    final draft = _draft!;
    setState(() {
      draft.replaceText(value);
      _selected = _first(draft);
    });
  }

  void _setSync(bool sync) {
    FocusScope.of(context).unfocus();
    setState(() {
      _sync = sync;
      if (sync && _selected >= _draft!.lines.length) _selected = _first(_draft!);
    });
    if (sync) {
      _scrollToSelected();
      WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted && _sync) _syncFocus.requestFocus(); });
    }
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
    final at = _draft!.lines[i].time;
    final player = context.read<PlayerService>();
    if (at != null && _canCapture(player)) player.seek(player.fromSourcePosition(at)).ignore();
  }

  void _capture() {
    final draft = _draft;
    final player = context.read<PlayerService>();
    if (_busy || draft == null || draft.instrumental || !_canCapture(player) || _selected >= draft.lines.length) return;
    setState(() {
      draft.setTime(_selected, player.sourcePosition(player.position));
      _selected = draft.next(_selected);
    });
    _scrollToSelected();
  }

  void _nudge(int milliseconds) {
    final draft = _draft;
    if (_busy || draft == null || _selected >= draft.lines.length) return;
    final at = draft.lines[_selected].time;
    if (at == null) return;
    final duration = _duration(context.read<PlayerService>());
    var next = at + Duration(milliseconds: milliseconds);
    if (next.isNegative) next = Duration.zero;
    if (duration != null && duration > Duration.zero && next > duration) next = duration;
    if (next != at) setState(() => draft.setTime(_selected, next));
  }

  Future<void> _editTime(int i) async {
    final draft = _draft!;
    final compact = _compact;
    final result = await showDialog<({Duration? time})>(
      context: context,
      builder: (_) => _LineTimestampDialog(time: draft.lines[i].time, compact: compact),
    );
    if (mounted && result != null) setState(() => draft.setTime(i, result.time));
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
      });
    } catch (_) {
      _say(tr('Could not import lyrics.'));
    }
  }

  Future<void> _export() async {
    final draft = _draft!;
    final lrc = draft.lrc;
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
        !await _confirm(tr('Save plain lyrics?'), tr('Some timestamps are missing, out of order or outside the recording. Only the text will be saved.'), tr('Save plain lyrics'))) {
      return;
    }
    if (!mounted) return;
    setState(() => _busy = true);
    try {
      await context.read<LyricsService>().saveCustom(_track,
        plain: draft.instrumental ? '' : draft.plain,
        lrc: synced, words: synced == null ? null : draft.words,
        instrumental: draft.instrumental, resetShift: draft.timingEdited);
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
        plain: draft.plain, synced: draft.fits(duration) ? draft.lrc : null,
        instrumental: draft.instrumental, hadWordTiming: draft.originalWords != null),
    );
    if (success == true) _say(tr('Lyrics published to LRCLIB.'));
  }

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

  Widget _compactLine(DraftLine line, int index, bool selected) {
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
              Text(line.time == null ? '—' : _stamp(line.time!),
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant, fontFeatures: const [FontFeature.tabularFigures()],
                )),
            ]),
          )),
        ]),
      ),
    ));
  }

  Widget _compactTiming(LyricsDraft draft) {
    final selected = _selected < draft.lines.length;
    final at = selected ? draft.lines[_selected].time : null;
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

  Widget _syncEditor(LyricsDraft draft, PlayerService player) {
    final canCapture = _canCapture(player);
    final compact = _compact;
    final scheme = Theme.of(context).colorScheme;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter): _capture,
        const SingleActivator(LogicalKeyboardKey.space): () { if (canCapture) player.toggle(); },
      },
      child: Focus(focusNode: _syncFocus, autofocus: true, child: Column(children: [
        if (!canCapture)
          Padding(padding: const EdgeInsets.all(12), child: Text(tr('Play the full original recording to synchronize its lyrics.'))),
        if (context.read<LyricsService>().shiftOf(_track) != Duration.zero)
          Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text(tr('Changing timestamps replaces the previous timing adjustment.'))),
        Expanded(child: ListView.builder(
          controller: _scroll, itemExtent: _rowHeight, itemCount: draft.lines.length,
          itemBuilder: (context, i) {
            final line = draft.lines[i], selected = i == _selected;
            if (compact) return _compactLine(line, i, selected);
            return ListTile(
              selected: selected, selectedTileColor: scheme.surfaceContainerHigh, selectedColor: scheme.onSurface,
              onTap: _busy ? null : () => _select(i),
              leading: SizedBox(width: 80, child: Text(line.time == null ? '—' : _stamp(line.time!), style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]))),
              title: Text(line.text.isEmpty ? '♪' : line.text, maxLines: 2, overflow: TextOverflow.ellipsis),
              trailing: IconButton(tooltip: tr('Line timestamp'), icon: const Icon(Icons.edit_outlined), onPressed: _busy ? null : () => _editTime(i)),
            );
          },
        )),
        SafeArea(top: false, child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(children: [
            if (canCapture) Row(children: [
              IconButton(tooltip: tr('Rewind 5 seconds'), onPressed: () => player.seek(player.position - const Duration(seconds: 5)), icon: const Icon(Icons.replay_5_rounded)),
              const Expanded(child: PlaybackSeekBar(compact: true)),
              IconButton(tooltip: tr('Forward 5 seconds'), onPressed: () => player.seek(player.position + const Duration(seconds: 5)), icon: const Icon(Icons.forward_5_rounded)),
              IconButton.filled(tooltip: player.playing ? tr('Pause') : tr('Play'), onPressed: player.toggle, icon: Icon(player.playing ? Icons.pause_rounded : Icons.play_arrow_rounded)),
            ]),
            if (compact) _compactTiming(draft),
            const SizedBox(height: 8),
            SizedBox(width: double.infinity, child: FilledButton.icon(
              onPressed: !_busy && canCapture && !draft.instrumental && _selected < draft.lines.length ? _capture : null,
              icon: const Icon(Icons.timer_outlined), label: Text(tr('Set timestamp & next')),
            )),
            Text(tr('{0} of {1} lines synchronized', [draft.timed, draft.total])),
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
        resizeToAvoidBottomInset: !_sync,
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
                  if (action == 'clear' && await _confirm(tr('Clear timestamps?'), tr('The text will be kept.'), tr('Clear')) && mounted) {
                    setState(() { draft.clearTimes(); _selected = _first(draft); });
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(value: 'export', enabled: !draft.instrumental && draft.plain.isNotEmpty, child: Text(tr('Export lyrics'))),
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
                  Padding(padding: const EdgeInsets.all(8), child: SegmentedButton<bool>(
                    segments: [
                      ButtonSegment(value: false, label: Text(tr('Text')), icon: const Icon(Icons.notes_rounded)),
                      ButtonSegment(value: true, enabled: !draft.instrumental, label: Text(tr('Sync')), icon: const Icon(Icons.timer_outlined)),
                    ],
                    selected: {_sync && !draft.instrumental}, onSelectionChanged: _busy ? null : (value) => _setSync(value.first),
                  )),
                  if (_busy) const LinearProgressIndicator(),
                  Expanded(child: _sync && !draft.instrumental ? _syncEditor(draft, player) : _textEditor(draft)),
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
