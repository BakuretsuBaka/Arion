import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/credits.dart';
import '../../services/artist_names.dart';

export '../../core/credits.dart';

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
  /// One per name, kept between builds. A span counts as the same only with
  /// the same handlers; new ones on each build made a resting mouse leave and
  /// enter it on every frame, and the click got lost in between.
  final _links = <int, ({TapGestureRecognizer tap, PointerEnterEventListener enter, PointerExitEventListener exit})>{};
  int? _hovered;

  void _clear() {
    for (final link in _links.values) {
      link.tap.dispose();
    }
    _links.clear();
  }

  @override
  void initState() {
    super.initState();
    // Find out before a click which names belong together.
    ArtistNames.shared?.addListener(_namesLearned);
    ArtistNames.shared?.check(widget.artists);
  }

  void _namesLearned() {
    if (!mounted) return;
    _clear();
    setState(() => _hovered = null);
  }

  void _hover(int? i) {
    if (mounted && _hovered != i) setState(() => _hovered = i);
  }

  @override
  void didUpdateWidget(ArtistLinks old) {
    super.didUpdateWidget(old);
    if (old.artists != widget.artists) ArtistNames.shared?.check(widget.artists);
    if (old.artists != widget.artists || (old.onTap == null) != (widget.onTap == null)) {
      _clear();
      _hovered = null;
    }
  }

  @override
  void dispose() {
    ArtistNames.shared?.removeListener(_namesLearned);
    _clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    TextSpan span(int i, CreditPart part) {
      if (!part.isName || widget.onTap == null) return TextSpan(text: part.text);
      final link = _links[i] ??= (
        tap: TapGestureRecognizer()..onTap = () => widget.onTap?.call(part.text),
        enter: (_) => _hover(i),
        exit: (_) => _hover(null),
      );
      return TextSpan(
        text: part.text,
        recognizer: link.tap,
        mouseCursor: SystemMouseCursors.click,
        onEnter: link.enter,
        onExit: link.exit,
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
