import 'de.dart';
import 'es.dart';
import 'fr.dart';
import 'ru.dart';

/// The app language: 'system' follows the device, otherwise 'en', 'de', 'es', 'fr' or 'ru'.
class Lang {
  static const options = {
    'system': 'System default',
    'en': 'English',
    'de': 'Deutsch',
    'es': 'Español',
    'fr': 'Français',
    'ru': 'Русский',
  };

  static String _code = 'en';
  static String get code => _code;

  /// [setting] is the stored choice; [device] the device's language code.
  static void set(String setting, String device) {
    final c = setting == 'system' ? device : setting;
    _code = const {'de', 'es', 'fr', 'ru'}.contains(c) ? c : 'en';
  }

  static Map<String, String>? get _table => switch (_code) {
        'de' => de,
        'es' => es,
        'fr' => fr,
        'ru' => ru,
        _ => null,
      };
}

/// Translates a UI text. The English text is the key; `{0}`, `{1}` … are
/// filled with [args]. Texts without a translation stay English.
String tr(String en, [List<Object?> args = const []]) {
  var s = Lang._table?[en] ?? en;
  for (var i = 0; i < args.length; i++) {
    s = s.replaceAll('{$i}', '${args[i]}');
  }
  return s;
}

/// "1 song" / "5 songs" in the app language (with each language's plural rules).
String songCountText(int n) {
  switch (Lang.code) {
    case 'de':
      return n == 1 ? '1 Song' : '$n Songs';
    case 'es':
      return n == 1 ? '1 canción' : '$n canciones';
    case 'fr':
      return n <= 1 ? '$n titre' : '$n titres';
    case 'ru':
      final m10 = n % 10, m100 = n % 100;
      final word = m10 == 1 && m100 != 11 ? 'песня' : (m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14) ? 'песни' : 'песен');
      return '$n $word';
    default:
      return n == 1 ? '1 song' : '$n songs';
  }
}
