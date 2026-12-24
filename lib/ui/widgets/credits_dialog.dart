import 'package:flutter/material.dart';

import '../../core/track.dart';
import '../../l10n/tr.dart';
import '../../services/song_credits.dart';

/// Who made [track], like Spotify's "Show credits".
Future<void> showSongCredits(BuildContext context, Track track, CreditsLookup lookup) {
  final found = lookup.of(track);
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(tr('Song credits')),
      content: SizedBox(
        width: 360,
        child: FutureBuilder<SongCredits?>(
          future: found,
          builder: (context, answer) {
            if (answer.connectionState != ConnectionState.done) {
              return const SizedBox(height: 96, child: Center(child: CircularProgressIndicator()));
            }
            if (answer.hasError) return Text(tr('Could not get the credits'));
            final credits = answer.data;
            if (credits == null) return Text(tr('No credits found for this song'));
            final muted = TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13);
            return SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                for (final section in credits.sections) ...[
                  Text(_role(section.role), style: const TextStyle(fontWeight: FontWeight.w700)),
                  Text(section.names.join(', '), style: muted),
                  const SizedBox(height: 14),
                ],
                Text(tr('From {0}: {1}', [credits.service, '${credits.title} • ${credits.artist}']), style: muted.copyWith(fontSize: 11)),
              ]),
            );
          },
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Close')))],
    ),
  );
}

/// The headings the services use, in your language; any other stays as sent.
String _role(String role) => switch (role) {
      'Performed by' => tr('Performed by'),
      'Written by' => tr('Written by'),
      'Produced by' => tr('Produced by'),
      'Music metadata provided by' => tr('Music metadata provided by'),
      'Music' => tr('Music'),
      'Lyrics' => tr('Lyrics'),
      'Starring' => tr('Starring'),
      _ => role,
    };
