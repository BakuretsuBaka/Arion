import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import 'page_share.dart';
import 'links.dart' show openMusicLink;
import 'arion_server.dart';
import 'archive_upload.dart';
import 'local_upload.dart';
import 'playlist_upload.dart';
import '../core/external_track.dart';
import '../core/track.dart';
import '../ui/playlist_page.dart';
import '../ui/widgets/track_actions.dart' show openingToast, toast;
import 'playlist_file.dart';
import 'artist_memory.dart';
import 'listening_history.dart';
import 'podcast_library.dart';
import 'snapshot_writer.dart' show decodeJsonMap;
import 'lyrics.dart' show LyricsService;
import 'settings.dart';
import 'song_code.dart';
import 'songlink.dart';
import 'user_library.dart';
import '../core/errors.dart';
import '../l10n/tr.dart';
import 'share_origin.dart';
import '../ui/widgets/tab_shell.dart';

// ---------------------------------------------------------------------------
// Sharing a link: the share sheet on Android, "copy link" on desktop (like
// Spotify's "Copy song link").

Future<void> shareText(BuildContext context, String text, {required String copied}) async {
  text = await ArionServer.shorten(text);
  if (Platform.isAndroid || Platform.isIOS) {
    await SharePlus.instance.share(ShareParams(sharePositionOrigin: shareOrigin, text: text));
    return;
  }
  await Clipboard.setData(ClipboardData(text: text));
  if (context.mounted) toast(context, copied);
}

/// The song's page on its site (its file, where a site has no page per song),
/// or for a local file the link remembered for it, else null.
String? songLink(Track t, [UserLibrary? user]) =>
    t.isLocal ? user?.ownLink(t.id) : publicSongLink(t);

/// The link [t]'s Arion code holds. A file of yours not found online has the
/// one you uploaded it for, while uploads are on and it hasn't expired.
String? codeLink(Track t, UserLibrary user, SettingsService? settings) {
  // A remix's code leads to its original.
  final song = t.remix == null ? t : user.sourceOf(t);
  final own = songLink(song, user);
  if (own != null || !song.isLocal || !(settings?.ownLinks ?? false)) return own;
  final uploaded = user.uploadLink(song.id);
  return uploaded == null ? null : ArchiveUpload.pageFor(uploaded);
}

/// Whether [t] can be named by an Arion code.
bool hasSongCode(Track t) {
  final song = t.remix?.source ?? t;
  return !song.isRadio && !song.isPodcast && song.artist != 'Unknown artist';
}

/// The link [t]'s Arion code holds. [link] is where it can be played.
String songCode(Track t, String? link) {
  // As the source names it: the other device may show names differently.
  final song = t.remix?.source ?? t;
  return SongCode(
    title: song.rawTitle,
    artist: song.rawArtist,
    duration: song.duration,
    link: link,
    fx: t.remix?.fx,
    remixTitle: t.remix == null ? null : t.rawTitle,
    remixArtist: t.remix == null || t.rawArtist == song.rawArtist ? null : t.rawArtist,
  ).encode();
}

/// Whether links copied for [t] are to be its Arion code's. A remix's always
/// are: no other link plays it as it sounds.
bool copiesSongCode(Track t, SettingsService settings) => (settings.shareArionLinks || t.remix != null) && hasSongCode(t);

Future<void> shareSong(BuildContext context, Track t) async {
  final user = context.read<UserLibrary>();
  final settings = context.read<SettingsService>();
  final link = copiesSongCode(t, settings) ? songCode(t, codeLink(t, user, settings)) : songLink(t, user);
  if (link == null) return;
  await shareText(context, link, copied: tr('Song link copied'));
}

// ---------------------------------------------------------------------------
// Playlist links: the whole playlist is packed into the part after "#" of a
// link to a small page on GitHub Pages (docs/p/ in the repo). Nothing is
// stored anywhere: the page and Arion unpack it from the link itself.
// In a browser the page lists the songs and offers to open Arion; Arion
// opens these links directly (Android "supported links", or pasted into
// Search).

class SharedPlaylist {
  SharedPlaylist(this.name, this.description, this.tracks, {this.by});
  final String name;

  /// The sharer's name, if they set one in Settings.
  final String? by;
  final String? description;
  final List<Track> tracks;
}

/// The most a link may unzip to; a longer one is shared as a file instead.
const playlistCodeLimit = 2 << 20;

/// Unzips a playlist code, giving up past [limit] bytes: a link is short,
/// but a hand-made one could unzip to gigabytes and freeze the app.
List<int> _inflate(List<int> packed, {int limit = playlistCodeLimit}) {
  final out = _CappedSink(limit);
  final input = gzip.decoder.startChunkedConversion(out);
  for (var i = 0; i < packed.length; i += 4096) {
    input.add(packed.sublist(i, i + 4096 > packed.length ? packed.length : i + 4096));
  }
  input.close();
  return out.bytes.takeBytes();
}

class _CappedSink implements Sink<List<int>> {
  _CappedSink(this.limit);
  final int limit;
  final bytes = BytesBuilder(copy: false);

  @override
  void add(List<int> chunk) {
    bytes.add(chunk);
    if (bytes.length > limit) throw const FormatException('Playlist code is too large');
  }

  @override
  void close() {}
}

class PlaylistCode {
  static String get prefix => '${ArionServer.base}/p/#';

  /// Builds the link; local files can't be shared and are left out.
  static String encode(String name, List<Track> tracks, {String? description, String? by}) =>
      encodeOrNull(name, tracks, description: description, by: by)!;

  /// Like [encode], but null when the link would be longer than Arion itself
  /// opens.
  static String? encodeOrNull(String name, List<Track> tracks, {String? description, String? by}) {
    final j = {
      'n': name,
      if (by != null && by.trim().isNotEmpty) 'b': by.trim(),
      if (description != null && description.isNotEmpty) 'd': description,
      't': [for (final t in tracks) if (!t.isLocal && !t.fromJamHost && !(t.remix?.source.isLocal ?? false)) t.toPortableJson()],
    };
    final raw = utf8.encode(jsonEncode(j));
    if (raw.length > playlistCodeLimit) return null;
    final packed = gzip.encode(raw);
    return '$prefix${base64Url.encode(packed).replaceAll('=', '')}';
  }

  static final _code = RegExp(r'(?:arion:(?://)?playlist/|(?:github\.io/Arion|arion\.feliko\.de)/p/?#)([A-Za-z0-9_\-]+)');

  /// Whether [text] has something that looks like a playlist link, even a
  /// damaged one, so a broken link can be told apart from no link at all.
  static bool contains(String text) => _code.hasMatch(text);

  /// Finds a playlist code anywhere in [text] (e.g. a forwarded message).
  /// Null when there is none or it is damaged (see [contains]).
  static SharedPlaylist? decode(String text) {
    final m = _code.firstMatch(text);
    if (m == null) return null;
    try {
      var b64 = m.group(1)!;
      b64 = b64.padRight((b64.length + 3) ~/ 4 * 4, '=');
      final j = jsonDecode(utf8.decode(_inflate(base64Url.decode(b64)))) as Map<String, dynamic>;
      // Anyone can write a link: keep only songs that pass the checks.
      final tracks = [for (final t in (j['t'] as List? ?? const [])) ?trackFromExternalJson(t)];
      final by = (j['b'] as String?)?.trim();
      return SharedPlaylist('${j['n'] ?? tr('Shared playlist')}', j['d'] as String?, tracks,
          by: by == null || by.isEmpty ? null : by);
    } catch (_) {
      return null;
    }
  }
}

/// The catbox.moe link of your playlist, uploading it after asking; null when
/// you say no. Throws when the upload fails.
Future<String?> playlistUploadLink(BuildContext context, Playlist pl, List<Track> tracks) async {
  final user = context.read<UserLibrary>();
  final settings = context.read<SettingsService>();
  final uploads = settings.localLinkHours != 0;
  final shareable = [for (final t in tracks) ?user.sharedCopy(t, uploads: uploads)];
  if (shareable.isEmpty) {
    toast(context, tr('Only songs from online sources can be shared'));
    return null;
  }
  Uint8List? cover;
  var ext = 'jpg';
  if (pl.cover case final String path when File(path).existsSync()) {
    cover = File(path).readAsBytesSync();
    ext = p.extension(path).replaceFirst('.', '').toLowerCase();
  }
  final bytes = PlaylistFile(name: pl.name, description: pl.description, by: settings.shareName, tracks: shareable, cover: cover, coverExt: ext).encode();
  if (bytes.length > PlaylistFile.maxBytes) {
    toast(context, tr('This playlist is too large to share as a file'));
    return null;
  }
  if (PlaylistUpload.known(settings, bytes) case final link?) return link;
  if (settings.offlineMode) {
    toast(context, tr('Uploading needs the internet; offline mode is on'));
    return null;
  }
  final go = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(tr('Upload this playlist to get a link?')),
      content: SizedBox(
        width: 420,
        child: Text([
          tr('“{0}” is uploaded to {1} with its songs, description, cover and your name for shared playlists. Anyone with the link can get it, the site sees your IP address, and you can’t delete it yourself.', [pl.name, LocalUpload.host(settings.linkHours)]),
          settings.linkHours < 0 ? tr('The file stays until nobody has opened it for 2 years.') : tr('The file is removed after {0} hours.', [settings.linkHours]),
        ].join('\n\n')),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(tr('Upload'))),
      ],
    ),
  );
  if (go != true || !context.mounted) return null;
  openingToast(context, tr('Uploading…'));
  final messenger = ScaffoldMessenger.of(context);
  try {
    return await PlaylistUpload.upload(settings, bytes);
  } finally {
    messenger.hideCurrentSnackBar();
  }
}

Future<void> sharePlaylist(BuildContext context, Playlist pl, List<Track> tracks) async {
  if (context.read<SettingsService>().playlistUploads) {
    try {
      final link = await playlistUploadLink(context, pl, tracks);
      if (link == null || !context.mounted) return;
      return await sharePage(context, CodeKind.playlist, title: pl.name, subtitle: tr('Playlist'), link: link, copied: tr('Playlist link copied'));
    } catch (e) {
      logError('Could not upload a playlist', e);
      if (!context.mounted) return;
      toast(context, tr('Upload failed: {0}', [friendlyError(e)]));
      return;
    }
  }
  final user = context.read<UserLibrary>();
  final uploads = context.read<SettingsService>().localLinkHours != 0;
  final shareable = [for (final t in tracks) ?user.sharedCopy(t, uploads: uploads)];
  if (shareable.isEmpty) {
    toast(context, tr('Only songs from online sources can be shared'));
    return;
  }
  final settings = context.read<SettingsService>();
  final code = PlaylistCode.encodeOrNull(pl.name, shareable,
      description: pl.description, by: settings.shareName);
  if (code == null) {
    // Too long for a link Arion would open: a file has no such limit.
    toast(context, tr('This playlist is too long for a link, so it is shared as a file'));
    await sharePlaylistFile(context, pl, tracks);
    return;
  }
  final skipped = tracks.length - shareable.length;
  await shareText(context, code,
      copied: (skipped > 0 ? tr('Playlist link copied ({0} local songs left out)', [skipped]) : tr('Playlist link copied')));
}

/// The playlist as a file, with its cover: saved where you choose on desktop,
/// handed to the share sheet on phones.
Future<void> sharePlaylistFile(BuildContext context, Playlist pl, List<Track> tracks) async {
  final user = context.read<UserLibrary>();
  final uploads = context.read<SettingsService>().localLinkHours != 0;
  final shareable = [for (final t in tracks) ?user.sharedCopy(t, uploads: uploads)];
  if (shareable.isEmpty) {
    toast(context, tr('Only songs from online sources can be shared'));
    return;
  }
  final by = context.read<SettingsService>().shareName;
  try {
    Uint8List? cover;
    var ext = 'jpg';
    if (pl.cover case final String path when File(path).existsSync()) {
      cover = await File(path).readAsBytes();
      ext = p.extension(path).replaceFirst('.', '').toLowerCase();
    }
    final bytes = PlaylistFile(
      name: pl.name,
      description: pl.description,
      by: by,
      tracks: shareable,
      cover: cover,
      coverExt: ext,
    ).encode();
    if (bytes.length > PlaylistFile.maxBytes) {
      if (context.mounted) toast(context, tr('This playlist is too large to share as a file'));
      return;
    }
    final name = PlaylistFile.fileName(pl.name);
    if (Platform.isAndroid || Platform.isIOS) {
      final file = File(p.join((await getTemporaryDirectory()).path, name));
      await file.writeAsBytes(bytes);
      await SharePlus.instance.share(ShareParams(sharePositionOrigin: shareOrigin, files: [XFile(file.path, mimeType: 'application/json')]));
      return;
    }
    final saved = await FilePicker.saveFile(
      dialogTitle: tr('Save playlist file'),
      fileName: name,
      bytes: bytes,
      mimeType: 'application/json',
    );
    final skipped = tracks.length - shareable.length;
    if (saved != null && context.mounted) {
      toast(context, skipped > 0 ? tr('Playlist file saved ({0} local songs left out)', [skipped]) : tr('Playlist file saved'));
    }
  } catch (e) {
    if (context.mounted) toast(context, tr('Couldn’t save the playlist file: {0}', [friendlyError(e)]));
  }
}

/// The long link behind [short], or null after saying why there is none, unless
/// it is no longer [wanted].
Future<String?> expandShortLink(BuildContext context, String short, {required bool Function() wanted}) async {
  try {
    final long = await ArionServer.expand(short);
    if (long == null && context.mounted && wanted()) toast(context, tr('This short link doesn’t exist any more. Ask for it again.'));
    return long;
  } catch (e) {
    logError('Could not expand a short link', e);
    if (context.mounted && wanted()) toast(context, tr('Couldn’t open link: {0}', [friendlyError(e)]));
    return null;
  }
}

/// Asks to add a shared playlist; opens it when added. Returns false if
/// [text] has no playlist code.
Future<bool> openPlaylistCode(BuildContext context, String text) async {
  // What it stands for is asked for first, which something picked since ends.
  if (ArionServer.shortLink(text) != null) return openMusicLink(context, text);
  final shared = PlaylistCode.decode(text);
  if (shared == null) {
    if (!PlaylistCode.contains(text)) return false;
    toast(context, tr('This playlist link is damaged or incomplete. Ask for it again.'));
    return true;
  }
  await addSharedList(context, shared.name, shared.tracks, by: shared.by, description: shared.description);
  return true;
}

/// Asks to add a playlist someone shared; opens it when added.
Future<void> addSharedList(BuildContext context, String name, List<Track> tracks,
    {String? by, String? description, Uint8List? cover, String coverExt = 'jpg'}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr('Add “{0}”?', [name])),
      content: Text([
        by == null
            ? tr('A shared playlist with {0}.', [songCountText(tracks.length)])
            : tr('Shared by {0} with {1}.', [by, songCountText(tracks.length)]),
        ?description,
      ].join('\n\n')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Add to Your Library'))),
      ],
    ),
  );
  if (ok != true || !context.mounted) return;
  final user = context.read<UserLibrary>();
  final navigator = Navigator.of(context);
  final pl = user.addSharedPlaylist(name, tracks, description: description);
  if (cover != null) {
    try {
      await user.setPlaylistCover(pl, cover, ext: coverExt);
    } catch (e) {
      logError('Could not use the playlist cover', e);
    }
  }
  openPage(navigator, MaterialPageRoute<void>(builder: (_) => PlaylistPage(playlist: pl)));
}

// ---------------------------------------------------------------------------
// Backup: liked songs, playlists and settings in one file.

/// What a backup file holds.
Future<Map<String, dynamic>> backupData(UserLibrary user, SettingsService settings, ListeningHistory history, [PodcastLibrary? podcasts, LyricsService? lyrics]) async => {
  'arion': 'backup',
  'version': 1,
  'library': await user.exportData(),
  'settings': settings.exportPortable(),
  if (!history.isEmpty) 'history': history.toBackup(),
  if (podcasts?.syncState() case final state? when state.isNotEmpty) 'podcasts': state,
  if (settings.allTurnedDown case final no when no.isNotEmpty) 'notSuggested': no,
  if (await lyrics?.backupChoices() case final chosen? when chosen.isNotEmpty) 'lyrics': chosen,
  if (ArtistMemory.shared?.toBackup() case final seen? when seen.isNotEmpty) 'artists': seen,
};

/// What a backup says about suggestions turned down and lyrics chosen. What
/// was chosen here since stays.
Future<void> restoreChoices(Map<String, dynamic> backup, SettingsService settings, LyricsService? lyrics) async {
  try {
    if (backup['notSuggested'] case final Map no) settings.turnDownAll(no);
    if (backup['lyrics'] case final Map chosen) await lyrics?.takeChoices(chosen, fill: true);
  } catch (error) {
    debugPrint('Could not import the chosen lyrics: ${error.runtimeType}');
  }
}

Future<void> exportBackup(BuildContext context) async {
  final user = context.read<UserLibrary>();
  final settings = context.read<SettingsService>();
  final data = {
    ...await backupData(user, settings, context.read<ListeningHistory>(), context.read<PodcastLibrary?>(), context.read<LyricsService?>()),
    'exportedAt': DateTime.now().toIso8601String(),
  };
  final bytes = await _backupBytes(data);
  final d = DateTime.now();
  String two(int n) => n.toString().padLeft(2, '0');
  try {
    final saved = await FilePicker.saveFile(
      dialogTitle: tr('Save Arion backup'),
      fileName: 'arion-backup-${d.year}-${two(d.month)}-${two(d.day)}.json',
      bytes: bytes,
      mimeType: 'application/json',
    );
    if (saved != null && context.mounted) toast(context, tr('Backup saved'));
  } catch (e) {
    if (context.mounted) toast(context, tr('Couldn’t save the backup: {0}', [friendlyError(e)]));
  }
}

/// Off the UI thread: with a large library this takes a while.
Future<Uint8List> _backupBytes(Map<String, dynamic> data) =>
    Isolate.run(() => utf8.encode(const JsonEncoder.withIndent(' ').convert(data)));

/// What to take from a backup besides its library.
typedef BackupChoice = ({bool settings, bool history, bool podcasts});

class _BackupDialog extends StatefulWidget {
  const _BackupDialog(this.backup);
  final Map<String, dynamic> backup;

  @override
  State<_BackupDialog> createState() => _BackupDialogState();
}

class _BackupDialogState extends State<_BackupDialog> {
  late final _has = (
    settings: widget.backup['settings'] is Map,
    history: widget.backup['history'] is Map,
    podcasts: widget.backup['podcasts'] is Map,
  );
  late bool _settings = false, _history = _has.history, _podcasts = _has.podcasts;

  @override
  Widget build(BuildContext context) {
    final library = widget.backup['library'];
    int count(String key) => switch (library is Map ? library[key] : null) {
          final Map m => m.length,
          final List l => l.length,
          _ => 0,
        };
    Widget part(String label, bool value, ValueChanged<bool>? onChanged) => CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          title: Text(label),
          value: value,
          onChanged: onChanged == null ? null : (v) => setState(() => onChanged(v ?? false)),
        );
    return AlertDialog(
      title: Text(tr('Import backup?')),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr('What the backup has is added to your library; nothing here is removed.')),
          const SizedBox(height: 8),
          part(tr('Liked Songs ({0}) and playlists ({1})', [count('liked'), count('playlists')]), true, null),
          if (_has.history) part(tr('Listening history'), _history, (v) => _history = v),
          if (_has.podcasts) part(tr('Podcasts'), _podcasts, (v) => _podcasts = v),
          if (_has.settings) part(tr('Settings (theme, accent colour, sources, …), in place of yours'), _settings, (v) => _settings = v),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
        FilledButton(
          onPressed: () => Navigator.pop<BackupChoice>(context, (settings: _settings, history: _history, podcasts: _podcasts)),
          child: Text(tr('Import')),
        ),
      ],
    );
  }
}

Future<void> importBackup(BuildContext context) async {
  final user = context.read<UserLibrary>();
  final settings = context.read<SettingsService>();
  final history = context.read<ListeningHistory>();
  final podcasts = context.read<PodcastLibrary?>();
  final lyrics = context.read<LyricsService?>();
  try {
    final f = await FilePicker.pickFile(dialogTitle: tr('Choose an Arion backup'), type: FileType.any);
    if (f == null) return;
    final j = await decodeJsonMap(utf8.decode(await f.readAsBytes()));
    if (j['arion'] != 'backup') throw FormatException(tr('This isn’t an Arion backup'));
    if (!context.mounted) return;
    final take = await showDialog<BackupChoice>(context: context, builder: (_) => _BackupDialog(j));
    if (take == null) return;
    final (liked, playlists) = await user.importData(((j['library'] as Map?) ?? const {}).cast());
    // Each part by itself: a damaged one must not look like nothing arrived.
    try {
      if (take.settings) settings.importPortable(((j['settings'] as Map?) ?? const {}).cast());
    } catch (error) {
      debugPrint('Could not import the settings: ${error.runtimeType}');
    }
    try {
      if (j['history'] case final Map h when take.history) history.merge(h.cast());
    } catch (error) {
      debugPrint('Could not import the history: ${error.runtimeType}');
    }
    try {
      if (take.podcasts) podcasts?.restore(j['podcasts']);
    } catch (error) {
      debugPrint('Could not import the podcasts: ${error.runtimeType}');
    }
    await restoreChoices(j, settings, lyrics);
    try {
      ArtistMemory.shared?.merge(j['artists']);
    } catch (error) {
      debugPrint('Could not import the artists: ${error.runtimeType}');
    }
    if (context.mounted) toast(context, tr('Imported {0} and {1}', [songCountText(liked), playlistCountText(playlists)]));
  } catch (e) {
    if (context.mounted) toast(context, tr('Couldn’t import: {0}', [friendlyError(e)]));
  }
}
