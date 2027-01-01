import 'widgets/file_drop.dart';
import 'widgets/copyable.dart';
import 'widgets/findable.dart';
import 'widgets/reload.dart';
import 'dart:async';
import 'dart:io';

import '../services/desktop_window.dart';
import '../services/window_state.dart';
import '../core/track.dart';
import 'package:app_links/app_links.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../services/recap_season.dart';
import 'recap_art.dart';
import 'recap_page.dart';

import '../services/library.dart';
import '../services/open_files.dart';
import '../services/links.dart';
import '../services/sharing.dart';
import '../services/player.dart';
import '../services/settings.dart';
import '../services/updater.dart';
import '../services/user_library.dart';
import '../sources/site_link.dart';
import 'app_pages.dart';
import 'search_request.dart';
import 'setup_dialog.dart';
import 'settings_page.dart';
import 'tabs/for_you_tab.dart';
import 'tabs/library_tab.dart';
import 'tabs/radio_tab.dart';
import 'tabs/search_tab.dart';
import 'update_dialog.dart';
import 'widgets/mini_player.dart';
import 'widgets/pointer_popup.dart';
import 'widgets/track_actions.dart' show addSongsTo, askName, shareAction, toast;
import 'playlist_actions.dart' show newPlaylistFolder;
import 'playlist_import_page.dart';
import 'jam_page.dart';
import '../services/jam.dart' show jamCodeIn;
import '../l10n/tr.dart';
import 'widgets/tab_shell.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  /// The page shown (an id from SettingsService.pages).
  late String _page = context.read<SettingsService>().startPage;
  bool _startChecked = false;

  /// Keeps the tabs (and e.g. the current search) alive when the window
  /// crosses the phone/desktop layout breakpoint, e.g. entering full screen.
  final _bodyKey = GlobalKey();
  final _visited = <String>{};

  /// Each tab's own pages, where the bars stay put (see [TabShell]).
  final _tabs = <String, GlobalKey<NavigatorState>>{};
  final _tabWatches = <String, NavigatorObserver>{};

  bool get _shell => !desktopMenus;

  NavigatorState? _pagesOf(String id) => _tabs[id]?.currentState;

  /// The tab on screen. The one you opened stays while it has a page open,
  /// also when it is taken out of the bar on that page.
  String _shown(List<String> bar) =>
      bar.contains(_page) || _shell && (_pagesOf(_page)?.canPop() ?? false) ? _page : bar.first;

  NavigatorState? _currentPages() => mounted && _shell ? _pagesOf(_shown(_bar())) : null;

  /// Back goes through the tab's pages first: whether there are any is known
  /// before it is pressed.
  void _pagesChanged() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) setState(() {});
  });

  void _show(String id) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _page = id);
  }

  /// Tapped in the bar: that tab as it was left, or its start when it is the
  /// one on screen.
  void _tapped(String id) {
    if (id == _shown(_bar())) {
      if (_shell) _pagesOf(id)?.popUntil((r) => r.isFirst);
      _searchRequests.restart(id);
    } else {
      _show(id);
    }
  }
  bool _updatePrompted = false;
  late final RecapSeason? _recap = context.read<RecapSeason?>();

  /// Once a year: the recap is ready. Not over the first start's setup.
  void _announceRecap() => scheduleMicrotask(() async {
    final recap = _recap;
    if (!mounted || recap == null || !recap.toAnnounce || context.read<SettingsService>().setupPending) return;
    final year = recap.year!;
    recap.announced();
    final navigator = Navigator.of(context);
    if (await showRecapReady(context, year)) await navigator.push(MaterialPageRoute(builder: (_) => const RecapPage()));
  });

  @override
  void initState() {
    super.initState();
    TabShell.current = _currentPages;
    HardwareKeyboard.instance.addHandler(_onKey);
    _recap?.addListener(_announceRecap);
    WidgetsBinding.instance.addPostFrameCallback((_) => _announceRecap());
    if (context.read<SettingsService>().setupPending) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) showSetup(context);
      });
    }
    if (context.read<UserLibrary>().damaged) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _tellOfDamage();
      });
    }
    _searchRequests = context.read<SearchRequests>();
    _asked = _searchRequests.asked.listen(_onSearchRequest);
    _searchOpened = _searchRequests.opened.listen((_) {
      if (mounted) _openSearch();
    });
    // Links Arion is asked to open, including the one that launched it.
    // Android: music links it's allowed to open (App info → Open by default
    // → Supported links). macOS / Windows: arion: links from the "Open in
    // Arion" button on shared playlist pages.
    if (launchFiles.isNotEmpty) {
      final files = launchFiles;
      launchFiles = const [];
      final links = [for (final f in files) Uri.file(f).toString()];
      // On Windows the other files opened together with it are still coming.
      if (Platform.isWindows) {
        links.forEach(_arriving.add);
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) => _openFiles(links));
      }
    }
    if (Platform.isMacOS || Platform.isLinux) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        listenForOpenedFiles((links) async {
          if (mounted) await _openFiles(links);
        });
      });
    }
    if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS || Platform.isWindows) {
      _links = AppLinks().uriLinkStream.listen((uri) {
        if (!mounted) return;
        // Closed to the tray: what a link opens should be seen.
        if (WindowState.supported) unawaited(DesktopWindow.show());
        () async {
          if (uri.scheme == 'arion' && uri.host == 'open') {
            final code = jamCodeIn(uri.queryParameters['jam'] ?? '');
            if (code != null) return openPage(Navigator.of(context), MaterialPageRoute<void>(builder: (_) => JamPage(code: code)));
          }
          final link = sharedLink(uri) ?? uri.toString();
          // Windows hands several files over one at a time.
          if (Platform.isWindows && audioFilePathFromLink(link) != null) return _arriving.add(link);
          if (await _openFile(link) || !mounted || offlineLink(context, link)) return;
          if (await openPlaylistCode(context, link) || !mounted) return;
          if (await openMusicLink(context, link) || !mounted) return;
          // Any other page: tried as when its link is pasted.
          if (SiteLink.parse(link) != null) {
            await openSiteLink(context, link);
          } else {
            toast(context, tr('Arion can’t open this kind of link'));
          }
        }();
      });
    }
  }

  /// Plays an audio file Arion was opened with: a double-click, "Open with",
  /// or being chosen as the default player. False when [link] isn't one.
  Future<bool> _openFile(String link) async {
    if (audioFilePathFromLink(link) == null && !isContentLink(link)) return false;
    await _openFiles([link]);
    return true;
  }

  /// Plays the audio files Arion was opened with, in order, as one queue. One
  /// that can't be read doesn't stop the others.
  Future<void> _openFiles(List<String> links, {int? asked}) async {
    final library = context.read<LibraryService>();
    final player = context.read<PlayerService>();
    // Asked for now: reading a file can take a while, and something picked
    // meanwhile stays.
    asked ??= ++player.playRequests;
    final tracks = <Track>[];
    var failed = false;
    String? copied;
    for (final link in links) {
      var path = audioFilePathFromLink(link);
      if (path == null && isContentLink(link)) {
        path = await copyContentFile(link);
        copied = path ?? copied;
      }
      if (path == null) {
        failed = failed || isContentLink(link);
        continue;
      }
      final track = await library.resolveOpenedFile(path);
      if (track == null) {
        failed = true;
      } else {
        tracks.add(track);
      }
    }
    if (!mounted) return;
    if (copied != null) {
      final now = {for (final t in tracks) t.id};
      unawaited(tidyOpenedFiles(copied, keep: (path) {
        final id = 'local:$path';
        return now.contains(id) || library.user.keepsFile(id) || player.queue.any((t) => t.id == id || t.openedFile == path);
      }));
    }
    if (player.playRequests != asked) return;
    if (failed && tracks.isEmpty) toast(context, tr('Arion can’t open this file'));
    if (tracks.length == 1) {
      await player.playOne(tracks.single);
    } else if (tracks.length > 1) {
      // In their own order, also with shuffle on.
      await player.playQueue(tracks, start: 0, shuffled: false);
    }
  }

  StreamSubscription<Uri>? _links;
  late final _arriving = LinkBatch(() {
    // Asked for now, not when the batch is complete.
    final asked = ++context.read<PlayerService>().playRequests;
    return (links) {
      if (mounted) unawaited(_openFiles(links, asked: asked));
    };
  });
  late final SearchRequests _searchRequests;
  late final StreamSubscription<String> _asked;
  late final StreamSubscription<void> _searchOpened;

  @override
  void dispose() {
    if (TabShell.current == _currentPages) TabShell.current = null;
    _recap?.removeListener(_announceRecap);
    _links?.cancel();
    _arriving.cancel();
    HardwareKeyboard.instance.removeHandler(_onKey);
    _asked.cancel();
    _searchOpened.cancel();
    super.dispose();
  }

  /// Desktop shortcuts: space play/pause, ⌘/Ctrl+←/→ previous/next,
  /// ⌘/Ctrl+↑/↓ volume, ⌘/Ctrl+Z undo a removal from a playlist, ⌘/Ctrl+F search (the
  /// page's own box when it has one),
  /// ⌘/Ctrl+R reload, ⌘/Ctrl+C copy the page's or song's link, ⌘/Ctrl+V open a
  /// copied link. Ignored while typing in a
  /// text field.
  bool _onKey(KeyEvent e) {
    if (e is! KeyDownEvent) return false;
    // Reload works from a text field too; it types nothing.
    final keys = HardwareKeyboard.instance;
    if ((keys.isMetaPressed || keys.isControlPressed) && e.logicalKey == LogicalKeyboardKey.keyR) {
      return reloadPage();
    }
    final focus = FocusManager.instance.primaryFocus?.context;
    if (focus != null &&
        (focus.widget is EditableText ||
            focus.findAncestorWidgetOfExactType<EditableText>() != null)) {
      return false;
    }
    final player = context.read<PlayerService>();
    final kb = HardwareKeyboard.instance;
    final mod = kb.isMetaPressed || kb.isControlPressed;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.space && !mod) {
      player.toggle();
    } else if (mod && k == LogicalKeyboardKey.arrowRight) {
      player.next();
    } else if (mod && k == LogicalKeyboardKey.arrowLeft) {
      player.previous();
    } else if (mod && k == LogicalKeyboardKey.arrowUp) {
      player.setVolume(player.volume + 10);
    } else if (mod && k == LogicalKeyboardKey.arrowDown) {
      player.setVolume(player.volume - 10);
    } else if (mod && k == LogicalKeyboardKey.keyV && !kb.isShiftPressed && !kb.isAltPressed) {
      unawaited(_openPasted());
    } else if (mod && k == LogicalKeyboardKey.keyC && !kb.isShiftPressed && !kb.isAltPressed) {
      return _copyLink();
    } else if (mod && k == LogicalKeyboardKey.keyZ) {
      return context.read<UserLibrary>().undoRemoval();
    } else if (mod && k == LogicalKeyboardKey.keyF) {
      // A page with its own search box gets the cursor there.
      if (findOnPage()) return true;
      _openSearch();
    } else {
      return false;
    }
    return true;
  }

  void _openSearch() {
    _openPage('search');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchRequests.focusSearchBox();
    });
  }

  /// The link of the page on screen, else of the song that is on.
  bool _copyLink() {
    if (copyPageLink()) return true;
    final song = context.read<PlayerService>().current;
    final copy = song == null ? null : shareAction(context, song);
    copy?.call();
    return copy != null;
  }

  Future<void> _openPasted() async {
    final link = pastedLink((await Clipboard.getData(Clipboard.kTextPlain))?.text);
    if (link == null || !mounted || offlineLink(context, link)) return;
    if (await openPlaylistCode(context, link) || !mounted) return;
    if (await openMusicLink(context, link) || !mounted) return;
    // Any other link: tried on the sites yt-dlp knows.
    await openSiteLink(context, link);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final u = context.watch<UpdateService>();
    if (!_updatePrompted && u.state == UpdateState.available) {
      _updatePrompted = true;
      // Offered once per version: after "Later" it waits in the settings.
      final settings = context.read<SettingsService>(), version = u.latest?.version ?? '';
      if (version == settings.updateOffered) return;
      settings.updateOffered = version;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) showUpdateDialog(context);
      });
    }
  }

  void _tellOfDamage() {
    final kept = context.read<UserLibrary>().damagedCopy;
    final computer = Platform.isMacOS || Platform.isWindows || Platform.isLinux;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Part of your library couldn’t be read')),
        content: Text([
          tr('Songs or playlists may be missing. If you have a backup, import it to bring them back.'),
          if (kept != null && computer) tr('The old file was kept as {0}', [kept]),
        ].join('\n\n')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Close'))),
          FilledButton(
            onPressed: () {
              Navigator.pop(ctx);
              importBackup(context);
            },
            child: Text(tr('Import from a backup')),
          ),
        ],
      ),
    );
  }

  void _goOnline() => _openPage('search');

  /// Search for something asked for elsewhere (e.g. a radio station's song):
  /// closes what's on top and shows Search with the query.
  void _onSearchRequest(String q) {
    if (!mounted) return;
    if (_bar().contains('search')) {
      _openPage('search');
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _searchRequests.showInSearchTab(q);
      });
    } else {
      _openPage('search', query: q);
    }
  }

  List<String> _bar() => context.read<SettingsService>().barPages(
    wide: MediaQuery.sizeOf(context).width >= MiniPlayer.wideBreakpoint,
  );

  /// Shows a page: in place when it's in the bar, else on its own screen
  /// (pages left out of the bar live in the ⋯ menu).
  void _openPage(String id, {String? query}) {
    if (_bar().contains(id)) {
      Navigator.of(context).popUntil((r) => r.isFirst);
      if (_shell) _pagesOf(id)?.popUntil((r) => r.isFirst);
      _show(id);
      return;
    }
    final label = tr(pageInfo[id]!.$3);
    if (query != null) (_currentPages() ?? Navigator.of(context)).popUntil((r) => r.isFirst);
    openPage(
      Navigator.of(context),
      MaterialPageRoute<void>(
        builder: (routeContext) => Scaffold(
          appBar: AppBar(
            title: Text(
              label,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
          body: query != null && id == 'search'
              ? SearchTab(initialQuery: query)
              : _pageBody(id, screenContext: routeContext),
          bottomNavigationBar: const MiniPlayer(),
        ),
      ),
    );
  }

  Widget _pageBody(String id, {BuildContext? screenContext}) {
    final offline = (screenContext ?? context).select<SettingsService, bool>(
      (s) => s.offlineMode,
    );
    if (offline && id == 'radio') {
      return Center(child: Text(tr('Available when Offline mode is off')));
    }
    return switch (id) {
      'search' => const SearchTab(),
      'radio' => const RadioTab(),
      'library' => LibraryTab(onGoSearch: _goOnline),
      _ => ForYouTab(offline: offline, onGoOnline: _goOnline),
    };
  }

  @override
  Widget build(BuildContext context) {
    final screen = _shell ? _withBack(context, _screen(context)) : _screen(context);
    if (!(Platform.isMacOS || Platform.isWindows || Platform.isLinux)) return screen;
    // Music files and folders can be dragged onto the window to play them, or
    // onto a playlist or Liked Songs to add them there.
    return DropTarget(
      onDragEntered: (drag) => FileDrop.at(context, drag.globalPosition, highlight: true),
      onDragUpdated: (drag) => FileDrop.at(context, drag.globalPosition, highlight: true),
      onDragExited: (_) => FileDrop.leave(),
      onDragDone: (drop) {
        final paths = [for (final f in drop.files) f.path];
        final spot = FileDrop.at(context, drop.globalPosition);
        FileDrop.leave();
        spot == null ? _openDropped(paths) : addDroppedFiles(context, spot, paths);
      },
      child: screen,
    );
  }

  /// Back closes the tab's pages, then goes to the first tab, then leaves.
  Widget _withBack(BuildContext context, Widget screen) {
    final bar = _bar();
    final page = _shown(bar);
    return PopScope(
      canPop: page == bar.first && !(_pagesOf(page)?.canPop() ?? false),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        final pages = _currentPages();
        pages != null && pages.canPop() ? pages.maybePop() : _show(_bar().first);
      },
      child: screen,
    );
  }

  Future<void> _openDropped(List<String> paths) async {
    // Asked for now: going through a folder can take a while.
    final player = context.read<PlayerService>();
    final asked = ++player.playRequests;
    final files = await droppedAudioFiles(paths);
    if (!mounted || player.playRequests != asked) return;
    if (files.isEmpty) {
      // A playlist is read as one chosen on the import page.
      final list = paths.where((path) => PlaylistImportPage.reads(path) && File(path).existsSync()).toList();
      if (list.length > 1) return toast(context, tr('Drop one playlist file at a time'));
      if (list.length == 1) {
        openPage(Navigator.of(context), MaterialPageRoute<void>(builder: (_) => PlaylistImportPage(file: File(list.single))));
        return;
      }
      toast(context, tr('Arion can’t open this file'));
      return;
    }
    await _openFiles([for (final f in files) Uri.file(f).toString()], asked: asked);
  }

  /// A tab and the pages opened from it.
  Widget _tab(String id) => TabShell(
    // Back is answered in [build], for the tab on screen only.
    child: NotificationListener<NavigationNotification>(
      onNotification: (_) => true,
      child: Navigator(
        key: _tabs[id] ??= GlobalKey(),
        observers: [_tabWatches[id] ??= _PageWatch(_pagesChanged)],
        onGenerateRoute: (settings) => MaterialPageRoute<void>(
          settings: settings,
          builder: (context) => Scaffold(appBar: _appBar(context, id), body: _pageBody(id, screenContext: context)),
        ),
      ),
    ),
  );

  PreferredSizeWidget _appBar(BuildContext context, String page) {
    final lib = context.read<LibraryService>();
    final settings = context.read<SettingsService>();
    final wide = MediaQuery.sizeOf(context).width >= MiniPlayer.wideBreakpoint;
    final bar = context.select<SettingsService, List<String>>((s) => s.barPages(wide: wide));
    final pageOrder = context.select<SettingsService, List<String>>((s) => s.pageOrder);
    final offline = context.select<SettingsService, bool>((s) => s.offlineMode);
    final inMenu = context.select<SettingsService, bool>((s) => s.pagesInMenu);
    final menuPages = [
      for (final p in pageOrder)
        if (inMenu && !bar.contains(p)) p,
    ];

    return AppBar(
      centerTitle: false,
      title: Text(
        tr(pageInfo[page]!.$3),
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
      actions: [
        if (page == 'library')
          PopupMenuButton<String>(
            useRootNavigator: true,
            tooltip: tr('Create'),
            icon: const Icon(Icons.add_rounded),
            itemBuilder: (_) => [
              PopupMenuItem(value: 'playlist', child: ListTile(leading: const Icon(Icons.queue_music_rounded), title: Text(tr('Playlist')))),
              PopupMenuItem(value: 'folder', child: ListTile(leading: const Icon(Icons.folder_outlined), title: Text(tr('Folder')))),
            ],
            onSelected: (choice) async {
              if (choice == 'folder') {
                await newPlaylistFolder(context);
                return;
              }
              final user = context.read<UserLibrary>();
              final name = await askName(context);
              if (name != null && name.trim().isNotEmpty) {
                user.createPlaylist(name);
              }
            },
          ),
        PopupMenuButton<String>(
          useRootNavigator: true,
          onSelected: (v) {
            if (v == 'rescan') {
              lib.scan([...settings.libraryFolders, settings.downloadFolder]);
            }
            if (v == 'offline') settings.offlineMode = !settings.offlineMode;
            if (v == 'settings') {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const SettingsPage()),
              );
            }
            if (v.startsWith('page:')) _openPage(v.substring(5));
          },
          itemBuilder: (context) {
            final accent = Theme.of(context).colorScheme.primary;
            PopupMenuItem<String> item(String value, IconData icon, String label, {Color? color}) => PopupMenuItem(
              value: value,
              child: Row(
                children: [
                  Icon(icon, size: 20, color: color),
                  const SizedBox(width: 12),
                  Text(label, style: color == null ? null : TextStyle(color: color)),
                ],
              ),
            );
            return [
              // Pages that aren't in the bar (Settings → Appearance).
              for (final id in menuPages) item('page:$id', pageInfo[id]!.$1, tr(pageInfo[id]!.$3)),
              if (menuPages.isNotEmpty) const PopupMenuDivider(),
              // A cut cloud in the accent colour while offline.
              item(
                'offline',
                offline ? Icons.cloud_off_rounded : Icons.cloud_queue_rounded,
                tr('Offline mode'),
                color: offline ? accent : null,
              ),
              item('rescan', Icons.refresh_rounded, tr('Rescan library')),
              item('settings', Icons.settings_rounded, tr('Settings')),
            ];
          },
        ),
      ],
    );
  }

  Widget _screen(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= MiniPlayer.wideBreakpoint;
    final bar = context.select<SettingsService, List<String>>(
      (s) => s.barPages(wide: wide),
    );
    final inMenu = context.select<SettingsService, bool>((s) => s.pagesInMenu);
    // The page you opened stays if it was taken out of the bar; it's then
    // reached from the menu. A start page that's only in the menu opens on
    // top of the first page.
    final page = _shown(bar);
    if (!_startChecked) {
      _startChecked = true;
      // A hidden page can't be the start page.
      if (page != _page && inMenu) {
        final start = _page;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _openPage(start);
        });
      }
    }

    // One that left the bar starts over when it comes back.
    _visited
      ..removeWhere((id) => _shell && id != page && !bar.contains(id))
      ..add(page);
    final body = Stack(
      key: _bodyKey,
      fit: StackFit.expand,
      children: [
        for (final id in {...bar, page})
          if (_visited.contains(id))
            _TabPanel(
              key: ValueKey(id),
              active: id == page,
              child: TickerMode(enabled: id == page, child: _shell ? _tab(id) : _pageBody(id)),
            ),
      ],
    );
    if (wide) {
      // Spotify desktop: the player bar spans the whole window under the sidebar and content.
      return Scaffold(
        bottomNavigationBar: const MiniPlayer(),
        body: Row(
          children: [
            NavigationRail(
              selectedIndex: bar.contains(page) ? bar.indexOf(page) : null,
              onDestinationSelected: (i) => _tapped(bar[i]),
              labelType: NavigationRailLabelType.all,
              leading: const SizedBox(height: 8),
              destinations: [
                for (final id in bar)
                  NavigationRailDestination(
                    icon: Icon(pageInfo[id]!.$1),
                    selectedIcon: Icon(pageInfo[id]!.$2),
                    label: Text(tr(pageInfo[id]!.$3)),
                  ),
              ],
            ),
            const VerticalDivider(width: 1),
            Expanded(
              child: _shell ? body : Scaffold(appBar: _appBar(context, page), body: body),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      appBar: _shell ? null : _appBar(context, page),
      body: body,
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          MiniPlayer(aboveNavBar: bar.length > 1),
          // NavigationBar needs two or more destinations.
          if (bar.length > 1)
            NavigationBar(
              // It always marks one.
              selectedIndex: bar.contains(page) ? bar.indexOf(page) : 0,
              onDestinationSelected: (i) => _tapped(bar[i]),
              destinations: [
                for (final id in bar)
                  NavigationDestination(
                    icon: Icon(pageInfo[id]!.$1),
                    selectedIcon: Icon(pageInfo[id]!.$2),
                    label: tr(pageInfo[id]!.$3),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

/// Tells when a tab's pages change.
class _PageWatch extends NavigatorObserver {
  _PageWatch(this.changed);
  final VoidCallback changed;

  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) => changed();

  // One further down can go too.
  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => changed();
}

/// Retains tab state while keeping inactive tabs out of layout and painting.
class _TabPanel extends SingleChildRenderObjectWidget {
  const _TabPanel({super.key, required this.active, required super.child});
  final bool active;

  @override
  _RenderTabPanel createRenderObject(BuildContext context) =>
      _RenderTabPanel(active);

  @override
  void updateRenderObject(BuildContext context, _RenderTabPanel renderObject) {
    renderObject.active = active;
  }
}

class _RenderTabPanel extends RenderProxyBox {
  _RenderTabPanel(this._active);
  bool _active;

  set active(bool value) {
    if (_active == value) return;
    _active = value;
    markNeedsLayout();
    markNeedsSemanticsUpdate();
  }

  @override
  void performLayout() {
    size = constraints.biggest;
    if (_active) child?.layout(BoxConstraints.tight(size));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_active) super.paint(context, offset);
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      _active && super.hitTest(result, position: position);

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (_active) super.visitChildrenForSemantics(visitor);
  }
}

/// Adds the music in [paths], dragged in from the computer, to the playlist or
/// Liked Songs they were dropped on.
Future<void> addDroppedFiles(BuildContext context, FileDropSpot spot, List<String> paths) async {
  final library = context.read<LibraryService>();
  final user = context.read<UserLibrary>();
  final tracks = <Track>[
    for (final file in await droppedAudioFiles(paths)) ?await library.resolveOpenedFile(file),
  ];
  if (!context.mounted) return;
  if (tracks.isEmpty) {
    toast(context, tr('Arion can’t open this file'));
    return;
  }
  final playlist = spot.playlist;
  if (playlist == null) {
    user.likeAll(tracks);
    toast(context, tr('Added to Liked Songs'));
  } else if (user.playlists.contains(playlist)) {
    final said = await addSongsTo(user, playlist, tracks);
    if (context.mounted) toast(context, said);
  }
}
