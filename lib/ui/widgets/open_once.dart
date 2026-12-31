import 'package:flutter/material.dart';

import 'tab_shell.dart';

/// Artist, album and show pages that are somewhere in a history: each tab has
/// its own.
final _pages = <(NavigatorState, String), Route<dynamic>>{};

/// The page keys, so every way of opening the same page agrees.
String artistPageKey(String name) =>
    'artist:${name.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '')}';
String albumPageKey(String albumKey) => 'album:$albumKey';

/// True when the page on top is already [page].
bool isOnTop(NavigatorState from, String page) {
  final navigator = pagesFor(from);
  var onTop = false;
  // popUntil that stops at once: the only way to ask for the top route.
  navigator.popUntil((route) {
    onTop = route.settings.name == page;
    return true;
  });
  return onTop;
}

/// Opens [page], keeping only one copy of it in the history, so Back never
/// walks through the same page twice. Every page has the player bar, so going
/// artist → album → artist would otherwise pile them up. Nothing happens when
/// the page is already on top; a copy further down moves to the top. Nor does
/// anything when the tab that asked has gone.
void openOnce(NavigatorState from, String page, WidgetBuilder builder) {
  if (!from.mounted) return;
  final navigator = pagesFor(from);
  if (isOnTop(navigator, page)) return showTabs(navigator);
  _pages.removeWhere((_, route) => !route.isActive);
  final older = _pages[(navigator, page)];
  if (older != null) navigator.removeRoute(older);
  final route = MaterialPageRoute<void>(settings: RouteSettings(name: page), builder: builder);
  _pages[(navigator, page)] = route;
  openPage(navigator, route);
}
