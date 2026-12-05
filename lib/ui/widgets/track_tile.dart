import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/track.dart';
import '../../services/downloads.dart';
import '../../services/player.dart';
import '../../services/settings.dart';
import 'artwork.dart';

class TrackTile extends StatelessWidget {
  const TrackTile({super.key, required this.track, this.onTap, this.leadingNumber, this.trailing});

  final Track track;
  final VoidCallback? onTap;
  final int? leadingNumber;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerService>();
    final isCurrent = player.current?.id == track.id;
    final scheme = Theme.of(context).colorScheme;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
      onTap: onTap,
      leading: Stack(
        children: [
          Artwork(bytes: track.artBytes, url: track.artUrl, size: 50, radius: 10),
          if (isCurrent)
            Positioned.fill(
              child: Container(
                decoration: BoxDecoration(color: Colors.black45, borderRadius: BorderRadius.circular(10)),
                child: Icon(player.playing ? Icons.equalizer_rounded : Icons.pause_rounded, color: Colors.white),
              ),
            ),
        ],
      ),
      title: Text(track.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: isCurrent ? scheme.primary : null, fontWeight: FontWeight.w500)),
      subtitle: Text(
        [track.artist, if (track.duration != null) formatDuration(track.duration)].join(' • '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: trailing ?? TrackMenuButton(track: track),
    );
  }
}

class TrackMenuButton extends StatelessWidget {
  const TrackMenuButton({super.key, required this.track});
  final Track track;

  @override
  Widget build(BuildContext context) {
    final player = context.read<PlayerService>();
    return PopupMenuButton<String>(
      icon: const Icon(Icons.more_vert_rounded),
      onSelected: (v) async {
        final messenger = ScaffoldMessenger.of(context);
        switch (v) {
          case 'next':
            await player.addToQueue(track, next: true);
            messenger.showSnackBar(SnackBar(content: Text('“${track.title}” plays next')));
          case 'queue':
            await player.addToQueue(track);
            messenger.showSnackBar(SnackBar(content: Text('Added “${track.title}” to queue')));
          case 'download':
            final folder = context.read<SettingsService>().downloadFolder;
            messenger.showSnackBar(SnackBar(content: Text('Downloading “${track.title}”…')));
            await context.read<DownloadService>().download(track, folder);
          case 'page':
            await launchUrl(Uri.parse(track.pageUrl!), mode: LaunchMode.externalApplication);
        }
      },
      itemBuilder: (_) => [
        if (track.isPlayable) const PopupMenuItem(value: 'next', child: Text('Play next')),
        if (track.isPlayable) const PopupMenuItem(value: 'queue', child: Text('Add to queue')),
        if (track.isDownloadable) const PopupMenuItem(value: 'download', child: Text('Download')),
        if (track.pageUrl != null) PopupMenuItem(value: 'page', child: Text('Open on ${track.origin.label}')),
      ],
    );
  }
}
