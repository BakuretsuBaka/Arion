import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/library.dart';
import '../services/player.dart';
import '../services/settings.dart';
import '../services/updater.dart';
import 'settings_page.dart';
import 'tabs/for_you_tab.dart';
import 'tabs/library_tab.dart';
import 'tabs/search_tab.dart';
import 'update_dialog.dart';
import 'widgets/mini_player.dart';
import 'widgets/track_tile.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _tab = 0;

  /// Keeps the tabs (and e.g. the current search) alive when the window
  /// crosses the phone/desktop layout breakpoint, e.g. entering full screen.
  final _bodyKey = GlobalKey();
  bool _updatePrompted = false;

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

  static const _destinations = [
    (Icons.home_outlined, Icons.home_rounded, 'Home'),
    (Icons.search_rounded, Icons.manage_search_rounded, 'Search'),
    (Icons.library_music_outlined, Icons.library_music_rounded, 'Library'),
  ];

  void _goOnline() => setState(() => _tab = 1);

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 840;
    final lib = context.read<LibraryService>();
    final settings = context.read<SettingsService>();

    final body = IndexedStack(key: _bodyKey, index: _tab, children: [
      ForYouTab(onGoOnline: _goOnline),
      const SearchTab(),
      LibraryTab(onGoSearch: _goOnline),
    ]);

    final appBar = AppBar(
      centerTitle: true,
      leading: IconButton(
        tooltip: 'Search library',
        icon: const Icon(Icons.search_rounded),
        onPressed: () => showSearch(context: context, delegate: _LibrarySearch()),
      ),
      title: Text(_destinations[_tab].$3, style: const TextStyle(fontWeight: FontWeight.w700)),
      actions: [
        PopupMenuButton<String>(
          onSelected: (v) {
            if (v == 'rescan') lib.scan(settings.libraryFolders);
            if (v == 'settings') Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsPage()));
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'rescan', child: Text('Rescan library')),
            PopupMenuItem(value: 'settings', child: Text('Settings')),
          ],
        ),
      ],
    );

    if (wide) {
      return Scaffold(
        body: Row(children: [
          NavigationRail(
            selectedIndex: _tab,
            onDestinationSelected: (i) => setState(() => _tab = i),
            labelType: NavigationRailLabelType.all,
            leading: Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text('Arion',
                  style: TextStyle(
                      fontWeight: FontWeight.w800, fontSize: 20, color: Theme.of(context).colorScheme.primary)),
            ),
            destinations: [
              for (final d in _destinations)
                NavigationRailDestination(icon: Icon(d.$1), selectedIcon: Icon(d.$2), label: Text(d.$3)),
            ],
          ),
          const VerticalDivider(width: 1),
          Expanded(child: Scaffold(appBar: appBar, body: body, bottomNavigationBar: const MiniPlayer())),
        ]),
      );
    }

    return Scaffold(
      appBar: appBar,
      body: body,
      bottomNavigationBar: Column(mainAxisSize: MainAxisSize.min, children: [
        const MiniPlayer(),
        NavigationBar(
          selectedIndex: _tab,
          onDestinationSelected: (i) => setState(() => _tab = i),
          destinations: [
            for (final d in _destinations) NavigationDestination(icon: Icon(d.$1), selectedIcon: Icon(d.$2), label: d.$3),
          ],
        ),
      ]),
    );
  }
}

class _LibrarySearch extends SearchDelegate<void> {
  @override
  String get searchFieldLabel => 'Search your library';

  @override
  List<Widget> buildActions(BuildContext context) => [IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => query = '')];

  @override
  Widget buildLeading(BuildContext context) =>
      IconButton(icon: const Icon(Icons.arrow_back_rounded), onPressed: () => close(context, null));

  @override
  Widget buildResults(BuildContext context) => buildSuggestions(context);

  @override
  Widget buildSuggestions(BuildContext context) {
    final results = context.read<LibraryService>().search(query);
    final player = context.read<PlayerService>();
    return ListView.builder(
      itemCount: results.length,
      itemBuilder: (context, i) => TrackTile(track: results[i], onTap: () => player.playQueue(results, start: i)),
    );
  }
}
