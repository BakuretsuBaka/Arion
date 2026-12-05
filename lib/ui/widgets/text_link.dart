import 'package:flutter/material.dart';

/// One line of text that acts as a link: click cursor and underline on hover,
/// like Spotify's artist and album names.
class TextLink extends StatefulWidget {
  const TextLink({super.key, required this.text, required this.style, this.onTap});
  final String text;
  final TextStyle style;
  final VoidCallback? onTap;

  @override
  State<TextLink> createState() => _TextLinkState();
}

class _TextLinkState extends State<TextLink> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final text = Text(widget.text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: widget.style.copyWith(decoration: _hover && widget.onTap != null ? TextDecoration.underline : null));
    if (widget.onTap == null) return text;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(onTap: widget.onTap, child: text),
    );
  }
}
