import 'dart:io';

import 'package:flutter/material.dart';

import '../../l10n/tr.dart';
import 'playlist_track_tools.dart';

/// Spotify's table layout for a song list on wide windows: number, title,
/// album, when it was added, and length.
class TrackColumns {
  const TrackColumns({required this.number, this.added, this.album = true, this.dates = true});
  final int number;
  final DateTime? added;

  /// An album's own page has no album column, and only Liked Songs and your
  /// playlists know when a song was added.
  final bool album;
  final bool dates;

  /// From this window width on, lists are tables: on desktop and tablets.
  /// Phones keep the plain rows however wide they are.
  static const minWidth = 800.0;
  static bool fits(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final phone = (Platform.isAndroid || Platform.isIOS) && size.shortestSide < 600;
    return !phone && size.width >= minWidth;
  }

  // Shared by the rows and their header, so the columns line up.
  static const rowHeight = 64.0;
  static const numberWidth = 36.0;
  static const durationWidth = 52.0;
  static const buttonWidth = 40.0;
  static const titleFlex = 5;
  static const albumFlex = 3;
  static const addedFlex = 2;
}

/// "today", "3 days ago", "2 weeks ago", then the date.
String addedAgo(BuildContext context, DateTime added, {DateTime? now}) {
  final today = DateUtils.dateOnly(now ?? DateTime.now());
  final days = (today.difference(DateUtils.dateOnly(added)).inHours / 24).round();
  if (days <= 0) return tr('Today');
  if (days == 1) return tr('1 day ago');
  if (days < 7) return tr('{0} days ago', ['$days']);
  if (days < 14) return tr('1 week ago');
  if (days < 28) return tr('{0} weeks ago', ['${days ~/ 7}']);
  return MaterialLocalizations.of(context).formatMediumDate(added) + (added.year == today.year ? '' : ' ${added.year}');
}

/// The column titles; clicking one sorts by it.
class TrackTableHeader extends StatelessWidget {
  const TrackTableHeader({super.key, required this.view, required this.onChanged, this.album = true, this.dates = true});
  final bool album;
  final bool dates;
  final PlaylistTrackView view;
  final ValueChanged<PlaylistTrackView> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final style = TextStyle(color: scheme.onSurfaceVariant, fontSize: 13);

    Widget column(PlaylistTrackOrder order, Widget child, {PlaylistTrackOrder? also, String? tooltip}) {
      final active = view.order == order || (also != null && view.order == also);
      final cell = InkWell(
        borderRadius: BorderRadius.circular(4),
        onTap: () => onChanged(view.clicked(order)),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(child: child),
              if (active && order != PlaylistTrackOrder.original)
                Icon(view.descending ? Icons.arrow_drop_down_rounded : Icons.arrow_drop_up_rounded, size: 20, color: scheme.primary),
            ],
          ),
        ),
      );
      return tooltip == null ? cell : Tooltip(message: tooltip, child: cell);
    }

    Widget text(String label) => Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);
    Widget flexed(int flex, Widget child) => Expanded(flex: flex, child: Align(alignment: AlignmentDirectional.centerStart, child: child));

    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 0, 2),
        child: Row(children: [
          SizedBox(
            width: TrackColumns.numberWidth,
            child: Align(alignment: AlignmentDirectional.centerStart, child: column(PlaylistTrackOrder.original, text('#'))),
          ),
          flexed(
            TrackColumns.titleFlex,
            column(
              PlaylistTrackOrder.title,
              text(view.order == PlaylistTrackOrder.artist ? tr('Artist') : tr('Title')),
              also: PlaylistTrackOrder.artist,
            ),
          ),
          // The cover and the gap after it.
          const SizedBox(width: 60),
          if (album) flexed(TrackColumns.albumFlex, column(PlaylistTrackOrder.album, text(tr('Album')))),
          if (dates) flexed(TrackColumns.addedFlex, column(PlaylistTrackOrder.added, text(tr('Date added')))),
          // Like and menu buttons around the length.
          const SizedBox(width: TrackColumns.buttonWidth + 16),
          SizedBox(
            width: TrackColumns.durationWidth,
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: column(
                PlaylistTrackOrder.duration,
                Icon(Icons.schedule_rounded, size: 18, color: scheme.onSurfaceVariant),
                tooltip: tr('Duration'),
              ),
            ),
          ),
          const SizedBox(width: TrackColumns.buttonWidth),
        ]),
      ),
      const Divider(height: 1, indent: 16, endIndent: 16),
    ]);
  }
}
