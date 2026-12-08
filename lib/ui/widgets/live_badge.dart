import 'package:flutter/material.dart';

import 'package:provider/provider.dart';

import '../../core/track.dart';
import '../../services/settings.dart';
import '../../services/song_match.dart';
import '../../services/user_library.dart';
import '../../sources/source.dart';
import '../search_request.dart';
import 'text_link.dart';
import 'track_actions.dart' show likeMessage;
import '../../l10n/tr.dart';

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
        tr('LIVE'),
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
            ? TextLink(text: tr('Live radio'), style: style)
            : Tooltip(
                message: tr('Search for this song'),
                child: TextLink(text: title!, style: style, onTap: () => context.read<SearchRequests>().searchFor(title!)),
              ),
      ),
      if (title != null) _SaveOnAir(key: ValueKey(title), title: title!, small: small),
    ]);
  }
}

/// ♡ next to the song on air: finds it among your sources in the background
/// and saves it to Liked Songs (with Undo). Tap again to remove it.
class _SaveOnAir extends StatefulWidget {
  const _SaveOnAir({super.key, required this.title, required this.small});
  final String title;
  final bool small;

  @override
  State<_SaveOnAir> createState() => _SaveOnAirState();
}

class _SaveOnAirState extends State<_SaveOnAir> {
  bool _busy = false;
  Track? _saved;

  Future<void> _save() async {
    final user = context.read<UserLibrary>();
    final messenger = ScaffoldMessenger.of(context);
    final saved = _saved;
    if (saved != null) {
      if (user.isLiked(saved)) user.toggleLike(saved);
      setState(() => _saved = null);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(likeMessage(context, saved, nowLiked: false)), behavior: SnackBarBehavior.floating));
      return;
    }
    final settings = context.read<SettingsService>();
    final sources = context.read<List<OnlineSource>>().where((s) => s.streamable && settings.sourceEnabled(s.id));
    setState(() => _busy = true);
    final t = await findOnAirSong(widget.title, sources);
    if (!mounted) return;
    setState(() => _busy = false);
    if (t == null) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
            content: Text(tr('Couldn’t find this song. Tap its title to search for it.')),
            behavior: SnackBarBehavior.floating));
      return;
    }
    final already = user.isLiked(t);
    if (!already) user.like(t);
    setState(() => _saved = t);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(already ? tr('“{0}” by {1} is already in Liked Songs', [t.title, t.artist]) : tr('Saved “{0}” by {1}', [t.title, t.artist])),
        action: already
            ? null
            : SnackBarAction(
                label: tr('Undo'),
                onPressed: () {
                  if (user.isLiked(t)) user.toggleLike(t);
                  if (mounted) setState(() => _saved = null);
                },
              ),
      ));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final size = widget.small ? 16.0 : 20.0;
    final liked = _saved != null && context.select((UserLibrary user) => user.isLiked(_saved!));
    return IconButton(
      tooltip: liked ? tr('Remove from Liked Songs') : tr('Save this song to Liked Songs'),
      visualDensity: VisualDensity.compact,
      iconSize: size,
      onPressed: _busy ? null : _save,
      icon: _busy
          ? SizedBox(width: size, height: size, child: const CircularProgressIndicator(strokeWidth: 2))
          : Icon(liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
              color: liked ? scheme.primary : scheme.onSurfaceVariant),
    );
  }
}
