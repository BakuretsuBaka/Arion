import 'link_text.dart';

/// Keep qualifiers such as "(Hurry)" and "(Remix)" when comparing game music.
String soundtrackName(String name) => name
    .toLowerCase()
    .replaceAll(RegExp("['’]"), '')
    .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
    .trim();

/// Common platform names used by the two catalogs.
String? gamePlatform(String name) => switch (soundtrackName(
  name.replaceFirst(RegExp(r'\s*\([^)]*\)\s*$'), ''),
)) {
  'nes' || 'nintendo nes' || 'famicom' => 'nes',
  'snes' || 'nintendo snes' || 'super nintendo' || 'super famicom' => 'snes',
  'gb' || 'game boy' || 'gameboy' => 'gb',
  'gbc' || 'game boy color' => 'gbc',
  'gba' || 'game boy advance' || 'gameboy advance' => 'gba',
  'n64' || 'nintendo 64' => 'n64',
  'gc' || 'gcn' || 'gamecube' || 'nintendo gamecube' => 'gcn',
  'wii' || 'nintendo wii' => 'wii',
  'wii u' || 'nintendo wii u' => 'wii u',
  'ds' || 'nds' || 'nintendo ds' => 'ds',
  '3ds' || 'nintendo 3ds' => '3ds',
  'switch' || 'nintendo switch' => 'switch',
  'ps1' || 'psx' || 'playstation' || 'playstation 1' => 'ps1',
  'ps2' || 'playstation 2' => 'ps2',
  'ps3' || 'playstation 3' => 'ps3',
  'ps4' || 'playstation 4' => 'ps4',
  'psp' || 'playstation portable' || 'playstation portable psp' => 'psp',
  'vita' || 'ps vita' || 'playstation vita' => 'vita',
  'genesis' ||
  'mega drive' ||
  'sega genesis' ||
  'sega mega drive' ||
  'sega mega drive genesis' => 'genesis',
  'game gear' || 'sega game gear' => 'game gear',
  'master system' || 'sega master system' => 'master system',
  'saturn' || 'sega saturn' => 'saturn',
  'dreamcast' || 'sega dreamcast' => 'dreamcast',
  'pc engine' || 'turbografx 16' => 'turbografx 16',
  'windows' => 'windows',
  'ms dos' || 'dos' => 'ms dos',
  'amiga' => 'amiga',
  'arcade' => 'arcade',
  'xbox' => 'xbox',
  'xbox 360' => 'xbox 360',
  _ => null,
};

/// Some KHInsider rips leave their platform field empty. A platform suffix
/// following the full game title still identifies those editions.
String? khinsiderGamePlatform(
  String title,
  String? albumUrl, {
  Iterable<String> platforms = const [],
  bool requireGameripSlug = false,
}) {
  final page = readableLink(albumUrl ?? '');
  final parts = page?.pathSegments;
  if (page?.host != 'downloads.khinsider.com' ||
      parts == null ||
      parts.length != 3 ||
      parts[0] != 'game-soundtracks' ||
      parts[1] != 'album') {
    return null;
  }
  final slug = soundtrackName(parts.last);
  if (requireGameripSlug && !slug.split(' ').contains('gamerip')) return null;
  final known = platforms.map(gamePlatform).toSet();
  if (known.length == 1 && !known.contains(null)) return known.single;
  final game = soundtrackName(title);
  if (game.isEmpty || !slug.startsWith('$game ')) return null;
  final suffix = slug
      .substring(game.length + 1)
      .replaceFirst(RegExp(r' \d{4}$'), '')
      .replaceFirst(RegExp(r' ?gamerip$'), '');
  final platform = gamePlatform(suffix);
  return known.isEmpty || known.contains(platform) ? platform : null;
}
