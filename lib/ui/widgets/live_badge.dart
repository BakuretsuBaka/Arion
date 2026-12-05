import 'package:flutter/material.dart';

import '../search_request.dart';
import 'text_link.dart';

/// The red "LIVE" pill shown for radio stations instead of a seek bar.
class LiveBadge extends StatelessWidget {
  const LiveBadge({super.key, this.small = false});
  final bool small;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: EdgeInsets.symmetric(horizontal: small ? 6 : 8, vertical: small ? 1 : 3),
      decoration: BoxDecoration(color: scheme.primary, borderRadius: BorderRadius.circular(4)),
      child: Text(
        'LIVE',
        style: TextStyle(
          color: scheme.onPrimary,
          fontSize: small ? 10 : 12,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.8,
        ),
      ),
    );
  }
}

/// LIVE plus what the station says is on air, in place of the seek bar.
/// Click the song to search for it.
class LiveStatus extends StatelessWidget {
  const LiveStatus({super.key, this.title, this.small = false});
  final String? title;
  final bool small;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final style = TextStyle(color: scheme.onSurfaceVariant, fontSize: small ? 12 : 15);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      LiveBadge(small: small),
      const SizedBox(width: 10),
      Flexible(
        child: title == null
            ? TextLink(text: 'Live radio', style: style)
            : Tooltip(
                message: 'Search for this song',
                child: TextLink(text: title!, style: style, onTap: () => searchFor(title!)),
              ),
      ),
    ]);
  }
}
