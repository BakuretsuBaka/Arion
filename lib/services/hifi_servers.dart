import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../core/errors.dart';
import '../core/request_cancellation.dart';
import '../sources/hifi.dart';
import '../sources/source.dart' show getText;

/// Public HiFi servers found working by a project that tests them every hour
/// (github.com/kipavy/spotube-plugin-lossless-sources). They are asked after
/// Arion's own, so a new one is used without an update of Arion.
class HifiServers {
  HifiServers(this._prefs, {bool Function()? enabled, Future<String> Function(Uri)? fetch, DateTime Function()? now})
    : _enabled = enabled ?? (() => true),
      _fetch = fetch ?? getText,
      _now = now ?? DateTime.now;

  final SharedPreferences _prefs;

  /// Off: the list isn't read, and the servers from it aren't asked.
  final bool Function() _enabled;
  final Future<String> Function(Uri) _fetch;
  final DateTime Function() _now;

  static final _list = Uri.parse(
    'https://raw.githubusercontent.com/kipavy/spotube-plugin-lossless-sources/main/sources.json',
  );
  static const _servers = 'hifiServers', _read = 'hifiServersRead';
  static const _every = Duration(days: 1), _again = Duration(hours: 1);
  static const _most = 5;

  DateTime? _tried;

  /// The servers known so far. A list older than a day is read again
  /// meanwhile, without holding up the song that is being looked for.
  List<String> call() {
    if (!_enabled()) return const [];
    unawaited(refresh());
    return _prefs.getStringList(_servers) ?? const [];
  }

  /// Whether [at] is less than [span] ago. A clock set back doesn't count.
  bool _within(DateTime? at, Duration span) {
    if (at == null) return false;
    final since = _now().difference(at);
    return !since.isNegative && since < span;
  }

  Future<void> refresh() async {
    if (_within(DateTime.tryParse(_prefs.getString(_read) ?? ''), _every) || _within(_tried, _again)) return;
    _tried = _now();
    try {
      // On its own: the search that asked may be cancelled.
      final found = parse(await RequestCancellation().run(() => _fetch(_list)));
      await _prefs.setStringList(_servers, found);
      await _prefs.setString(_read, _now().toIso8601String());
    } catch (e) {
      logError('HiFi server list', e);
    }
  }

  /// The working HiFi servers in the project's list; it has other kinds too.
  static List<String> parse(String body) {
    final sources = (jsonDecode(body) as Map)['sources'] as List;
    return {
      for (final s in sources)
        if (s case {'type': 'hifi-api', 'base': final String base})
          if (HifiSource.serverUri(base) case final uri? when uri.scheme == 'https') base.trim().replaceFirst(RegExp(r'/+$'), ''),
    }.take(_most).toList();
  }
}
