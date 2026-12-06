import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/archive_account.dart';
import '../services/library.dart';
import '../services/lyrics.dart';
import '../services/settings.dart';
import '../services/sharing.dart';
import '../services/updater.dart';
import '../services/user_library.dart';
import '../services/ytdlp.dart';
import '../sources/saavn.dart';
import '../sources/source.dart';
import 'app_pages.dart';
import 'playlist_actions.dart' show setLikedDownloads;
import 'equalizer_page.dart';
import 'storage_page.dart';
import 'update_dialog.dart';
import 'widgets/color_picker.dart';
import 'widgets/mini_player.dart' show MiniPlayer;
import 'widgets/track_actions.dart' show toast;

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<SettingsService>();
    final lib = context.read<LibraryService>();
    final scheme = Theme.of(context).colorScheme;

    Widget header(String t) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
          child: Text(t, style: TextStyle(color: scheme.onSurface, fontSize: 16, fontWeight: FontWeight.w700)),
        );

    final sources = context.read<List<OnlineSource>>();
    final desktop = Platform.isMacOS || Platform.isWindows || Platform.isLinux;

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(padding: const EdgeInsets.only(bottom: 32), children: [
        header('Appearance'),
        ListTile(
          leading: const Icon(Icons.brightness_6_rounded),
          title: const Text('Theme'),
          trailing: SegmentedButton<ThemeMode>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: ThemeMode.system, icon: Icon(Icons.brightness_auto_rounded), tooltip: 'System'),
              ButtonSegment(value: ThemeMode.light, icon: Icon(Icons.light_mode_rounded), tooltip: 'Light'),
              ButtonSegment(value: ThemeMode.dark, icon: Icon(Icons.dark_mode_rounded), tooltip: 'Dark'),
            ],
            selected: {s.themeMode},
            onSelectionChanged: (v) => s.themeMode = v.first,
          ),
        ),
        SwitchListTile(
          secondary: const Icon(Icons.contrast_rounded),
          title: const Text('Pure black dark mode'),
          subtitle: const Text('Saves battery on OLED screens'),
          value: s.pureBlack,
          onChanged: (v) => s.pureBlack = v,
        ),
        ListTile(
          leading: const Icon(Icons.palette_rounded),
          title: const Text('Accent colour'),
          subtitle: Text(hexOf(s.accent)),
          trailing: CircleAvatar(radius: 14, backgroundColor: s.accent),
          onTap: () async {
            final c = await pickColor(context, s.accent, presets: SettingsService.accents);
            if (c != null) s.accent = c;
          },
        ),
        ListTile(
          leading: const Icon(Icons.start_rounded),
          title: const Text('Open on'),
          trailing: DropdownButton<String>(
            value: s.startPage,
            underline: const SizedBox.shrink(),
            items: [
              for (final id in SettingsService.pages) DropdownMenuItem(value: id, child: Text(pageInfo[id]!.$3)),
            ],
            onChanged: (v) => s.startPage = v ?? 'home',
          ),
        ),
        // Which pages get a place in the bar; the rest are in the ⋯ menu.
        Builder(builder: (context) {
          final wide = MediaQuery.sizeOf(context).width >= MiniPlayer.wideBreakpoint;
          final bar = s.barPages(wide: wide);
          return Column(children: [
            ListTile(
              leading: const Icon(Icons.view_sidebar_rounded),
              title: Text(wide ? 'In the sidebar' : 'In the bottom bar'),
              subtitle: const Text('The other pages are in the ⋯ menu at the top right'),
            ),
            // Drag a page by its handle to change the order.
            ReorderableListView(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              onReorder: s.movePage,
              children: [
                for (final (i, id) in s.pageOrder.indexed)
                  ListTile(
                    key: ValueKey(id),
                    dense: true,
                    contentPadding: const EdgeInsets.only(left: 48, right: 16),
                    leading: Row(mainAxisSize: MainAxisSize.min, children: [
                      ReorderableDragStartListener(
                        index: i,
                        child: const MouseRegion(
                          cursor: SystemMouseCursors.grab,
                          child: Padding(padding: EdgeInsets.all(8), child: Icon(Icons.drag_indicator_rounded, size: 20)),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(pageInfo[id]!.$1, size: 20),
                    ]),
                    title: Text(pageInfo[id]!.$3),
                    trailing: Checkbox(
                      value: bar.contains(id),
                      // At least one page stays in the bar.
                      onChanged: bar.length == 1 && bar.contains(id) ? null : (v) => s.setInBar(id, v ?? false, wide: wide),
                    ),
                    onTap: bar.length == 1 && bar.contains(id) ? null : () => s.setInBar(id, !bar.contains(id), wide: wide),
                  ),
              ],
            ),
          ]);
        }),

        header('Playback'),
        SwitchListTile(
          secondary: const Icon(Icons.restore_rounded),
          title: const Text('Resume where you left off'),
          subtitle: const Text('Reopen with your last queue, paused at the same spot'),
          value: s.resumeSession,
          onChanged: (v) => s.resumeSession = v,
        ),
        SwitchListTile(
          secondary: const Icon(Icons.graphic_eq_rounded),
          title: const Text('Normalize volume'),
          subtitle: const Text('Keeps loud and quiet songs at a similar level'),
          value: s.normalizeVolume,
          onChanged: (v) => s.normalizeVolume = v,
        ),
        ListTile(
          leading: const Icon(Icons.blur_linear_rounded),
          title: const Text('Fade between songs'),
          subtitle: Text(s.fadeSeconds == 0 ? 'Off' : '${s.fadeSeconds} seconds'),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Slider(
            value: s.fadeSeconds.toDouble(),
            max: 12,
            divisions: 12,
            label: s.fadeSeconds == 0 ? 'Off' : '${s.fadeSeconds} s',
            onChanged: (v) => s.fadeSeconds = v.round(),
          ),
        ),
        ListTile(
          leading: const Icon(Icons.equalizer_rounded),
          title: const Text('Equalizer'),
          subtitle: Text(s.eqOn ? 'On' : 'Off'),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const EqualizerPage())),
        ),
        SwitchListTile(
          secondary: const Icon(Icons.skip_next_rounded),
          title: const Text('Skip songs that can’t be played'),
          subtitle: const Text('Otherwise playback stops with an error'),
          value: s.skipUnplayable,
          onChanged: (v) => s.skipUnplayable = v,
        ),
        SwitchListTile(
          secondary: const Icon(Icons.lyrics_outlined),
          title: const Text('Lyrics'),
          subtitle: const Text('Synced lyrics from LRCLIB, fetched when a song starts and kept for offline'),
          value: s.lyricsEnabled,
          onChanged: (v) => s.lyricsEnabled = v,
        ),
        if (desktop)
          ListTile(
            leading: const Icon(Icons.keyboard_rounded),
            title: const Text('Keyboard shortcuts'),
            onTap: () => _showShortcuts(context),
          ),

        header('Library'),
        for (final f in s.libraryFolders)
          ListTile(
            leading: const Icon(Icons.folder_rounded),
            title: Text(f),
            trailing: IconButton(
              tooltip: 'Remove folder',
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

        header('Downloads'),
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
          onChanged: (v) => setLikedDownloads(context, v),
        ),

        header('Sources'),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
          child: Text('Switched-off sources are left out of Search and Discover.',
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13)),
        ),
        Builder(builder: (context) {
          final on = sources.where((x) => s.sourceEnabled(x.id)).toList();
          final picked = on.where((x) => s.inAllSearch(x.id)).map((x) => x.name).toList();
          return ListTile(
            leading: const Icon(Icons.manage_search_rounded),
            title: const Text('Searched by default'),
            subtitle: Text(picked.length == on.length ? 'All sources' : (picked.isEmpty ? 'None' : picked.join(', '))),
            onTap: () => showDialog<void>(context: context, builder: (_) => _DefaultSearchDialog(sources: on)),
          );
        }),
        for (final src in sources)
          SwitchListTile(
            secondary: Icon(src.icon),
            title: Text(src.name),
            subtitle: Text(src.description),
            value: s.sourceEnabled(src.id),
            onChanged: (v) => s.setSourceEnabled(src.id, v),
          ),
        Builder(builder: (context) {
          final a = context.watch<ArchiveAccount>();
          return ListTile(
            leading: const Icon(Icons.account_circle_outlined),
            title: const Text('archive.org account'),
            subtitle: Text(a.signedIn
                ? 'Signed in as ${a.screenname}'
                : 'Sign in to play archive.org items that are only for members'),
            trailing: a.signedIn
                ? TextButton(onPressed: a.signOut, child: const Text('Sign out'))
                : const Icon(Icons.chevron_right_rounded),
            onTap: a.signedIn ? null : () => showDialog<void>(context: context, builder: (_) => const _ArchiveSignInDialog()),
          );
        }),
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

        header('Sharing'),
        ListTile(
          leading: const Icon(Icons.badge_outlined),
          title: const Text('Your name'),
          subtitle: Text(s.shareName.isEmpty
              ? 'Not set. Shared playlists say “Shared playlist”'
              : 'Shared playlists say “${s.shareName} shared a playlist”'),
          onTap: () => _editShareName(context, s),
        ),

        header('Backup'),
        ListTile(
          leading: const Icon(Icons.upload_file_rounded),
          title: const Text('Export library and settings'),
          subtitle: const Text('Liked Songs, playlists and settings in one file, to move to another device'),
          onTap: () => exportBackup(context),
        ),
        ListTile(
          leading: const Icon(Icons.download_rounded),
          title: const Text('Import from a backup'),
          subtitle: const Text('Adds the backup’s songs and playlists; nothing is removed'),
          onTap: () => importBackup(context),
        ),

        header('Privacy & storage'),
        ListTile(
          leading: const Icon(Icons.history_rounded),
          title: const Text('Clear recent searches'),
          enabled: s.recentSearches.isNotEmpty,
          onTap: () {
            s.clearRecentSearches();
            toast(context, 'Recent searches cleared');
          },
        ),
        ListTile(
          leading: const Icon(Icons.history_toggle_off_rounded),
          title: const Text('Clear recently played'),
          enabled: context.watch<UserLibrary>().recent.isNotEmpty,
          onTap: () {
            context.read<UserLibrary>().clearRecent();
            toast(context, 'Recently played cleared');
          },
        ),
        ListTile(
          leading: const Icon(Icons.pie_chart_outline_rounded),
          title: const Text('Storage'),
          subtitle: const Text('What takes up space'),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const StoragePage())),
        ),
        if (Platform.isAndroid)
          SwitchListTile(
            secondary: const Icon(Icons.wifi_rounded),
            title: const Text('Download on Wi-Fi only'),
            subtitle: const Text('Downloads wait until you’re on Wi-Fi'),
            value: s.wifiOnlyDownloads,
            onChanged: (v) => s.wifiOnlyDownloads = v,
          ),
        const _CacheTile(),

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
        ListTile(
          leading: const Icon(Icons.info_outline_rounded),
          title: const Text('Arion'),
          subtitle: Text('Version ${context.read<UpdateService>().currentVersion} • Respect the terms of each source and the rights of artists.'),
        ),
        ListTile(
          leading: const Icon(Icons.code_rounded),
          title: const Text('Source code'),
          subtitle: const Text('github.com/BakuretsuBaka/Arion'),
          onTap: () => launchUrl(Uri.parse(_repo), mode: LaunchMode.externalApplication),
        ),
        ListTile(
          leading: const Icon(Icons.bug_report_outlined),
          title: const Text('Report a problem'),
          onTap: () => launchUrl(Uri.parse('$_repo/issues/new'), mode: LaunchMode.externalApplication),
        ),
        ListTile(
          leading: const Icon(Icons.description_outlined),
          title: const Text('Open-source licences'),
          onTap: () => showLicensePage(context: context, applicationName: 'Arion'),
        ),
      ]),
    );
  }

  static const _repo = 'https://github.com/BakuretsuBaka/Arion';

  void _showShortcuts(BuildContext context) {
    final mod = Platform.isMacOS ? '⌘' : 'Ctrl';
    final rows = [
      ('Space', 'Play / pause'),
      ('$mod →', 'Next song'),
      ('$mod ←', 'Previous song'),
      ('$mod ↑ / ↓', 'Volume up / down'),
      ('$mod F', 'Search'),
    ];
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Keyboard shortcuts'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final (k, what) in rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(children: [
                SizedBox(width: 90, child: Text(k, style: const TextStyle(fontWeight: FontWeight.w700))),
                Text(what),
              ]),
            ),
        ]),
        actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
      ),
    );
  }

  Future<void> _editShareName(BuildContext context, SettingsService s) async {
    final controller = TextEditingController(text: s.shareName);
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Your name'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Shown on playlists you share, as “Name shared a playlist”. Any name works: it’s only '
              'kept on this device and put into the links you share, not an account. Leave empty to share without a name.'),
          const SizedBox(height: 12),
          TextField(
            controller: controller,
            autofocus: true,
            maxLength: 40,
            decoration: const InputDecoration(hintText: 'Name', border: OutlineInputBorder()),
            onSubmitted: (v) => Navigator.pop(context, v),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text), child: const Text('Save')),
        ],
      ),
    );
    if (value != null) s.shareName = value;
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

/// Lyrics and temporary audio files (SoundCloud songs joined for playback).
/// Downloads and artist photos are kept.
class _CacheTile extends StatefulWidget {
  const _CacheTile();

  @override
  State<_CacheTile> createState() => _CacheTileState();
}

class _CacheTileState extends State<_CacheTile> {
  late Future<int> _size = _measure();

  Future<Directory> _hlsDir() async => Directory(p.join((await getTemporaryDirectory()).path, 'arion_hls'));

  Future<int> _measure() async {
    var total = await context.read<LyricsService>().cacheSize();
    final d = await _hlsDir();
    if (await d.exists()) {
      total += d.listSync().whereType<File>().fold<int>(0, (a, f) => a + f.lengthSync());
    }
    return total;
  }

  Future<void> _clear() async {
    final lyrics = context.read<LyricsService>();
    await lyrics.clearCache();
    final d = await _hlsDir();
    if (await d.exists()) await d.delete(recursive: true);
    if (!mounted) return;
    setState(() => _size = _measure());
    toast(context, 'Cache cleared');
  }

  static String _fmt(int b) => b < 1024 * 1024 ? '${(b / 1024).toStringAsFixed(0)} KB' : '${(b / 1024 / 1024).toStringAsFixed(1)} MB';

  @override
  Widget build(BuildContext context) => FutureBuilder<int>(
        future: _size,
        builder: (context, snap) => ListTile(
          leading: const Icon(Icons.cleaning_services_rounded),
          title: const Text('Clear cache'),
          subtitle: Text('Lyrics and temporary audio files${snap.hasData ? ' • ${_fmt(snap.data!)}' : ''}. Downloads are kept.'),
          onTap: _clear,
        ),
      );
}

/// Which sources the normal search asks. The rest are still searched when
/// their chip is tapped.
class _DefaultSearchDialog extends StatelessWidget {
  const _DefaultSearchDialog({required this.sources});
  final List<OnlineSource> sources;

  @override
  Widget build(BuildContext context) {
    final s = context.watch<SettingsService>();
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('Searched by default'),
      contentPadding: const EdgeInsets.fromLTRB(0, 16, 0, 0),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text(
                'Sources the normal search asks. Unticked ones are only searched when you tap their chip above the results — handy for slow or niche sources.',
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
              ),
            ),
            for (final src in sources)
              CheckboxListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 24),
                secondary: Icon(src.icon),
                title: Text(src.name),
                value: s.inAllSearch(src.id),
                onChanged: (v) => s.setInAllSearch(src.id, v ?? true),
              ),
          ]),
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Done'))],
    );
  }
}

class _ArchiveSignInDialog extends StatefulWidget {
  const _ArchiveSignInDialog();

  @override
  State<_ArchiveSignInDialog> createState() => _ArchiveSignInDialogState();
}

class _ArchiveSignInDialogState extends State<_ArchiveSignInDialog> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  bool _show = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_email.text.trim().isEmpty || _password.text.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await context.read<ArchiveAccount>().signIn(_email.text, _password.text);
      if (!mounted) return;
      Navigator.pop(context);
      toast(context, 'Signed in to archive.org');
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('Sign in to archive.org'),
      content: SizedBox(
        width: 380,
        child: AutofillGroup(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
              'Your password goes only to archive.org and isn’t saved; Arion keeps the sign-in archive.org gives back, like a browser does.',
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _email,
              autofocus: true,
              keyboardType: TextInputType.emailAddress,
              autofillHints: const [AutofillHints.email, AutofillHints.username],
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(labelText: 'Email', border: OutlineInputBorder(), isDense: true),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _password,
              obscureText: !_show,
              autofillHints: const [AutofillHints.password],
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: 'Password',
                border: const OutlineInputBorder(),
                isDense: true,
                suffixIcon: IconButton(
                  tooltip: _show ? 'Hide password' : 'Show password',
                  icon: Icon(_show ? Icons.visibility_off_rounded : Icons.visibility_rounded),
                  onPressed: () => setState(() => _show = !_show),
                ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: TextStyle(color: scheme.error)),
            ],
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: _busy
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('Sign in'),
        ),
      ],
    );
  }
}
