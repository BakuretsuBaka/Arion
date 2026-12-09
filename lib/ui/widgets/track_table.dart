import 'package:flutter/material.dart';

import '../../l10n/tr.dart';

/// Spotify's table layout for a song list on wide windows: number, title,
/// album, when it was added, and length.
class TrackColumns {
  const TrackColumns({required this.number, this.added});
  final int number;
  final DateTime? added;

  /// From this window width on, lists are tables.
  static const minWidth = 800.0;
  static bool fits(BuildContext context) => MediaQuery.sizeOf(context).width >= minWidth;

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

class TrackTableHeader extends StatelessWidget {
  const TrackTableHeader({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final style = TextStyle(color: scheme.onSurfaceVariant, fontSize: 13);
    Widget label(String text, int flex) => Expanded(
      flex: flex,
      child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
    );
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 0, 6),
        child: Row(children: [
          SizedBox(width: TrackColumns.numberWidth, child: Text('#', style: style)),
          // The cover and the gap after it.
          label(tr('Title'), TrackColumns.titleFlex),
          const SizedBox(width: 60),
          label(tr('Album'), TrackColumns.albumFlex),
          label(tr('Date added'), TrackColumns.addedFlex),
          // Like and menu buttons around the length.
          const SizedBox(width: TrackColumns.buttonWidth + 16),
          SizedBox(
            width: TrackColumns.durationWidth,
            child: Icon(Icons.schedule_rounded, size: 18, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(width: TrackColumns.buttonWidth),
        ]),
      ),
      const Divider(height: 1, indent: 16, endIndent: 16),
    ]);
  }
}
