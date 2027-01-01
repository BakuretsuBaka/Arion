import 'package:flutter/material.dart';

/// Starts a menu in Settings: what follows it, up to the next one, is in it.
/// In search results it stands above what was found in that menu.
class SettingsHeader extends StatelessWidget {
  const SettingsHeader(this.title, {super.key, this.id = '', this.icon, this.about = ''});
  final String title;

  /// Stays the same when the language changes.
  final String id;
  final IconData? icon;

  /// What is in the menu, in a few words.
  final String about;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
    child: Text(title, style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 16, fontWeight: FontWeight.w700)),
  );
}

/// Says what a setting is about when its widget doesn't show it by itself.
class SettingsWords extends StatelessWidget {
  const SettingsWords(this.words, this.child, {super.key});
  final List<String> words;
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

/// A setting that belongs to others, named by their titles: a search that
/// finds one of them shows this one too.
class SubSetting extends StatelessWidget {
  const SubSetting(this.of, this.child, {super.key});
  final List<String> of;
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

/// The words a tile shows, also where its subtitle holds more than one line or
/// a row of choices.
String _text(Widget? w) => switch (w) {
  Text() => w.data ?? '',
  Flex() => w.children.map(_text).join(' '),
  Padding() => _text(w.child),
  SegmentedButton() => w.segments.map((s) => _text(s.label)).join(' '),
  _ => '',
};

String? _about(Widget w) => switch (w) {
  SubSetting() => _about(w.child),
  SettingsWords() => w.words.join(' '),
  SwitchListTile() => '${_text(w.title)} ${_text(w.subtitle)}',
  ListTile() => '${_text(w.title)} ${_text(w.subtitle)}',
  _ => null,
};

/// What [SubSetting.of] calls a setting.
String _name(Widget w) => switch (w) {
  SubSetting() => _name(w.child),
  SettingsWords() => w.words.first,
  SwitchListTile() => _text(w.title),
  ListTile() => _text(w.title),
  _ => '',
};

/// The settings of the menu [id], without its header.
List<Widget> settingsIn(List<Widget> all, String id) =>
    all.skipWhile((w) => w is! SettingsHeader || w.id != id).skip(1).takeWhile((w) => w is! SettingsHeader).toList();

/// The settings that mention every word of [query], each under its menu's
/// title. A menu's own name finds everything in it, and a setting that is
/// found brings its sub-settings with it.
List<Widget> searchSettings(List<Widget> all, String query) {
  final words = query.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return all;
  final matches = <Widget>{};
  var section = '';
  for (final w in all) {
    if (w is SettingsHeader) {
      section = w.title;
      continue;
    }
    final about = _about(w);
    if (about == null) continue;
    final text = '$section $about'.toLowerCase();
    if (words.every(text.contains)) matches.add(w);
  }
  // Under each found setting, what belongs to it.
  final under = <Widget, List<Widget>>{};
  final brought = <Widget>{};
  for (final sub in all.whereType<SubSetting>()) {
    final parent = all.where((w) => matches.contains(w) && sub.of.contains(_name(w))).lastOrNull;
    if (parent == null) continue;
    (under[parent] ??= []).add(sub);
    brought.add(sub);
  }
  final found = <Widget>[];
  SettingsHeader? header;
  var shown = false;
  for (final w in all) {
    if (w is SettingsHeader) {
      header = w;
      shown = false;
      continue;
    }
    if (!matches.contains(w) || brought.contains(w)) continue;
    if (!shown && header != null) found.add(header);
    shown = true;
    found..add(w)..addAll(under[w] ?? const []);
  }
  return found;
}
