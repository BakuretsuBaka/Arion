import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/errors.dart';
import '../core/song_tags.dart';
import '../core/track.dart';
import '../l10n/tr.dart';
import '../services/artist_memory.dart';
import '../services/artist_profile.dart';
import '../services/settings.dart';
import '../sources/soundcloud.dart';
import '../sources/source.dart';
import '../sources/youtube_music.dart';
import 'widgets/artwork.dart';
import 'widgets/tag_chips.dart';

/// The source's name as songs from it say it.
String _label(String id) => TrackOrigin.values.asNameMap()[id]?.label ?? id;

typedef _About = ({String? text, String from, List<({String label, String url})> links, List<String> songs});

Future<void> _sheet(BuildContext context, Widget child) => showModalBottomSheet<void>(
  context: context,
  useRootNavigator: true,
  isScrollControlled: true,
  useSafeArea: true,
  constraints: const BoxConstraints(maxWidth: 720),
  builder: (_) => child,
);

/// What is written about [name]: by the page's own source, else by the first
/// of the others that has anything.
Future<void> showArtistAbout(
  BuildContext context, {
  required String name,
  required OnlineSource source,
  required Future<ArtistPageData> page,
  required Future<SaavnProfile?> saavn,
  CarriedFacts carried = const CarriedFacts(),
  void Function(String source, String text)? found,
}) {
  final settings = context.read<SettingsService?>();
  final sources = context.read<List<OnlineSource>?>() ?? const <OnlineSource>[];
  bool enabled(String id) => id != source.id && (settings?.sourceEnabled(id) ?? false);
  Future<_About> find() async {
    final data = await page;
    final profile = await saavn;
    final links = mergedLinks(profile?.links ?? data.links, carried.links);
    final songs = [for (final t in data.topSongs) t.id];
    final own = data.about ?? profile?.about;
    if (own != null) return (text: own, from: _label(source.id), links: links, songs: songs);
    // What another source's page already told, before asking anyone.
    if (carried.about case final seen?) return (text: seen, from: _label(carried.aboutFrom!), links: links, songs: songs);
    final youtube = sources.whereType<YouTubeMusicSource>().firstOrNull;
    final soundcloud = sources.whereType<SoundCloudSource>().firstOrNull;
    final others = <(String, Future<String?> Function())>[
      if (youtube != null && enabled('youtube')) (youtube.id, () => youtube.about(name)),
      if (soundcloud != null && enabled('soundcloud')) (soundcloud.id, () => soundcloud.about(name)),
      if (enabled('saavn')) ('saavn', () async => (await SaavnProfiles.shared.of(name))?.about),
    ];
    for (final (id, ask) in others) {
      final label = _label(id);
      try {
        final text = await ask().timeout(const Duration(seconds: 12));
        if (text != null) {
          found?.call(id, text);
          return (text: text, from: label, links: links, songs: songs);
        }
      } catch (e) {
        logError('Could not read about an artist on $label', e);
      }
    }
    return (text: null, from: '', links: links, songs: songs);
  }

  return _aboutSheet(context, name, find());
}

/// About an artist from what was remembered alone, for your own artist page.
Future<void> showRememberedAbout(BuildContext context, {required String name, required CarriedFacts carried}) => _aboutSheet(
    context, name, Future.value((text: carried.about, from: carried.aboutFrom == null ? '' : _label(carried.aboutFrom!), links: carried.links, songs: const <String>[])));

/// The page's own links, then other sources', each address once.
List<({String label, String url})> mergedLinks(List<({String label, String url})> own, List<({String label, String url})> others) {
  final seen = <String>{};
  return [for (final l in [...own, ...others]) if (seen.add(ArtistMemory.linkKey(l.url))) l];
}

Future<void> _aboutSheet(BuildContext context, String name, Future<_About> found) {
  final settings = context.read<SettingsService?>();
  return _sheet(context, FractionallySizedBox(
    heightFactor: 0.75,
    child: FutureBuilder<_About>(
      future: found,
      builder: (context, snapshot) {
        final scheme = Theme.of(context).colorScheme;
        if (snapshot.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
        if (snapshot.hasError) return Center(child: Text(friendlyError(snapshot.error!), textAlign: TextAlign.center));
        final about = snapshot.data!;
        final tags = settings?.tagChips ?? false ? SongTags.of(about.songs) : const <String>[];
        return ListView(padding: const EdgeInsets.fromLTRB(20, 20, 20, 32), children: [
          Text(name, style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 12),
          SelectableText(about.text ?? tr('Nothing is written about this artist.')),
          if (about.text != null) ...[
            const SizedBox(height: 12),
            Text(tr('From {0}', [about.from]), style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
          ],
          if (tags.isNotEmpty) ...[
            const SizedBox(height: 16),
            TagChips(tags: tags, onPicked: () => Navigator.of(context).pop()),
          ],
          if (about.links.isNotEmpty) ...[
            const SizedBox(height: 16),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final l in about.links)
                ActionChip(
                  label: Text(l.label == 'Website' ? tr('Website') : l.label),
                  onPressed: () => launchUrl(Uri.parse(l.url), mode: LaunchMode.externalApplication),
                ),
            ]),
          ],
        ]);
      },
    ),
  ));
}

/// The band as its source lists it, in that source's groups. A member with a
/// page of their own opens it through [onOpen].
Future<void> showBandMembers(BuildContext context, String name, List<BandMember> members, {required void Function(OnlineResult artist) onOpen}) {
  final groups = <String, List<BandMember>>{};
  for (final m in members) {
    (groups[m.group] ??= []).add(m);
  }
  return _sheet(context, Builder(builder: (sheet) {
    final scheme = Theme.of(sheet).colorScheme;
    Widget member(BandMember m) => ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
          leading: Artwork(url: m.picture, size: 48, radius: 24, icon: Icons.person_rounded),
          title: Text(m.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
          subtitle: m.years.isEmpty ? null : Text(m.years),
          trailing: m.artist == null ? null : Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant),
          onTap: m.artist == null
              ? null
              : () {
                  Navigator.pop(sheet);
                  onOpen(m.artist!);
                },
        );
    return LayoutBuilder(builder: (context, box) {
      // Two side by side where there is room.
      final width = box.maxWidth >= 560 ? box.maxWidth / 2 : box.maxWidth;
      return ListView(shrinkWrap: true, padding: const EdgeInsets.only(top: 16, bottom: 32), children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(name, style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
        ),
        for (final group in groups.entries) ...[
          if (group.key.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Text(group.key, style: const TextStyle(fontWeight: FontWeight.w700)),
            ),
          Wrap(children: [for (final m in group.value) SizedBox(width: width, child: member(m))]),
        ],
      ]);
    });
  }));
}
