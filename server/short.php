<?php
// Short links for Arion: /track/abc123, /album/abc123, /playlist/abc123,
// /artist/abc123 and /show/abc123 lead to the long link, which still holds
// everything itself after "#". All that is
// stored is that long link, one file per short one. A file's date is when it
// was last used; after two years without use it is deleted.
//
// Anyone can ask for a short link, so new ones are limited: per address and
// hour, per day, and in how much room they take. To count them, rate.json
// holds scrambled addresses for up to an hour.

const HOME = 'https://arion.feliko.de';
const DIR = __DIR__ . '/links';
const KEEP = 2 * 365 * 86400;
const LONGEST = 100000;
const MOST = 20000;
const ROOM = 100 * 1000 * 1000;
const PER_HOUR = 30;
const PER_DAY = 500;
const KINDS = ['track', 'album', 'playlist', 'artist', 'show'];
// What a chat app shows under a short link: only its kind, which is in the
// address.
const PREVIEWS = [
    'track' => ['A song on Arion', 'Open it to play the song in Arion.'],
    'album' => ['An album on Arion', 'Open it to play the album in Arion.'],
    'playlist' => ['A playlist on Arion', 'Open it to see the songs and add it to Arion.'],
    'artist' => ['An artist on Arion', 'Open it to hear the artist in Arion.'],
    'show' => ['A podcast on Arion', 'Open it to hear the podcast in Arion.'],
];

// Errors go to the server's log, never to a visitor.
ini_set('display_errors', '0');
header('X-Content-Type-Options: nosniff');
header('X-Frame-Options: DENY');

function answer(int $status, string $text): void {
    http_response_code($status);
    header('Content-Type: text/plain; charset=utf-8');
    header('Cache-Control: no-store');
    echo $text;
    exit;
}

function expired(string $file): bool {
    return filemtime($file) < time() - KEEP;
}

/** Deletes what nobody used for two years. */
function clean(): void {
    foreach (glob(DIR . '/*.txt') as $file) {
        if (expired($file)) @unlink($file);
    }
}

function full(): bool {
    $files = glob(DIR . '/*.txt');
    return count($files) >= MOST || array_sum(array_map('filesize', $files)) >= ROOM;
}

/** Counts a new link for this visitor, and stops when there were too many. */
function count_new(): void {
    $file = fopen(DIR . '/rate.json', 'c+');
    if ($file === false || !flock($file, LOCK_EX)) answer(500, 'Could not save');
    $seen = json_decode((string) stream_get_contents($file), true);
    if (!is_array($seen)) $seen = [];
    $hour = intdiv(time(), 3600);
    $day = intdiv(time(), 86400);
    if (($seen['day'] ?? 0) !== $day) $seen = ['day' => $day, 'made' => 0];
    // A new hour forgets the addresses, and what scrambled them.
    if (($seen['hour'] ?? 0) !== $hour) {
        $seen['hour'] = $hour;
        $seen['salt'] = bin2hex(random_bytes(16));
        $seen['from'] = [];
    }
    // With IPv6 one visitor has a whole block of addresses.
    $address = (string) @inet_pton($_SERVER['REMOTE_ADDR'] ?? '');
    if (strlen($address) === 16) $address = substr($address, 0, 8);
    $who = substr(hash_hmac('sha256', $address, $seen['salt']), 0, 16);
    if (($seen['from'][$who] ?? 0) >= PER_HOUR || $seen['made'] >= PER_DAY) answer(429, 'Too many new links, try later');
    $seen['from'][$who] = ($seen['from'][$who] ?? 0) + 1;
    $seen['made']++;
    ftruncate($file, 0);
    rewind($file);
    fwrite($file, json_encode($seen));
    fclose($file);
}

if ($_SERVER['REQUEST_METHOD'] === 'POST') {
    // A browser only sends this header across sites after asking, and is told
    // nothing: other websites can't have their visitors make links.
    if (($_SERVER['HTTP_X_ARION'] ?? '') !== '1') answer(403, 'Only for Arion');
    $url = trim((string) file_get_contents('php://input', false, null, 0, LONGEST + 1));
    if (strlen($url) > LONGEST) answer(413, 'Link too long');
    // Only Arion's own pages, so this can't be used to hide other addresses.
    if (!preg_match('~^' . preg_quote(HOME, '~') . '/([ps])/#[\x21-\x7e]+$~D', $url, $m)) answer(400, 'Not an Arion link');
    // A playlist's link, or an Arion code: "k" says what kind of page it is
    // for, and a song has none.
    $kind = 'playlist';
    if ($m[1] === 's') {
        $kind = preg_match('~[#&]k=(album|playlist|artist|show)(?:&|$)~D', $url, $k) ? $k[1] : 'track';
    }
    // One at a time from here on, so two new links never get the same code.
    // Let go when this request ends.
    $turn = fopen(DIR . '/turn.lock', 'c');
    if ($turn === false || !flock($turn, LOCK_EX)) answer(500, 'Could not save');
    if (random_int(1, 50) === 1) clean();
    // The same link gets the same short one again.
    for ($try = 0; $try < 20; $try++) {
        $hex = substr(hash('sha256', $try . "\n" . $url), 0, 13);
        $code = substr(str_pad(base_convert($hex, 16, 36), 6, '0', STR_PAD_LEFT), -6);
        $file = DIR . "/$kind-$code.txt";
        if (is_file($file) && !expired($file)) {
            if (file_get_contents($file) !== $url) continue;
            touch($file);
            answer(200, HOME . "/$kind/$code");
        }
        count_new();
        if (full()) {
            clean();
            if (full()) answer(507, 'No room for more links');
        }
        // Written aside and renamed, so nobody reads half a link.
        $aside = tempnam(DIR, 'new');
        if ($aside === false || file_put_contents($aside, $url) !== strlen($url) || !rename($aside, $file)) answer(500, 'Could not save');
        answer(200, HOME . "/$kind/$code");
    }
    answer(500, 'No free code');
}

$kind = $_GET['kind'] ?? '';
$code = $_GET['code'] ?? '';
if (!is_string($kind) || !is_string($code) || !in_array($kind, KINDS, true) || !preg_match('~^[a-z0-9]{6}$~D', $code)) answer(404, 'No such link');
$file = DIR . "/$kind-$code.txt";
// An expired one is deleted when links are made: here a new one could be taking
// its place.
if (!is_file($file) || expired($file)) answer(404, 'No such link');
$url = file_get_contents($file);
touch($file);

// Arion asks for the long link itself.
if (isset($_GET['raw'])) answer(200, $url);

// A browser is sent on by the page: a playlist's link is too long for a
// Location header.
header('Content-Type: text/html; charset=utf-8');
header('Cache-Control: no-store');
header('Referrer-Policy: no-referrer');
$js = json_encode($url, JSON_HEX_TAG | JSON_HEX_AMP | JSON_HEX_APOS | JSON_HEX_QUOT);
$href = htmlspecialchars($url, ENT_QUOTES);
[$title, $text] = PREVIEWS[$kind];
$tags = '';
foreach (['og:type' => 'website', 'og:site_name' => 'Arion', 'og:title' => $title, 'og:description' => $text,
          'og:image' => HOME . "/img/og-$kind.png", 'og:image:width' => '1200', 'og:image:height' => '630'] as $name => $value) {
    $tags .= "<meta property=\"$name\" content=\"$value\">";
}
echo "<!DOCTYPE html><meta charset=\"utf-8\"><meta name=\"robots\" content=\"noindex\"><title>$title</title>"
    . "<meta name=\"theme-color\" content=\"#d10200\"><meta name=\"twitter:card\" content=\"summary_large_image\">$tags"
    . "<script>location.replace($js)</script><noscript><a href=\"$href\">Open the link</a></noscript>";
