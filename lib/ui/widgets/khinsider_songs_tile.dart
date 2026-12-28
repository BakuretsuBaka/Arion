import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../l10n/tr.dart';
import '../../services/file_sync.dart' show formatBytes;
import '../../services/game_songs.dart';

/// Offers the list of KHInsider's songs, shows how its download is going, and
/// has it updated or removed. In Settings under the sources, and among
/// KHInsider's own search results until it is there.
class KhinsiderSongsTile extends StatelessWidget {
  const KhinsiderSongsTile({super.key});

  @override
  Widget build(BuildContext context) {
    final list = context.watch<KhinsiderSongs>();
    final progress = list.progress;
    final from = list.from;
    return ListTile(
      leading: const Icon(Icons.manage_search_rounded),
      title: Text(tr('Find KHInsider songs by title')),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            list.error ??
                (progress != null
                    ? tr('Downloading… {0}%', [(progress * 100).round()])
                    : list.ready && from != null
                    ? '${songCountText(list.songs!)} • ${MaterialLocalizations.of(context).formatShortDate(from.toLocal())}'
                    : tr('Search then finds single songs there too, not only albums. Downloads a list of all titles once ({0}).', [formatBytes(KhinsiderSongs.downloadSize)])),
          ),
          if (progress != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: LinearProgressIndicator(value: progress, borderRadius: BorderRadius.circular(2)),
            ),
        ],
      ),
      trailing: progress != null
          ? IconButton(tooltip: tr('Cancel'), icon: const Icon(Icons.close_rounded), onPressed: list.cancel)
          : list.ready
          ? Row(mainAxisSize: MainAxisSize.min, children: [
              IconButton(tooltip: tr('Update'), icon: const Icon(Icons.refresh_rounded), onPressed: list.download),
              IconButton(tooltip: tr('Remove'), icon: const Icon(Icons.delete_outline_rounded), onPressed: list.remove),
            ])
          : IconButton(tooltip: tr('Download'), icon: const Icon(Icons.download_rounded), onPressed: list.download),
      onTap: list.ready || progress != null ? null : list.download,
    );
  }
}
