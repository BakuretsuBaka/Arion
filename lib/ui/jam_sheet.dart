import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../core/track.dart';
import '../l10n/tr.dart';
import '../services/jam.dart';
import '../services/player.dart';
import '../services/share_origin.dart';
import 'jam_page.dart';
import 'jam_qr.dart';
import 'queue_page.dart';
import 'search_request.dart';
import 'widgets/artwork.dart';
import 'widgets/jam_parts.dart';
import 'widgets/track_actions.dart';
import 'widgets/tab_shell.dart';

/// The queue: the Jam's while you are in one.
void openQueue(BuildContext context) {
  if (context.read<JamService?>()?.active ?? false) {
    showJamSheet(context);
  } else {
    wholeScreen(context).push(MaterialPageRoute(builder: (_) => const QueuePage()));
  }
}

/// The Jam over whatever page you are on: who is in it, what plays and what
/// comes up.
Future<void> showJamSheet(BuildContext context) => showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 640),
      builder: (_) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: .75,
        minChildSize: .4,
        maxChildSize: 1,
        builder: (_, scroll) => JamSheet(scroll: scroll),
      ),
    );

/// The Jam's code, to scan, copy or send.
class JamInvite extends StatelessWidget {
  const JamInvite({super.key, required this.code});
  final String code;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      SelectableText(code,
          textAlign: TextAlign.center,
          style: text.headlineMedium?.copyWith(fontFamily: 'monospace', fontWeight: FontWeight.w700, letterSpacing: 1)),
      const SizedBox(height: 12),
      Wrap(spacing: 8, children: [
        OutlinedButton.icon(
          onPressed: () {
            Clipboard.setData(ClipboardData(text: code));
            toast(context, tr('Code copied'));
          },
          icon: const Icon(Icons.copy_rounded),
          label: Text(tr('Copy')),
        ),
        OutlinedButton.icon(
          onPressed: () => SharePlus.instance.share(ShareParams(sharePositionOrigin: shareOrigin, text: tr('Join my Arion Jam with this code: {0}', [code]))),
          icon: const Icon(Icons.ios_share_rounded),
          label: Text(tr('Share')),
        ),
      ]),
      if (code.isNotEmpty) ...[
        const SizedBox(height: 16),
        JamQrCode(code: code),
        const SizedBox(height: 8),
        Text(tr('Scan in Arion to join'), style: text.bodySmall),
      ],
    ]);
  }
}

class JamSheet extends StatefulWidget {
  const JamSheet({super.key, this.scroll});
  final ScrollController? scroll;

  @override
  State<JamSheet> createState() => _JamSheetState();
}

class _JamSheetState extends State<JamSheet> {
  bool _closing = false;

  /// The Jam is over: so is its sheet.
  void _close() {
    if (_closing) return;
    _closing = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final route = mounted ? ModalRoute.of(context) : null;
      if (route != null && route.isActive && !route.isFirst) Navigator.of(context).removeRoute(route);
    });
  }

  void _invite(String code) => showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(tr('Invite to the Jam')),
          content: SingleChildScrollView(child: SizedBox(width: 280, child: JamInvite(code: code))),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Close')))],
        ),
      );

  Future<void> _leave(JamService jam) async {
    if (jam.role == JamRole.host && jam.guestNames.isNotEmpty) {
      final sure = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(tr('End the Jam for everyone?')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(tr('End Jam'))),
          ],
        ),
      );
      if (sure != true) return;
    }
    await jam.stop();
  }

  @override
  Widget build(BuildContext context) {
    final jam = context.watch<JamService>();
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    if (!jam.active) {
      _close();
      return const SizedBox.shrink();
    }
    final host = jam.role == JamRole.host;
    // The host's queue is the player's own; a guest has the host's word for it.
    final player = host ? context.watch<PlayerService>() : null;
    final code = jam.inviteCode;
    final red = TextButton.styleFrom(foregroundColor: scheme.error);

    final Widget? now;
    final Widget list;
    final int count;
    if (player != null) {
      final current = player.current;
      final first = player.index + 1;
      final up = player.upNext, by = jam.addersOf(up);
      count = up.length;
      now = current == null
          ? null
          : _Row(
              art: Artwork(track: current, bytes: current.artBytes, url: current.artUrl, size: 48, radius: 6),
              title: current.title,
              artist: current.artist,
              playing: true,
              trailing: [
                IconButton(
                  tooltip: player.playingOrStarting ? tr('Pause') : tr('Play'),
                  icon: Icon(player.playingOrStarting ? Icons.pause_rounded : Icons.play_arrow_rounded),
                  onPressed: player.toggle,
                ),
              ],
            );
      list = SliverReorderableList(
        itemCount: count,
        onReorderItem: (from, to) => player.move(first + from, first + to),
        itemBuilder: (context, i) {
          final Track t = up[i];
          return _Row(
            key: ValueKey('${t.id}#$i'),
            index: i,
            art: Artwork(track: t, bytes: t.artBytes, url: t.artUrl, size: 48, radius: 6),
            title: t.title,
            artist: t.artist,
            addedBy: by[i],
            onTap: () => player.jumpTo(first + i),
            trailing: [
              IconButton(tooltip: tr('Remove from queue'), icon: const Icon(Icons.close_rounded), onPressed: () => player.removeAt(first + i)),
            ],
          );
        },
      );
    } else {
      final current = jam.nowPlaying;
      final up = jam.upNext;
      count = up.length;
      now = current == null
          ? null
          : _Row(
              art: Artwork(url: current.artUrl, size: 48, radius: 6),
              title: current.title,
              artist: current.artist,
              playing: true,
              trailing: [
                JamHeart(current),
                if (jam.canControl)
                  IconButton(
                    tooltip: jam.playing ? tr('Pause') : tr('Play'),
                    icon: Icon(jam.playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
                    onPressed: jam.toggle,
                  ),
              ],
            );
      list = SliverReorderableList(
        itemCount: count,
        onReorderItem: (from, to) => jam.moveSong(up[from], to),
        itemBuilder: (context, i) {
          final t = up[i];
          return _Row(
            key: ValueKey('${t.id}#${t.entry ?? i}'),
            index: jam.hostAllowsControl ? i : null,
            art: Artwork(url: t.artUrl, size: 48, radius: 6),
            title: t.title,
            artist: t.artist,
            addedBy: jam.adderOf(t),
            onTap: jam.hostAllowsControl ? () => jam.playNow(t) : null,
            trailing: [
              if (jam.hostAllowsControl || (t.yours ?? jam.mine.contains(t.id)))
                IconButton(tooltip: tr('Remove from queue'), icon: const Icon(Icons.close_rounded), onPressed: () => jam.removeSong(t)),
            ],
          );
        },
      );
    }

    void add() {
      final search = context.read<SearchRequests?>();
      Navigator.of(context).popUntil((route) => route.isFirst);
      search?.open();
    }

    return Column(children: [
      Expanded(
        child: CustomScrollView(controller: widget.scroll, slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(jam.reconnecting ? tr('Reconnecting to the Jam…') : jamTitle(jam), style: text.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
                const SizedBox(height: 8),
                Row(children: [
                  if (code != null) ...[
                    IconButton.filledTonal(
                      tooltip: tr('Invite to the Jam'),
                      constraints: const BoxConstraints.tightFor(width: 36, height: 36),
                      padding: EdgeInsets.zero,
                      icon: const Icon(Icons.add_rounded),
                      onPressed: () => _invite(code),
                    ),
                    const SizedBox(width: 8),
                  ],
                  JamAvatars(jam.people, size: 32),
                  const Spacer(),
                  TextButton(style: red, onPressed: () => _leave(jam), child: Text(host ? tr('End') : tr('Leave'))),
                ]),
                if (jam.people.any((p) => p.name.isNotEmpty))
                  Padding(
                    padding: const EdgeInsets.only(top: 4, right: 8),
                    child: Text(jam.people.map((p) => p.name).where((name) => name.isNotEmpty).join(', '),
                        maxLines: 2, overflow: TextOverflow.ellipsis, style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                  ),
              ]),
            ),
          ),
          SliverToBoxAdapter(
            child: now ??
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
                  child: Text(tr('Nothing is playing. Add a song!'), style: TextStyle(color: scheme.onSurfaceVariant)),
                ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 12, 4),
              child: Row(children: [
                Expanded(
                  child: Text(count == 0 ? tr('The queue is empty') : tr('Up next'), style: text.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                ),
                if (player != null && count > 0) TextButton(onPressed: () => clearWithUndo(context, player, player.clearUpNext), child: Text(tr('Clear'))),
              ]),
            ),
          ),
          list,
          if (jam.moreCount > 0 && !host)
            SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.fromLTRB(20, 8, 20, 8), child: Text(tr('+ {0} more', ['${jam.moreCount}'])))),
          const SliverToBoxAdapter(child: SizedBox(height: 16)),
        ]),
      ),
      SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Row(children: [
            Expanded(child: FilledButton.icon(onPressed: add, icon: const Icon(Icons.add_rounded), label: Text(tr('Add songs')))),
            const SizedBox(width: 8),
            IconButton.filledTonal(
              tooltip: tr('Jam options'),
              icon: const Icon(Icons.tune_rounded),
              onPressed: () {
                final navigator = Navigator.of(context)..pop();
                openPage(navigator, MaterialPageRoute<void>(builder: (_) => const JamPage()));
              },
            ),
          ]),
        ),
      ),
    ]);
  }
}

class _Row extends StatelessWidget {
  const _Row({super.key, required this.art, required this.title, required this.artist, required this.trailing, this.playing = false, this.addedBy, this.index, this.onTap});
  final Widget art;
  final String title, artist;
  final List<Widget> trailing;
  final bool playing;

  /// The guest who added it.
  final JamPerson? addedBy;

  /// Its place in the list, where it can be moved.
  final int? index;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final row = Material(
      type: MaterialType.transparency,
      child: ListTile(
        contentPadding: const EdgeInsets.only(left: 20, right: 8),
        horizontalTitleGap: 12,
        leading: art,
        title: Text(title,
            maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500, color: playing ? scheme.primary : null)),
        subtitle: Row(children: [
          if (addedBy case final person?) ...[
            Tooltip(message: tr('Added by {0}', [person.name]), child: JamAvatar(person, size: 16)),
            const SizedBox(width: 6),
          ],
          Flexible(child: Text(artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant))),
        ]),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          ...trailing,
          if (index case final i?)
            ReorderableDragStartListener(index: i, child: const Padding(padding: EdgeInsets.all(8), child: Icon(Icons.drag_handle_rounded))),
        ]),
        onTap: onTap,
      ),
    );
    return index == null ? row : ReorderableDelayedDragStartListener(index: index!, child: row);
  }
}
