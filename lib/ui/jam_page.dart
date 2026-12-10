import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../l10n/tr.dart';
import '../services/jam.dart';
import 'queue_page.dart';
import 'widgets/findable.dart';
import 'widgets/artwork.dart';
import 'widgets/track_actions.dart' show toast;
import 'widgets/mini_player.dart';

/// Start a Jam on this device, or join someone else's.
class JamPage extends StatelessWidget {
  const JamPage({super.key});

  @override
  Widget build(BuildContext context) {
    final jam = context.watch<JamService>();
    return Scaffold(
      bottomNavigationBar: const MiniPlayer(),
      appBar: AppBar(title: Text(tr('Jam'))),
      body: switch (jam.role) {
        JamRole.off => const _Start(),
        JamRole.host => const _Host(),
        JamRole.guest => const _Guest(),
      },
    );
  }
}

class _Start extends StatefulWidget {
  const _Start();

  @override
  State<_Start> createState() => _StartState();
}

class _StartState extends State<_Start> {
  final _code = TextEditingController();
  final _name = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _code.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _run(Future<String?> Function() job) async {
    setState(() => _busy = true);
    final err = await job();
    if (!mounted) return;
    setState(() => _busy = false);
    if (err != null) toast(context, err);
  }

  @override
  Widget build(BuildContext context) {
    final jam = context.read<JamService>();
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final notice = context.select<JamService, String?>((j) => j.notice);
    return ListView(padding: const EdgeInsets.all(16), children: [
      if (notice != null)
        Card(
          color: scheme.secondaryContainer,
          child: Padding(padding: const EdgeInsets.all(14), child: Text(notice)),
        ),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tr('Start a Jam'), style: text.titleMedium),
            const SizedBox(height: 6),
            Text(
              tr('Music plays on this device. People nearby join with a code, search and add songs to the queue. Everyone needs to be on the same Wi-Fi, or connected to your hotspot.'),
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _busy ? null : () => _run(jam.startHosting),
              icon: const Icon(Icons.wifi_tethering_rounded),
              label: Text(tr('Start a Jam')),
            ),
          ]),
        ),
      ),
      const SizedBox(height: 12),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tr('Join a Jam'), style: text.titleMedium),
            const SizedBox(height: 12),
            TextField(
              controller: _code,
              textCapitalization: TextCapitalization.characters,
              autocorrect: false,
              decoration: InputDecoration(labelText: tr('Code'), hintText: 'XXXX-XXXX-XXXX-X', border: const OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _name,
              maxLength: 24,
              decoration: InputDecoration(labelText: tr('Your name (optional)'), border: const OutlineInputBorder()),
            ),
            FilledButton.icon(
              onPressed: _busy ? null : () => _run(() => jam.join(_code.text, _name.text)),
              icon: const Icon(Icons.login_rounded),
              label: Text(tr('Join')),
            ),
          ]),
        ),
      ),
    ]);
  }
}

class _Host extends StatelessWidget {
  const _Host();

  @override
  Widget build(BuildContext context) {
    final jam = context.watch<JamService>();
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final code = jam.code ?? '';
    return ListView(padding: const EdgeInsets.all(16), children: [
      Text(tr('Your Jam is on'), style: text.titleMedium),
      const SizedBox(height: 4),
      Text(tr('Share this code. Music plays on this device.'), style: TextStyle(color: scheme.onSurfaceVariant)),
      const SizedBox(height: 12),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(children: [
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
                onPressed: () => SharePlus.instance.share(ShareParams(text: tr('Join my Arion Jam with this code: {0}', [code]))),
                icon: const Icon(Icons.ios_share_rounded),
                label: Text(tr('Share')),
              ),
            ]),
          ]),
        ),
      ),
      if (jam.addresses.length > 1) ...[
        const SizedBox(height: 8),
        Text(tr('If others can’t join, pick another network:'), style: TextStyle(color: scheme.onSurfaceVariant)),
        const SizedBox(height: 4),
        Wrap(spacing: 8, children: [
          for (final a in jam.addresses)
            ChoiceChip(
              label: Text('${a.interfaceName} · ${a.text}'),
              selected: jam.address == a,
              onSelected: (_) => jam.selectAddress(a),
            ),
        ]),
      ],
      const SizedBox(height: 8),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(tr('Guests can skip songs')),
        value: jam.allowSkip,
        onChanged: jam.setAllowSkip,
      ),
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.queue_music_rounded),
        title: Text(tr('Queue')),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const QueuePage())),
      ),
      const Divider(),
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Text(jam.guests.isEmpty ? tr('Nobody has joined yet') : tr('In the Jam'), style: text.titleSmall),
      ),
      for (final (id, name) in jam.guests)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.person_rounded),
          title: Text(name),
          trailing: IconButton(
            tooltip: tr('Remove'),
            icon: const Icon(Icons.person_remove_rounded),
            onPressed: () => jam.kick(id),
          ),
        ),
      const SizedBox(height: 16),
      FilledButton.tonalIcon(
        onPressed: jam.stop,
        icon: const Icon(Icons.stop_circle_outlined),
        label: Text(tr('End Jam')),
      ),
    ]);
  }
}

class _Guest extends StatefulWidget {
  const _Guest();

  @override
  State<_Guest> createState() => _GuestState();
}

class _GuestState extends State<_Guest> {
  final _query = TextEditingController();
  final _queryFocus = FocusNode();
  List<JamTrack>? _results;
  bool _searching = false;
  final Set<String> _added = {};

  @override
  void dispose() {
    _queryFocus.dispose();
    _query.dispose();
    super.dispose();
  }

  Future<void> _search(JamService jam) async {
    final q = _query.text.trim();
    if (q.isEmpty) return;
    setState(() => _searching = true);
    final r = await jam.searchSongs(q);
    if (!mounted) return;
    setState(() {
      _results = r;
      _searching = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final jam = context.watch<JamService>();
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final now = jam.nowPlaying;

    Widget tile(JamTrack t, {Widget? trailing}) => ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Artwork(url: t.artUrl, size: 48, radius: 8),
          title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: trailing,
        );

    return ListView(padding: const EdgeInsets.all(16), children: [
      Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: now == null
              ? Text(tr('Nothing is playing. Add a song!'), style: TextStyle(color: scheme.onSurfaceVariant))
              : Row(children: [
                  Artwork(url: now.artUrl, size: 64, radius: 10),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(jam.playing ? tr('Now playing') : tr('Paused'), style: text.labelMedium?.copyWith(color: scheme.primary)),
                      Text(now.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.titleMedium),
                      Text(now.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: scheme.onSurfaceVariant)),
                    ]),
                  ),
                  if (jam.hostAllowsSkip)
                    IconButton(tooltip: tr('Next'), icon: const Icon(Icons.skip_next_rounded), onPressed: jam.skip),
                ]),
        ),
      ),
      const SizedBox(height: 12),
      Findable(
        onFind: () {
          _queryFocus.requestFocus();
          _query.selection = TextSelection(baseOffset: 0, extentOffset: _query.text.length);
        },
        child: TextField(
        controller: _query,
        focusNode: _queryFocus,
        textInputAction: TextInputAction.search,
        onSubmitted: (_) => _search(jam),
        decoration: InputDecoration(
          hintText: tr('Search songs to add'),
          prefixIcon: const Icon(Icons.search_rounded),
          border: const OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(28))),
          suffixIcon: _searching
              ? const Padding(padding: EdgeInsets.all(12), child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)))
              : null,
        ),
      )),
      if (_results != null) ...[
        const SizedBox(height: 8),
        if (_results!.isEmpty) Padding(padding: const EdgeInsets.all(12), child: Text(tr('No results'))),
        for (final t in _results!)
          tile(
            t,
            trailing: IconButton(
              tooltip: tr('Add to queue'),
              icon: Icon(_added.contains(t.id) ? Icons.check_rounded : Icons.add_rounded),
              onPressed: _added.contains(t.id)
                  ? null
                  : () {
                      jam.addSong(t);
                      setState(() => _added.add(t.id));
                      toast(context, tr('Added to the queue'));
                    },
            ),
          ),
      ],
      const Divider(height: 32),
      Text(jam.upNext.isEmpty ? tr('The queue is empty') : tr('Up next'), style: text.titleSmall),
      const SizedBox(height: 4),
      for (final t in jam.upNext)
        tile(
          t,
          trailing: jam.mine.contains(t.id)
              ? IconButton(tooltip: tr('Remove'), icon: const Icon(Icons.close_rounded), onPressed: () => jam.removeSong(t))
              : null,
        ),
      if (jam.moreCount > 0) Padding(padding: const EdgeInsets.all(8), child: Text(tr('+ {0} more', ['${jam.moreCount}']))),
      if (jam.others.isNotEmpty) ...[
        const Divider(height: 32),
        Text(tr('In the Jam'), style: text.titleSmall),
        const SizedBox(height: 4),
        Text(jam.others.join(', '), style: TextStyle(color: scheme.onSurfaceVariant)),
      ],
      const SizedBox(height: 16),
      FilledButton.tonalIcon(
        onPressed: jam.stop,
        icon: const Icon(Icons.logout_rounded),
        label: Text(tr('Leave Jam')),
      ),
    ]);
  }
}
