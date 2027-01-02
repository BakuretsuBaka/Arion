import 'widgets/findable.dart';
import 'widgets/settings_search.dart';
import 'widgets/tab_shell.dart';
import 'dart:io';

import '../core/song_menu.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/clean_names.dart';
import '../core/genres.dart';
import '../services/listening_history.dart';
import '../services/listenbrainz.dart';
import '../services/auto_backup.dart';
import '../services/music_app.dart';
import '../services/archive_account.dart';
import '../services/file_sync.dart' show formatBytes;
import '../services/hls.dart' show hlsCacheDirectory;
import '../services/library.dart';
import '../services/lyrics.dart';
import '../services/app_icon.dart';
import '../services/profile_picture.dart';
import '../services/square_cover.dart';
import '../services/settings.dart';
import '../services/local_upload.dart';
import '../services/downloads.dart' show canWriteTo;
import '../services/sharing.dart';
import '../services/updater.dart';
import '../services/user_library.dart';
import '../services/ytdlp.dart';
import '../sources/hifi.dart';
import '../sources/saavn.dart';
import '../sources/source.dart';
import 'app_pages.dart';
import 'blocked_artists_page.dart';
import 'crop_dialog.dart';
import 'equalizer_page.dart';
import 'storage_page.dart';
import 'update_dialog.dart';
import 'write_genres_dialog.dart';
import 'widgets/color_picker.dart';
import 'widgets/jam_parts.dart' show JamAvatar;
import 'widgets/khinsider_songs_tile.dart';
import 'widgets/mini_player.dart' show MiniPlayer;
import 'widgets/track_actions.dart' show isPhone, toast;
import '../l10n/tr.dart';
import '../core/errors.dart';
import '../services/folder_size.dart';

/// The entry's name, as the menu itself says it: phones share, computers copy.
String _songMenuLabel(String id) => id == 'share' && isPhone ? tr('Share') : tr(_songMenu[id]!.$2);

/// How Settings shows each of [songMenuEntries].
const _songMenu = <String, (IconData, String)>{
  'addToPlaylist': (Icons.playlist_add_rounded, 'Add to playlist'),
  'like': (Icons.favorite_border_rounded, 'Save to Liked Songs'),
  'playNext': (Icons.queue_play_next_rounded, 'Play next'),
  'addToQueue': (Icons.add_to_queue_rounded, 'Add to queue'),
  'saveFile': (Icons.save_alt_rounded, 'Save file as…'),
  'viewFiles': (Icons.folder_open_rounded, 'View in files'),
  'cover': (Icons.add_photo_alternate_outlined, 'Apply cover image'),
  'editMetadata': (Icons.edit_outlined, 'Edit metadata'),
  'editLyrics': (Icons.lyrics_outlined, 'Edit lyrics'),
  'audioLab': (Icons.science_rounded, 'Remix in Audio Lab'),
  'speed': (Icons.speed_rounded, 'Playback speed'),
  'sleep': (Icons.bedtime_outlined, 'Sleep timer'),
  'songRadio': (Icons.auto_awesome_motion_rounded, 'Start song mix'),
  'goToShow': (Icons.podcasts_rounded, 'Go to show'),
  'chapters': (Icons.segment_rounded, 'Chapters and details'),
  'markPlayed': (Icons.check_circle_outline_rounded, 'Mark as played'),
  'goToArtist': (Icons.person_rounded, 'Go to artist'),
  'fixArtistNames': (Icons.people_alt_rounded, 'Fix artist names'),
  'goToAlbum': (Icons.album_rounded, 'Go to album'),
  'musicVideo': (Icons.ondemand_video_rounded, 'Watch music video'),
  'credits': (Icons.badge_outlined, 'Song credits'),
  'arionCode': (Icons.qr_code_rounded, 'Arion code'),
  'share': (Icons.link_rounded, 'Copy song link'),
  'openPage': (Icons.open_in_new_rounded, 'Open the song’s web page'),
};

/// The menus with the settings in them. In a wide window they stay at the
/// side; in a narrow one each opens as a page of its own.
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, this.menu});

  /// Shows only this menu. Searching still finds every setting.
  final String? menu;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _search = TextEditingController();
  final _searchFocus = FocusNode();

  /// The menu shown beside the others in a wide window.
  String _beside = 'appearance';

  @override
  void dispose() {
    _searchFocus.dispose();
    _search.dispose();
    super.dispose();
  }

  Widget _menuTile(SettingsHeader menu, {required bool wide}) => ListTile(
    key: ValueKey('settings ${menu.id}'),
    visualDensity: wide ? VisualDensity.compact : null,
    leading: Icon(menu.icon),
    title: Text(menu.title),
    subtitle: wide ? null : Text(menu.about, maxLines: 1, overflow: TextOverflow.ellipsis),
    trailing: wide ? null : const Icon(Icons.chevron_right_rounded),
    selected: wide && _search.text.trim().isEmpty && menu.id == _beside,
    onTap: wide
        ? () => setState(() {
            _beside = menu.id;
            _search.clear();
          })
        : () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => SettingsPage(menu: menu.id))),
  );

  /// The search box, and under it the menus, or the settings it finds.
  Widget _page(List<Widget> all) {
    final searching = _search.text.trim().isNotEmpty;
    final wide = widget.menu == null && MediaQuery.sizeOf(context).width >= MiniPlayer.wideBreakpoint;
    final menus = [for (final w in all) if (w is SettingsHeader) w];
    final menu = widget.menu ?? (wide ? _beside : null);
    final shown = searching
        ? searchSettings(all, _search.text)
        : menu != null
            ? settingsIn(all, menu)
            : [for (final m in menus) _menuTile(m, wide: false)];
    final settings = shown.isEmpty
        ? Center(child: Text(tr('No settings found')))
        : ListView(
            // A new list per search and menu, so it starts at the top.
            key: ValueKey((menu, _search.text.trim())),
            padding: const EdgeInsets.only(bottom: 32),
            children: shown,
          );
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
        child: Findable(
        onFind: () {
          _searchFocus.requestFocus();
          _search.selection = TextSelection(baseOffset: 0, extentOffset: _search.text.length);
        },
        child: CallbackShortcuts(
          bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => setState(_search.clear)},
          child: TextField(
            controller: _search,
            focusNode: _searchFocus,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: tr('Search settings'),
              prefixIcon: const Icon(Icons.search_rounded, size: 20),
              suffixIcon: _search.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: tr('Clear search'),
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: () => setState(_search.clear),
                    ),
              isDense: true,
              filled: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: BorderSide.none),
            ),
          ),
        )),
      ),
      Expanded(
        child: !wide
            ? settings
            : Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(
                  width: 280,
                  child: ListView(
                    padding: const EdgeInsets.only(bottom: 32),
                    children: [for (final m in menus) _menuTile(m, wide: true)],
                  ),
                ),
                const VerticalDivider(width: 1),
                // A tile's own colour when it is pointed at is painted here,
                // not behind the menus.
                Expanded(child: Material(type: MaterialType.transparency, child: settings)),
              ]),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<SettingsService>();
    final lib = context.read<LibraryService>();
    final scheme = Theme.of(context).colorScheme;

    final sources = s.inSourceOrder(context.read<List<OnlineSource>>(), (x) => x.id);
    final desktop = Platform.isMacOS || Platform.isWindows || Platform.isLinux;
    final ownOnly = defaultTargetPlatform == TargetPlatform.iOS;

    final all = <Widget>[
      SettingsHeader(tr('Appearance'), id: 'appearance', icon: Icons.palette_rounded, about: tr('Theme, colour, language, start page, tabs, song menu')),
      ListTile(
        leading: const Icon(Icons.brightness_6_rounded),
        title: Text(tr('Theme')),
        trailing: SegmentedButton<ThemeMode>(
          showSelectedIcon: false,
          segments: [
            ButtonSegment(value: ThemeMode.system, icon: Icon(Icons.brightness_auto_rounded), tooltip: tr('System')),
            ButtonSegment(value: ThemeMode.light, icon: Icon(Icons.light_mode_rounded), tooltip: tr('Light')),
            ButtonSegment(value: ThemeMode.dark, icon: Icon(Icons.dark_mode_rounded), tooltip: tr('Dark')),
          ],
          selected: {s.themeMode},
          onSelectionChanged: (v) => s.themeMode = v.first,
        ),
      ),
      SwitchListTile(
        secondary: const Icon(Icons.contrast_rounded),
        title: Text(tr('Pure black dark mode')),
        subtitle: Text(tr('Saves battery on OLED screens')),
        value: s.pureBlack,
        onChanged: (v) => s.pureBlack = v,
      ),
      ListTile(
        leading: const Icon(Icons.palette_rounded),
        title: Text(tr('Accent colour')),
        subtitle: Text(hexOf(s.accent)),
        trailing: CircleAvatar(radius: 14, backgroundColor: s.accent),
        onTap: () async {
          final c = await pickColor(context, s.accent, presets: SettingsService.accents);
          if (c != null) s.accent = c;
        },
      ),
      SwitchListTile(
        secondary: const Icon(Icons.crop_square_rounded),
        title: Text(tr('Sharp cover corners')),
        subtitle: Text(tr('Covers aren’t rounded. Pictures of artists stay round.')),
        value: s.squareCovers,
        onChanged: (v) => s.squareCovers = v,
      ),
      if (AppIcon.supported)
        SettingsWords([tr('App icon')], Builder(builder: (context) {
          final names = [
            tr('Red'), tr('Orange'), tr('Gold'), tr('Yellow'), tr('Lime'), tr('Green'), tr('Cyan'), tr('Blue'),
            tr('Indigo'), tr('Violet'), tr('Pink'), tr('White'),
          ];
          return ListTile(
            leading: const Icon(Icons.apps_rounded),
            title: Text(tr('App icon')),
            subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (Platform.isAndroid) Text(tr('Changes when you leave Arion. Some launchers move or remove the icon on your home screen.')),
              const SizedBox(height: 8),
              Wrap(spacing: 4, runSpacing: 4, children: [
                for (final (i, color) in AppIcon.colors.indexed)
                  Semantics(
                    selected: s.appIcon == color,
                    button: true,
                    label: names[i],
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () async {
                        if (await AppIcon.set(color)) {
                          s.appIcon = color;
                        } else if (context.mounted) {
                          toast(context, tr('Couldn’t change the app icon'));
                        }
                      },
                      child: Container(
                        padding: const EdgeInsets.all(2),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(width: 2, color: s.appIcon == color ? Theme.of(context).colorScheme.primary : Colors.transparent),
                        ),
                        child: Image.asset('assets/icons/$color.png', width: 52, height: 52),
                      ),
                    ),
                  ),
              ]),
            ]),
          );
        })),
      ListTile(
        leading: const Icon(Icons.language_rounded),
        title: Text(tr('Language')),
        trailing: DropdownButton<String>(
          value: s.language,
          underline: const SizedBox.shrink(),
          items: [
            for (final e in Lang.options.entries)
              DropdownMenuItem(value: e.key, child: Text(e.key == 'system' ? tr(e.value) : e.value)),
          ],
          onChanged: (v) => s.language = v ?? 'system',
        ),
      ),
      ListTile(
        leading: const Icon(Icons.start_rounded),
        title: Text(tr('Open on')),
        trailing: DropdownButton<String>(
          value: s.startPage,
          underline: const SizedBox.shrink(),
          items: [
            for (final id in SettingsService.pages) DropdownMenuItem(value: id, child: Text(tr(pageInfo[id]!.$3))),
          ],
          onChanged: (v) => s.startPage = v ?? 'home',
        ),
      ),
      // Which pages get a place in the bar; the rest are in the ⋯ menu,
      // or hidden.
      SettingsWords([tr('In the sidebar'), tr('In the bottom bar'), tr('Keep other pages in the ⋯ menu'), for (final page in pageInfo.values) tr(page.$3)], Builder(builder: (context) {
        final wide = MediaQuery.sizeOf(context).width >= MiniPlayer.wideBreakpoint;
        final bar = s.barPages(wide: wide);
        return Column(children: [
          ListTile(
            leading: const Icon(Icons.view_sidebar_rounded),
            title: Text(wide ? tr('In the sidebar') : tr('In the bottom bar')),
            subtitle: Text(s.pagesInMenu ? tr('The other pages are in the ⋯ menu at the top right') : tr('The other pages are hidden')),
          ),
          // Drag a page by its handle to change the order.
          ReorderableListView(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            // movePage takes the old-style index (before removing the
            // dragged item); onReorderItem gives the final one.
            onReorderItem: (from, to) => s.movePage(from, to > from ? to + 1 : to),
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
                  title: Text(tr(pageInfo[id]!.$3)),
                  trailing: Checkbox(
                    value: bar.contains(id),
                    // At least one page stays in the bar.
                    onChanged: bar.length == 1 && bar.contains(id) ? null : (v) => s.setInBar(id, v ?? false, wide: wide),
                  ),
                  onTap: bar.length == 1 && bar.contains(id) ? null : () => s.setInBar(id, !bar.contains(id), wide: wide),
                ),
            ],
          ),
          SwitchListTile(
            secondary: const Icon(Icons.more_horiz_rounded),
            title: Text(tr('Keep other pages in the ⋯ menu')),
            subtitle: Text(tr('Turn off to hide them altogether')),
            value: s.pagesInMenu,
            onChanged: (v) => s.pagesInMenu = v,
          ),
        ]);
      })),
      SettingsWords([tr('Song menu'), for (final id in songMenuEntries) _songMenuLabel(id)], ExpansionTile(
        leading: const Icon(Icons.more_vert_rounded),
        title: Text(tr('Song menu')),
        subtitle: Text(tr('Tick what a song’s menu offers. An entry only shows where it applies.')),
        shape: const Border(),
        children: [
          for (final id in songMenuEntries)
            CheckboxListTile(
              dense: true,
              contentPadding: const EdgeInsets.only(left: 48, right: 16),
              secondary: Icon(id == 'share' && isPhone ? Icons.share_rounded : _songMenu[id]!.$1, size: 20),
              title: Text(_songMenuLabel(id)),
              subtitle: id == 'musicVideo' ? Text(tr('Opens the song’s video on YouTube, in your browser or the YouTube app. It is looked for only when you choose it.')) : null,
              value: !s.songMenuHidden.contains(id),
              onChanged: (v) => s.setInSongMenu(id, v ?? true),
            ),
        ],
      )),
      SwitchListTile(
        secondary: const Icon(Icons.bar_chart_rounded),
        title: Text(tr('Play counts')),
        subtitle: Text(tr('How often a song was played, beside it, where its source says.')),
        value: s.playCounts,
        onChanged: (v) => s.playCounts = v,
      ),

      SettingsHeader(tr('Player & playback'), id: 'playback', icon: Icons.play_circle_outline_rounded, about: tr('Fading, volume, equalizer, shuffle, similar songs, the large player')),
      SwitchListTile(
        secondary: const Icon(Icons.restore_rounded),
        title: Text(tr('Resume where you left off')),
        subtitle: Text(tr('Reopen with your last queue, paused at the same spot')),
        value: s.resumeSession,
        onChanged: (v) => s.resumeSession = v,
      ),
      SwitchListTile(
        secondary: const Icon(Icons.all_inclusive_rounded),
        title: Text(tr('Gapless playback')),
        subtitle: Text(tr('Songs run into each other without a pause')),
        value: s.gapless,
        onChanged: (v) => s.gapless = v,
      ),
      ListTile(
        leading: const Icon(Icons.blur_linear_rounded),
        title: Text(tr('Fade between songs')),
        subtitle: Text(s.fadeSeconds == 0 ? tr('Off') : tr('{0} seconds', [s.fadeSeconds])),
      ),
      SubSetting([tr('Fade between songs')], SettingsWords([tr('Fade between songs')], Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Slider(
          value: s.fadeSeconds.toDouble(),
          max: 12,
          divisions: 12,
          label: s.fadeSeconds == 0 ? tr('Off') : '${s.fadeSeconds} s',
          onChanged: (v) => s.fadeSeconds = v.round(),
        ),
      ))),
      SwitchListTile(
        secondary: const Icon(Icons.graphic_eq_rounded),
        title: Text(tr('Normalize volume')),
        subtitle: Text(tr('Keeps loud and quiet songs at a similar level')),
        value: s.normalizeVolume,
        onChanged: (v) => s.normalizeVolume = v,
      ),
      ListTile(
        leading: const Icon(Icons.equalizer_rounded),
        title: Text(tr('Equalizer')),
        subtitle: Text(s.eqOn ? tr('On') : tr('Off')),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const EqualizerPage())),
      ),
      SwitchListTile(
        secondary: const Icon(Icons.auto_awesome_rounded),
        title: Text(tr('Smart shuffle')),
        subtitle: Text(tr('Press shuffle twice on a playlist or Liked Songs to mix in similar songs. Looks them up online, so it isn’t available offline.')),
        value: s.smartShuffle,
        onChanged: (v) => s.smartShuffle = v,
      ),
      if (s.smartShuffle)
        SubSetting([tr('Smart shuffle')], ListTile(
          leading: const Icon(Icons.format_list_numbered_rounded),
          title: Text(tr('Songs between suggestions')),
          subtitle: Text(tr('A suggestion follows after this many songs of your list.')),
          trailing: DropdownButton<int>(
            value: s.smartShuffleEvery,
            underline: const SizedBox.shrink(),
            items: [for (var n = 1; n <= SettingsService.smartShuffleMost; n++) DropdownMenuItem(value: n, child: Text('$n'))],
            onChanged: (v) => s.smartShuffleEvery = v ?? 3,
          ),
        )),
      SwitchListTile(
        secondary: const Icon(Icons.auto_awesome_motion_rounded),
        title: Text(tr('Carry on with similar songs')),
        subtitle: Text(tr('When the last song ends, similar songs follow.')),
        value: s.radioWhenDone,
        onChanged: (v) => s.radioWhenDone = v,
      ),
      SwitchListTile(
        secondary: const Icon(Icons.queue_music_rounded),
        title: Text(tr('Queue search results')),
        subtitle: Text(tr('Clicking a song in Search plays the other results next. Off: only that song plays.')),
        value: s.queueSearchResults,
        onChanged: (v) => s.queueSearchResults = v,
      ),
      SwitchListTile(
        secondary: const Icon(Icons.skip_next_rounded),
        title: Text(tr('Skip songs that can’t be played')),
        subtitle: Text(tr('Otherwise playback stops with an error')),
        value: s.skipUnplayable,
        onChanged: (v) => s.skipUnplayable = v,
      ),
      SwitchListTile(
        secondary: const Icon(Icons.skip_next_outlined),
        title: Text(tr('Skip the parts that aren’t music')),
        subtitle: Text(tr('In YouTube music videos, jumps over talking and skits that people marked on SponsorBlock. Sends a short code made from the video’s id to sponsor.ajay.app. Segments: SponsorBlock, CC BY-NC-SA 4.0.')),
        value: s.skipNonMusic,
        onChanged: (v) => s.skipNonMusic = v,
      ),
      SubSetting([tr('Skip the parts that aren’t music')], SwitchListTile(
        secondary: const Icon(Icons.how_to_vote_outlined),
        title: Text(tr('Also skip parts nobody has voted on')),
        subtitle: Text(tr('Without this, only parts someone voted up or a moderator confirmed are skipped. Parts with more downvotes than upvotes are never skipped.')),
        value: s.skipNonMusicUnrated,
        onChanged: s.skipNonMusic ? (v) => s.skipNonMusicUnrated = v : null,
      )),
      SwitchListTile(
        secondary: const Icon(Icons.volume_mute_rounded),
        title: Text(tr('Skip silent intros and outros')),
        subtitle: Text(tr('In downloaded songs and your own files, starts at the first sound and moves on after the last one.')),
        value: s.skipSilence,
        onChanged: (v) => s.skipSilence = v,
      ),
      ListTile(
        leading: const Icon(Icons.downloading_rounded),
        title: Text(tr('Songs loaded ahead')),
        subtitle: Text(tr('This many of the next songs in your queue are fetched early, so they start at once. More uses more data.')),
        trailing: DropdownButton<int>(
          value: s.preloadSongs,
          underline: const SizedBox.shrink(),
          items: [for (var n = 0; n <= SettingsService.preloadMost; n++) DropdownMenuItem(value: n, child: Text('$n'))],
          onChanged: (v) => s.preloadSongs = v ?? 1,
        ),
      ),
      if (Platform.isAndroid || Platform.isIOS)
        SwitchListTile(
          secondary: const Icon(Icons.wifi_rounded),
          title: Text(tr('Load ahead on Wi-Fi only')),
          subtitle: Text(tr('On mobile data, the next songs aren’t fetched early. “Download on Wi-Fi only” does this too.')),
          value: s.wifiOnlyAhead || s.wifiOnlyDownloads,
          onChanged: s.wifiOnlyDownloads ? null : (v) => s.wifiOnlyAhead = v,
        ),
      ListTile(
        leading: const Icon(Icons.block_rounded),
        title: Text(tr('Blocked artists')),
        subtitle: Text(tr('The ones you chose not to hear')),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const BlockedArtistsPage())),
      ),
      SwitchListTile(
        title: Text(tr('Offline mode')),
        subtitle: Text(tr('Play music stored on this device')),
        value: s.offlineMode,
        onChanged: (v) => s.offlineMode = v,
      ),
      // A phone's small player has no room for one; a tablet's wide bar does.
      if (isPhone && MediaQuery.sizeOf(context).shortestSide < 600)
        SwitchListTile(
          secondary: const Icon(Icons.waves_rounded),
          title: Text(tr('Waveform seek bar')),
          subtitle: Text(tr('Shows how loud each part of a downloaded or local song is')),
          value: s.waveformSeekBar,
          onChanged: (v) => s.waveformSeekBar = v,
        )
      else ListTile(
        leading: const Icon(Icons.waves_rounded),
        title: Text(tr('Waveform seek bar')),
        // Below the words: beside them it doesn't fit a phone in every language.
        subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr('Shows how loud each part of a downloaded or local song is')),
          const SizedBox(height: 8),
          SegmentedButton<int>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(value: 0, label: Text(tr('Off'))),
              ButtonSegment(value: 1, label: Text(tr('Full player'))),
              ButtonSegment(value: 2, label: Text(tr('Everywhere'))),
            ],
            selected: {!s.waveformSeekBar ? 0 : s.waveformPlayerOnly ? 1 : 2},
            onSelectionChanged: (v) {
              s.waveformPlayerOnly = v.first == 1;
              s.waveformSeekBar = v.first != 0;
            },
          ),
        ]),
      ),
      SwitchListTile(
        secondary: const Icon(Icons.album_outlined),
        title: Text(tr('Album name in the player')),
        subtitle: Text(tr('In the large player, with the artist. Tapping the cover opens the album either way.')),
        value: s.albumInPlayer,
        onChanged: (v) => s.albumInPlayer = v,
      ),
      SwitchListTile(
        secondary: const Icon(Icons.timer_outlined),
        title: Text(tr('Totals in the queue')),
        subtitle: Text(tr('Song count and total time for each part of the queue; while repeat is on, no time for the album or playlist')),
        value: s.queueTotals,
        onChanged: (v) => s.queueTotals = v,
      ),
      if (desktop)
        SwitchListTile(
          secondary: const Icon(Icons.close_fullscreen_rounded),
          title: Text(tr('Keep playing when the window is closed')),
          subtitle: Text(tr('Arion stays in the tray (on a Mac also the Dock). Quit from the tray icon’s menu.')),
          value: s.keepPlayingWhenClosed,
          onChanged: (v) => s.keepPlayingWhenClosed = v,
        ),

      SettingsHeader(tr('Lyrics'), id: 'lyrics', icon: Icons.lyrics_outlined, about: tr('Where they come from, and lyrics with your downloads')),
      SwitchListTile(
        secondary: const Icon(Icons.lyrics_outlined),
        title: Text(tr('Lyrics')),
        subtitle: Text(tr('Synced lyrics from LRCLIB, fetched when a song starts and kept for offline')),
        value: s.lyricsEnabled,
        onChanged: (v) => s.lyricsEnabled = v,
      ),
      SubSetting([tr('Lyrics')], SwitchListTile(
        secondary: const Icon(Icons.edit_outlined),
        title: Text(tr('Lyrics editor')),
        subtitle: Text(tr('Edit and synchronize lyrics, and optionally contribute them to LRCLIB.')),
        value: s.lyricsEditor,
        onChanged: s.lyricsEnabled ? (v) => s.lyricsEditor = v : null,
      )),
      SubSetting([tr('Lyrics')], SwitchListTile(
        secondary: const Icon(Icons.spellcheck_rounded),
        title: Text(tr('Word-by-word lyrics')),
        subtitle: Text(tr('Lights up each word as it’s sung, where LRCLIB has the timing. Not every song does, and the timing can be off.')),
        value: s.wordLyrics,
        onChanged: s.lyricsEnabled ? (v) => s.wordLyrics = v : null,
      )),
      SubSetting([tr('Lyrics')], SwitchListTile(
        secondary: const Icon(Icons.library_music_outlined),
        title: Text(tr('Lyrics from YouTube Music too')),
        subtitle: Text(tr('When LRCLIB has none. Plain text only, no timing, and now and then another version of the song.')),
        value: s.lyricsOtherSources,
        onChanged: s.lyricsEnabled ? (v) => s.lyricsOtherSources = v : null,
      )),
      SubSetting([tr('Lyrics')], SwitchListTile(
        secondary: const Icon(Icons.manage_search_rounded),
        title: Text(tr('Search in lyrics')),
        subtitle: Text(tr('Searching your songs also finds words sung in them, in songs whose lyrics Arion has: ones you played or downloaded, or that carry them in the file.')),
        value: s.searchLyrics,
        onChanged: s.lyricsEnabled ? (v) => s.searchLyrics = v : null,
      )),
      SubSetting([tr('Lyrics')], SwitchListTile(
        secondary: const Icon(Icons.download_for_offline_outlined),
        title: Text(tr('Save lyrics with downloads')),
        subtitle: Text(tr('So downloaded songs have their lyrics offline')),
        value: s.lyricsWithDownloads,
        onChanged: s.lyricsEnabled ? (v) => s.lyricsWithDownloads = v : null,
      )),
      SubSetting([tr('Lyrics')], ListTile(
        leading: const Icon(Icons.sell_outlined),
        title: Text(tr('Lyrics in downloaded files')),
        subtitle: Text(tr('Writes them into the file’s tags, for other players. Some players show timed lyrics with the times in the text. Files that have lyrics are left as they are.')),
        enabled: s.lyricsEnabled,
        trailing: DropdownButton<String>(
          value: s.lyricsInTags,
          underline: const SizedBox.shrink(),
          items: [
            DropdownMenuItem(value: 'off', child: Text(tr('Off'))),
            DropdownMenuItem(value: 'plain', child: Text(tr('Plain'))),
            DropdownMenuItem(value: 'timed', child: Text(tr('Timed'))),
          ],
          onChanged: s.lyricsEnabled ? (v) => s.lyricsInTags = v ?? 'off' : null,
        ),
      )),
      SubSetting([tr('Lyrics')], SwitchListTile(
        secondary: const Icon(Icons.subtitles_outlined),
        title: Text(tr('Lyrics files beside downloads')),
        subtitle: Text(tr('A .lrc file next to each song that has timed lyrics')),
        value: s.lyricsLrcFiles,
        onChanged: s.lyricsEnabled ? (v) => s.lyricsLrcFiles = v : null,
      )),
      if (desktop)
        SubSetting([tr('Lyrics')], SwitchListTile(
          secondary: const Icon(Icons.vertical_align_center_rounded),
          title: Text(tr('Keep the player still')),
          subtitle: Text(tr('In the large player, the controls stay in place, whether or not there are lyrics and however long the title is')),
          value: s.steadyPlayer,
          onChanged: s.lyricsEnabled ? (v) => s.steadyPlayer = v : null,
        )),

      SettingsHeader(tr('Search & sources'), id: 'sources', icon: Icons.travel_explore_rounded, about: tr('Which sources are asked, quality, servers')),
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
        child: Text(tr('Switched-off sources are left out of Search and Discover.'),
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13)),
      ),
      SettingsWords([tr('Main search')], Builder(builder: (context) {
        final on = sources.where((x) => s.sourceEnabled(x.id)).toList();
        final picked = [
          for (final x in on)
            if (s.inAllSearch(x.id)) x.name,
          if (s.podcasts && s.inAllSearch('podcasts')) tr('Podcasts'),
        ];
        return ListTile(
          leading: const Icon(Icons.manage_search_rounded),
          title: Text(tr('Main search')),
          subtitle: Text(picked.length == on.length + (s.podcasts ? 1 : 0) ? tr('All sources') : (picked.isEmpty ? tr('None') : picked.join(', '))),
          onTap: () => showDialog<void>(context: context, builder: (_) => _DefaultSearchDialog(sources: sources)),
        );
      })),
      // Drag a source by its handle to change the order of Search's chips and results.
      SettingsWords([for (final src in sources) '${src.name} ${src.description}'], ReorderableListView(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        buildDefaultDragHandles: false,
        onReorderItem: (from, to) {
          final ids = [for (final x in sources) x.id];
          s.setSourceOrder(ids..insert(to, ids.removeAt(from)));
        },
        children: [
          for (final (i, src) in sources.indexed)
            SwitchListTile(
              key: ValueKey(src.id),
              secondary: Row(mainAxisSize: MainAxisSize.min, children: [
                ReorderableDragStartListener(
                  index: i,
                  child: const MouseRegion(
                    cursor: SystemMouseCursors.grab,
                    child: Padding(padding: EdgeInsets.all(8), child: Icon(Icons.drag_indicator_rounded, size: 20)),
                  ),
                ),
                const SizedBox(width: 4),
                Icon(src.icon),
              ]),
              title: Text(src.name),
              subtitle: Text(tr(src.description)),
              value: s.sourceEnabled(src.id),
              onChanged: (v) => s.setSourceEnabled(src.id, v),
            ),
        ],
      )),
      if (s.sourceEnabled('khinsider'))
        SettingsWords([
          tr('Find KHInsider songs by title'),
          tr('Search then finds single songs there too, not only albums. Downloads a list of all titles once ({0}).'),
        ], const KhinsiderSongsTile()),
      SettingsWords([tr('archive.org account')], Builder(builder: (context) {
        final a = context.watch<ArchiveAccount>();
        return ListTile(
          leading: const Icon(Icons.account_circle_outlined),
          title: Text(tr('archive.org account')),
          subtitle: Text(a.signedIn
              ? tr('Signed in as {0}', [a.screenname])
              : tr('Sign in to play archive.org items that are only for members')),
          trailing: a.signedIn
              ? TextButton(onPressed: a.signOut, child: Text(tr('Sign out')))
              : const Icon(Icons.chevron_right_rounded),
          onTap: a.signedIn ? null : () => showDialog<void>(context: context, builder: (_) => const _ArchiveSignInDialog()),
        );
      })),
      ListTile(
        leading: const Icon(Icons.filter_list_rounded),
        title: Text(tr('Search chips')),
        subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(s.searchChips == 'groups'
              ? tr('Catalog, Independent, Game OSTs and Archive, from the sources you have on')
              : tr('Songs, Albums, Playlists and every source you have on')),
          const SizedBox(height: 8),
          SegmentedButton<String>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(value: 'groups', label: Text(tr('Grouped'))),
              ButtonSegment(value: 'sources', label: Text(tr('Every source'))),
            ],
            selected: {s.searchChips},
            onSelectionChanged: (v) => s.searchChips = v.first,
          ),
        ]),
      ),
      SwitchListTile(
        secondary: const Icon(Icons.interests_rounded),
        title: Text(tr('Moods and genres in Search')),
        subtitle: Text(tr('Shown under the search bar until you click it. From YouTube Music.')),
        value: s.searchCategories,
        onChanged: (v) => s.searchCategories = v,
      ),
      SwitchListTile(
        secondary: const Icon(Icons.high_quality_rounded),
        title: Text(tr('Prefer FLAC when available')),
        subtitle: Text(tr('Sources that offer both MP3 and FLAC give you the FLAC. Songs from other sources are looked up on HiFi and NetEase first, in the order of your sources. Files are several times larger.')),
        value: s.preferFlac,
        onChanged: (v) => s.preferFlac = v,
      ),
      SwitchListTile(
        secondary: const Icon(Icons.explicit_rounded),
        title: Text(tr('Prefer explicit versions')),
        subtitle: Text(tr('When a song isn’t marked explicit, Arion looks for its explicit version in your sources and plays and downloads that. Songs can take a moment longer to start.')),
        value: s.preferExplicit,
        onChanged: (v) => s.preferExplicit = v,
      ),
      ListTile(
        leading: const Icon(Icons.high_quality_rounded),
        title: Text(tr('Saavn quality')),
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
        title: Text(tr('JioSaavn API server')),
        subtitle: Text(s.saavnHost.isEmpty ? tr('Default ({0})', [SaavnSource.defaultHost]) : s.saavnHost),
        onTap: () => _editSaavnHost(context, s),
      ),
      ListTile(
        leading: const Icon(Icons.dns_rounded),
        title: Text(tr('HiFi API server')),
        subtitle: Text(s.hifiHost.isEmpty ? tr('Public mirrors') : s.hifiHost),
        onTap: () => _editHifiHost(context, s),
      ),
      SwitchListTile(
        secondary: const Icon(Icons.travel_explore_rounded),
        title: Text(tr('Find new HiFi servers')),
        subtitle: Text(tr('Reads a public list of working servers from GitHub once a day. They are asked after the built-in ones, and can see what you search and play on HiFi.')),
        value: s.findHifiServers,
        onChanged: (v) => s.findHifiServers = v,
      ),
      SettingsWords([tr('yt-dlp (YouTube Music, SoundCloud)')], Builder(builder: (context) {
        final y = context.watch<YtDlp>();
        return ListTile(
          leading: const Icon(Icons.smart_display_rounded),
          title: Text(tr('yt-dlp (YouTube Music, SoundCloud)')),
          subtitle: Text(y.status),
          trailing: y.busy
              ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.refresh_rounded),
          onTap: y.busy ? null : () => y.update(force: true),
        );
      })),
      SwitchListTile(
        secondary: const Icon(Icons.link_rounded),
        title: Text(tr('Open links from more services')),
        subtitle: Text(tr('Amazon Music, Napster, Pandora, Yandex Music and song.link links are looked up through song.link, which is sent the link you open.')),
        value: s.songLinkLookup,
        onChanged: (v) => s.songLinkLookup = v,
      ),
      SwitchListTile(
        secondary: const Icon(Icons.travel_explore_rounded),
        title: Text(tr('Try links from unsupported sites')),
        subtitle: Text(tr('yt-dlp searches the page for media. Only for links you paste yourself; it often finds nothing.')),
        value: s.genericLinks,
        onChanged: (v) => s.genericLinks = v,
      ),

      SettingsHeader(tr('Library & files'), id: 'library', icon: Icons.folder_rounded, about: tr('Music folders, names in titles, changes to your files')),
      if (lib.notAllowed)
        ListTile(
          leading: Icon(Icons.lock_outline_rounded, color: Theme.of(context).colorScheme.error),
          title: Text(tr('Arion isn’t allowed to read your music')),
          trailing: FilledButton(
            onPressed: () => lib.openPermissions([...s.libraryFolders, s.downloadFolder]),
            child: Text(tr('Allow access')),
          ),
        ),
      // iOS only lets Arion keep using its own folder.
      for (final f in s.libraryFolders)
        ListTile(
          leading: const Icon(Icons.folder_rounded),
          title: Text(f),
          trailing: IconButton(
            tooltip: tr('Remove folder'),
            icon: const Icon(Icons.remove_circle_outline_rounded),
            // Arion's own couldn't be added back on iPhone.
            onPressed: ownOnly && f == SettingsService.defaultMusicDir() ? null : () {
              s.libraryFolders = [...s.libraryFolders]..remove(f);
              lib.scan([...s.libraryFolders, s.downloadFolder]);
            },
          ),
        ),
      ListTile(
        leading: const Icon(Icons.create_new_folder_rounded),
        title: Text(tr('Add music folder')),
        enabled: !ownOnly,
        onTap: () async {
          final dir = await FilePicker.getDirectoryPath();
          if (dir == null) return;
          s.libraryFolders = {...s.libraryFolders, dir}.toList();
          lib.scan([...s.libraryFolders, s.downloadFolder]);
        },
      ),
      ListTile(
        leading: const Icon(Icons.refresh_rounded),
        title: Text(tr('Rescan library')),
        onTap: () => lib.scan([...s.libraryFolders, s.downloadFolder]),
      ),
      SwitchListTile(
        secondary: const Icon(Icons.file_copy_outlined),
        title: Text(tr('Copy liked files into Arion’s folder')),
        subtitle: Text(tr('Liking a file from outside your music folders saves a copy in Arion’s folder (Music/Arion unless you changed it), under Liked, so deleting the original doesn’t lose it. Unliking keeps the copy.')),
        value: s.copyLikedFiles,
        onChanged: (v) => s.copyLikedFiles = v,
      ),
      SwitchListTile(
        secondary: const Icon(Icons.title_rounded),
        title: Text(tr('Artist and song from upload titles')),
        subtitle: Text(tr('For uploads named “Artist - Song” on YouTube, SoundCloud, Audius, Bandcamp and other sites, with artist names capitalised as in your library. Songs already added keep their names.')),
        value: s.namesFromTitles,
        onChanged: (v) => s.namesFromTitles = v,
      ),
      SubSetting([tr('Artist and song from upload titles')], SwitchListTile(
        secondary: const Icon(Icons.person_search_rounded),
        title: Text(tr('Check the artist exists first')),
        subtitle: Text(tr('Titles are only split when the artist is one you follow or have, or Deezer knows them. Sends the name to Deezer; little-known artists may stay unsplit.')),
        value: s.checkTitleArtists,
        onChanged: s.namesFromTitles ? (v) => s.checkTitleArtists = v : null,
      )),
      ListTile(
        leading: const Icon(Icons.group_add_outlined),
        title: Text(tr('Featured artists in titles')),
        subtitle: Text(tr('For titles with “feat.”, “ft.”, “featuring” or “(with …)”. Your files change only if you switch that on below.')),
        trailing: DropdownButton<String>(
          value: s.featuredArtists,
          items: [
            DropdownMenuItem(value: 'off', child: Text(tr('Leave them'))),
            DropdownMenuItem(value: 'list', child: Text(tr('List under them too'))),
            DropdownMenuItem(value: 'move', child: Text(tr('Move to artists'))),
          ],
          onChanged: (v) => s.featuredArtists = v ?? 'off',
        ),
      ),
      ListTile(
        leading: const Icon(Icons.tune_rounded),
        title: Text(tr('Producers in titles')),
        subtitle: Text(tr('For titles with “(prod. …)” or “produced by”. Your files change only if you switch that on below.')),
        trailing: DropdownButton<String>(
          value: s.producerCredits,
          items: [
            DropdownMenuItem(value: 'off', child: Text(tr('Leave them'))),
            DropdownMenuItem(value: 'list', child: Text(tr('List under them too'))),
            DropdownMenuItem(value: 'move', child: Text(tr('Move to artists'))),
          ],
          onChanged: (v) => s.producerCredits = v ?? 'off',
        ),
      ),
      SubSetting([tr('Featured artists in titles'), tr('Producers in titles')], SwitchListTile(
        secondary: const Icon(Icons.edit_note_rounded),
        title: Text(tr('Write the cleaned names into my files')),
        subtitle: Text(tr('Title, artist and album as the settings above show them, in your music files and downloads. Changes the files themselves.')),
        value: s.cleanNamesInFiles,
        onChanged: (v) => v ? _cleanFiles(context, s) : s.cleanNamesInFiles = false,
      )),
      ListTile(
        leading: const Icon(Icons.edit_note_rounded),
        title: Text(tr('Write found genres into my files')),
        subtitle: Text(tr('Adds a genre to songs whose file has none, from Deezer and Apple. Songs that have one are left alone.')),
        onTap: () => writeGenresIntoFiles(context),
      ),

      SettingsHeader(tr('Downloads & storage'), id: 'downloads', icon: Icons.download_rounded, about: tr('Where downloads go, what takes up space')),
      ListTile(
        leading: const Icon(Icons.download_rounded),
        title: Text(tr('Download folder')),
        subtitle: Text(s.downloadFolder),
        onTap: ownOnly ? null : () async {
          final dir = await FilePicker.getDirectoryPath();
          if (dir == null) return;
          if (!await canWriteTo(dir)) {
            if (context.mounted) toast(context, tr('Arion can’t save files in that folder. Choose another one.'));
            return;
          }
          s.downloadFolder = dir;
          lib.scan([...s.libraryFolders, s.downloadFolder]);
        },
      ),
      if (Platform.isAndroid || Platform.isIOS)
        SwitchListTile(
          secondary: const Icon(Icons.wifi_rounded),
          title: Text(tr('Download on Wi-Fi only')),
          subtitle: Text(tr('Downloads wait until you’re on Wi-Fi')),
          value: s.wifiOnlyDownloads,
          onChanged: (v) => s.wifiOnlyDownloads = v,
        ),
      if (Platform.isMacOS) ...[
        SwitchListTile(
          secondary: const Icon(Icons.library_music_rounded),
          title: Text(tr('Add downloads to Apple Music')),
          subtitle: Text(tr('New downloads also appear in the Music app, using almost no extra space.')),
          value: s.addToMusicApp,
          onChanged: (v) {
            if (v && context.read<MusicApp>().folder == null) {
              toast(context, tr('Open the Music app once first, then try again.'));
              return;
            }
            s.addToMusicApp = v;
          },
        ),
        if (s.addToMusicApp)
          SubSetting([tr('Add downloads to Apple Music')], ListTile(
            leading: const Icon(Icons.playlist_add_rounded),
            title: Text(tr('Add earlier downloads to Apple Music')),
            onTap: () async {
              final user = context.read<UserLibrary>();
              final added = await context.read<MusicApp>().add([
                // Once per file: copies of a song can share one.
                for (final e in {for (final e in user.downloadEntries) e.value: e.key}.entries)
                  if (user.stored(e.value)?.isPodcast != true) (e.value, e.key),
              ]);
              if (context.mounted) toast(context, tr('Songs added: {0}', [added]));
            },
          )),
      ],
      ListTile(
        leading: const Icon(Icons.pie_chart_outline_rounded),
        title: Text(tr('Storage')),
        subtitle: Text(tr('What takes up space')),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const StoragePage())),
      ),
      SettingsWords([tr('Clear cache'), tr('Storage')], const _CacheTile()),

      SettingsHeader(tr('Covers & info'), id: 'info', icon: Icons.image_outlined, about: tr('Covers, artist photos, genres, album and artist details')),
      SwitchListTile(
        secondary: const Icon(Icons.image_search_rounded),
        title: Text(tr('Find covers for songs without one')),
        subtitle: Text(tr('Includes your own files. Sends the song’s artist and title to Deezer and Apple, and can pick the wrong album.')),
        value: s.lookupCovers,
        onChanged: (v) => s.lookupCovers = v,
      ),
      SwitchListTile(
        secondary: const Icon(Icons.image_search_rounded),
        title: Text(tr('Automatically embed missing album covers')),
        subtitle: Text(tr('Adds covers to downloads and to your own music files when Arion is idle. Looks up artist and title in Apple’s iTunes catalog.')),
        value: s.autoEmbedCovers,
        onChanged: (value) => s.autoEmbedCovers = value,
      ),
      SwitchListTile(
        secondary: const Icon(Icons.wallpaper_rounded),
        title: Text(tr('Real covers for pasted uploads')),
        subtitle: Text(tr('When a pasted video is someone’s upload, finds the song’s cover instead of the video’s picture. Sends the artist and title to Deezer and Apple.')),
        value: s.uploadCovers,
        onChanged: (v) => s.uploadCovers = v,
      ),
      ListTile(
        leading: const Icon(Icons.album_outlined),
        title: Text(tr('Musify covers')),
        subtitle: Text(tr('Musify’s pictures are small. “Same release” uses Apple’s sharp copy of your release’s cover, or the album’s for a song off a chart collection.')),
        trailing: DropdownButton<String>(
          value: s.musifyCovers,
          underline: const SizedBox.shrink(),
          items: [
            DropdownMenuItem(value: 'release', child: Text(tr('Same release'))),
            DropdownMenuItem(value: 'any', child: Text(tr('Any release'))),
            DropdownMenuItem(value: 'own', child: Text(tr('Musify’s own'))),
          ],
          onChanged: (v) => s.musifyCovers = v ?? 'release',
        ),
      ),
      SwitchListTile(
        secondary: const Icon(Icons.account_circle_outlined),
        title: Text(tr('Find artist photos online')),
        subtitle: Text(tr('Looks up a photo for artists that have none. Sends the artist’s name.')),
        value: s.lookupArtistPhotos,
        onChanged: (v) => s.lookupArtistPhotos = v,
      ),
      SwitchListTile(
        secondary: const Icon(Icons.groups_outlined),
        title: Text(tr('Check artist names online')),
        subtitle: Text(tr('Finds out whether “A & B” is one artist or two, with Deezer, or Apple when Deezer is down.')),
        value: s.lookupArtistNames,
        onChanged: (v) => s.lookupArtistNames = v,
      ),
      SwitchListTile(
        secondary: const Icon(Icons.category_outlined),
        title: Text(tr('Find genres online')),
        subtitle: Text(tr('Asks Deezer and Apple for the genre of songs that have none. Sends the song’s artist and title.')),
        value: s.lookupGenres,
        onChanged: (v) => s.lookupGenres = v,
      ),
      ListTile(
        leading: const Icon(Icons.category_rounded),
        title: Text(tr('Genres per song')),
        subtitle: Text(tr('The most genres a song is listed under in Genres and genre: searches.')),
        trailing: SizedBox(
          width: 190,
          child: Row(children: [
            Expanded(
              child: Slider(
                min: 1,
                max: storedGenres.toDouble(),
                divisions: storedGenres - 1,
                value: s.genreLimit.toDouble(),
                onChanged: (v) => s.genreLimit = v.round(),
              ),
            ),
            SizedBox(width: 20, child: Text('${s.genreLimit}', textAlign: TextAlign.end)),
          ]),
        ),
      ),
      SwitchListTile(
        secondary: const Icon(Icons.album_outlined),
        title: Text(tr('Album details')),
        subtitle: Text(tr('Release date, label and copyright under an album’s songs. Sends the artist and album to Deezer and Apple.')),
        value: s.albumDetails,
        onChanged: (v) => s.albumDetails = v,
      ),
      SwitchListTile(
        secondary: const Icon(Icons.sell_outlined),
        title: Text(tr('Tags')),
        subtitle: Text(tr('Tags from Bandcamp, SoundCloud and Audius under albums and in About. Tap one to search for it.')),
        value: s.tagChips,
        onChanged: (v) => s.tagChips = v,
      ),
      SwitchListTile(
        secondary: const Icon(Icons.people_outline_rounded),
        title: Text(tr('More similar artists')),
        subtitle: Text(tr('Asks Deezer and JioSaavn for “Fans also like” when nobody else has any.')),
        value: s.moreSimilarArtists,
        onChanged: (v) => s.moreSimilarArtists = v,
      ),
      SwitchListTile(
        secondary: const Icon(Icons.functions_rounded),
        title: Text(tr('Add up followers from all sources')),
        subtitle: Text(tr('Artist pages ask every source that counts followers (Audius, Deezer, JioSaavn, SoundCloud and YouTube Music) and show the total.')),
        value: s.combineFollowers,
        onChanged: (v) => s.combineFollowers = v,
      ),
      SwitchListTile(
        secondary: const Icon(Icons.history_edu_rounded),
        title: Text(tr('Remember artist details')),
        subtitle: Text(tr('Shop and support links, band members, About and follower counts seen on one source’s artist page also show on the others. Kept on this device and in backups.')),
        value: s.rememberArtists,
        onChanged: (v) => s.rememberArtists = v,
      ),

      SettingsHeader(tr('Podcasts'), id: 'podcasts', icon: Icons.podcasts_rounded, about: tr('Where to look for them, chapters and transcripts')),
      SwitchListTile(
        secondary: const Icon(Icons.podcasts_rounded),
        title: Text(tr('Podcasts')),
        subtitle: Text(tr('Search and follow podcasts. Episodes come straight from each show’s own feed.')),
        value: s.podcasts,
        onChanged: (v) => s.podcasts = v,
      ),
      SubSetting([tr('Podcasts')], SwitchListTile(
        secondary: const Icon(Icons.manage_search_rounded),
        title: Text(tr('Search fyyd for podcasts too')),
        subtitle: Text(tr('When Apple finds nothing or can’t be reached. A smaller directory.')),
        value: s.podcastsOtherDirectories,
        onChanged: s.podcasts ? (v) => s.podcastsOtherDirectories = v : null,
      )),
      SubSetting([tr('Podcasts')], SwitchListTile(
        secondary: const Icon(Icons.segment_rounded),
        title: Text(tr('Podcast extras')),
        subtitle: Text(tr('Chapters, transcripts, episode numbers and people, where a podcast has them.')),
        value: s.podcastExtras,
        onChanged: (v) => s.podcastExtras = v,
      )),

      SettingsHeader(tr('History & accounts'), id: 'history', icon: Icons.history_rounded, about: desktop
          ? tr('Listening history, ListenBrainz, Discord, clearing what was played')
          : tr('Listening history, ListenBrainz, clearing what was played')),
      SwitchListTile(
        secondary: const Icon(Icons.timeline_rounded),
        title: Text(tr('Listening history')),
        subtitle: Text(tr('Remembers what you play, on this device, your synced devices and in your backups.')),
        value: s.recordHistory,
        onChanged: (v) => s.recordHistory = v,
      ),
      SwitchListTile(
        secondary: const Icon(Icons.auto_awesome_rounded),
        title: Text(tr('Smart playlists')),
        subtitle: Text(tr('On Repeat and Repeat Rewind in your library. Both need listening history.')),
        value: s.smartPlaylists,
        onChanged: (v) => s.smartPlaylists = v,
      ),
      ListTile(
          leading: const Icon(Icons.auto_delete_outlined),
          title: Text(tr('Clear listening history')),
          enabled: !context.watch<ListeningHistory>().isEmpty,
          onTap: () async {
            final history = context.read<ListeningHistory>();
            final go = await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: Text(tr('Clear listening history?')),
                content: Text(tr('On Repeat, Repeat Rewind and your Yearly Recap start over, on your synced devices too. This can’t be undone.')),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Cancel'))),
                  FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Clear'))),
                ],
              ),
            );
            if (go != true) return;
            history.clear();
            if (context.mounted) toast(context, tr('Listening history cleared'));
          },
        ),
      ListTile(
        leading: const Icon(Icons.history_toggle_off_rounded),
        title: Text(tr('Clear recently played')),
        enabled: context.watch<UserLibrary>().recent.isNotEmpty,
        onTap: () {
          context.read<UserLibrary>().clearRecent();
          toast(context, tr('Recently played cleared'));
        },
      ),
      ListTile(
        leading: const Icon(Icons.history_rounded),
        title: Text(tr('Clear recent searches')),
        enabled: s.recentSearches.isNotEmpty || s.recentItems.isNotEmpty,
        onTap: () {
          s.clearRecentSearches();
          toast(context, tr('Recent searches cleared'));
        },
      ),
      ListTile(
        leading: const Icon(Icons.podcasts_rounded),
        title: Text(tr('ListenBrainz scrobbling')),
        subtitle: s.listenBrainzRejected && s.listenBrainzToken.isNotEmpty ? Text(
          tr('ListenBrainz no longer accepts the token. Enter a new one; what you played meanwhile is kept and sent then.'),
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ) : Text(s.listenBrainzUser.isNotEmpty
            ? tr('Connected as {0}. Sends the artist, title and album of what you play.', [s.listenBrainzUser])
            : tr('Off. Keeps your listens on your ListenBrainz profile.')),
        onTap: () => showDialog<void>(context: context, builder: (_) => _ListenBrainzDialog(s)),
      ),
      if (desktop)
        SwitchListTile(
          secondary: const Icon(Icons.forum_outlined),
          title: Text(tr('Show on Discord')),
          subtitle: Text(tr('Shows the song you’re playing on your Discord profile, while the Discord app is open. Not for radio or podcasts.')),
          value: s.discordPresence,
          onChanged: (v) => s.discordPresence = v,
        ),
      if (desktop)
        SubSetting([tr('Show on Discord')], SwitchListTile(
          secondary: const Icon(Icons.smart_button_rounded),
          title: Text(tr('Buttons on Discord')),
          subtitle: Text(tr('“Listen to this song” and “Get Arion” under your status')),
          value: s.discordButtons,
          onChanged: s.discordPresence ? (v) => s.discordButtons = v : null,
        )),

      SettingsHeader(tr('Sharing & Jam'), id: 'sharing', icon: Icons.share_rounded, about: tr('Your name and picture, links, uploads')),
      ListTile(
        leading: const Icon(Icons.badge_outlined),
        title: Text(tr('Your name')),
        subtitle: Text(s.shareName.isEmpty
            ? tr('Not set. Shared playlists say “Shared playlist”')
            : tr('Shared playlists say “{0} shared a playlist”', [s.shareName])),
        onTap: () => _editShareName(context, s),
      ),
      ListTile(
        leading: _MyPicture(name: s.shareName, picture: s.profilePicture),
        title: Text(tr('Your picture')),
        subtitle: Text(tr('Shown to the others in a Jam. Without one, it’s the first letter of your name.')),
        trailing: s.profilePicture.isEmpty
            ? null
            : IconButton(
                tooltip: tr('Remove your picture'),
                icon: const Icon(Icons.close_rounded),
                onPressed: () => s.profilePicture = '',
              ),
        onTap: () => _pickPicture(context, s),
      ),
      SwitchListTile(
        secondary: const Icon(Icons.qr_code_rounded),
        title: Text(tr('Copy Arion links')),
        subtitle: Text(tr('“{0}” and Discord’s listen button give the link of the song’s Arion code. Arion plays it from the other person’s sources, and a browser shows a page for it. Replaces song.link links.', [isPhone ? tr('Share') : tr('Copy song link')])),
        value: s.shareArionLinks,
        onChanged: (v) => s.shareArionLinks = v,
      ),
      SwitchListTile(
        secondary: const Icon(Icons.share_outlined),
        title: Text(tr('Share song.link links')),
        subtitle: Text(tr('“{0}” and Discord’s listen button give a song.link page for songs and albums from YouTube Music, SoundCloud and Tidal. It opens on any streaming service. Other links stay as they are. Replaces Arion links.', [isPhone ? tr('Share') : tr('Copy link')])),
        value: s.shareSongLinks,
        onChanged: (v) => s.shareSongLinks = v,
      ),
      ListTile(
        leading: const Icon(Icons.dns_outlined),
        title: Text(tr('Link server')),
        subtitle: Text(tr('Where Arion codes and playlist links lead. felikode is arion.feliko.de and copies short links.')),
        trailing: DropdownButton<String>(
          value: s.arionServer,
          underline: const SizedBox.shrink(),
          items: const [
            DropdownMenuItem(value: 'github', child: Text('GitHub')),
            DropdownMenuItem(value: 'felikode', child: Text('felikode')),
          ],
          onChanged: (v) => s.arionServer = v ?? 'github',
        ),
      ),
      SwitchListTile(
        secondary: const Icon(Icons.backup_table_rounded),
        title: Text(tr('Upload your playlists for links')),
        subtitle: Text(tr('“{0}” uploads the playlist to catbox.moe, after asking, and gives that link. Playlists then have an Arion code too.', [isPhone ? tr('Share') : tr('Copy playlist link')])),
        value: s.playlistUploads,
        onChanged: (v) => s.playlistUploads = v,
      ),
      SwitchListTile(
        secondary: const Icon(Icons.cloud_upload_outlined),
        title: Text(tr('Links for your own files')),
        subtitle: Text(tr('“{0}” on a file with no link of its own uploads it to catbox.moe, after asking', [isPhone ? tr('Share') : tr('Copy song link')])),
        value: s.localLinks,
        onChanged: (v) => s.localLinks = v,
      ),
      if (context.select((ArchiveAccount a) => a.signedIn)) SettingsWords([tr('Upload to archive.org')], Builder(builder: (context) {
        final a = context.watch<ArchiveAccount>();
        return SwitchListTile(
          secondary: const Icon(Icons.account_balance_outlined),
          title: Text(tr('Upload to archive.org')),
          subtitle: Text(a.uploadAuth == null
              ? tr('Sign out of archive.org and in again to use this.')
              : tr('Songs and albums of your own become public pages there. With links for your own files on too, you choose each time.')),
          value: s.archiveUploads && a.uploadAuth != null,
          onChanged: a.uploadAuth == null ? null : (v) => s.archiveUploads = v,
        );
      })),
      if (s.ownLinks)
        SubSetting([tr('Links for your own files')], SwitchListTile(
          secondary: const Icon(Icons.travel_explore_rounded),
          title: Text(tr('Search online before uploading')),
          subtitle: Text(tr('Sends the file’s title and artist to your search sources. If the song is found, you get that link and nothing is uploaded.')),
          value: s.localLinkSearch,
          onChanged: (v) => s.localLinkSearch = v,
        )),
      // One lifetime for both kinds of upload, so it is there for either.
      if (s.localLinks || s.playlistUploads)
        SubSetting([tr('Upload your playlists for links'), tr('Links for your own files')], SettingsWords([tr('Link expiry'), for (final h in LocalUpload.choices) _linkLife(h)], ListTile(
          leading: const Icon(Icons.timer_outlined),
          title: Text(tr('Link expiry')),
          subtitle: Text(tr('How long the links from your uploads last.')),
          trailing: DropdownButton<int>(
            value: s.linkHours,
            underline: const SizedBox.shrink(),
            items: [for (final h in LocalUpload.choices) DropdownMenuItem(value: h, child: Text(_linkLife(h)))],
            onChanged: (v) => s.linkHours = v ?? s.linkHours,
          ),
        ))),

      SettingsHeader(tr('Backup'), id: 'backup', icon: Icons.backup_outlined, about: tr('Export, import, automatic backups')),
      ListTile(
        leading: const Icon(Icons.upload_file_rounded),
        title: Text(tr('Export library and settings')),
        subtitle: Text(tr('Liked Songs, playlists and settings in one file, to move to another device')),
        onTap: () => exportBackup(context),
      ),
      ListTile(
        leading: const Icon(Icons.download_rounded),
        title: Text(tr('Import from a backup')),
        subtitle: Text(tr('Adds the backup’s songs and playlists; nothing is removed')),
        onTap: () => importBackup(context),
      ),
      SettingsWords([tr('Automatic backups'), tr('Saves a copy once a day when something changed. The last 7 are kept.')], Builder(builder: (context) {
        final backup = context.watch<AutoBackup>();
        final on = s.autoBackupFolder.isNotEmpty;
        return SwitchListTile(
          secondary: const Icon(Icons.backup_outlined),
          title: Text(tr('Automatic backups')),
          subtitle: Text(!on
              ? tr('Saves a copy once a day when something changed. The last 7 are kept.')
              : backup.failed
                  ? tr('Couldn’t write to {0}', [s.autoBackupFolder])
                  : s.autoBackupFolder),
          value: on,
          onChanged: (v) async {
            if (!v) {
              s.autoBackupFolder = '';
              return;
            }
            final dir = await FilePicker.getDirectoryPath();
            if (dir == null) return;
            s.autoBackupFolder = dir;
            // Write one now, so a folder Arion can't use shows at once.
            if (!await backup.run(force: true)) {
              if (s.autoBackupFolder == dir) s.autoBackupFolder = '';
              if (context.mounted) toast(context, tr('Couldn’t write to {0}', [dir]));
            }
          },
        );
      })),

      SettingsHeader(tr('About'), id: 'about', icon: Icons.info_outline_rounded, about: tr('Updates, version, source code, licences')),
      // An iOS app can't update itself: SideStore does that.
      if (!Platform.isIOS) ...[
        SwitchListTile(
          secondary: const Icon(Icons.update_rounded),
          title: Text(tr('Check for updates on launch')),
          value: s.autoUpdate,
          onChanged: (v) => s.autoUpdate = v,
        ),
        SettingsWords([tr('Check for updates')], Builder(builder: (context) {
          final u = context.watch<UpdateService>();
          return ListTile(
            leading: const Icon(Icons.system_update_rounded),
            title: Text(tr('Check for updates')),
            subtitle: Text(switch (u.state) {
              UpdateState.checking => tr('Checking…'),
              UpdateState.upToDate => tr('Arion {0} is up to date', [u.currentVersion]),
              UpdateState.available => tr('Version {0} is available', [u.latest?.version]),
              UpdateState.failed => tr('Could not check: {0}', [u.error]),
              UpdateState.downloading || UpdateState.installing => tr('Updating…'),
              UpdateState.idle => tr('Downloads new versions from GitHub Releases'),
            }),
            onTap: () async {
              await u.check();
              if (context.mounted && u.state == UpdateState.available) showUpdateDialog(context);
            },
          );
        })),
      ],
      ListTile(
        leading: const Icon(Icons.info_outline_rounded),
        title: Text(tr('Arion')),
        subtitle: Text(tr('Version {0} • Respect the terms of each source and the rights of artists.', [context.select((UpdateService u) => u.currentVersion)])),
      ),
      ListTile(
        leading: const Icon(Icons.code_rounded),
        title: Text(tr('Source code')),
        subtitle: Text(tr('github.com/BakuretsuBaka/Arion')),
        onTap: () => launchUrl(Uri.parse(_repo), mode: LaunchMode.externalApplication),
      ),
      ListTile(
        leading: const Icon(Icons.bug_report_outlined),
        title: Text(tr('Report a problem')),
        onTap: () => launchUrl(Uri.parse('$_repo/issues/new'), mode: LaunchMode.externalApplication),
      ),
      ListTile(
        leading: const Icon(Icons.coffee_rounded),
        title: Text(tr('Support the creator')),
        subtitle: const Text('buymeacoffee.com/bakubaka'),
        onTap: () => launchUrl(Uri.parse(supportPage), mode: LaunchMode.externalApplication),
      ),
      ListTile(
        leading: const Icon(Icons.description_outlined),
        title: Text(tr('Open-source licences')),
        onTap: () => showLicensePage(context: context, applicationName: 'Arion'),
      ),
      if (desktop)
        ListTile(
          leading: const Icon(Icons.keyboard_rounded),
          title: Text(tr('Keyboard shortcuts')),
          onTap: () => _showShortcuts(context),
        ),
    ];

    return Scaffold(
      bottomNavigationBar: const MiniPlayer(),
      appBar: AppBar(title: Text(all.whereType<SettingsHeader>().where((m) => m.id == widget.menu).firstOrNull?.title ?? tr('Settings'))),
      body: _page(all),
    );
  }

  static const _repo = 'https://github.com/BakuretsuBaka/Arion';

  void _showShortcuts(BuildContext context) {
    final mod = Platform.isMacOS ? '⌘' : 'Ctrl';
    final rows = [
      (tr('Space'), tr('Play / pause')),
      ('$mod →', tr('Next song')),
      ('$mod ←', tr('Previous song')),
      ('$mod ↑ / ↓', tr('Volume up / down')),
      ('$mod F', tr('Search')),
      ('$mod V', tr('Open a pasted link')),
      ('$mod Z', tr('Undo')),
      ('$mod R', tr('Reload')),
    ];
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Keyboard shortcuts')),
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
        actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('OK')))],
      ),
    );
  }

  Future<void> _editShareName(BuildContext context, SettingsService s) async {
    final controller = TextEditingController(text: s.shareName);
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('Your name')),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr('Shown on playlists you share, as “Name shared a playlist”, and filled in when you join a Jam. '
              'Any name works: it’s not an account. Leave empty to go without a name.')),
          const SizedBox(height: 12),
          TextField(
            controller: controller,
            autofocus: true,
            maxLength: 40,
            decoration: InputDecoration(hintText: tr('Name'), border: OutlineInputBorder()),
            onSubmitted: (v) => Navigator.pop(context, v),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text), child: Text(tr('Save'))),
        ],
      ),
    );
    if (value != null) s.shareName = value;
  }

  Future<void> _pickPicture(BuildContext context, SettingsService s) async {
    try {
      final bytes = await (await FilePicker.pickFile(type: FileType.image, dialogTitle: tr('Choose a photo')))?.readAsBytes();
      if (bytes == null) return;
      final picture = await compute(readPicture, bytes);
      if (picture == null) throw const FormatException();
      if (!context.mounted) return;
      final square = await cropPicture(context, picture);
      if (square == null) return;
      s.profilePicture = await compute(makeProfilePicture, square) ?? (throw const FormatException());
    } catch (_) {
      if (context.mounted) toast(context, tr('Couldn’t open that picture'));
    }
  }

  Future<void> _editHifiHost(BuildContext context, SettingsService s) async {
    final form = GlobalKey<FormState>();
    var host = s.hifiHost;
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('HiFi API server')),
        content: Form(
          key: form,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(tr('Enter a HiFi API server to try it first, or leave blank to use public mirrors.')),
            const SizedBox(height: 12),
            TextFormField(
              initialValue: host,
              keyboardType: TextInputType.url,
              autofocus: true,
              onChanged: (value) => host = value,
              validator: (value) => (value?.trim().isEmpty ?? true) ||
                      HifiSource.serverUri(value!) != null
                  ? null
                  : tr('Enter an HTTP or HTTPS server URL.'),
              decoration: const InputDecoration(
                hintText: 'https://hifi.example.com',
                border: OutlineInputBorder(),
              ),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) Navigator.pop(context, host);
            },
            child: Text(tr('Save')),
          ),
        ],
      ),
    );
    if (value != null) s.hifiHost = value;
  }

  Future<void> _editSaavnHost(BuildContext context, SettingsService s) async {
    final controller = TextEditingController(text: s.saavnHost);
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('JioSaavn API server')),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(tr('By default, JioSaavn uses {0} and can switch to public mirrors if it is unavailable. '
              'These servers can see what you search and play.', [Uri.parse(SaavnSource.defaultHost).host])),
          const SizedBox(height: 8),
          Text(tr('JioSaavn shows a smaller catalog outside India. Host your own copy of '
              'github.com/ODSkyler/jiosaavn-api (e.g. on Vercel, Mumbai region) and paste its URL here. '
              'Leave empty for the default.')),
          const SizedBox(height: 12),
          TextField(
            controller: controller,
            autofocus: true,
            decoration: const InputDecoration(hintText: SaavnSource.defaultHost, border: OutlineInputBorder()),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(context, controller.text), child: Text(tr('Save'))),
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

  Future<Directory> _hlsDir() => hlsCacheDirectory();

  Future<int> _measure() async {
    var total = await context.read<LyricsService>().cacheSize();
    return total + await folderSize(await _hlsDir());
  }

  Future<void> _clear() async {
    final lyrics = context.read<LyricsService>();
    await lyrics.clearCache();
    final d = await _hlsDir();
    var failed = false;
    try {
      if (await d.exists()) await d.delete(recursive: true);
    } on FileSystemException {
      // A song that is playing right now holds its file.
      failed = true;
    }
    if (!mounted) return;
    setState(() => _size = _measure());
    toast(context, failed ? tr('Some audio is in use and was kept') : tr('Cache cleared'));
  }


  @override
  Widget build(BuildContext context) => FutureBuilder<int>(
        future: _size,
        builder: (context, snap) => ListTile(
          leading: const Icon(Icons.cleaning_services_rounded),
          title: Text(tr('Clear cache')),
          subtitle: Text(tr('Lyrics and temporary audio files{0}. Downloads are kept.', [snap.hasData ? ' • ${formatBytes(snap.data!)}' : ''])),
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
      title: Text(tr('Main search')),
      contentPadding: const EdgeInsets.fromLTRB(0, 16, 0, 0),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
              child: Text(
                tr('Sources the normal search asks. Unticked ones are only searched when you tap their chip above the results — handy for slow or niche sources.'),
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
              ),
            ),
            for (final src in sources)
              CheckboxListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 24),
                secondary: Icon(src.icon),
                title: Text(src.name),
                subtitle: s.sourceEnabled(src.id) ? null : Text(tr('Switched off. Ticking it switches it on.')),
                value: s.sourceEnabled(src.id) && s.inAllSearch(src.id),
                onChanged: (v) {
                  if (v == true) s.setSourceEnabled(src.id, true);
                  s.setInAllSearch(src.id, v ?? true);
                },
              ),
            if (s.podcasts)
              CheckboxListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 24),
                secondary: const Icon(Icons.podcasts_rounded),
                title: Text(tr('Podcasts')),
                value: s.inAllSearch('podcasts'),
                onChanged: (v) => s.setInAllSearch('podcasts', v ?? true),
              ),
          ]),
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Done')))],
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
      closeOwn(context);
      toast(context, tr('Signed in to archive.org'));
    } catch (e) {
      if (mounted) setState(() => _error = e is ArchiveSignInException ? tr(e.message, e.args) : friendlyError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(tr('Sign in to archive.org')),
      content: SizedBox(
        width: 380,
        child: AutofillGroup(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
              tr('Your password goes only to archive.org and isn’t saved; Arion keeps the sign-in archive.org gives back, like a browser does.'),
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _email,
              autofocus: true,
              keyboardType: TextInputType.emailAddress,
              autofillHints: const [AutofillHints.email, AutofillHints.username],
              textInputAction: TextInputAction.next,
              decoration: InputDecoration(labelText: tr('Email'), border: OutlineInputBorder(), isDense: true),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _password,
              obscureText: !_show,
              autofillHints: const [AutofillHints.password],
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: tr('Password'),
                border: const OutlineInputBorder(),
                isDense: true,
                suffixIcon: IconButton(
                  tooltip: _show ? tr('Hide password') : tr('Show password'),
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
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: Text(tr('Cancel'))),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: _busy
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : Text(tr('Sign in')),
        ),
      ],
    );
  }
}

String _linkLife(int hours) => switch (hours) {
      < 0 => tr('Never'),
      1 => tr('1 hour'),
      12 => tr('12 hours'),
      24 => tr('1 day'),
      _ => tr('3 days'),
    };

class _ListenBrainzDialog extends StatefulWidget {
  const _ListenBrainzDialog(this.settings);
  final SettingsService settings;

  @override
  State<_ListenBrainzDialog> createState() => _ListenBrainzDialogState();
}

class _ListenBrainzDialogState extends State<_ListenBrainzDialog> {
  final _token = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _token.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    final token = _token.text.trim();
    // A token is one word of plain characters: anything else can't be sent.
    if (!RegExp(r'^[A-Za-z0-9-]+$').hasMatch(token)) {
      setState(() => _error = tr('That token doesn’t work.'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    String? user, error;
    try {
      user = await ListenBrainz(widget.settings).userOf(token);
      if (user == null) error = tr('That token doesn’t work.');
    } catch (e) {
      error = friendlyError(e);
    }
    if (!mounted) return;
    if (user != null) {
      widget.settings.connectListenBrainz(token, user);
      Navigator.pop(context);
    } else {
      setState(() {
        _busy = false;
        _error = error;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final connected = widget.settings.listenBrainzToken.isNotEmpty;
    return AlertDialog(
      title: Text(tr('ListenBrainz scrobbling')),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (connected)
          Text(tr('Connected as {0}. Sends the artist, title and album of what you play.', [widget.settings.listenBrainzUser]))
        else ...[
          Text(tr('Paste the user token from your ListenBrainz settings.')),
          TextButton(
            onPressed: () => launchUrl(Uri.parse('https://listenbrainz.org/settings/'), mode: LaunchMode.externalApplication),
            child: Text(tr('Get your token')),
          ),
          TextField(
            controller: _token,
            obscureText: true,
            onSubmitted: (_) => _connect(),
            decoration: InputDecoration(labelText: tr('User token'), errorText: _error),
          ),
        ],
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
        FilledButton(
          onPressed: _busy
              ? null
              : connected
              ? () {
                  widget.settings.connectListenBrainz('', '');
                  Navigator.pop(context);
                }
              : _connect,
          child: Text(connected ? tr('Disconnect') : tr('Connect')),
        ),
      ],
    );
  }
}

/// Says what will be rewritten, before the switch goes on.
Future<void> _cleanFiles(BuildContext context, SettingsService settings) async {
  final count = filesToClean(context.read<LibraryService>()).length;
  final go = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(tr('Change your files?')),
      content: Text(tr('Files to rewrite now: {0}. While this is on, new files and downloads are rewritten too. Switching it off doesn’t bring the old tags back.', ['$count'])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(tr('Change files'))),
      ],
    ),
  );
  if (go == true) settings.cleanNamesInFiles = true;
}

/// You as a Jam shows you. Reads the picture once, not for every redraw.
class _MyPicture extends StatefulWidget {
  const _MyPicture({required this.name, required this.picture});
  final String name, picture;

  @override
  State<_MyPicture> createState() => _MyPictureState();
}

class _MyPictureState extends State<_MyPicture> {
  late Uint8List? _read = readProfilePicture(widget.picture);

  @override
  void didUpdateWidget(_MyPicture old) {
    super.didUpdateWidget(old);
    if (old.picture != widget.picture) _read = readProfilePicture(widget.picture);
  }

  @override
  Widget build(BuildContext context) => JamAvatar((name: widget.name, named: widget.name.isNotEmpty, picture: _read), size: 32);
}
