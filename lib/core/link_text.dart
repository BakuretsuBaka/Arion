import 'dart:convert';

/// The address in [text], or null when it isn't one or can't be read. Dart
/// takes "%E4" (an "ä" written the old way) as an address, but throws once its
/// path or query is looked at.
Uri? readableLink(String text) {
  final uri = Uri.tryParse(text);
  if (uri == null) return null;
  try {
    uri.pathSegments;
    uri.queryParameters;
    return uri;
  } on FormatException {
    return null;
  } on ArgumentError {
    return null;
  }
}

/// [text] without its %-escapes; as it is where they can't be read ("100% Love").
String unescaped(String text) {
  try {
    return Uri.decodeComponent(text);
  } on FormatException {
    // Escaped the old way, as Latin-1.
    return Uri.decodeQueryComponent(text.replaceAll('+', '%2B'), encoding: latin1);
  } on ArgumentError {
    return text;
  }
}

/// The last part of [link]'s path, readable.
String lastPart(Uri link) => unescaped(link.path.substring(link.path.lastIndexOf('/') + 1));
