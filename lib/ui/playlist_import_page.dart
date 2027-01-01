import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../core/track.dart';
import '../l10n/tr.dart';
import '../services/library.dart';
import '../services/playlist_file.dart';
import '../services/playlist_import.dart';
import '../services/settings.dart';
import '../services/user_library.dart';
import '../sources/source.dart';
import 'playlist_page.dart';
import 'tabs/search_tab.dart';
import 'widgets/mini_player.dart';
import 'widgets/swimming_dolphin.dart';

/// Brings a playlist from Spotify, Deezer or Apple Music (a link) or from an
/// exported file into Arion as a new playlist.
class PlaylistImportPage extends StatefulWidget {
  const PlaylistImportPage({super.key, this.link, this.file});
  final String? link;

  /// A playlist file to read as the page opens.
  final File? file;

  /// Whether [path] is a file this page reads.
  static bool reads(String path) => _types.contains(p.extension(path).toLowerCase().replaceFirst('.', ''));
  static const _types = ['csv', 'json', 'txt', 'm3u', 'm3u8'];

  @override
  State<PlaylistImportPage> createState() => _PlaylistImportPageState();
}

class _PlaylistImportPageState extends State<PlaylistImportPage> {
  late final _link = TextEditingController(text: widget.link ?? '');
  String? _error;
  String? _stage; // null = input form
  int _done = 0, _total = 0;
  bool _cancelled = false;
  Playlist? _result;
  List<ImportedSong> _missing = const [];
  int _found = 0;

  /// Songs of the list found so far.
  int _matched = 0;

  /// Set when the file was the user's saved songs: how many are new in Liked Songs.
  int? _likedAdded;

  /// How many songs were read, when the link didn't give all.
  int? _cut;

  @override
  void initState() {
    super.initState();
    if (widget.link != null) WidgetsBinding.instance.addPostFrameCallback((_) => _fromLink());
    if (widget.file case final file?) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _read(p.basename(file.path), file.length, file.readAsBytes));
    }
  }

  @override
  void dispose() {
    _cancelled = true;
    _link.dispose();
    super.dispose();
  }

  Future<void> _fromLink() async {
    final text = _link.text.trim();
    if (!PlaylistImport.isImportLink(text)) {
      setState(() => _error = tr('That link isn’t a playlist or album from Spotify, Deezer or Apple Music.'));
      return;
    }
    await _run(() => PlaylistImport.fromLink(text));
  }

  Future<void> _fromFile() async {
    try {
      final f = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: PlaylistImportPage._types);
      if (f != null) await _read(f.name, f.length, f.readAsBytes);
    } catch (e) {
      if (mounted) setState(() => _error = tr('Couldn’t open that file'));
    }
  }

  Future<void> _read(String file, Future<int?> Function() length, Future<List<int>> Function() read) async {
    try {
      // Far more than any list of songs needs: don't read something else into memory.
      if ((await length() ?? 0) > 2 * PlaylistFile.maxBytes) {
        if (mounted) setState(() => _error = tr('Couldn’t open that file'));
        return;
      }
      final bytes = await read();
      final m3u = RegExp(r'\.m3u8?$', caseSensitive: false).hasMatch(file);
      String text;
      try {
        text = utf8.decode(bytes);
      } on FormatException {
        // Old M3U files are often Latin-1.
        text = m3u ? latin1.decode(bytes) : utf8.decode(bytes, allowMalformed: true);
      }
      // A playlist saved by Arion: nothing to look up.
      final shared = text.length <= PlaylistFile.maxBytes ? PlaylistFile.decode(text) : null;
      if (shared != null) {
        await _addShared(shared);
        return;
      }
      final name = file.replaceFirst(RegExp(r'\.\w+$'), '').replaceAll('_', ' ');
      await _run(() async => m3u ? PlaylistImport.fromM3u(text, name: name) : PlaylistImport.fromFile(text, name: name));
    } catch (e) {
      if (mounted) setState(() => _error = e is ImportException ? tr(e.message) : tr('Couldn’t open that file'));
    }
  }

  Future<void> _addShared(PlaylistFile shared) async {
    if (!mounted) return;
    if (shared.tracks.isEmpty) {
      setState(() => _error = tr('None of the songs could be found.'));
      return;
    }
    final user = context.read<UserLibrary>();
    final pl = user.addSharedPlaylist(shared.name, shared.tracks, description: shared.description);
    if (shared.cover != null) {
      try {
        await user.setPlaylistCover(pl, shared.cover, ext: shared.coverExt);
      } catch (e) {
        debugPrint('Could not use the playlist cover: $e');
      }
    }
    if (!mounted) return;
    Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => PlaylistPage(playlist: pl)));
  }

  Future<void> _run(Future<ImportedList> Function() read) async {
    final sources = context.read<List<OnlineSource>>();
    final settings = context.read<SettingsService>();
    final user = context.read<UserLibrary>();
    final library = context.read<LibraryService>();
    setState(() {
      _error = null;
      _stage = tr('Reading the playlist…');
      _done = 0;
      _total = 0;
      _matched = 0;
    });
    try {
      final list = await read();
      if (!mounted) return;
      // The sources that find songs by title and artist, best first.
      // In the order you arranged your sources.
      final use = settings.inSourceOrder([
        for (final s in sources)
          if (!settings.offlineMode && s.findsSongs && settings.sourceEnabled(s.id)) s,
      ], (s) => s.id);
      setState(() {
        _stage = tr('Finding songs…');
        _total = list.songs.length;
      });
      final tracks = await PlaylistImport.match(list.songs, use,
          findInLibrary: library.songLookup(),
          findByPath: PlaylistImport.byPath(library.tracks),
          onFound: (_) => _matched++,
          onProgress: (n) {
            if (mounted) setState(() => _done = n);
          },
          cancelled: () => _cancelled);
      if (!mounted || _cancelled) return;
      final seen = <String>{};
      final found = <Track>[
        for (final t in tracks)
          if (t != null && seen.add(t.id)) t,
      ];
      final missing = [
        for (var i = 0; i < tracks.length; i++)
          if (tracks[i] == null) list.songs[i],
      ];
      Playlist? pl;
      int? likedAdded;
      if (found.isNotEmpty) {
        // Keep the dates the songs were saved on, so the order matches.
        final byTrack = <String, DateTime>{};
        for (var i = 0; i < tracks.length; i++) {
          final t = tracks[i], d = list.songs[i].addedAt;
          if (t != null && d != null) byTrack.putIfAbsent(t.id, () => d);
        }
        if (list.liked) {
          likedAdded = user.likeImported(found, at: byTrack);
        } else {
          pl = user.createPlaylist(list.name, tracks: found, at: byTrack);
        }
      }
      setState(() {
        _cut = list.cut ? list.songs.length : null;
        _likedAdded = likedAdded;
        _result = pl;
        _found = found.length;
        _missing = missing;
        _stage = 'done';
        if (pl == null && likedAdded == null) {
          _error = use.isEmpty && !settings.offlineMode
              ? tr('Turn on a source with single songs in Settings to find these songs.')
              : tr('None of the songs could be found.');
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _stage = null;
        _error = e is ImportException ? tr(e.message) : tr('Couldn’t read that playlist.');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: _stage == null || _stage == 'done',
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _askToStop();
      },
      child: Scaffold(
      bottomNavigationBar: const MiniPlayer(),
      appBar: AppBar(title: Text(tr('Import a playlist'))),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        if (_stage == null) ..._form(scheme) else if (_stage == 'done') ..._summary(scheme) else ..._progress(scheme),
      ]),
    ));
  }

  Future<void> _askToStop() async {
    final stop = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Stop importing?')),
        content: Text(tr('The songs found so far won’t be added.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Stop importing'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Keep importing'))),
        ],
      ),
    );
    // Finished while you were asked: the result is there to see.
    if (stop == true && mounted && _stage != 'done') {
      _cancelled = true;
      setState(() => _stage = null);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).pop();
      });
    }
  }

  List<Widget> _form(ColorScheme scheme) => [
        Text(tr('Paste a link from Spotify, Deezer or Apple Music. The playlist has to be public.'),
            style: TextStyle(color: scheme.onSurfaceVariant)),
        const SizedBox(height: 12),
        TextField(
          controller: _link,
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            hintText: 'https://open.spotify.com/playlist/…',
            errorText: _error,
            errorMaxLines: 3,
          ),
          onSubmitted: (_) => _fromLink(),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(onPressed: _fromLink, icon: const Icon(Icons.link_rounded), label: Text(tr('Import from link'))),
        const SizedBox(height: 28),
        Text(tr('Or use an exported file (CSV, JSON or M3U), for example from Exportify, or a playlist file from Arion.'),
            style: TextStyle(color: scheme.onSurfaceVariant)),
        const SizedBox(height: 12),
        OutlinedButton.icon(onPressed: _fromFile, icon: const Icon(Icons.upload_file_rounded), label: Text(tr('Choose a file'))),
        const SizedBox(height: 8),
        Text(tr('A file called “liked songs” (like Exportify’s liked_songs.csv) goes to your Liked Songs. Any other file becomes a playlist.'),
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
        const SizedBox(height: 24),
        Text(tr('Arion looks up each song in your switched-on sources, in your order. Some songs may not be found, or a different version may match.'),
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
      ];

  List<Widget> _progress(ColorScheme scheme) => [
        const SizedBox(height: 24),
        // Each song found goes from the left count to the right one.
        SwimmingDolphin(
          from: _total == 0 ? null : '${_total - _matched}',
          to: _total == 0 ? null : '$_matched',
        ),
        const SizedBox(height: 16),
        Center(child: Text(_stage!, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
        const SizedBox(height: 16),
        LinearProgressIndicator(value: _total == 0 ? null : _done / _total),
        const SizedBox(height: 8),
        if (_total > 0) Center(child: Text('$_done / $_total', style: TextStyle(color: scheme.onSurfaceVariant))),
      ];

  List<Widget> _summary(ColorScheme scheme) => [
        if (_cut != null) ...[
          Text(tr('Only the first {0} songs could be read from this link, so some may be missing. An exported file (for example from Exportify) has them all.', [_cut]),
              style: TextStyle(color: scheme.error)),
          const SizedBox(height: 16),
        ],
        if (_likedAdded != null) ...[
          Text(tr('Added to Liked Songs'), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Text(tr('{0} new songs in Liked Songs · {1} of {2} songs found', [_likedAdded, _found, _found + _missing.length]),
              style: TextStyle(color: scheme.onSurfaceVariant)),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.check_rounded),
            label: Text(tr('Done')),
          ),
        ] else if (_result != null) ...[
          Text(tr('Created “{0}”', [_result!.name]), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Text(tr('{0} of {1} songs found', [_found, _found + _missing.length]), style: TextStyle(color: scheme.onSurfaceVariant)),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: () => Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => PlaylistPage(playlist: _result!))),
            icon: const Icon(Icons.queue_music_rounded),
            label: Text(tr('Open playlist')),
          ),
        ] else
          Text(_error ?? '', style: TextStyle(color: scheme.error)),
        if (_missing.isNotEmpty) ...[
          const SizedBox(height: 16),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(tr('Not found ({0})', [_missing.length])),
            children: [
              for (final s in _missing)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(s.title),
                  subtitle: Text(s.artist),
                  trailing: const Icon(Icons.search_rounded),
                  // Over this page, so that back leads to the rest of them.
                  onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => Scaffold(
                      appBar: AppBar(title: Text(tr('Search'))),
                      body: SearchTab(initialQuery: [s.artist, s.title].where((x) => x.isNotEmpty).join(' ')),
                      bottomNavigationBar: const MiniPlayer(),
                    ),
                  )),
                ),
            ],
          ),
        ],
      ];
}
