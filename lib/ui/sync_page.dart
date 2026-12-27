import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../core/errors.dart';
import '../l10n/tr.dart';
import '../services/device_sync.dart';
import '../services/file_sync.dart';
import '../services/library.dart';
import '../services/settings.dart';
import 'devices_sheet.dart';
import 'widgets/track_actions.dart' show toast;
import 'widgets/mini_player.dart';

/// Copy music between your own devices over Wi-Fi: share it on one, get it on
/// the other.
class SyncPage extends StatelessWidget {
  const SyncPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      bottomNavigationBar: const MiniPlayer(),
      appBar: AppBar(title: Text(tr('Sync'))),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: const [_Devices(), SizedBox(height: 12), _Share(), SizedBox(height: 12), _Get()],
      ),
    );
  }
}

/// Devices that keep each other up to date.
class _Devices extends StatefulWidget {
  const _Devices();

  @override
  State<_Devices> createState() => _DevicesState();
}

class _DevicesState extends State<_Devices> {
  final _code = TextEditingController();
  bool _entering = false, _busy = false;
  String? _error;
  DeviceSyncService? _sync;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync = context.read<DeviceSyncService?>();
  }

  @override
  void dispose() {
    _code.dispose();
    // A code is only good while you're looking at it.
    final sync = _sync;
    if (sync != null) scheduleMicrotask(sync.hideCode);
    super.dispose();
  }

  Future<void> _pair() async {
    if (_busy || _code.text.trim().isEmpty) return;
    setState(() => _busy = true);
    final error = await _sync!.pair(_code.text);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
      if (error == null) {
        _entering = false;
        _code.clear();
      }
    });
  }

  String _status(DeviceSyncService sync, PairedDevice device) {
    if (device.outdated) return tr('Update Arion on that device to connect.');
    if (sync.busy && device.reachable) return tr('Syncing…');
    final at = device.syncedAt;
    if (at == null) return device.reachable ? tr('Syncing…') : tr('Not found on this network');
    final time = TimeOfDay.fromDateTime(at).format(context);
    final today = DateUtils.isSameDay(at, DateTime.now());
    final when = today ? time : '${MaterialLocalizations.of(context).formatShortDate(at)}, $time';
    return tr('Last synced {0}', [when]);
  }

  @override
  Widget build(BuildContext context) {
    final sync = context.watch<DeviceSyncService?>();
    if (sync == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final code = sync.code;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr('Keep my devices in sync'), style: text.titleMedium),
          const SizedBox(height: 6),
          Text(
            tr('Paired devices update each other while Arion is open on both and they’re on the same Wi-Fi: liked songs, playlists, albums, podcasts, recently played, listening history, where you left off, and your music files.'),
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 6),
          Text(
            tr('What they send each other is encrypted. Tap a paired device to control what it plays.'),
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
          for (final device in sync.devices)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.devices_rounded),
              title: Text(device.name),
              subtitle: Text(_status(sync, device)),
              onTap: () => showDevices(context),
              trailing: IconButton(
                tooltip: tr('Stop syncing with this device'),
                icon: const Icon(Icons.link_off_rounded),
                onPressed: () => sync.remove(device),
              ),
            ),
          const SizedBox(height: 8),
          if (code != null) ...[
            Text(tr('On your other device, choose “Enter a code” and type:')),
            const SizedBox(height: 8),
            SelectableText(code, style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w800, letterSpacing: 2)),
            const SizedBox(height: 8),
            TextButton(onPressed: sync.hideCode, child: Text(tr('Cancel'))),
          ] else if (_entering) ...[
            TextField(
              controller: _code,
              autofocus: true,
              textCapitalization: TextCapitalization.characters,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: tr('Code'),
                hintText: 'XXXX-XXXX-XXXX-X',
                border: const OutlineInputBorder(),
                errorText: _error,
                errorMaxLines: 3,
              ),
              onSubmitted: (_) => _pair(),
            ),
            const SizedBox(height: 8),
            Wrap(spacing: 8, children: [
              FilledButton(onPressed: _busy ? null : _pair, child: Text(tr('Pair'))),
              TextButton(onPressed: () => setState(() => _entering = false), child: Text(tr('Cancel'))),
            ]),
          ] else
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.icon(
                icon: const Icon(Icons.password_rounded),
                label: Text(tr('Show a code')),
                onPressed: () async {
                  final error = await sync.showCode();
                  if (error != null && context.mounted) toast(context, error);
                },
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.keyboard_rounded),
                label: Text(tr('Enter a code')),
                onPressed: () => setState(() {
                  _entering = true;
                  _error = null;
                }),
              ),
              if (sync.devices.isNotEmpty)
                TextButton.icon(
                  icon: const Icon(Icons.sync_rounded),
                  label: Text(tr('Sync now')),
                  onPressed: sync.busy ? null : () => sync.syncNow(force: true),
                ),
            ]),
        ]),
      ),
    );
  }
}

class _Share extends StatefulWidget {
  const _Share();

  @override
  State<_Share> createState() => _ShareState();
}

class _ShareState extends State<_Share> {
  bool _busy = false;

  Future<void> _start() async {
    final sync = context.read<FileSyncService>();
    final folders = context.read<SettingsService>().libraryFolders;
    setState(() => _busy = true);
    final err = await sync.start(folders);
    if (!mounted) return;
    setState(() => _busy = false);
    if (err != null) toast(context, err);
  }

  @override
  Widget build(BuildContext context) {
    final sync = context.watch<FileSyncService>();
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final code = sync.code;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr('Share this device’s music'), style: text.titleMedium),
          const SizedBox(height: 6),
          if (code == null) ...[
            Text(
              tr('Another device of yours on the same Wi-Fi, or on this device’s hotspot, can copy the songs from your music folders. Nothing leaves your network.'),
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _busy ? null : _start,
              icon: const Icon(Icons.wifi_tethering_rounded),
              label: Text(tr('Start sharing')),
            ),
            // Every file is read before there is a code to show.
            if (_busy) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
              const SizedBox(height: 6),
              Text(tr('Reading your music… The first time, this can take a few minutes.'), style: TextStyle(color: scheme.onSurfaceVariant)),
            ],
          ] else ...[
            Text(tr('Sharing {0} songs ({1}). Enter this code on the other device.', ['${sync.fileCount}', formatBytes(sync.totalBytes)]),
                style: TextStyle(color: scheme.onSurfaceVariant)),
            const SizedBox(height: 12),
            Center(
              child: SelectableText(code,
                  style: text.headlineSmall?.copyWith(fontFamily: 'monospace', fontWeight: FontWeight.w700, letterSpacing: 1)),
            ),
            const SizedBox(height: 8),
            Wrap(spacing: 8, children: [
              OutlinedButton.icon(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: code));
                  toast(context, tr('Code copied'));
                },
                icon: const Icon(Icons.copy_rounded),
                label: Text(tr('Copy')),
              ),
              FilledButton.tonalIcon(
                onPressed: sync.stop,
                icon: const Icon(Icons.stop_circle_outlined),
                label: Text(tr('Stop sharing')),
              ),
            ]),
            if (sync.addresses.length > 1) ...[
              const SizedBox(height: 12),
              Text(tr('If the other device can’t connect, pick another network:'), style: TextStyle(color: scheme.onSurfaceVariant)),
              const SizedBox(height: 4),
              Wrap(spacing: 8, children: [
                for (final a in sync.addresses)
                  ChoiceChip(
                    label: Text('${a.interfaceName} · ${a.text}'),
                    selected: sync.address == a,
                    onSelected: (_) => sync.selectAddress(a),
                  ),
              ]),
            ],
            const SizedBox(height: 8),
            Text(tr('Keep Arion open while the other device copies.'), style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
          ],
        ]),
      ),
    );
  }
}

class _Get extends StatefulWidget {
  const _Get();

  @override
  State<_Get> createState() => _GetState();
}

class _GetState extends State<_Get> {
  final _code = TextEditingController();
  FileSyncClient? _client;
  List<SyncEntry>? _entries;
  Set<SyncEntry> _pending = {};
  final Set<String> _picked = {};
  SyncJob? _job;
  bool _busy = false;
  String? _error;

  late final String _root = p.join(context.read<SettingsService>().downloadFolder, 'Synced');

  @override
  void dispose() {
    _job?.dispose();
    _client?.close();
    _code.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    if (_busy) return;
    final client = FileSyncClient.fromCode(_code.text);
    if (client == null) {
      setState(() => _error = tr('That code doesn’t look right. It has 13 letters and digits.'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final all = await client.manifest();
      final pending = <SyncEntry>{};
      final ledger = await SyncLedger.load(_root);
      for (final entry in all) {
        if (!mounted) break;
        if (!await FileSyncClient.has(_root, entry, ledger: ledger)) pending.add(entry);
      }
      ledger.save();
      if (!mounted) {
        client.close();
        return;
      }
      _client?.close();
      _client = client;
      _entries = all;
      _pending = pending;
      _picked
        ..clear()
        ..addAll(all.map((e) => e.folder));
      _job = null;
      if (all.isEmpty) _error = tr('The other device has no music to share.');
    } on SyncException catch (e) {
      client.close();
      _error = e.message;
    } catch (e) {
      client.close();
      _error = friendlyError(e);
    }
    if (mounted) setState(() => _busy = false);
  }

  List<SyncEntry> get _todo => [
        for (final e in _entries ?? const <SyncEntry>[])
          if (_picked.contains(e.folder) && _pending.contains(e)) e,
      ];

  Future<void> _get() async {
    final todo = _todo;
    if (_busy || todo.isEmpty || _client == null) return;
    final lib = context.read<LibraryService>();
    final settings = context.read<SettingsService>();
    final job = SyncJob(_client!, _root, todo);
    setState(() => _job = job);
    await job.run();
    // New songs show up in the library, also those that came before the page
    // was closed.
    lib.scan([...settings.libraryFolders, settings.downloadFolder]);
    if (!mounted) return;
    setState(() => _pending = _pending.difference(job.copied));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final job = _job;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr('Get music from another device'), style: text.titleMedium),
          const SizedBox(height: 12),
          if (job != null)
            ListenableBuilder(listenable: job, builder: (context, _) => _progress(job, scheme))
          else ...[
            TextField(
              controller: _code,
              textCapitalization: TextCapitalization.characters,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: tr('Code'),
                hintText: 'XXXX-XXXX-XXXX-X',
                border: const OutlineInputBorder(),
                errorText: _error,
                errorMaxLines: 3,
              ),
              onSubmitted: (_) => _connect(),
            ),
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: _busy ? null : _connect,
              icon: _busy
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.login_rounded),
              label: Text(tr('Connect')),
            ),
            if (_entries != null && _entries!.isNotEmpty) ..._folders(scheme),
          ],
        ]),
      ),
    );
  }

  List<Widget> _folders(ColorScheme scheme) {
    final folders = <String, List<SyncEntry>>{};
    for (final e in _entries!) {
      folders.putIfAbsent(e.folder, () => []).add(e);
    }
    final todo = _todo;
    final bytes = todo.fold<int>(0, (a, e) => a + e.size);
    return [
      const Divider(height: 28),
      for (final f in folders.entries)
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: _picked.contains(f.key),
          onChanged: (v) => setState(() => v == true ? _picked.add(f.key) : _picked.remove(f.key)),
          title: Text(f.key),
          subtitle: Text(tr('{0} songs · {1} new', [
            '${f.value.length}',
            '${f.value.where((e) => _pending.contains(e)).length}',
          ])),
        ),
      const SizedBox(height: 8),
      FilledButton.icon(
        onPressed: _busy || todo.isEmpty ? null : _get,
        icon: const Icon(Icons.download_rounded),
        label: Text(todo.isEmpty ? tr('Everything is already here') : tr('Get {0} new songs ({1})', ['${todo.length}', formatBytes(bytes)])),
      ),
      const SizedBox(height: 8),
      Text(tr('Saved to {0}. Keep Arion open until it is done.', [_root]), style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
    ];
  }

  Widget _progress(SyncJob job, ColorScheme scheme) {
    final done = job.doneFiles + job.failed;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (!job.finished) ...[
        LinearProgressIndicator(value: job.totalBytes == 0 ? null : (job.doneBytes / job.totalBytes).clamp(0, 1).toDouble()),
        const SizedBox(height: 8),
        Text(tr('{0} of {1} songs · {2} of {3}', ['$done', '${job.items.length}', formatBytes(job.doneBytes), formatBytes(job.totalBytes)])),
        const SizedBox(height: 8),
        OutlinedButton.icon(onPressed: job.cancelled ? null : job.cancel, icon: const Icon(Icons.close_rounded), label: Text(tr('Cancel'))),
      ] else ...[
        Text(job.cancelled ? tr('Stopped') : tr('Done'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        Text(tr('{0} songs copied', ['${job.doneFiles}']) + (job.failed > 0 ? ' · ${tr('{0} failed', ['${job.failed}'])}' : '')),
        if (job.error != null) Text(job.error!, style: TextStyle(color: scheme.error)),
        const SizedBox(height: 8),
        FilledButton.tonalIcon(
          onPressed: () => setState(() {
            _job = null;
            job.dispose();
          }),
          icon: const Icon(Icons.check_rounded),
          label: Text(job.failed > 0 || job.cancelled || job.error != null ? tr('Back') : tr('Done')),
        ),
      ],
    ]);
  }
}
