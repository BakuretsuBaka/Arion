import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/library.dart';
import '../services/settings.dart';
import '../services/sharing.dart';
import '../sources/source.dart';
import '../l10n/tr.dart';
import 'playlist_import_page.dart';
import 'widgets/tab_shell.dart';

/// What each source is good for, in everyday words.
const _about = {
  'youtube': 'The biggest catalog',
  'saavn': 'Indian and international hits',
  'soundcloud': 'Remixes and independent uploads',
  'archive': 'Free concerts and old recordings',
  'musify': 'A large library of MP3s',
  'khinsider': 'Video game soundtracks',
  'zophar': 'Video game soundtracks',
  'bandcamp': 'Independent artists',
  'audius': 'Independent music',
  'mailru': 'Songs its users uploaded',
  'listenfree': 'The Saavn catalog, another way in',
  'netease': 'NetEase and Kugou music catalogs',
};

/// The questions asked on a fresh install. Closing it either way ends it.
Future<void> showSetup(BuildContext context) =>
    showDialog<void>(context: context, barrierDismissible: false, routeSettings: TabShell.stays, builder: (_) => const SetupDialog());

class SetupDialog extends StatefulWidget {
  const SetupDialog({super.key, this.phone});

  /// Overrides "this is a phone", for tests.
  final bool? phone;

  @override
  State<SetupDialog> createState() => _SetupDialogState();
}

class _SetupDialogState extends State<SetupDialog> {
  late final SettingsService _settings = context.read<SettingsService>();
  late final List<OnlineSource> _sources = _settings.inSourceOrder(context.read<List<OnlineSource>>(), (s) => s.id);
  late final _on = {for (final s in _sources) if (_settings.sourceEnabled(s.id)) s.id};
  late var _folders = _settings.libraryFolders;
  late bool _podcasts = _settings.podcasts;
  late bool _radio = _settings.barPages(wide: !_phone).contains('radio');
  late bool _history = _settings.recordHistory;
  late ThemeMode _theme = _settings.themeMode;
  late Color _accent = _settings.accent;
  late bool _wifiOnly = _settings.wifiOnlyDownloads;
  int _step = 0;

  bool get _phone => widget.phone ?? (Platform.isAndroid || Platform.isIOS);
  static const _steps = 6;

  /// Nothing is saved until the end, so skipping really keeps the defaults.
  void _save() {
    for (final s in _sources) {
      if (_on.contains(s.id) != _settings.sourceEnabled(s.id)) _settings.setSourceEnabled(s.id, _on.contains(s.id));
    }
    if (_folders.join('\n') != _settings.libraryFolders.join('\n')) {
      _settings.libraryFolders = _folders;
      context.read<LibraryService>().scan([..._folders, _settings.downloadFolder]);
    }
    _settings.podcasts = _podcasts;
    // Phone and wide windows each have their own bar.
    for (final wide in [false, true]) {
      if (_radio != _settings.barPages(wide: wide).contains('radio')) _settings.setInBar('radio', _radio, wide: wide);
    }
    _settings.recordHistory = _history;
    _settings.smartPlaylists = _history;
    if (_theme != _settings.themeMode) _settings.themeMode = _theme;
    if (_accent != _settings.accent) _settings.accent = _accent;
    if (_phone) _settings.wifiOnlyDownloads = _wifiOnly;
    _settings.setupPending = false;
  }

  void _skip() {
    _settings.setupPending = false;
    Navigator.pop(context);
  }

  void _next() {
    if (_step == _steps - 1) _save();
    setState(() => _step++);
  }

  /// Closes the setup and goes on from the app behind it.
  void _import(void Function(NavigatorState navigator) open) {
    final navigator = Navigator.of(context)..pop();
    open(navigator);
  }

  Future<void> _addFolder() async {
    final dir = await FilePicker.getDirectoryPath();
    if (dir == null || !mounted) return;
    setState(() => _folders = {..._folders, dir}.toList());
  }

  String get _title => switch (_step) {
    0 => tr('Where should Arion look for music?'),
    1 => tr('Where is your own music?'),
    2 => tr('Do you listen to podcasts?'),
    3 => tr('Do you listen to the radio?'),
    4 => tr('Should Arion remember what you play?'),
    5 => tr('How should it look?'),
    _ => '${tr('You’re all set')} :)',
  };

  /// A grey card; the accent only marks the one picked, like the rest of Arion.
  Widget _choice({required bool selected, required IconData icon, required String title, required String subtitle, required VoidCallback onTap}) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: scheme.surfaceContainerHighest,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: selected ? scheme.primary : Colors.transparent, width: 2),
        ),
        child: ListTile(
          leading: Icon(icon),
          title: Text(title),
          subtitle: Text(subtitle),
          trailing: selected ? Icon(Icons.check_circle_rounded, color: scheme.primary) : const SizedBox(width: 24),
          onTap: onTap,
        ),
      ),
    );
  }

  /// Offered at the end, once the answers are saved: the search for an imported
  /// song uses the sources picked here.
  List<Widget> _imports() => [
    _offer(
      icon: Icons.move_to_inbox_rounded,
      title: tr('Import a playlist'),
      subtitle: tr('From Spotify, Deezer, Apple Music or a file'),
      onTap: () => _import((n) => openPage(n, MaterialPageRoute<void>(builder: (_) => const PlaylistImportPage()))),
    ),
    _offer(
      icon: Icons.upload_file_rounded,
      title: tr('Import from a backup'),
      subtitle: tr('Liked songs and playlists from another device'),
      onTap: () => _import((n) => importBackup(n.context)),
    ),
  ];

  Widget _offer({required IconData icon, required String title, required String subtitle, required VoidCallback onTap}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Material(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          child: ListTile(
            leading: Icon(icon),
            title: Text(title),
            subtitle: Text(subtitle),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: onTap,
          ),
        ),
      );

  List<Widget> _page() {
    final scheme = Theme.of(context).colorScheme;
    return switch (_step) {
      0 => [
        for (final s in _sources)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            secondary: Icon(s.icon),
            title: Text(s.name),
            subtitle: _about[s.id] == null ? null : Text(tr(_about[s.id]!)),
            value: _on.contains(s.id),
            onChanged: (v) => setState(() => v ? _on.add(s.id) : _on.remove(s.id)),
          ),
      ],
      1 => [
        Text(tr('Arion plays the songs it finds in these folders.')),
        const SizedBox(height: 8),
        for (final f in _folders)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.folder_rounded),
            title: Text(f),
            trailing: IconButton(
              tooltip: tr('Remove folder'),
              icon: const Icon(Icons.remove_circle_outline_rounded),
              onPressed: defaultTargetPlatform == TargetPlatform.iOS && f == SettingsService.defaultMusicDir()
                  ? null
                  : () => setState(() => _folders = [..._folders]..remove(f)),
            ),
          ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.create_new_folder_rounded),
          title: Text(tr('Add music folder')),
          // iOS only lets Arion keep using its own folder.
          enabled: defaultTargetPlatform != TargetPlatform.iOS,
          onTap: _addFolder,
        ),
      ],
      2 => [
        _choice(
          selected: _podcasts,
          icon: Icons.podcasts_rounded,
          title: tr('Yes, show podcasts'),
          subtitle: tr('Search for shows, follow them and listen.'),
          onTap: () => setState(() => _podcasts = true),
        ),
        _choice(
          selected: !_podcasts,
          icon: Icons.music_note_rounded,
          title: tr('No, just music'),
          subtitle: tr('Podcasts stay out of sight.'),
          onTap: () => setState(() => _podcasts = false),
        ),
      ],
      3 => [
        _choice(
          selected: _radio,
          icon: Icons.radio_rounded,
          title: tr('Yes, keep Radio at hand'),
          subtitle: tr('Live stations from around the world, one tap away.'),
          onTap: () => setState(() => _radio = true),
        ),
        _choice(
          selected: !_radio,
          icon: Icons.more_horiz_rounded,
          title: tr('Not really'),
          subtitle: tr('Radio moves out of the way, into the menu at the top right.'),
          onTap: () => setState(() => _radio = false),
        ),
      ],
      4 => [
        _choice(
          selected: _history,
          icon: Icons.auto_awesome_rounded,
          title: tr('Yes, remember it'),
          subtitle: tr('Arion makes playlists of what you play most. It stays on this device and in your backups.'),
          onTap: () => setState(() => _history = true),
        ),
        _choice(
          selected: !_history,
          icon: Icons.visibility_off_rounded,
          title: tr('No, don’t keep it'),
          subtitle: tr('No listening history and no automatic playlists.'),
          onTap: () => setState(() => _history = false),
        ),
      ],
      5 => [
        SegmentedButton<ThemeMode>(
          showSelectedIcon: false,
          segments: [
            ButtonSegment(value: ThemeMode.system, icon: const Icon(Icons.brightness_auto_rounded), label: Text(tr('System'))),
            ButtonSegment(value: ThemeMode.light, icon: const Icon(Icons.light_mode_rounded), label: Text(tr('Light'))),
            ButtonSegment(value: ThemeMode.dark, icon: const Icon(Icons.dark_mode_rounded), label: Text(tr('Dark'))),
          ],
          selected: {_theme},
          onSelectionChanged: (v) => setState(() => _theme = v.first),
        ),
        const SizedBox(height: 20),
        Text(tr('Accent colour'), style: TextStyle(color: scheme.onSurfaceVariant)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            for (final c in SettingsService.accents)
              InkWell(
                customBorder: const CircleBorder(),
                onTap: () => setState(() => _accent = c),
                child: CircleAvatar(
                  radius: 18,
                  backgroundColor: c,
                  child: c.toARGB32() == _accent.toARGB32() ? const Icon(Icons.check_rounded, color: Colors.white, size: 20) : null,
                ),
              ),
          ],
        ),
        if (_phone) ...[
          const SizedBox(height: 12),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Download on Wi-Fi only')),
            value: _wifiOnly,
            onChanged: (v) => setState(() => _wifiOnly = v),
          ),
        ],
      ],
      _ => const [],
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final done = _step == _steps;
    final body = Column(
      mainAxisSize: narrow ? MainAxisSize.max : MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!done) Padding(
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 4),
          child: Text(
            _step == 0 ? tr('Welcome to Arion') : '${_step + 1} / $_steps',
            style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w700),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(24, done ? 24 : 0, 24, done ? 12 : 4),
          child: Text(_title, style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
        ),
        if (!done) Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
          child: Text(tr('You can change all of this later in Settings.'), style: TextStyle(color: scheme.onSurfaceVariant)),
        ),
        // Where to go to change any of it.
        if (done) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(tr('To change any of this, open the menu at the top right and choose Settings.')),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.adaptive.more_rounded),
                const SizedBox(width: 10),
                const Icon(Icons.arrow_forward_rounded, size: 18),
                const SizedBox(width: 10),
                const Icon(Icons.settings_rounded),
                const SizedBox(width: 8),
                Flexible(child: Text(tr('Settings'), style: const TextStyle(fontWeight: FontWeight.w700))),
              ],
            ),
          ),
        ],
        Flexible(
          fit: narrow ? FlexFit.tight : FlexFit.loose,
          child: done
              ? Center(
                  heightFactor: narrow ? null : 1,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(child: Image.asset('assets/icon_foreground.png', height: 180, cacheHeight: 540)),
                        const SizedBox(height: 12),
                        ..._imports(),
                      ],
                    ),
                  ),
                )
              : SingleChildScrollView(
                  key: ValueKey(_step),
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: _page()),
                ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 16, 16),
          child: OverflowBar(
            alignment: done ? MainAxisAlignment.end : MainAxisAlignment.spaceBetween,
            overflowAlignment: OverflowBarAlignment.end,
            children: [
              if (!done) TextButton(onPressed: _skip, child: Text(tr('Skip setup'))),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_step > 0 && !done) TextButton(onPressed: () => setState(() => _step--), child: Text(tr('Back'))),
                  const SizedBox(width: 8),
                  FilledButton(
                    // With no source at all there would be nothing to search.
                    onPressed: _step == 0 && _on.isEmpty ? null : (done ? () => Navigator.pop(context) : _next),
                    child: Text(done ? tr('Start listening') : tr('Next')),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
    return PopScope(
      canPop: false,
      // The phone's Back button goes back a question.
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _step > 0 && !done) setState(() => _step--);
      },
      child: narrow
          ? Dialog.fullscreen(child: SafeArea(child: body))
          : Dialog(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 480, maxHeight: 640), child: body)),
    );
  }
}
