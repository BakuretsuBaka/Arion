import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../l10n/tr.dart';
import 'jam_qr.dart';
import 'widgets/tab_shell.dart';
import '../services/device_sync.dart';
import '../services/settings.dart';
import 'devices_sheet.dart';
import 'widgets/track_actions.dart' show toast;
import 'widgets/mini_player.dart';

/// Pairing your own devices, which then keep each other up to date.
class SyncPage extends StatelessWidget {
  const SyncPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      bottomNavigationBar: const MiniPlayer(),
      appBar: AppBar(title: Text(tr('Sync'))),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: const [_Devices(), SizedBox(height: 12), _Server()],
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

  Future<void> _scan() async {
    final code = await wholeScreen(context).push<String>(MaterialPageRoute(builder: (_) => const JamQrScanner(pairing: true)));
    if (code == null || !mounted) return;
    _code.text = code;
    setState(() {
      _entering = true;
      _error = null;
    });
    await _pair();
  }

  String _status(DeviceSyncService sync, PairedDevice device) {
    if (device.outdated) return tr('Update Arion on that device to connect.');
    if (sync.copying case final c? when c.device == device.id) return tr('Copying music: {0} of {1}', ['${c.done}', '${c.total}']);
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
    final settings = context.watch<SettingsService?>();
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
            tr('A download the other device already has is taken from there. If one can’t get a song, the other fetches it.'),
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
          if (settings != null)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('Sync settings too')),
              subtitle: Text(tr('Your sources, listening preferences, how song details are shown, your name and picture in a Jam, and your ListenBrainz and archive.org logins. Switching it here switches it on your paired devices too.')),
              value: settings.syncSettings,
              onChanged: (v) => settings.syncSettings = v,
            ),
          const SizedBox(height: 8),
          if (code != null) ...[
            Text(tr('On your other device, scan this with “Scan QR code”, or choose “Enter a code” and type it:')),
            const SizedBox(height: 8),
            SelectableText(code, style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w800, letterSpacing: 2)),
            const SizedBox(height: 8),
            JamQrCode(code: code, label: tr('QR code')),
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
              if (JamQrScanner.supported)
                OutlinedButton.icon(
                  icon: const Icon(Icons.qr_code_scanner_rounded),
                  label: Text(tr('Scan QR code')),
                  onPressed: _busy ? null : _scan,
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

/// Syncing through a server of your own or a friend's, for devices that are
/// never on together.
class _Server extends StatefulWidget {
  const _Server();

  @override
  State<_Server> createState() => _ServerState();
}

class _ServerState extends State<_Server> {
  final _address = TextEditingController(), _code = TextEditingController();
  bool _entering = false, _recovering = false, _busy = false;
  String? _error;

  @override
  void dispose() {
    _address.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _connect(ServerSync server) async {
    if (_busy || _address.text.trim().isEmpty || _code.text.trim().isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await (_recovering ? server.recover(_address.text, _code.text) : server.connect(_address.text, _code.text));
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
      if (error != null) return;
      _entering = false;
      _address.clear();
      _code.clear();
    });
    // The only way back in without another device.
    if (error == null && !_recovering) await _showCode(server);
  }

  Future<void> _showCode(ServerSync server) async {
    final code = server.box?.recoveryCode;
    if (code == null) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(tr('Recovery code')),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          SelectableText(code, style: Theme.of(ctx).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 12),
          Text(tr('Write it down and keep it to yourself. With it and the server’s address you can add a device that isn’t nearby, or get your library back if you lose all your devices. Without it, nobody can open what is on the server.')),
        ]),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: code));
              toast(ctx, tr('Copied'));
            },
            child: Text(tr('Copy')),
          ),
          FilledButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Done'))),
        ],
      ),
    );
  }

  Future<void> _remove(ServerSync server, ServerDevice device) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(tr('Remove {0}?', [device.name])),
        content: Text(tr('It no longer gets or sends changes, over Wi-Fi either, but keeps what it has. Your recovery code changes too.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Remove'))),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    setState(() => _busy = true);
    final error = await server.removeDevice(device.id);
    if (!mounted) return;
    setState(() => _busy = false);
    if (error != null) return toast(context, error);
    await _showCode(server);
  }

  Future<void> _disconnect(ServerSync server) async {
    var erase = false;
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, redraw) => AlertDialog(
          scrollable: true,
          title: Text(tr('Disconnect from the server?')),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tr('Your library stays on this device.')),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(tr('Also delete the copy on the server')),
              subtitle: Text(tr('Your other devices can’t use it any more either.')),
              value: erase,
              onChanged: (v) => redraw(() => erase = v ?? false),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Disconnect'))),
          ],
        ),
      ),
    );
    if (yes != true || !mounted) return;
    setState(() => _busy = true);
    final error = await server.disconnect(erase: erase);
    if (!mounted) return;
    setState(() => _busy = false);
    if (error != null) toast(context, error);
  }

  String _when(DateTime at) {
    final time = TimeOfDay.fromDateTime(at).format(context);
    return DateUtils.isSameDay(at, DateTime.now()) ? time : '${MaterialLocalizations.of(context).formatShortDate(at)}, $time';
  }

  @override
  Widget build(BuildContext context) {
    final sync = context.watch<DeviceSyncService?>();
    if (sync == null) return const SizedBox.shrink();
    final server = sync.server;
    final offline = context.select<SettingsService?, bool>((s) => s?.offlineMode ?? false);
    final scheme = Theme.of(context).colorScheme;
    final box = server.box;
    final faded = TextStyle(color: scheme.onSurfaceVariant);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr('Sync through a server'), style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 6),
          Text(
            tr('Optional: your devices then also sync when they’re not on the same Wi-Fi or not on at the same time. You or a friend runs the server; it only gets an encrypted copy it can’t read. Music files and the remote control stay on Wi-Fi.'),
            style: faded,
          ),
          const SizedBox(height: 8),
          if (server.problem case final problem?)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(problem.text, style: TextStyle(color: scheme.error)),
            ),
          if (box != null) ...[
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.dns_rounded),
              title: Text('${box.address.host}${box.address.hasPort ? ':${box.address.port}' : ''}'),
              subtitle: Text(offline
                  ? tr('Available when Offline mode is off')
                  : server.busy
                      ? tr('Syncing…')
                      : server.syncedAt == null
                          ? tr('Not synced yet')
                          : tr('Last synced {0}', [_when(server.syncedAt!)])),
            ),
            for (final device in server.devices)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.devices_rounded),
                title: Text(device.name),
                subtitle: Text(device.id == sync.id ? tr('This device') : tr('Last seen {0}', [_when(device.seen)])),
                trailing: device.id == sync.id
                    ? null
                    : IconButton(
                        tooltip: tr('Remove {0}', [device.name]),
                        icon: const Icon(Icons.link_off_rounded),
                        onPressed: _busy || offline ? null : () => _remove(server, device),
                      ),
              ),
            Text(tr('Devices you pair with a code join by themselves.'), style: faded),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.tonal(onPressed: _busy ? null : () => _showCode(server), child: Text(tr('Recovery code'))),
              TextButton(onPressed: _busy || offline || server.busy ? null : () => server.sync(force: true), child: Text(tr('Sync now'))),
              TextButton(onPressed: _busy ? null : () => _disconnect(server), child: Text(tr('Disconnect'))),
            ]),
          ] else if (_entering) ...[
            TextField(
              controller: _address,
              autofocus: true,
              autocorrect: false,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.next,
              decoration: InputDecoration(labelText: tr('Server address'), hintText: 'https://example.com/arion/', border: const OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _code,
              autocorrect: false,
              enableSuggestions: false,
              textCapitalization: TextCapitalization.characters,
              decoration: InputDecoration(labelText: _recovering ? tr('Recovery code') : tr('Invite code'), border: const OutlineInputBorder(), errorText: _error, errorMaxLines: 5),
              onSubmitted: (_) => _connect(server),
            ),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton(onPressed: _busy || offline ? null : () => _connect(server), child: Text(tr('Connect'))),
              TextButton(
                onPressed: _busy
                    ? null
                    : () => setState(() {
                          _recovering = !_recovering;
                          _error = null;
                        }),
                child: Text(_recovering ? tr('I have an invite code') : tr('I have a recovery code')),
              ),
              TextButton(onPressed: _busy ? null : () => setState(() => _entering = false), child: Text(tr('Cancel'))),
            ]),
          ] else
            OutlinedButton.icon(
              icon: const Icon(Icons.dns_rounded),
              label: Text(tr('Use a server')),
              onPressed: () => setState(() {
                _entering = true;
                _error = null;
              }),
            ),
        ]),
      ),
    );
  }
}
