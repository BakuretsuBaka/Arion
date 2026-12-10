import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// One part of an artist line: a name, or what stands between two names.
typedef CreditPart = ({String text, bool isName});

/// Names that have a comma or "&" of their own.
const _wholeNames = ['Tyler, The Creator', 'Earth, Wind & Fire', 'Crosby, Stills & Nash', 'Simon & Garfunkel', 'Hall & Oates', 'Above & Beyond', 'Chase & Status'];

/// "&" before "the", "his", "her" or "Sons" belongs to a band's name.
final _between = RegExp(
  r'\s*,\s*|\s+&\s+(?!(?:the|his|her|sons)\b)|\s+(?:feat|ft)\.?\s+|\s+featuring\s+',
  caseSensitive: false,
);

/// "A, B & C" as the names and what joins them, nothing lost.
List<CreditPart> creditParts(String artists) {
  final lower = artists.toLowerCase();
  final whole = [
    for (final name in _wholeNames)
      for (var i = lower.indexOf(name.toLowerCase()); i >= 0; i = lower.indexOf(name.toLowerCase(), i + 1)) (i, i + name.length),
  ];
  final parts = <CreditPart>[];
  var start = 0;
  for (final m in _between.allMatches(artists)) {
    if (whole.any((w) => m.start >= w.$1 && m.end <= w.$2)) continue;
    if (m.start > start) parts.add((text: artists.substring(start, m.start), isName: true));
    parts.add((text: m[0]!, isName: false));
    start = m.end;
  }
  if (start < artists.length) parts.add((text: artists.substring(start), isName: true));
  return parts;
}

/// Whether [name] is one of the artists credited in [artists], however
/// either one is written ("Zillakami" == "ZillaKami").
bool credits(String artists, String name) {
  String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');
  final wanted = norm(name);
  return wanted.isNotEmpty && (norm(artists) == wanted || creditParts(artists).any((p) => p.isName && norm(p.text) == wanted));
}

/// The credited artists on one line, each name its own link.
class ArtistLinks extends StatefulWidget {
  const ArtistLinks({super.key, required this.artists, required this.style, this.onTap});
  final String artists;
  final TextStyle style;

  /// Called with the name that was clicked; null shows plain text.
  final ValueChanged<String>? onTap;

  @override
  State<ArtistLinks> createState() => _ArtistLinksState();
}

class _ArtistLinksState extends State<ArtistLinks> {
  final _taps = <TapGestureRecognizer>[];
  int? _hovered;

  void _clear() {
    for (final tap in _taps) {
      tap.dispose();
    }
    _taps.clear();
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _clear();
    final onTap = widget.onTap;
    TextSpan span(int i, CreditPart part) {
      if (!part.isName || onTap == null) return TextSpan(text: part.text);
      final tap = TapGestureRecognizer()..onTap = () => onTap(part.text);
      _taps.add(tap);
      return TextSpan(
        text: part.text,
        recognizer: tap,
        mouseCursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = i),
        onExit: (_) {
          if (mounted) setState(() => _hovered = null);
        },
        style: _hovered == i ? const TextStyle(decoration: TextDecoration.underline) : null,
      );
    }

    return Text.rich(
      TextSpan(children: [for (final (i, part) in creditParts(widget.artists).indexed) span(i, part)]),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: widget.style,
    );
  }
}
