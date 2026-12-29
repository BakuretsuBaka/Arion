import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/tr.dart';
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
        children: const [_Devices()],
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
