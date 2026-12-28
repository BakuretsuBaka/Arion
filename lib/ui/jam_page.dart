import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../core/track.dart';
import '../l10n/tr.dart';
import '../services/jam.dart';
import '../services/player.dart';
import '../services/settings.dart';
import '../services/user_library.dart';
import 'jam_qr.dart';
import 'queue_page.dart';
import 'widgets/findable.dart';
import 'widgets/artwork.dart';
import 'widgets/track_actions.dart' show toast;
import 'widgets/mini_player.dart';
import '../services/share_origin.dart';

/// Start a Jam on this device, or join someone else's.
class JamPage extends StatelessWidget {
  const JamPage({super.key});

  @override
  Widget build(BuildContext context) {
    final jam = context.watch<JamService>();
    return Scaffold(
      // A guest's bar would only repeat what this page shows.
      bottomNavigationBar: jam.role == JamRole.guest ? null : const MiniPlayer(),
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
  bool _listen = false;

  @override
  void initState() {
    super.initState();
    // Your name from Settings, ready filled in; change it just for this Jam.
    _name.text = String.fromCharCodes(context.read<SettingsService>().shareName.runes.take(24));
  }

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
    // Joining a Jam: your own song stops, the Jam is what plays now.
    if (err == null && context.read<JamService>().role == JamRole.guest) {
      context.read<PlayerService?>()?.pause().ignore();
    }
    setState(() => _busy = false);
    if (err != null) toast(context, err);
  }

  Future<void> _scanCode() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    setState(() => _busy = true);
    final code = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const JamQrScanner()),
    );
    if (!mounted) return;
    if (code != null) _code.text = code;
    setState(() => _busy = false);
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
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('Listen on this device')),
              subtitle: Text(tr('Plays the Jam’s music here too, in step with the host. Without it, the music only plays on the host’s device and you control it from here.')),
              value: _listen,
              onChanged: (v) => setState(() => _listen = v),
            ),
            Text(tr('You need to be on the same Wi-Fi as the host.'), style: TextStyle(color: scheme.onSurfaceVariant)),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.icon(
                onPressed: _busy ? null : () => _run(() => jam.join(_code.text, _name.text, listen: _listen)),
                icon: const Icon(Icons.login_rounded),
                label: Text(tr('Join')),
              ),
              if (JamQrScanner.supported)
                OutlinedButton.icon(
                  onPressed: _busy ? null : _scanCode,
                  icon: const Icon(Icons.qr_code_scanner_rounded),
                  label: Text(tr('Scan QR code')),
                ),
            ]),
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
        title: Text(tr('Let guests change what’s playing')),
        subtitle: Text(tr('They can skip, play a song now, reorder and remove songs. Adding songs is always allowed.')),
        value: jam.allowControl,
        onChanged: jam.setAllowControl,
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

class _Busy extends StatelessWidget {
  const _Busy();

  @override
  Widget build(BuildContext context) => const Padding(
    padding: EdgeInsets.all(12),
    child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
  );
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
  String _asked = '';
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
    _asked = q;
    final r = await jam.searchSongs(q);
    // Searched for something else meanwhile: that answer counts.
    if (!mounted || _asked != q) return;
    setState(() {
      _results = r;
      _searching = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final jam = context.watch<JamService>();
    // The hearts follow what you like and unlike elsewhere.
    context.watch<UserLibrary?>();
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final now = jam.nowPlaying;

    // The host's files can be kept: the heart saves a copy here.
    Widget? heart(JamTrack t) {
      if (!t.file || !jam.canShareFiles) return null;
      if (jam.working.contains(t.id)) return const _Busy();
      final done = jam.isSaved(t);
      return IconButton(
        tooltip: done ? tr('Saved to your library') : tr('Save to your library'),
        icon: Icon(done ? Icons.favorite_rounded : Icons.favorite_border_rounded, color: done ? scheme.primary : null),
        onPressed: done
            ? null
            : () async {
                final ok = await jam.saveSong(t);
                if (context.mounted) toast(context, ok ? tr('Saved to your library') : tr('Couldn’t get that song'));
              },
      );
    }

    Widget tile(JamTrack t, {Widget? trailing}) {
      final like = heart(t);
      return ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Artwork(url: t.artUrl, size: 48, radius: 8),
        title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: like == null
            ? trailing
            : Row(mainAxisSize: MainAxisSize.min, children: [like, ?trailing]),
      );
    }

    // Your own files that match, to send to the host.
    final own = _results == null || !jam.canShareFiles ? const <Track>[] : jam.files!.search(_asked, limit: 8);

    return ListView(padding: const EdgeInsets.all(16), children: [
      Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: now == null
              ? Text(jam.reconnecting ? tr('Reconnecting to the Jam…') : tr('Nothing is playing. Add a song!'), style: TextStyle(color: scheme.onSurfaceVariant))
              : Row(children: [
                  Artwork(url: now.artUrl, size: 64, radius: 10),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(jam.reconnecting ? tr('Reconnecting to the Jam…') : jam.playing ? tr('Now playing') : tr('Paused'), style: text.labelMedium?.copyWith(color: scheme.primary)),
                      Text(now.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.titleMedium),
                      Text(now.artist, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: scheme.onSurfaceVariant)),
                    ]),
                  ),
                  ?heart(now),
                  if (jam.hostAllowsControl)
                    IconButton(tooltip: tr('Next'), icon: const Icon(Icons.skip_next_rounded), onPressed: jam.skip),
                ]),
        ),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(tr('Listen on this device')),
        subtitle: Text(jam.listenHere
            ? tr('Pausing here only silences this device. When you press play again you catch up with the host.')
            : tr('The music only plays on the host’s device.')),
        value: jam.listenHere,
        onChanged: jam.setListenHere,
      ),
      if (jam.listenHere && jam.cantPlay != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            jam.cantPlay!.file
                ? tr('“{0}” is a file on the host’s device, and the host doesn’t share files, so it can’t play here', [jam.cantPlay!.title])
                : tr('None of your sources has “{0}”, so it can’t play here', [jam.cantPlay!.title]),
            style: TextStyle(color: scheme.error),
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
        if (own.isNotEmpty) ...[
          Text(tr('On this device'), style: text.titleSmall),
          for (final t in own)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Artwork(track: t, file: t.artPath, bytes: t.artBytes, size: 48, radius: 8),
              title: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: jam.working.contains(t.id)
                  ? const _Busy()
                  : IconButton(
                      tooltip: tr('Add to queue'),
                      icon: Icon(_added.contains(t.id) ? Icons.check_rounded : Icons.add_rounded),
                      onPressed: _added.contains(t.id)
                          ? null
                          : () async {
                              final ok = await jam.sendSong(t);
                              if (!context.mounted) return;
                              if (ok) setState(() => _added.add(t.id));
                              toast(context, ok ? tr('Added to the queue') : tr('Couldn’t send that song'));
                            },
                    ),
            ),
          const SizedBox(height: 8),
        ],
        if (_results!.isEmpty && own.isEmpty) Padding(padding: const EdgeInsets.all(12), child: Text(tr('No results'))),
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
          trailing: jam.hostAllowsControl
              // Each entry holds on to its own song: the row the menu hangs
              // on shows the next one once the queue moves.
              ? PopupMenuButton<void>(
                  tooltip: tr('More'),
                  itemBuilder: (_) {
                    void move(int by) {
                      final i = jam.upNext.indexWhere((x) => x.id == t.id);
                      if (i >= 0) jam.moveSong(t, i + by);
                    }

                    return [
                      PopupMenuItem(onTap: () => jam.playNow(t), child: Text(tr('Play now'))),
                      PopupMenuItem(onTap: () => move(-1), child: Text(tr('Move up'))),
                      PopupMenuItem(onTap: () => move(1), child: Text(tr('Move down'))),
                      PopupMenuItem(onTap: () => jam.removeSong(t), child: Text(tr('Remove'))),
                    ];
                  },
                )
              : jam.mine.contains(t.id)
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
