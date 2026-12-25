/// The code naming one exact recording, where a service says it. Kept for this
/// run: names are still matched wherever a code is missing.
class Isrcs {
  static final _known = <String, String>{};
  static final _code = RegExp(r'^[A-Z]{2}[A-Z0-9]{3}\d{7}$');

  static String? clean(Object? value) {
    if (value is! String) return null;
    final code = value.replaceAll(RegExp(r'[\s-]'), '').toUpperCase();
    return _code.hasMatch(code) ? code : null;
  }

  static void remember(String id, Object? value) {
    final code = clean(value);
    if (code == null) return;
    _known.remove(id);
    _known[id] = code;
    if (_known.length > 5000) _known.remove(_known.keys.first);
  }

  static String? of(String id) => _known[id];

  /// Whether [other] is the recording [code] names. Uploaders type codes by
  /// hand, so a clearly different length still says no.
  static bool same(String? code, String id, Duration? length, Duration? other) =>
      code != null && _known[id] == code && (length == null || other == null || (length - other).abs() <= const Duration(seconds: 7));
}
