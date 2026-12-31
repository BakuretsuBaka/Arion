import 'package:flutter/material.dart';

/// On phones and tablets the bars stay where they are and each tab keeps its
/// own open pages between them, like Spotify. On computers there is none of
/// this: a page covers the whole window, with a player bar of its own.
class TabShell extends InheritedWidget {
  const TabShell({super.key, required super.child});

  /// The pages of the tab on screen; null while there are no tabs like this.
  static NavigatorState? Function()? current;

  /// Whether [context] is in a tab, so between the bars.
  static bool holds(BuildContext context) => context.getInheritedWidgetOfExactType<TabShell>() != null;

  /// For a dialog that a page opening elsewhere mustn't close: the questions of
  /// the first start, or work that is under way.
  static const stays = RouteSettings(name: 'stays');

  @override
  bool updateShouldNotify(TabShell oldWidget) => false;
}

/// Where a page opens that is asked for from [from]: in its own tab, else (from
/// the bars, the large player, a sheet) in the one on screen. [from] must still
/// be there: a tab taken out of the bar takes its pages along.
NavigatorState pagesFor(NavigatorState from) {
  final tab = TabShell.current?.call();
  return tab == null || !tab.mounted || TabShell.holds(from.context) ? from : tab;
}

/// Closes what lies over the tabs, such as the large player or the queue.
void showTabs(NavigatorState tab) {
  if (TabShell.current?.call() != tab) return;
  Navigator.of(tab.context, rootNavigator: true).popUntil((route) => route.isFirst || route.settings.name == TabShell.stays.name);
}

/// Opens a page that has the bars. One that covers them (the queue, lyrics,
/// a camera, an editor) goes to [wholeScreen] instead. Nothing opens when the tab
/// that asked has gone while the page was being looked up.
Future<T?> openPage<T>(NavigatorState from, Route<T> page) async {
  if (!from.mounted) return null;
  final to = pagesFor(from);
  if (to != from || TabShell.holds(to.context)) showTabs(to);
  return to.push(page);
}

/// Closes the dialog or page [context] is in, once it is done: that one, though
/// something else has opened over it since.
void closeOwn<T>(BuildContext context, [T? result]) {
  if (ModalRoute.of(context) case final route?) closeRoute(route, result);
}

void closeRoute<T>(Route<dynamic> route, [T? result]) {
  if (!route.isActive) return;
  route.isCurrent ? route.navigator!.pop(result) : route.navigator!.removeRoute(route, result);
}

/// Whether the page [context] is on is the one you see: on top in its tab, with
/// nothing over the tabs either.
bool onTop(BuildContext context) {
  if (!TickerMode.valuesOf(context).enabled || !(ModalRoute.of(context)?.isCurrent ?? true)) return false;
  return !TabShell.holds(context) || (ModalRoute.of(Navigator.of(context).context)?.isCurrent ?? true);
}

/// For pages that cover the bars.
NavigatorState wholeScreen(BuildContext context) => Navigator.of(context, rootNavigator: true);
