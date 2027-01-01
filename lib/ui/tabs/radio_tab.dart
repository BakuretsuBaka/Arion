import '../search_request.dart';
import '../widgets/load_failed.dart';
import '../widgets/findable.dart';
import '../widgets/reload.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/track.dart';
import '../../services/player.dart';
import '../../services/settings.dart';
import '../../services/user_library.dart';
import '../../sources/radio_browser.dart';
import '../widgets/artwork.dart';
import '../widgets/mini_player.dart';
import '../widgets/track_actions.dart';
import '../../l10n/tr.dart';

/// Plays [stations] starting at [i]. Next / previous go through the list
/// the station was picked from, in its order.
void playStations(BuildContext context, List<Track> stations, int i, String from) =>
    context.read<PlayerService>().playQueue(stations, start: i, from: from, shuffled: false);

/// Live radio: your saved stations, recently played, genres, popular in
/// your country, and a station search.
class RadioTab extends StatefulWidget {
  const RadioTab({super.key});

  /// The Radio page on its own (opened from the ⋯ menu when it isn't in the
  /// navigation bar).
  static Route<void> route() => MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(title: Text(tr('Radio'), style: TextStyle(fontWeight: FontWeight.w700))),
          body: const RadioTab(),
          bottomNavigationBar: const MiniPlayer(),
        ),
      );

  @override
  State<RadioTab> createState() => _RadioTabState();
}

class _RadioTabState extends State<RadioTab> with AutomaticKeepAliveClientMixin {
  final _controller = TextEditingController();
  final _searchFocus = FocusNode();
  Timer? _debounce;
  String _query = '';
  Future<List<Track>>? _results;

  String? _country;
  bool _requestedCountries = false;
  Future<List<Track>>? _popular;
  static List<RadioCountry>? _countries;
  static Future<List<RadioCountry>>? _countriesLoad;

  /// The country list (for names and the picker), loaded once.
  Future<List<RadioCountry>> _loadCountries() {
    final f = _countriesLoad ??= context.read<RadioBrowser>().countries();
    f.then((c) {
      if (mounted && _countries == null) setState(() => _countries = c);
    }, onError: (_) => _countriesLoad = null);
    return f;
  }

  void _reload() {
    if (context.read<SettingsService>().offlineMode) return;
    final radio = context.read<RadioBrowser>();
    // The country names, if they never arrived.
    _loadCountries().ignore();
    setState(() {
      if (_country case final country?) _popular = radio.popular(country);
      if (_query.isNotEmpty) _results = radio.search(_query);
    });
  }

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _restarted = context.read<SearchRequests?>()?.restarted.where((page) => page == 'radio').listen((_) {
      _controller.clear();
      _search('');
      _searchFocus.unfocus();
    });
  }

  StreamSubscription<void>? _restarted;

  @override
  void dispose() {
    _restarted?.cancel();
    _debounce?.cancel();
    _searchFocus.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), () => _search(v));
  }

  void _search(String v) {
    _debounce?.cancel();
    final q = v.trim();
    if (q == _query) return;
    setState(() {
      _query = q;
      _results = q.isEmpty ? null : context.read<RadioBrowser>().search(q);
    });
  }

  String _countryName(String code) =>
      _countries?.where((c) => c.code == code).firstOrNull?.name ?? code;

  Future<void> _pickCountry() async {
    final settings = context.read<SettingsService>();
    final picked = await showDialog<String>(context: context, builder: (_) => _CountryDialog(load: _loadCountries));
    if (picked != null) settings.radioCountry = picked;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final selectedCountry = context.select((SettingsService s) => s.radioCountry);
    // Coming back to the tab tries again for names that never arrived.
    if (!TickerMode.valuesOf(context).enabled && _countries == null) _requestedCountries = false;
    if (TickerMode.valuesOf(context).enabled) {
      if (!_requestedCountries) {
        _requestedCountries = true;
        _loadCountries().ignore();
      }
      if (selectedCountry != _country) {
        _country = selectedCountry;
        _popular = context.read<RadioBrowser>().popular(selectedCountry);
      }
    }
    final scheme = Theme.of(context).colorScheme;
    final user = context.watch<UserLibrary>();
    final country = _country ?? 'US';

    return Reloadable(onReload: _reload, child: Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
        child: Findable(
        onFind: () {
          _searchFocus.requestFocus();
          _controller.selection = TextSelection(baseOffset: 0, extentOffset: _controller.text.length);
        },
        child: SearchBar(
          controller: _controller,
          focusNode: _searchFocus,
          hintText: tr('Search radio stations'),
          leading: const Padding(padding: EdgeInsets.only(left: 8), child: Icon(Icons.search_rounded)),
          trailing: [
            if (_controller.text.isNotEmpty)
              IconButton(
                icon: const Icon(Icons.close_rounded),
                onPressed: () {
                  setState(_controller.clear);
                  _search('');
                },
              ),
          ],
          onChanged: (v) {
            setState(() {}); // show / hide the clear button
            _onChanged(v);
          },
          onSubmitted: _search,
          elevation: const WidgetStatePropertyAll(0),
          backgroundColor: WidgetStatePropertyAll(scheme.surfaceContainerHigh),
        )),
      ),
      Expanded(
        child: _query.isNotEmpty
            ? _StationList(onRetry: _reload, future: _results!, from: tr('Search'), emptyText: tr('No stations found for “{0}”.', [_query]))
            : ListView(padding: const EdgeInsets.only(bottom: 24), children: [
                if (user.stations.isNotEmpty) ...[
                  _heading(tr('Your stations')),
                  _StationRow(stations: user.stations, from: tr('Your stations')),
                ],
                if (user.recentStations.isNotEmpty) ...[
                  _heading(tr('Recently played')),
                  _StationRow(stations: user.recentStations, from: tr('Recently played')),
                ],
                _heading(tr('Genres')),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final (label, tag) in RadioBrowser.genres)
                      ActionChip(
                        label: Text(label),
                        onPressed: () => Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => StationListPage(
                              title: label,
                              load: () => context.read<RadioBrowser>().genre(tag, countryCode: country),
                            ),
                          ),
                        ),
                      ),
                  ]),
                ),
                _heading(tr('Popular in {0}', [_countryName(country)]),
                    trailing: TextButton.icon(
                      onPressed: _pickCountry,
                      icon: const Icon(Icons.public_rounded, size: 18),
                      label: Text(tr('Change country')),
                    )),
                _StationList(
                  onRetry: _reload,
                  future: _popular!,
                  from: tr('Popular in {0}', [_countryName(country)]),
                  emptyText: tr('No stations found for this country.'),
                  shrinkWrap: true,
                ),
              ]),
      ),
    ]));
  }

  Widget _heading(String s, {Widget? trailing}) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 8, 8),
        child: Row(children: [
          Expanded(child: Text(s, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
          ?trailing,
        ]),
      );
}

/// A list of stations from Radio Browser, with loading and error states.
class _StationList extends StatelessWidget {
  const _StationList({required this.onRetry, required this.future, required this.from, required this.emptyText, this.shrinkWrap = false});
  final Future<List<Track>> future;
  final String from;
  final String emptyText;
  final bool shrinkWrap;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return FutureBuilder<List<Track>>(
      future: future,
      builder: (context, snap) {
        Widget message(String text) => Padding(
              padding: const EdgeInsets.all(32),
              child: Center(child: Text(text, textAlign: TextAlign.center, style: TextStyle(color: scheme.onSurfaceVariant))),
            );
        if (snap.connectionState != ConnectionState.done) {
          return const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()));
        }
        if (snap.hasError) return LoadFailed(tr('Couldn’t load stations. Check your connection and try again.'), onRetry: onRetry);
        final list = snap.data ?? const [];
        if (list.isEmpty) return message(emptyText);
        if (shrinkWrap) {
          return Column(children: [
            for (var i = 0; i < list.length; i++) StationTile(stations: list, index: i, from: from),
          ]);
        }
        return ListView.builder(
          padding: const EdgeInsets.only(bottom: 24),
          itemCount: list.length,
          itemBuilder: (_, i) => StationTile(stations: list, index: i, from: from),
        );
      },
    );
  }
}

/// A full page of stations (a genre).
class StationListPage extends StatefulWidget {
  const StationListPage({super.key, required this.title, required this.load});
  final String title;
  final Future<List<Track>> Function() load;

  @override
  State<StationListPage> createState() => _StationListPageState();
}

class _StationListPageState extends State<StationListPage> {
  late var _stations = widget.load();

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(widget.title, style: const TextStyle(fontWeight: FontWeight.w700))),
        body: _StationList(onRetry: () => setState(() => _stations = widget.load()), future: _stations, from: widget.title, emptyText: tr('No stations found.')),
        bottomNavigationBar: const MiniPlayer(),
      );
}

/// One station in a list: logo, name, country and genres, ♡.
class StationTile extends StatelessWidget {
  const StationTile({super.key, required this.stations, required this.index, required this.from});
  final List<Track> stations;
  final int index;
  final String from;

  @override
  Widget build(BuildContext context) {
    final t = stations[index];
    final player = context.read<PlayerService>();
    final (current, playing) = context.select((PlayerService p) {
      final current = p.current?.id == t.id;
      return (current, current && p.playing);
    });
    final scheme = Theme.of(context).colorScheme;
    return GestureDetector(
      onSecondaryTapUp: (d) => showTrackMenuAt(context, t, d.globalPosition),
      child: ListTile(
        contentPadding: const EdgeInsets.only(left: 16, right: 4),
        leading: Stack(children: [
          Artwork(url: t.artUrl, size: 48, radius: 6, icon: Icons.radio_rounded, name: t.title),
          if (current)
            Positioned.fill(
              child: Container(
                decoration: BoxDecoration(color: Colors.black45, borderRadius: coverCorners(context, 6)),
                child: Icon(playing ? Icons.equalizer_rounded : Icons.pause_rounded, color: Colors.white),
              ),
            ),
        ]),
        title: Text(t.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontWeight: FontWeight.w600, color: current ? scheme.primary : null)),
        subtitle: Text(t.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: LikeButton(track: t),
        onTap: () => current ? player.toggle() : playStations(context, stations, index, from),
        onLongPress: () => showTrackActions(context, t),
      ),
    );
  }
}

/// Stations as a row of covers (Your stations, Recently played).
class _StationRow extends StatelessWidget {
  const _StationRow({required this.stations, required this.from});
  final List<Track> stations;
  final String from;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final list = List<Track>.of(stations);
    return SizedBox(
      height: 200,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: list.length,
        separatorBuilder: (_, _) => const SizedBox(width: 14),
        itemBuilder: (_, i) => Builder(builder: (context) {
          final t = list[i];
          final current = context.select((PlayerService p) => p.current?.id == t.id);
          final player = context.read<PlayerService>();
          return GestureDetector(
            onSecondaryTapUp: (d) => showTrackMenuAt(context, t, d.globalPosition),
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => current ? player.toggle() : playStations(context, list, i, from),
              onLongPress: () => showTrackActions(context, t),
              child: SizedBox(
                width: 140,
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Artwork(url: t.artUrl, size: 140, radius: 8, icon: Icons.radio_rounded, name: t.title),
                  const SizedBox(height: 8),
                  Text(t.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontWeight: FontWeight.w600, color: current ? scheme.primary : null)),
                ]),
              ),
            ),
          );
        }),
      ),
    );
  }
}

/// Pick the country for "Popular in …", with a filter field.
class _CountryDialog extends StatefulWidget {
  const _CountryDialog({required this.load});
  final Future<List<RadioCountry>> Function() load;

  @override
  State<_CountryDialog> createState() => _CountryDialogState();
}

class _CountryDialogState extends State<_CountryDialog> {
  late final Future<List<RadioCountry>> _future = widget.load();
  String _filter = '';

  @override
  Widget build(BuildContext context) {
    final current = context.read<SettingsService>().radioCountry;
    return AlertDialog(
      title: Text(tr('Country')),
      contentPadding: const EdgeInsets.fromLTRB(0, 12, 0, 0),
      content: SizedBox(
        width: 380,
        height: 460,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: TextField(
              autofocus: true,
              decoration: InputDecoration(hintText: tr('Search countries'), prefixIcon: Icon(Icons.search_rounded)),
              onChanged: (v) => setState(() => _filter = v.trim().toLowerCase()),
            ),
          ),
          Expanded(
            child: FutureBuilder<List<RadioCountry>>(
              future: _future,
              builder: (context, snap) {
                if (snap.hasError) return Center(child: Text(tr('Couldn’t load the countries.')));
                if (!snap.hasData) return const Center(child: CircularProgressIndicator());
                final list = snap.data!.where((c) => _filter.isEmpty || c.name.toLowerCase().contains(_filter)).toList();
                return ListView.builder(
                  itemCount: list.length,
                  itemBuilder: (_, i) {
                    final c = list[i];
                    return ListTile(
                      title: Text(c.name),
                      subtitle: Text(tr('{0} stations', [c.stations])),
                      trailing: c.code == current ? const Icon(Icons.check_rounded) : null,
                      onTap: () => Navigator.pop(context, c.code),
                    );
                  },
                );
              },
            ),
          ),
        ]),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel')))],
    );
  }
}
