import 'package:flutter/material.dart';

/// A section title in Settings.
class SettingsHeader extends StatelessWidget {
  const SettingsHeader(this.title, {super.key});
  final String title;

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
  SettingsWords() => w.words.join(' '),
  SwitchListTile() => '${_text(w.title)} ${_text(w.subtitle)}',
  ListTile() => '${_text(w.title)} ${_text(w.subtitle)}',
  _ => null,
};

/// The settings that mention every word of [query], each under its section
/// title. A section's own name finds everything in it.
List<Widget> searchSettings(List<Widget> all, String query) {
  final words = query.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return all;
  final found = <Widget>[];
  SettingsHeader? header;
  var shown = false;
  for (final w in all) {
    if (w is SettingsHeader) {
      header = w;
      shown = false;
      continue;
    }
    final about = _about(w);
    if (about == null) continue;
    final text = '${header?.title ?? ''} $about'.toLowerCase();
    if (!words.every(text.contains)) continue;
    if (!shown && header != null) found.add(header);
    shown = true;
    found.add(w);
  }
  return found;
}
