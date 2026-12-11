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
  final s = Lang._table?[en] ?? en;
  if (args.isEmpty) return s;
  // One pass, so a value that itself contains "{1}" is left as it is.
  return s.replaceAllMapped(_placeholder, (m) {
    final i = int.parse(m[1]!);
    return i < args.length ? '${args[i]}' : m[0]!;
  });
}

final _placeholder = RegExp(r'\{(\d)\}');

/// "1 song" / "5 songs" in the app language (with each language's plural rules).
String songCountText(int n) => _count(n,
    en: ('song', 'songs'), de: ('Song', 'Songs'), es: ('canción', 'canciones'), fr: ('titre', 'titres'),
    ru: ('песня', 'песни', 'песен'));

/// "1 playlist" / "5 playlists" in the app language.
String playlistCountText(int n) => _count(n,
    en: ('playlist', 'playlists'), de: ('Playlist', 'Playlists'), es: ('lista', 'listas'),
    fr: ('playlist', 'playlists'), ru: ('плейлист', 'плейлиста', 'плейлистов'));

/// "1 follower" / "12,345 followers", the digits grouped as the language does.
String followerCountText(int n) {
  final mark = switch (Lang.code) { 'de' || 'es' => '.', 'fr' || 'ru' => '\u00a0', _ => ',' };
  final digits = '$n'.replaceAllMapped(RegExp(r'\B(?=(\d{3})+$)'), (_) => mark);
  return _count(n,
          en: ('follower', 'followers'), de: ('Follower', 'Follower'), es: ('seguidor', 'seguidores'),
          fr: ('abonné', 'abonnés'), ru: ('подписчик', 'подписчика', 'подписчиков'))
      .replaceFirst('$n', digits);
}

String _count(int n,
    {required (String, String) en,
    required (String, String) de,
    required (String, String) es,
    required (String, String) fr,
    required (String, String, String) ru}) {
  String two((String, String) w, {bool zeroIsOne = false}) => '$n ${n == 1 || (zeroIsOne && n == 0) ? w.$1 : w.$2}';
  switch (Lang.code) {
    case 'de':
      return two(de);
    case 'es':
      return two(es);
    case 'fr':
      return two(fr, zeroIsOne: true);
    case 'ru':
      final m10 = n % 10, m100 = n % 100;
      final word = m10 == 1 && m100 != 11 ? ru.$1 : (m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14) ? ru.$2 : ru.$3);
      return '$n $word';
    default:
      return two(en);
  }
}
