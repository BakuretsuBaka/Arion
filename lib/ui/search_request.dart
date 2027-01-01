import 'dart:async';

import '../core/track.dart' show cleanTag;

/// Asks the app to open Search with a query, from anywhere (e.g. the song a
/// radio station is playing). Provided once at the top of the app.
///
/// Streams instead of a global value, so the same query twice is two
/// requests without any reset trick, and nothing outlives the app.
class SearchRequests {
  final _asked = StreamController<String>.broadcast();
  final _forSearchTab = StreamController<String>.broadcast();
  final _focus = StreamController<void>.broadcast();

  /// Anything in the app asked to search; the home screen shows Search.
  Stream<String> get asked => _asked.stream;

  /// The home screen hands a query to the Search page that's already open.
  Stream<String> get forSearchTab => _forSearchTab.stream;

  /// Put the cursor in the search box (⌘/Ctrl+F).
  Stream<void> get focus => _focus.stream;

  void searchFor(String query) {
    final q = cleanTag(query.trim());
    if (q.isNotEmpty) _asked.add(q);
  }

  final _open = StreamController<void>.broadcast();

  /// Show Search with the cursor in its box, whatever page is open.
  Stream<void> get opened => _open.stream;
  void open() => _open.add(null);

  void showInSearchTab(String query) => _forSearchTab.add(query);

  void focusSearchBox() => _focus.add(null);

  final _restart = StreamController<String>.broadcast();

  /// The page on screen was tapped in the bar again: its search is closed.
  Stream<String> get restarted => _restart.stream;
  void restart(String page) => _restart.add(page);

  void dispose() {
    _asked.close();
    _open.close();
    _forSearchTab.close();
    _focus.close();
    _restart.close();
  }
}
