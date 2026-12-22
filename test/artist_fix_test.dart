import 'package:arion/core/credits.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/ui/widgets/artist_fix_dialog.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

List<String> names(String credit) => [for (final p in creditParts(credit)) if (p.isName) p.text];

/// Chooses [separate] for [credit] and applies it, as the dialog does.
void choose(String credit, List<bool> separate) {
  final (one, not) = decideArtists(credit, separate, {...Track.yoursTogether}, {...Track.yoursApart});
  Track.setYourNames(one, not);
}

void main() {
  tearDown(() => Track.setYourNames(const [], const []));

  test('a name wrongly cut in two can be kept whole, and cut again', () {
    const credit = 'Nick Cave & Warren Ellis';
    expect(names(credit), ['Nick Cave', 'Warren Ellis']);
    choose(credit, [false]);
    expect(names(credit), [credit]);
    expect(Track.primaryArtist(credit), credit);
    // A source listing them one by one or together doesn't change your say.
    choose(credit, [true]);
    expect(names(credit), ['Nick Cave', 'Warren Ellis']);
    Track.learnArtists([credit]);
    expect(names(credit), ['Nick Cave', 'Warren Ellis']);
  });

  test('only the chosen part of a longer credit is joined', () {
    const credit = 'Mumford, Sons, Laura Marling';
    choose(credit, [false, true]);
    expect(names(credit), ['Mumford, Sons', 'Laura Marling']);
    expect(Track.primaryArtist(credit), 'Mumford, Sons');
    expect(Track.yoursTogether, {'mumford, sons'});
  });

  test('a built-in or "& The" name can be split', () {
    const built = 'Simon & Garfunkel';
    expect(names(built), [built]);
    choose(built, [true]);
    expect(names(built), ['Simon', 'Garfunkel']);
    const the = 'Florence & The Machine';
    expect(names(the), [the]);
    choose(the, [true]);
    expect(names(the), ['Florence', 'The Machine']);
    // Taken back, the built-in name is left to what is known again.
    Track.setYourNames(const [], const []);
    Track.wholeArtistNames.add('simon & garfunkel');
  });

  test('saving without a change remembers nothing', () {
    choose('A & B, C', [true, true]);
    expect(Track.yoursTogether, isEmpty);
    expect(Track.yoursApart, isEmpty);
  });

  testWidgets('the dialog saves your choice with the settings', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: settings,
      child: MaterialApp(home: Builder(builder: (context) => TextButton(onPressed: () => showArtistFixDialog(context, 'Nick Cave & Warren Ellis'), child: const Text('open')))),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Switch));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(settings.artistsTogether, ['nick cave & warren ellis']);
    final other = SettingsService(await SharedPreferences.getInstance())..importPortable(settings.exportPortable());
    expect(other.artistsTogether, settings.artistsTogether);
  });
}
