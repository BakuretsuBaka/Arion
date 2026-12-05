import 'package:flutter/material.dart';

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
class LiveStatus extends StatelessWidget {
  const LiveStatus({super.key, this.title, this.small = false});
  final String? title;
  final bool small;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      LiveBadge(small: small),
      const SizedBox(width: 10),
      Flexible(
        child: Text(
          title ?? 'Live radio',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: scheme.onSurfaceVariant, fontSize: small ? 12 : 15),
        ),
      ),
    ]);
  }
}
