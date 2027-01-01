import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/track.dart';
import '../../services/artist_images.dart';
import '../../services/artwork_cache.dart';
import '../../services/settings.dart';
import '../../services/song_details.dart';
import '../../services/library.dart';
import '../../services/user_library.dart';
import '../../sources/musify.dart';
import 'cover_image.dart';

/// The corners of a cover: [radius], or sharp ones if you chose those.
BorderRadius coverCorners(BuildContext context, double radius) =>
    context.select<SettingsService?, bool>((s) => s?.squareCovers ?? false) ? BorderRadius.zero : BorderRadius.circular(radius);

/// Downloads a large cover before it is shown, so the small one never is.
Future<String?> fetchedCover(Future<String?> url, ArtworkCache? cache) async {
  final found = await url;
  try {
    await cache?.cache(found, forDisplay: true);
  } catch (e) {
    debugPrint('Could not fetch the large cover: $e');
  }
  return found;
}

/// The cover growing from the mini player into the large one. The large one
/// may still be loading at the sizes in between (Musify's is another picture),
/// so the mini player's, already on screen, lies under it. Shrinking back
/// shows the mini player's alone, as before.
Widget coverFlight(BuildContext _, Animation<double> _, HeroFlightDirection direction, BuildContext from, BuildContext to) {
  final destination = (to.widget as Hero).child;
  if (direction == HeroFlightDirection.pop) return destination;
  return Stack(fit: StackFit.expand, children: [
    Builder(builder: (context) => ClipRRect(borderRadius: coverCorners(context, 28), child: (from.widget as Hero).child)),
    destination,
  ]);
}

class Artwork extends StatelessWidget {
  const Artwork({
    super.key,
    this.bytes,
    this.url,
    this.track,
    this.resolveLocalArt = true,
    this.file,
    this.size,
    this.radius = 12,
    this.icon = Icons.music_note_rounded,
    this.name,
    this.fallback,
  });

  final Uint8List? bytes;
  final String? url;
  final Track? track;
  final bool resolveLocalArt;

  /// A picture on disk (takes precedence).
  final String? file;
  final double? size;
  final double radius;
  final IconData icon;
  final Widget? fallback;

  /// When set (radio stations), a missing picture becomes a coloured tile
  /// with this name on it instead of an icon.
  final String? name;

  @override
  Widget build(BuildContext context) {
    final t = track;
    if (file == null &&
        bytes == null &&
        t?.artPath == null &&
        t != null &&
        (url == null && t.origin == TrackOrigin.musify || (url == null || url == t.artUrl) && SongDetails.needsCover(t)) &&
        TickerMode.valuesOf(context).enabled &&
        !context.select(
          (SettingsService? settings) => settings?.offlineMode ?? false,
        )) {
      return _FoundCover(
        key: ValueKey((t.artist, t.title)),
        track: t,
        // Nothing found: what the source sent, if anything.
        builder: (context, found) => _build(context, found ?? url),
      );
    }
    return _build(context, url);
  }

  Widget _build(BuildContext context, String? url) {
    final scheme = Theme.of(context).colorScheme;
    Widget placeholderIcon(double side) =>
        Icon(icon, size: side * 0.42, color: scheme.onSurfaceVariant);
    final placeholder = fallback ?? (name != null && name!.trim().isNotEmpty
        ? NameTile(name: name!)
        : Container(
            color: scheme.surfaceContainerHighest,
            alignment: Alignment.center,
            child: size != null
                ? placeholderIcon(size!)
                : LayoutBuilder(
                    builder: (_, constraints) {
                      final side = constraints.biggest.shortestSide;
                      return placeholderIcon(side.isFinite ? side : 48);
                    },
                  ),
          ));
    final isArchive = track?.origin == TrackOrigin.archive;
    final cache = context.read<ArtworkCache?>();
    final offline =
        url != null &&
        context.select<SettingsService?, bool>((s) => s?.offlineMode ?? false);
    final local = !resolveLocalArt || track == null || track!.artPath != null
        ? track?.artPath
        : context.select<LibraryService?, String?>(
            (library) => library?.resolveForDisplay(track!).artPath,
          );
    final fetch =
        url != null &&
        !offline &&
        file == null &&
        bytes == null &&
        local == null &&
        TickerMode.valuesOf(context).enabled;
    final (embedded, cached) = !isArchive && url == null
        ? (null, null)
        : context.select<ArtworkCache?, (String?, String?)>((cache) {
            final embedded = isArchive
                ? cache?.archivePathFor(track!, verify: false)
                : null;
            return (
              embedded,
              url == null
                  ? null
                  : cache?.pathForDisplay(
                      url,
                      fetch: fetch && embedded == null,
                    ),
            );
          });
    // A cover chosen for the song's album goes before the song's own.
    final chosen = track == null ? null : context.select<UserLibrary?, String?>((user) => user?.albumCoverPath(track!.id));
    final disk = file ?? chosen ?? embedded ?? local;
    final hasImage =
        disk != null ||
        bytes != null ||
        cached != null ||
        (url != null && !offline && cache == null);
    Widget imageAt(double side) {
      final pixels = side.isFinite && side > 0 ? CoverImage.sideFor(side) : null;
      Widget cover<T extends Object>(ImageProvider<T> source, Widget Function() fallback) =>
          Image(
            image: pixels == null ? source : CoverImage<T>(source, pixels),
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => fallback(),
          );
      Widget onlineCover() => url == null || offline
          ? placeholder
          : cover(NetworkImage(url), () => placeholder);
      Widget fallback() {
        if (bytes != null) return cover(MemoryImage(bytes!), () => placeholder);
        if (cached != null) return cover(FileImage(File(cached)), onlineCover);
        return onlineCover();
      }

      return disk == null ? fallback() : cover(FileImage(File(disk)), fallback);
    }

    final ratio = hasImage ? MediaQuery.devicePixelRatioOf(context) : 1.0;
    final picture = size != null
        ? SizedBox.square(
            dimension: size!,
            child: hasImage ? imageAt(size! * ratio) : placeholder,
          )
        : AspectRatio(
            aspectRatio: 1,
            child: hasImage
                ? LayoutBuilder(
                    builder: (_, constraints) =>
                        imageAt(constraints.biggest.shortestSide * ratio),
                  )
                : placeholder,
          );
    return radius == 0
        ? picture
        : ClipRRect(
            // A round one is a person's picture, and stays round.
            borderRadius: size != null && radius * 2 >= size! ? BorderRadius.circular(radius) : coverCorners(context, radius),
            child: picture,
          );
  }
}

/// A cover looked up for a song whose source sends none.
class _FoundCover extends StatefulWidget {
  const _FoundCover({super.key, required this.track, required this.builder});
  final Track track;
  final Widget Function(BuildContext, String?) builder;

  @override
  State<_FoundCover> createState() => _FoundCoverState();
}

class _FoundCoverState extends State<_FoundCover> {
  late final _url = widget.track.origin == TrackOrigin.musify
      ? MusifySource.coverFor(widget.track.rawArtist, widget.track.rawTitle)
      : SongDetails.shared.listCover(widget.track);

  @override
  Widget build(BuildContext context) => FutureBuilder<String?>(
    future: _url,
    // One found before is there from the first frame.
    initialData: widget.track.origin == TrackOrigin.musify
        ? MusifySource.knownCover(widget.track.rawArtist, widget.track.rawTitle)
        : SongDetails.shared.knownCover(widget.track),
    builder: (context, artwork) => widget.builder(context, artwork.data),
  );
}

/// A round artist picture: their photo (from YouTube Music, cached on disk)
/// when there is one, else the cover of one of their songs.
class ArtistArtwork extends StatelessWidget {
  const ArtistArtwork({
    super.key,
    required this.name,
    this.bytes,
    this.url,
    this.file,
    this.size,
    this.tracks = const [],
    this.albumCoverUrl,
  });
  final String name;
  final Uint8List? bytes;
  final String? url;
  final String? file;
  final double? size;
  final List<Track> tracks;
  final String? albumCoverUrl;

  @override
  Widget build(BuildContext context) {
    final photo = context.select(
      (ArtistImageService images) => images.cachedPathFor(name),
    );
    // One you gave an artist who had none.
    final own = context.select((UserLibrary? user) => user?.coverPath(artistCoverKey(name)));
    final offline = context.select(
      (SettingsService? settings) => settings?.offlineMode ?? false,
    );
    // With a photo saved too: that one may be due another look.
    if (!offline && TickerMode.valuesOf(context).enabled) {
      context.read<ArtistImageService>().pathFor(name);
    }
    return ClipOval(
      child: Artwork(
        file: own ?? photo ?? file,
        bytes: bytes,
        url: url,
        size: size,
        radius: 0,
        icon: Icons.person_rounded,
        fallback: tracks.isEmpty && albumCoverUrl == null
            ? null
            : _ArtistReleaseCover(name: name, tracks: tracks, albumCoverUrl: albumCoverUrl, size: size),
      ),
    );
  }
}

class _ArtistReleaseCover extends StatelessWidget {
  const _ArtistReleaseCover({
    required this.name,
    required this.tracks,
    required this.albumCoverUrl,
    required this.size,
  });

  final String name;
  final List<Track> tracks;
  final String? albumCoverUrl;
  final double? size;

  @override
  Widget build(BuildContext context) {
    final library = context.read<LibraryService?>();
    final user = context.read<UserLibrary?>();
    if (library != null) {
      context.select((LibraryService library) => library.contentRevision);
    } else {
      context.select((UserLibrary? user) => (user?.tracksRevision, user?.downloadsRevision));
    }
    final offline = context.select((SettingsService? settings) => settings?.offlineMode ?? false);
    final details = SongDetails.shared;
    final covers = <(Track, String?)>[];
    for (final original in tracks) {
      final track = library?.resolveForDisplay(original) ?? user?.resolveForDisplay(original) ?? original;
      final url = SongDetails.needsCover(track) && !details.showsArtistPhoto(track)
          ? details.knownCover(track) ?? track.artUrl
          : track.artUrl;
      covers.add((track, url));
      if (track.artPath != null || track.artBytes != null) break;
    }
    final local = covers.where((cover) => cover.$1.artPath != null || cover.$1.artBytes != null).firstOrNull;
    final cachedIndex = local == null ? context.select((ArtworkCache? cache) {
      if (cache == null) return null;
      for (final (index, (track, url)) in covers.indexed) {
        if (cache.archivePathFor(track, verify: false) != null ||
            (url != null && cache.pathForDisplay(url) != null)) {
          return index;
        }
      }
      return null;
    }) : null;
    final candidate = local ?? (cachedIndex != null
        ? covers[cachedIndex]
        : offline ? null : covers.where((cover) => cover.$2?.isNotEmpty == true).firstOrNull);
    return Artwork(
      track: candidate?.$1,
      resolveLocalArt: false,
      bytes: candidate?.$1.artBytes,
      url: candidate?.$2 ?? (candidate == null ? albumCoverUrl : null),
      size: size,
      radius: 0,
      icon: Icons.person_rounded,
      // Nothing of theirs has a cover either: their name, not a blank.
      name: name,
    );
  }
}

/// A cover made from a name: a colour picked from the name, with the name
/// (or its initials, when small) on it.
class NameTile extends StatelessWidget {
  const NameTile({super.key, required this.name});
  final String name;

  static const _colors = [
    Color(0xFF8C1C13),
    Color(0xFF1E3A8A),
    Color(0xFF14532D),
    Color(0xFF6B21A8),
    Color(0xFF9A3412),
    Color(0xFF155E75),
    Color(0xFF831843),
    Color(0xFF3F3F46),
    Color(0xFF854D0E),
    Color(0xFF312E81),
  ];

  /// Same name, same colour (String.hashCode can differ between runs).
  static Color colorFor(String name) {
    var h = 0;
    for (final c in name.toLowerCase().codeUnits) {
      h = (h * 31 + c) & 0x7fffffff;
    }
    return _colors[h % _colors.length];
  }

  static String initials(String name) {
    final words = name
        .trim()
        .split(RegExp(r'[\s\-_.]+'))
        .where((w) => w.isNotEmpty)
        .toList();
    return words.take(2).map((w) => w.characters.first.toUpperCase()).join();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: colorFor(name),
      alignment: Alignment.center,
      child: LayoutBuilder(
        builder: (context, c) {
          final side = c.biggest.shortestSide.isFinite
              ? c.biggest.shortestSide
              : 140.0;
          final small = side < 80;
          return Padding(
            padding: EdgeInsets.all(side * 0.1),
            child: Text(
              small ? initials(name) : name.trim(),
              textAlign: TextAlign.center,
              maxLines: small ? 1 : 4,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w800,
                height: 1.1,
                fontSize: small ? side * 0.36 : side * 0.12,
              ),
            ),
          );
        },
      ),
    );
  }
}
