import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/credits.dart';
import '../../l10n/tr.dart';
import '../../services/settings.dart';

/// Lets you say, for each place a song's artist line is cut, whether both
/// sides are one artist's name. It holds for every song with that name.
Future<void> showArtistFixDialog(BuildContext context, String credit) async {
  final settings = context.read<SettingsService>();
  final joins = creditJoins(credit);
  final separate = [for (final j in joins) j.split];
  final save = await showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: Text(tr('Fix artist names')),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr('Switch on where both sides belong to one artist’s name')),
              const SizedBox(height: 8),
              for (final (i, j) in joins.indexed)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('${j.left}${j.joiner}${j.right}'),
                  subtitle: Text(separate[i] ? tr('Separate artists') : tr('One artist')),
                  value: !separate[i],
                  onChanged: (one) => setState(() => separate[i] = !one),
                ),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(tr('Save'))),
        ],
      ),
    ),
  );
  if (save != true) return;
  final (together, apart) = decideArtists(credit, separate, settings.artistsTogether.toSet(), settings.artistsApart.toSet());
  settings.setArtistNames(together.toList(), apart.toList());
}
