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
import 'widgets/track_actions.dart' show addSongsTo, askName, shareAction, toast;
import 'playlist_actions.dart' show newPlaylistFolder;
import '../l10n/tr.dart';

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
    HardwareKeyboard.instance.addHandler(_onKey);
    _recap?.addListener(_announceRecap);
    WidgetsBinding.instance.addPostFrameCallback((_) => _announceRecap());
    if (context.read<SettingsService>().setupPending) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) showSetup(context);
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
          final link = sharedLink(uri) ?? uri.toString();
          // Windows hands several files over one at a time.
          if (Platform.isWindows && audioFilePathFromLink(link) != null) return _arriving.add(link);
          if (await _openFile(link) || !mounted || offlineLink(context, link)) return;
          if (await openPlaylistCode(context, link) || !mounted) return;
          if (!await openMusicLink(context, link) && mounted) {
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
    for (final link in links) {
      var path = audioFilePathFromLink(link);
      if (path == null && isContentLink(link)) path = await copyContentFile(link);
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
    if (!mounted || player.playRequests != asked) return;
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
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) showUpdateDialog(context);
      });
    }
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
      setState(() => _page = id);
      return;
    }
    final label = tr(pageInfo[id]!.$3);
    if (query != null) Navigator.of(context).popUntil((r) => r.isFirst);
    Navigator.of(context).push(
      MaterialPageRoute(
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
    final screen = _screen(context);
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

  Future<void> _openDropped(List<String> paths) async {
    // Asked for now: going through a folder can take a while.
    final player = context.read<PlayerService>();
    final asked = ++player.playRequests;
    final files = await droppedAudioFiles(paths);
    if (!mounted || player.playRequests != asked) return;
    if (files.isEmpty) {
      toast(context, tr('Arion can’t open this file'));
      return;
    }
    await _openFiles([for (final f in files) Uri.file(f).toString()], asked: asked);
  }

  Widget _screen(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= MiniPlayer.wideBreakpoint;
    final lib = context.read<LibraryService>();
    final settings = context.read<SettingsService>();
    final bar = context.select<SettingsService, List<String>>(
      (s) => s.barPages(wide: wide),
    );
    final pageOrder = context.select<SettingsService, List<String>>(
      (s) => s.pageOrder,
    );
    final offline = context.select<SettingsService, bool>((s) => s.offlineMode);
    final inMenu = context.select<SettingsService, bool>((s) => s.pagesInMenu);
    // The page you opened stays if it was taken out of the bar; it's then
    // reached from the menu. A start page that's only in the menu opens on
    // top of the first page.
    final page = bar.contains(_page) ? _page : bar.first;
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
    final menuPages = [
      for (final p in pageOrder)
        if (inMenu && !bar.contains(p)) p,
    ];

    _visited.add(page);
    final body = Stack(
      key: _bodyKey,
      fit: StackFit.expand,
      children: [
        for (final id in bar)
          if (_visited.contains(id))
            _TabPanel(
              key: ValueKey(id),
              active: id == page,
              child: TickerMode(enabled: id == page, child: _pageBody(id)),
            ),
      ],
    );

    final appBar = AppBar(
      centerTitle: false,
      title: Text(
        tr(pageInfo[page]!.$3),
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
      actions: [
        if (page == 'library')
          PopupMenuButton<String>(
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

    if (wide) {
      // Spotify desktop: the player bar spans the whole window under the sidebar and content.
      return Scaffold(
        bottomNavigationBar: const MiniPlayer(),
        body: Row(
          children: [
            NavigationRail(
              selectedIndex: bar.indexOf(page),
              onDestinationSelected: (i) => setState(() => _page = bar[i]),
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
              child: Scaffold(appBar: appBar, body: body),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      appBar: appBar,
      body: body,
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const MiniPlayer(aboveNavBar: true),
          // NavigationBar needs two or more destinations.
          if (bar.length > 1)
            NavigationBar(
              selectedIndex: bar.indexOf(page),
              onDestinationSelected: (i) => setState(() => _page = bar[i]),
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
