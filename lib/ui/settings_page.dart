import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/library.dart';
import '../services/settings.dart';
import '../services/updater.dart';
import '../services/ytdlp.dart';
import '../sources/saavn.dart';
import 'update_dialog.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<SettingsService>();
    final lib = context.read<LibraryService>();
    final scheme = Theme.of(context).colorScheme;

    Widget header(String t) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 8),
          child: Text(t, style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w700)),
        );

    return Scaffold(
      appBar: AppBar(title: const Text('Settings'), centerTitle: true),
      body: ListView(children: [
        header('Appearance'),
        ListTile(
          leading: const Icon(Icons.brightness_6_rounded),
          title: const Text('Theme'),
          trailing: SegmentedButton<ThemeMode>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: ThemeMode.system, icon: Icon(Icons.brightness_auto_rounded)),
              ButtonSegment(value: ThemeMode.light, icon: Icon(Icons.light_mode_rounded)),
              ButtonSegment(value: ThemeMode.dark, icon: Icon(Icons.dark_mode_rounded)),
            ],
            selected: {s.themeMode},
            onSelectionChanged: (v) => s.themeMode = v.first,
          ),
        ),
        SwitchListTile(
          secondary: const Icon(Icons.contrast_rounded),
          title: const Text('Pure black dark mode'),
          value: s.pureBlack,
          onChanged: (v) => s.pureBlack = v,
        ),
        ListTile(
          leading: const Icon(Icons.palette_rounded),
          title: const Text('Accent colour'),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Wrap(spacing: 12, runSpacing: 12, children: [
              for (final c in SettingsService.accents)
                GestureDetector(
                  onTap: () => s.accent = c,
                  child: CircleAvatar(
                    radius: 18,
                    backgroundColor: c,
                    child: s.accent.toARGB32() == c.toARGB32() ? const Icon(Icons.check_rounded, color: Colors.black87) : null,
                  ),
                ),
            ]),
          ),
        ),
        header('Library'),
        for (final f in s.libraryFolders)
          ListTile(
            leading: const Icon(Icons.folder_rounded),
            title: Text(f),
            trailing: IconButton(
              icon: const Icon(Icons.remove_circle_outline_rounded),
              onPressed: () {
                s.libraryFolders = [...s.libraryFolders]..remove(f);
                lib.scan(s.libraryFolders);
              },
            ),
          ),
        ListTile(
          leading: const Icon(Icons.create_new_folder_rounded),
          title: const Text('Add music folder'),
          onTap: () async {
            final dir = await FilePicker.getDirectoryPath();
            if (dir == null) return;
            s.libraryFolders = {...s.libraryFolders, dir}.toList();
            lib.scan(s.libraryFolders);
          },
        ),
        ListTile(
          leading: const Icon(Icons.refresh_rounded),
          title: const Text('Rescan library'),
          onTap: () => lib.scan(s.libraryFolders),
        ),
        header('Online'),
        ListTile(
          leading: const Icon(Icons.download_rounded),
          title: const Text('Download folder'),
          subtitle: Text(s.downloadFolder),
          onTap: () async {
            final dir = await FilePicker.getDirectoryPath();
            if (dir != null) s.downloadFolder = dir;
          },
        ),
        SwitchListTile(
          secondary: const Icon(Icons.offline_pin_rounded),
          title: const Text('Download Liked Songs'),
          subtitle: const Text('Liking a song downloads it; unliking deletes the download'),
          value: s.downloadLiked,
          onChanged: (v) => s.downloadLiked = v,
        ),
        ListTile(
          leading: const Icon(Icons.high_quality_rounded),
          title: const Text('Saavn quality'),
          trailing: SegmentedButton<int>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 96, label: Text('96')),
              ButtonSegment(value: 160, label: Text('160')),
              ButtonSegment(value: 320, label: Text('320')),
            ],
            selected: {s.saavnQuality},
            onSelectionChanged: (v) => s.saavnQuality = v.first,
          ),
        ),
        ListTile(
          leading: const Icon(Icons.dns_rounded),
          title: const Text('JioSaavn API server'),
          subtitle: Text(s.saavnHost.isEmpty ? 'Default (${SaavnSource.defaultHost})' : s.saavnHost),
          onTap: () => _editSaavnHost(context, s),
        ),
        Builder(builder: (context) {
          final y = context.watch<YtDlp>();
          return ListTile(
            leading: const Icon(Icons.smart_display_rounded),
            title: const Text('yt-dlp (YouTube Music, SoundCloud)'),
            subtitle: Text(y.status),
            trailing: y.busy
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh_rounded),
            onTap: y.busy ? null : () => y.update(force: true),
          );
        }),
        header('Updates'),
        SwitchListTile(
          secondary: const Icon(Icons.update_rounded),
          title: const Text('Check for updates on launch'),
          value: s.autoUpdate,
          onChanged: (v) => s.autoUpdate = v,
        ),
        Builder(builder: (context) {
          final u = context.watch<UpdateService>();
          return ListTile(
            leading: const Icon(Icons.system_update_rounded),
            title: const Text('Check for updates'),
            subtitle: Text(switch (u.state) {
              UpdateState.checking => 'Checking…',
              UpdateState.upToDate => 'Arion ${u.currentVersion} is up to date',
              UpdateState.available => 'Version ${u.latest?.version} is available',
              UpdateState.failed => 'Could not check: ${u.error}',
              UpdateState.downloading || UpdateState.installing => 'Updating…',
              UpdateState.idle => 'Downloads new versions from GitHub Releases',
            }),
            onTap: () async {
              await u.check();
              if (context.mounted && u.state == UpdateState.available) showUpdateDialog(context);
            },
          );
        }),
        header('About'),
        const ListTile(
          leading: Icon(Icons.info_outline_rounded),
          title: Text('Arion'),
          subtitle: Text('A music player with online search. Respect the terms of each source and the rights of artists.'),
        ),
      ]),
    );
  }

  Future<void> _editSaavnHost(BuildContext context, SettingsService s) async {
    final controller = TextEditingController(text: s.saavnHost);
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('JioSaavn API server'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('JioSaavn shows a smaller catalog outside India. Host your own copy of '
              'github.com/ODSkyler/jiosaavn-api (e.g. on Vercel, Mumbai region) and paste its URL here. '
              'Leave empty for the default.'),
          const SizedBox(height: 12),
          TextField(
            controller: controller,
            autofocus: true,
            decoration: const InputDecoration(hintText: SaavnSource.defaultHost, border: OutlineInputBorder()),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text), child: const Text('Save')),
        ],
      ),
    );
    if (value != null) s.saavnHost = value;
  }
}
