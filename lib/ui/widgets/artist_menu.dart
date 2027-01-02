import '../artist_about.dart';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/errors.dart';
import '../../core/track.dart';
import '../../l10n/tr.dart';
import '../../services/page_share.dart';
import '../../services/player.dart';
import '../../services/settings.dart';
import '../../services/song_code.dart';
import '../../services/user_library.dart';
import '../../sources/source.dart';
import '../song_code_dialog.dart';
import 'track_actions.dart';

/// The ⋯ menu of an artist's page: follow, don't play, radio, link and code.
class ArtistMenu extends StatelessWidget {
  const ArtistMenu({super.key, required this.name, required this.songs, this.link, this.merch, this.links, this.station, this.extra, this.about, this.members, this.openMember, this.memberOf, this.openBand, this.support, this.offline = false});

  /// What the page offers besides, on top: its own songs' entries.
  final List<(IconData, String, VoidCallback)> Function()? extra;

  /// The page where the artist sells their music or takes support.
  final String? Function()? support;

  /// Opens what is known about them.
  final VoidCallback? about;

  /// The band's members, where the page's source lists them.
  final List<BandMember> Function()? members;

  /// Opens the page of a member who has one.
  final void Function(OnlineResult artist)? openMember;

  /// Bands this artist is in, as far as their pages have been seen.
  final List<({String source, OnlineResult page})> Function()? memberOf;
  final void Function(String source, OnlineResult page)? openBand;

  final String name;

  /// The artist's songs, for the radio to start from.
  final Future<List<Track>> Function() songs;

  /// Their page's address; null where it has to be looked up by name.
  final String? link;
  final bool offline;

  /// How to find their shop page, when the menu opens; null where the source
  /// has no shops. The finding itself waits for a click.
  final Future<String?> Function()? Function()? merch;

  /// Their site and profiles, when the menu opens.
  final List<({String label, String url})> Function()? links;

  /// The source's own station for this very artist, asked before anything.
  final Future<List<Track>> Function()? station;

  Future<void> _shop(BuildContext context, Future<String?> Function() find) async {
    try {
      final shop = await find();
      if (shop != null) {
        await launchUrl(Uri.parse(shop), mode: LaunchMode.externalApplication);
      } else if (context.mounted) {
        toast(context, tr('No shop found for {0}', [name]));
      }
    } catch (e) {
      logError('Could not look for an artist’s shop', e);
      if (context.mounted) toast(context, tr('Couldn’t open link: {0}', [friendlyError(e)]));
    }
  }

  Future<void> _radio(BuildContext context) async {
    try {
      final from = [for (final t in await songs()) if (t.isPlayable) t];
      if (!context.mounted) return;
      if (from.isEmpty) return toast(context, tr('No songs to start a mix from'));
      // One of their first few, so it isn't the same radio each time.
      await startSongRadio(context, from[Random().nextInt(min(5, from.length))], label: name, station: station);
    } catch (e) {
      logError('Could not start an artist radio', e);
      if (context.mounted) toast(context, tr('Couldn’t open link: {0}', [friendlyError(e)]));
    }
  }

  /// The "Copy link" entry, also on ⌘C.
  Future<void> copy(BuildContext context) async {
    var page = link;
    if (page == null && !offline) page = await findArtistLink(context, name);
    if (!context.mounted) return;
    // No page found anywhere: the Arion code's link finds them by name.
    page ??= pageCode(CodeKind.artist, title: name, subtitle: tr('Artist'));
    await sharePage(context, CodeKind.artist, title: name, subtitle: tr('Artist'), link: page);
  }

  /// What the menu offers, also where it is opened from a card.
  List<(IconData, String, VoidCallback)> actions(BuildContext context) {
    final user = context.read<UserLibrary>();
    final following = user.isFollowing(name), blocked = user.isBlocked(name);
    return [
      (following ? Icons.favorite_rounded : Icons.favorite_border_rounded, following ? tr('Unfollow') : tr('Follow'), () {
        following ? user.unfollow(name) : user.follow(name);
        toast(context, following ? tr('Unfollowed {0}', [name]) : tr('Following {0}', [name]));
      }),
      (blocked ? Icons.check_circle_outline_rounded : Icons.block_rounded,
          blocked ? tr('Allow this artist to play') : tr('Don’t play this artist'), () {
        user.setBlocked(name, !blocked);
        context.read<PlayerService>().blocksChanged();
        toast(context, blocked ? tr('{0} can be played again', [name]) : tr('{0} won’t be played', [name]));
      }),
      if (!blocked && !offline) (Icons.auto_awesome_motion_rounded, tr('Start artist mix'), () => _radio(context)),
      (isPhone ? Icons.share_rounded : Icons.link_rounded, isPhone ? tr('Share') : tr('Copy link'), () => copy(context)),
      (Icons.qr_code_rounded, tr('Show Arion code'), () => showPageCode(context, title: name, subtitle: tr('Artist'),
          code: pageCode(CodeKind.artist, title: name, subtitle: tr('Artist'), link: link))),
      if (about case final open?) (Icons.info_outline_rounded, tr('About'), open),
      if (members?.call() case final band? when band.isNotEmpty)
        (Icons.groups_outlined, tr('Band members'), () => showBandMembers(context, name, band, onOpen: openMember ?? (_) {})),
      for (final band in memberOf?.call() ?? const <({String source, OnlineResult page})>[])
        (Icons.group_outlined, tr('Member of {0}', [band.page.title]), () => openBand?.call(band.source, band.page)),
      if (support?.call() case final url?)
        (Icons.favorite_border_rounded, tr('Buy or support'), () => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication)),
      if (merch?.call() case final find?) (Icons.shopping_bag_outlined, tr('Merch'), () => _shop(context, find)),
      for (final l in links?.call() ?? const <({String label, String url})>[])
        (l.label == 'Website' ? Icons.language_rounded : Icons.open_in_new_rounded, l.label == 'Website' ? tr('Website') : l.label,
            () => launchUrl(Uri.parse(l.url), mode: LaunchMode.externalApplication)),
    ];
  }

  @override
  Widget build(BuildContext context) => PopupMenuButton<VoidCallback>(
    useRootNavigator: true,
    icon: const Icon(Icons.more_horiz_rounded),
    onSelected: (run) => run(),
    itemBuilder: (_) => [
      for (final (icon, label, run) in [...?extra?.call(), ...actions(context)])
        PopupMenuItem(value: run, child: Row(children: [Icon(icon), const SizedBox(width: 12), Flexible(child: Text(label))])),
    ],
  );
}

/// The artist's page on the first of your sources that has one.
Future<String?> findArtistLink(BuildContext context, String name) async {
  final settings = context.read<SettingsService>();
  final sources = [for (final s in context.read<List<OnlineSource>>()) if (settings.sourceEnabled(s.id)) s];
  for (final s in sources) {
    try {
      final hit = bestArtist(await s.searchArtists(name).timeout(const Duration(seconds: 8)), name);
      if (hit != null) {
        if (artistLink(hit, s.id) case final link?) return link;
      }
    } catch (_) {
      // The next source.
    }
  }
  return null;
}
