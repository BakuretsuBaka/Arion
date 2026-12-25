import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/tr.dart';
import '../sources/hifi.dart';
import '../sources/musify.dart';
import '../sources/source.dart';
import '../ui/widgets/track_actions.dart' show toast;
import 'links.dart';
import 'playlist_import.dart';
import 'playlist_upload.dart';
import 'settings.dart';
import 'sharing.dart' show shareText;
import 'song_code.dart';

/// Whether Arion opens [link] as an album or playlist.
bool opensCollection(String link) {
  final kind = MusicLink.parse(link)?.kind;
  return kind == LinkKind.album ||
      kind == LinkKind.playlist ||
      PlaylistImport.isAlbumLink(link) ||
      PlaylistImport.isImportLink(link) ||
      PlaylistUpload.isLink(link);
}

/// The Arion code of a page, or null when the other person's Arion couldn't
/// open it. An artist can be looked for by name, so needs no link.
String? pageCode(CodeKind kind, {required String title, String subtitle = '', String? link}) {
  final usable = link != null &&
      switch (kind) {
        CodeKind.artist => MusicLink.parse(link)?.kind == LinkKind.artist,
        CodeKind.show => true,
        CodeKind.album || CodeKind.playlist => opensCollection(link),
      };
  if (title.trim().isEmpty || (!usable && kind != CodeKind.artist)) return null;
  final code = SongCode(title: title, artist: subtitle, link: usable ? link : null, kind: kind).encode();
  // A very long address doesn't fit in a code.
  return kind != CodeKind.artist && SongCode.decode(code)?.link == null ? null : code;
}

/// The address of [artist]'s page on [sourceId], if Arion opens it.
String? artistLink(OnlineResult artist, String sourceId) {
  final id = artist.collectionId;
  for (final link in [
    artist.pageUrl,
    id,
    if (id != null)
      switch (sourceId) {
        'youtube' => 'https://music.youtube.com/channel/$id',
        HifiSource.sourceId => HifiSource.page('artist', id),
        'listenfree' => 'https://listenfree.in/artist/${Uri.encodeComponent(id)}',
        'musify' => '${MusifySource.base}$id',
        'mailru' => 'https://my.mail.ru/music/artists/${Uri.encodeComponent(id)}',
        _ => null,
      },
  ]) {
    if (link != null && MusicLink.parse(link)?.kind == LinkKind.artist) return link;
  }
  return null;
}

/// Copies (on phones: shares) a page's link: its Arion code's with "copied
/// links are Arion links" on.
Future<void> sharePage(BuildContext context, CodeKind kind, {required String title, String subtitle = '', String? link, String? copied}) async {
  final code = context.read<SettingsService>().shareArionLinks ? pageCode(kind, title: title, subtitle: subtitle, link: link) : null;
  final text = code ?? link;
  if (text == null) return toast(context, tr('This page has no link to share'));
  await shareText(context, text, copied: copied ?? tr('Link copied'));
}
