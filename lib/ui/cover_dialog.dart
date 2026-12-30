import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/track.dart';
import '../l10n/tr.dart';
import '../services/artist_names.dart';
import '../services/library.dart';
import '../services/settings.dart';
import '../services/song_details.dart';
import '../services/square_cover.dart';
import '../services/track_metadata.dart';
import '../services/user_library.dart';
import '../sources/source.dart';
import 'crop_dialog.dart';
import 'widgets/artwork.dart';

/// Gives a song without a cover one: looked up online, or a picture of yours.
Future<void> applyCoverImage(BuildContext context, Track track) =>
    showDialog<void>(context: context, builder: (_) => CoverDialog(tracks: [track]));

/// The same for an album without one: every song of it gets the picture.
Future<void> applyAlbumCover(BuildContext context, List<Track> tracks) =>
    showDialog<void>(context: context, builder: (_) => CoverDialog(tracks: [...tracks]));

/// The picture of an artist who has none.
Future<void> applyArtistImage(BuildContext context, String artist) =>
    showDialog<void>(context: context, builder: (_) => CoverDialog(artist: artist));

/// The cover found online for [track], if any.
Future<Uint8List?> _findOnline(Track track) async {
  final url = await SongDetails.shared.listCover(track);
  if (url == null) return null;
  final response = await httpClient.bufferedRequest('GET', Uri.parse(url));
  return response.statusCode == 200 ? response.bodyBytes : null;
}

/// The artist's picture in Deezer's catalogue, if it has one.
Future<Uint8List?> _findArtist(String name) async {
  final url = await ArtistNames.shared?.picture(name);
  if (url == null) return null;
  final response = await httpClient.bufferedRequest('GET', Uri.parse(url));
  return response.statusCode == 200 ? response.bodyBytes : null;
}

class CoverDialog extends StatefulWidget {
  const CoverDialog({super.key, this.tracks = const [], this.artist, this.find = _findOnline});

  /// The songs that get the picture: one, or an album's.
  final List<Track> tracks;

  /// Set instead for an artist's picture.
  final String? artist;
  final Future<Uint8List?> Function(Track track) find;

  @override
  State<CoverDialog> createState() => _CoverDialogState();
}

class _CoverDialogState extends State<CoverDialog> {
  Uint8List? _cover;
  String? _message;
  bool _busy = false;
  bool _applying = false;

  /// Shows what [get] brings, as [shape] leaves it. Nothing from either
  /// leaves things as they were; an error says [failed].
  Future<void> _load(Future<Uint8List?> Function() get, Future<Uint8List?> Function(Uint8List) shape, String failed) async {
    setState(() {
      _busy = true;
      _message = null;
    });
    Uint8List? cover;
    String? message;
    try {
      final bytes = await get();
      if (bytes != null) {
        cover = await shape(bytes);
      }
    } catch (_) {
      message = failed;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (cover != null) _cover = cover;
      _message = message;
    });
  }

  Future<void> _search() async {
    var found = false;
    // Covers online are square already.
    await _load(
      () async {
        final artist = widget.artist;
        final bytes = artist == null ? await widget.find(widget.tracks.first) : await _findArtist(artist);
        found = bytes != null;
        return bytes;
      },
      (bytes) async => await compute(squareCover, bytes) ?? (throw const FormatException()),
      tr('No cover found'),
    );
    if (mounted && !found) setState(() => _message = tr('No cover found'));
  }

  Future<void> _choose() => _load(
    () async => (await FilePicker.pickFile(type: FileType.image, dialogTitle: tr('Choose a photo')))?.readAsBytes(),
    // Which part of your own picture to use is up to you.
    (bytes) async {
      final picture = await compute(readPicture, bytes);
      if (picture == null) throw const FormatException();
      return mounted ? cropPicture(context, picture) : null;
    },
    tr('Couldn’t open that picture'),
  );

  Future<void> _apply() async {
    final user = context.read<UserLibrary>();
    final library = context.read<LibraryService>();
    final settings = context.read<SettingsService>();
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final cover = _cover!;
    setState(() => _busy = _applying = true);
    try {
      if (widget.artist case final artist?) await user.setCover(artistCoverKey(artist), cover);
      for (final track in widget.tracks) {
        await user.setCover(track.id, cover);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = _applying = false;
        _message = tr('Could not save the cover: {0}', [error]);
      });
      return;
    }
    // Files on this device take the picture along. When one can't, Arion
    // still shows it.
    var rescan = false;
    for (final track in widget.tracks) {
      final file = track.remix == null ? user.playableFile(track) : null;
      if (file == null || !TrackMetadata.supports(file)) continue;
      try {
        if (await TrackMetadata.embedCover(file, cover)) {
          if (user.downloadedPath(track) == file) {
            await library.refreshEmbeddedArtwork(file);
          } else {
            rescan = true;
          }
        }
      } catch (error) {
        debugPrint('Could not put the cover into the file: ${error.runtimeType}');
      }
    }
    if (rescan) await library.scan([...settings.libraryFolders, settings.downloadFolder]);
    if (mounted) navigator.pop();
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(tr('Cover added'))));
  }

  @override
  Widget build(BuildContext context) {
    final offline = context.select((SettingsService s) => s.offlineMode);
    // Closing it halfway through would leave some of an album's songs without.
    return PopScope(canPop: !_applying, child: AlertDialog(
      title: Text(tr('Apply cover image')),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_cover != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: ClipRRect(
                    borderRadius: coverCorners(context, 8),
                    child: Image.memory(_cover!, width: 200, height: 200, fit: BoxFit.cover, gaplessPlayback: true),
                  ),
                ),
              if (_busy) const Padding(padding: EdgeInsets.all(8), child: CircularProgressIndicator()),
              if (_message != null) Padding(padding: const EdgeInsets.all(8), child: Text(_message!)),
              if (!offline)
                ListTile(
                  leading: const Icon(Icons.image_search_rounded),
                  title: Text(tr('Search for a cover')),
                  enabled: !_busy,
                  onTap: _search,
                ),
              ListTile(
                leading: const Icon(Icons.photo_library_outlined),
                title: Text(tr('Choose a picture')),
                enabled: !_busy,
                onTap: _choose,
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: _applying ? null : () => Navigator.pop(context), child: Text(tr('Cancel'))),
        FilledButton(onPressed: _cover == null || _busy ? null : _apply, child: Text(tr('Apply'))),
      ],
    ));
  }
}
