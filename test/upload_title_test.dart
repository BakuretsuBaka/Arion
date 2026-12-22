import 'package:arion/core/upload_title.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('notes on the upload go whether or not the title is split', () {
    expect(UploadTitle.of('Starlight (Official Music Video)', account: 'Someone'), ('Someone', 'Starlight'));
    expect(UploadTitle.of('Starlight [Lyrics]', given: 'Band', account: 'Someone'), ('Band', 'Starlight'));
    expect(UploadTitle.clean('Starlight (Remix) (HD)'), 'Starlight (Remix)');
    expect(UploadTitle.clean('(Lyrics)'), '(Lyrics)');
    UploadTitle.enabled = false;
    addTearDown(() => UploadTitle.enabled = true);
    expect(UploadTitle.clean('Starlight (Music Video)'), 'Starlight (Music Video)');
  });

  test('an upload’s title is split at the dash, without notes about the video', () {
    const split = UploadTitle.split;
    expect(split('Some Band - A Song (Lyrics)'), ('Some Band', 'A Song'));
    expect(split('Some Band – A Song [Official Music Video] (HD)'), ('Some Band', 'A Song'));
    expect(split('Some Band - A Song (Lyric Video)'), ('Some Band', 'A Song'));
    expect(split('Some Band - A Song (feat. Guest) (Remix)'), ('Some Band', 'A Song (feat. Guest) (Remix)'));
    expect(split('Some Band - A Song - Take Two'), ('Some Band', 'A Song - Take Two'));
    expect(split('Jay-Kay Anthem (Lyrics)'), isNull);
    expect(split('Some Band - (Lyrics)'), isNull);
    expect(split('A Song - Remastered 2011'), isNull);
    expect(split('someband- So Quiet'), ('someband', 'So Quiet'));
    expect(split('Pre- and Post-Show'), isNull);
    expect(split('Ein- und Ausgang'), isNull);
    expect(split('A Song (Part 1- Intro)'), isNull);
    expect(split('Some Band (UK - Leeds) - A Song'), ('Some Band (UK - Leeds)', 'A Song'));
    const naming = UploadTitle.naming;
    expect(naming('SomeBand - A Song (Prod. By Them)', 'Some Band'), ('Some Band', 'A Song (Prod. By Them)'));
    expect(naming('A Song - Some Band', 'Some Band'), ('Some Band', 'A Song'));
    expect(naming('Some Band x Guest - A Song', 'Some Band'), ('Some Band x Guest', 'A Song'));
    expect(naming('Some Band - Live', 'Some Band'), ('Some Band', 'Live'));
    expect(naming('A Song - Part Two', 'Some Band'), isNull);
    UploadTitle.followed = () => ['deLta Unit'];
    UploadTitle.credits = () => [
      ('SomeBand', true), ('SomeBand, Guest', false), ('someband', false), ('someband', false), ('someband', false),
      ('Delta Unit', false), ('Delta Unit', false), ('only upload', false),
    ];
    addTearDown(() {
      UploadTitle.followed = () => const [];
      UploadTitle.credits = () => const [];
    });
    const spelled = UploadTitle.spelled;
    expect(spelled('someband'), 'SomeBand');
    expect(spelled('SOMEBAND x guest'), 'SomeBand x Guest');
    expect(spelled('delta unit'), 'deLta Unit');
    expect(spelled('Some Band'), 'Some Band');
    expect(spelled('Only Upload'), 'only upload');
    UploadTitle.enabled = false;
    expect(spelled('someband'), 'someband');
    expect(naming('Some Band - A Song', 'Some Band'), isNull);
    addTearDown(() => UploadTitle.enabled = true);
    expect(split('Some Band - A Song'), isNull);
  });

  test('version notes and track numbers are not read as artists and songs', () {
    for (final title in ['Song - Remastered Version', 'Song - Live at the Hall', 'Song - Original Mix', 'Song - Somebody Remix', 'Song - Part II', 'Song - From "A Film"', '01 - Song', '3. - Song', 'Episode 12 - Talking']) {
      expect(UploadTitle.split(title), isNull, reason: title);
    }
    expect(UploadTitle.split('311 - Down'), ('311', 'Down'));
    expect(UploadTitle.split('Band - Live Wire'), ('Band', 'Live Wire'));
  });

  test('with the check on, only an artist that exists is split off', () async {
    final asked = <String>[];
    UploadTitle.verify = true;
    UploadTitle.exists = (name) async {
      asked.add(name);
      return name == 'Real Band';
    };
    addTearDown(() {
      UploadTitle.verify = false;
      UploadTitle.exists = null;
    });
    expect(UploadTitle.split('Real Band - Song'), isNull);
    await UploadTitle.check(['Real Band - Song', 'Chapter One - The Start', 'Real Band x Friend - Other', 'No dash']);
    expect(asked, containsAll(['Real Band', 'Chapter One']));
    expect(UploadTitle.split('Real Band - Song'), ('Real Band', 'Song'));
    expect(UploadTitle.split('Real Band x Friend - Other'), ('Real Band x Friend', 'Other'));
    expect(UploadTitle.split('Chapter One - The Start'), isNull);
  });
}
