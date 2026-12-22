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
  // Shared by every ♡ (mini player, full player, a reopened one), so a song
  // just liked stays red wherever it shows. Kept per library.
  static final _memory = Expando<({Map<String, Track> saved, ValueNotifier<Set<String>> busy})>();
  late final _user = context.read<UserLibrary>();
  late final _kept = _memory[_user] ??= (saved: <String, Track>{}, busy: ValueNotifier(const <String>{}));

  Future<void> _save() async {
    final user = _user;
    final kept = _kept;
    final title = widget.title;
    final messenger = ScaffoldMessenger.of(context);
    final saved = kept.saved[title];
    if (saved != null && user.isLiked(saved)) {
      kept.saved.remove(title);
      user.toggleLike(saved);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(likeMessage(context, saved, nowLiked: false)), behavior: SnackBarBehavior.floating));
      return;
    }
    final settings = context.read<SettingsService>();
    final sources = context.read<List<OnlineSource>>().where((s) => settings.sourceEnabled(s.id));
    final missing = tr('Couldn’t find this song. Tap its title to search for it.');
    // The search takes a while: closing the player meanwhile still saves it.
    kept.busy.value = {...kept.busy.value, title};
    final Track? t;
    try {
      t = await findOnAirSong(title, sources);
    } finally {
      kept.busy.value = {...kept.busy.value}..remove(title);
    }
    if (t == null) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(missing), behavior: SnackBarBehavior.floating));
      return;
    }
    final found = t;
    final already = user.isLiked(found);
    kept.saved[title] = found;
    if (!already) user.like(found);
    if (mounted) setState(() {});
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        // With a button it would otherwise stay until pressed.
        persist: false,
        content: Text(already ? tr('“{0}” by {1} is already in Liked Songs', [found.title, found.artist]) : tr('Saved “{0}” by {1}', [found.title, found.artist])),
        action: already
            ? null
            : SnackBarAction(
                label: tr('Undo'),
                onPressed: () {
                  kept.saved.remove(title);
                  if (user.isLiked(found)) user.toggleLike(found);
                },
              ),
      ));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final size = widget.small ? 16.0 : 20.0;
    final kept = _kept;
    final liked = context.select((UserLibrary user) {
      final saved = kept.saved[widget.title];
      return saved != null && user.isLiked(saved);
    });
    return ValueListenableBuilder(
      valueListenable: _kept.busy,
      builder: (context, busy, _) {
        final searching = busy.contains(widget.title);
        return IconButton(
      tooltip: liked ? tr('Remove from Liked Songs') : tr('Save this song to Liked Songs'),
      visualDensity: VisualDensity.compact,
      iconSize: size,
      onPressed: searching ? null : _save,
      icon: searching
          ? SizedBox(width: size, height: size, child: const CircularProgressIndicator(strokeWidth: 2))
          : Icon(liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
              color: liked ? scheme.primary : scheme.onSurfaceVariant),
        );
      },
    );
  }
}
