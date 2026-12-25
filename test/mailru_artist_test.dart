import 'package:arion/sources/mailru.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('albums, similar artists and the picture are read from an artist page', () {
    const page = '''
<script class="data-artist" type="text/plain">{ "Name": "Lamp Post", "AvatarURL": "https://a.my.mail.ru/pic?url=x&#037;2F&amp;sigt=1" }</script>
<div class="b-music__albums--list__item"><div data-src="https://b.my.mail.ru/pic?url=c&mw=156"></div>
<a href="/music/albums/Lamp_Post-Tides-2014-1" class="t-music__h2 sp-music-booster">Tides</a><div class="b-music__albums--list__item__year">2014</div></div>
<div class="b-music__artist__similar-artists__item" data-clns="1">
  <a href="/music/artists/The Ferries"
     class="b-music__artist__similar-artists__item__cover sp-music-booster"
     style="background-image: url('https://c.my.mail.ru/pic?url=y');"></a>
</div>''';
    expect(MailRuSource.avatarOnPage(page), 'https://a.my.mail.ru/pic?url=x%2F&sigt=1');
    final set = MailRuSource.setsOnPage(page, 'Lamp Post').single;
    expect((set.title, set.subtitle, set.collectionType, set.collectionId), ('Tides', '2014', 'album', 'albums/Lamp_Post-Tides-2014-1'));
    final similar = MailRuSource.similarOnPage(page).single;
    expect((similar.title, similar.artUrl), ('The Ferries', 'https://c.my.mail.ru/pic?url=y'));
  });
}
