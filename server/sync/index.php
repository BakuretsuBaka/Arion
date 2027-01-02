<?php
// Arion sync server. Keeps an encrypted copy of each person's library, so that
// their devices can sync without being on at the same time or on one Wi-Fi.
// Needs PHP 7.4 or newer and nothing else. See README.md.
//
// The server can't read anything: devices encrypt what they send, and the key
// never comes here. What it knows is the name you gave an invite, how much
// somebody keeps, and when they last synced.
//
// A person has a "box": a folder with documents under scrambled names. Every
// change gets a number, and a device has to say which number it has seen last
// to replace a document. So two devices never overwrite each other unseen.
//
//   data/invites.json      sha256 of each open invite => name and date
//   data/boxes/<sha256>/   meta.json and the documents

ini_set('display_errors', '0');
ini_set('zlib.output_compression', '0');
header('X-Content-Type-Options: nosniff');
header('X-Frame-Options: DENY');
header('Referrer-Policy: no-referrer');
header('Cache-Control: no-store');

const DOCS = 4000;
const CLOSED_FOR = 365 * 86400;

$config = (static function () {
    $c = is_file(__DIR__ . '/config.php') ? include __DIR__ . '/config.php' : [];
    return (is_array($c) ? $c : []) + ['password' => '', 'room' => 1000, 'data' => __DIR__ . '/data'];
})();
define('DATA', rtrim((string) $config['data'], '/'));
define('ROOM', max(1, (int) $config['room']) * 1000 * 1000);

function answer(int $status, string $text, string $type = 'text/plain; charset=utf-8'): void {
    http_response_code($status);
    header('Content-Type: ' . $type);
    header('Content-Length: ' . strlen($text));
    echo $text;
    exit;
}

function bytes_of(string $setting): int {
    $n = (int) $setting;
    switch (strtolower(substr(trim($setting), -1))) {
        case 'g': return $n * 1024 * 1024 * 1024;
        case 'm': return $n * 1024 * 1024;
        case 'k': return $n * 1024;
    }
    return $n;
}

/** The largest document: what PHP lets through, and has the memory for. */
function largest(): int {
    $most = 16 * 1024 * 1024;
    $post = bytes_of((string) ini_get('post_max_size'));
    if ($post > 0) $most = min($most, $post);
    $memory = bytes_of((string) ini_get('memory_limit'));
    if ($memory > 0) $most = min($most, intdiv($memory, 4));
    return $most;
}

/** Makes the folders the first time, closed to the web where Apache is asked. */
function prepare(): void {
    if (!is_dir(DATA . '/boxes') && !@mkdir(DATA . '/boxes', 0700, true) && !is_dir(DATA . '/boxes')) answer(500, 'data');
    if (!is_file(DATA . '/.htaccess')) @file_put_contents(DATA . '/.htaccess', "Require all denied\n");
    if (!is_file(DATA . '/index.html')) @file_put_contents(DATA . '/index.html', '');
}

/** Holds the lock until the request ends, or the handle is closed. */
function lock(string $file) {
    $turn = @fopen($file, 'c');
    if ($turn === false || !flock($turn, LOCK_EX)) return false;
    return $turn;
}

/** Written aside and renamed, so nobody reads half a file. */
function save(string $file, string $text): bool {
    $aside = $file . '.' . bin2hex(random_bytes(6)) . '.new';
    if (@file_put_contents($aside, $text) === strlen($text) && @rename($aside, $file)) return true;
    @unlink($aside);
    return false;
}

function read_json(string $file): ?array {
    $text = @file_get_contents($file);
    $j = $text === false ? null : json_decode($text, true);
    return is_array($j) ? $j : null;
}

function empty_box(string $dir): void {
    foreach (scandir($dir) ?: [] as $f) {
        if ($f !== '.' && $f !== '..') @unlink("$dir/$f");
    }
}

function remove_box(string $dir): void {
    // The lock goes last: whoever waits for it finds no meta.json then.
    @unlink("$dir/meta.json");
    empty_box($dir);
    @rmdir($dir);
}

/** Each box's folder with its meta.json. */
function boxes(): array {
    $all = [];
    foreach (glob(DATA . '/boxes/*', GLOB_ONLYDIR) ?: [] as $dir) {
        $meta = read_json("$dir/meta.json");
        if ($meta !== null) $all[$dir] = $meta;
    }
    return $all;
}

// ---- what the app asks ----

function given(string $header, string $pattern): string {
    $value = $_SERVER['HTTP_X_ARION_' . $header] ?? '';
    if (!is_string($value) || !preg_match($pattern, $value)) answer(400, 'bad');
    return $value;
}

function folder_of(string $box): string {
    return DATA . '/boxes/' . hash('sha256', $box);
}

function new_meta(string $key, string $person, string $label, int $n): array {
    return ['auth' => hash('sha256', $key), 'person' => $person, 'label' => $label, 'made' => time(), 'used' => time(), 'n' => $n, 'docs' => new stdClass()];
}

function put_meta(string $dir, array $meta): void {
    if (($meta['docs'] ?? []) === []) $meta['docs'] = new stdClass();
    if (!save("$dir/meta.json", json_encode($meta, JSON_INVALID_UTF8_SUBSTITUTE))) answer(500, 'save');
}

function api(string $do): void {
    header('X-Arion-Sync: 1');
    if ($_SERVER['REQUEST_METHOD'] !== 'POST') answer(405, 'post');
    if ($do === 'hello') answer(200, json_encode(['arion-sync' => 1, 'largest' => largest()]), 'application/json');
    prepare();
    $box = given('BOX', '~^[a-f0-9]{64}$~D');
    $key = given('KEY', '~^[a-f0-9]{64}$~D');
    $dir = folder_of($box);

    if ($do === 'join') {
        $turn = lock(DATA . '/lock');
        if ($turn === false) answer(500, 'save');
        $meta = read_json("$dir/meta.json");
        // Asked again because the answer got lost: it is yours already.
        if ($meta !== null) answer(hash_equals($meta['auth'], hash('sha256', $key)) ? 200 : 403, 'joined');
        $invite = strtoupper(preg_replace('~[^A-Za-z0-9]~', '', (string) ($_SERVER['HTTP_X_ARION_INVITE'] ?? '')));
        $invites = read_json(DATA . '/invites.json') ?? [];
        $hash = hash('sha256', $invite);
        if (!isset($invites[$hash])) answer(403, 'invite');
        if (!is_dir($dir) && !@mkdir($dir, 0700)) answer(500, 'save');
        put_meta($dir, new_meta($key, bin2hex(random_bytes(8)), (string) $invites[$hash]['label'], 0));
        unset($invites[$hash]);
        if (!save(DATA . '/invites.json', json_encode($invites ?: new stdClass(), JSON_INVALID_UTF8_SUBSTITUTE))) {
            remove_box($dir);
            answer(500, 'save');
        }
        answer(200, 'joined');
    }

    // Looked at before anything is made or locked for a stranger.
    $meta = read_json("$dir/meta.json");
    if ($meta === null || !hash_equals((string) $meta['auth'], hash('sha256', $key))) answer(404, 'box');
    $name = '';
    if (in_array($do, ['get', 'put', 'delete'], true)) {
        $name = $_GET['name'] ?? '';
        if (!is_string($name) || !preg_match('~^[dp][a-f0-9]{40}$~D', $name)) answer(400, 'bad');
    }
    // Read before the lock: a slow sender doesn't hold up the others.
    $body = '';
    if (in_array($do, ['put', 'sibling', 'close'], true)) {
        $most = largest();
        if ((int) ($_SERVER['CONTENT_LENGTH'] ?? 0) > $most) answer(413, 'large');
        $body = (string) file_get_contents('php://input', false, null, 0, $most + 1);
        if (strlen($body) > $most) answer(413, 'large');
        // Cut off on the way.
        if (isset($_SERVER['CONTENT_LENGTH']) && strlen($body) !== (int) $_SERVER['CONTENT_LENGTH']) answer(400, 'bad');
    }

    $turn = lock("$dir/lock");
    $meta = read_json("$dir/meta.json");
    if ($turn === false || $meta === null) answer(404, 'box');
    if (isset($meta['closed'])) answer(410, (string) $meta['notes'], 'application/json');
    $docs = (array) $meta['docs'];

    switch ($do) {
        case 'list':
            if ($meta['used'] < time() - 3600) {
                $meta['used'] = time();
                put_meta($dir, $meta);
            }
            $list = [];
            foreach ($docs as $k => $d) $list[$k] = ['v' => $d['v'], 'size' => $d['size'], 'age' => max(0, time() - $d['at'])];
            answer(200, json_encode(['n' => $meta['n'], 'largest' => largest(), 'docs' => $list ?: new stdClass()]), 'application/json');

        case 'get':
            if (!isset($docs[$name])) answer(404, 'doc');
            $file = @fopen("$dir/$name-{$docs[$name]['v']}", 'rb');
            if ($file === false) answer(404, 'doc');
            // Open, so it can be replaced meanwhile.
            flock($turn, LOCK_UN);
            header('X-Arion-Version: ' . $docs[$name]['v']);
            header('Content-Type: application/octet-stream');
            header('Content-Length: ' . $docs[$name]['size']);
            fpassthru($file);
            exit;

        case 'put':
            if (($docs[$name]['v'] ?? 0) !== (int) ($_GET['v'] ?? -1)) answer(409, 'changed');
            $taken = strlen($body) - ($docs[$name]['size'] ?? 0);
            foreach ($docs as $d) $taken += $d['size'];
            if ($taken > ROOM || !isset($docs[$name]) && count($docs) >= DOCS) answer(507, 'full');
            $old = $docs[$name]['v'] ?? null;
            $v = ++$meta['n'];
            if (@file_put_contents("$dir/$name-$v", $body) !== strlen($body)) {
                @unlink("$dir/$name-$v");
                answer(507, 'full');
            }
            $docs[$name] = ['v' => $v, 'size' => strlen($body), 'at' => time()];
            $meta['docs'] = $docs;
            $meta['used'] = time();
            put_meta($dir, $meta);
            if ($old !== null) @unlink("$dir/$name-$old");
            answer(200, (string) $v);

        case 'delete':
            if (!isset($docs[$name])) answer(200, 'gone');
            if ($docs[$name]['v'] !== (int) ($_GET['v'] ?? -1)) answer(409, 'changed');
            $old = $docs[$name]['v'];
            unset($docs[$name]);
            $meta['n']++;
            $meta['docs'] = $docs;
            put_meta($dir, $meta);
            @unlink("$dir/$name-$old");
            answer(200, 'gone');

        // A device is taken out: the others move to a new box, which is
        // filled first, and then the old one is closed.
        case 'sibling':
            $j = json_decode($body, true);
            $next = $j['box'] ?? '';
            $nextKey = $j['key'] ?? '';
            // Which device is at it: two can be at the same time.
            $by = $j['by'] ?? '';
            if (!is_string($by) || !preg_match('~^[a-f0-9]{64}$~D', $by)) answer(400, 'bad');
            if (!is_string($next) || !is_string($nextKey) || !preg_match('~^[a-f0-9]{64}$~D', $next) || !preg_match('~^[a-f0-9]{64}$~D', $nextKey)) answer(400, 'bad');
            $there = folder_of($next);
            if (is_dir($there)) answer(409, 'changed');
            $begun = pending_of($meta);
            // Its own that it never finished, and those others left lying.
            foreach ($begun as $who => $folder) {
                $m = read_json(DATA . "/boxes/$folder/meta.json");
                if ($who !== $by && $m !== null && $m['made'] > time() - 86400) continue;
                drop_pending($folder);
                unset($begun[$who]);
            }
            if (!@mkdir($there, 0700)) answer(500, 'save');
            $fresh = new_meta($nextKey, $meta['person'], $meta['label'], $meta['n']);
            $fresh['pending'] = true;
            put_meta($there, $fresh);
            $begun[$by] = basename($there);
            $meta['next'] = $begun;
            put_meta($dir, $meta);
            answer(200, (string) $meta['n']);

        case 'close':
            // Something was still saved here: it has to be taken along first.
            if ($meta['n'] !== (int) ($_GET['v'] ?? -1)) answer(409, 'changed');
            $j = json_decode($body, true);
            $begun = pending_of($meta);
            // Only the box the asking device has filled.
            $folder = $begun[$j['by'] ?? ''] ?? '-';
            $there = DATA . '/boxes/' . $folder;
            $next = read_json("$there/meta.json");
            if ($next === null || !isset($j['notes']) || !hash_equals($folder, (string) ($j['next'] ?? ''))) answer(400, 'bad');
            unset($next['pending']);
            put_meta($there, $next);
            unset($meta['next']);
            $meta['docs'] = [];
            $meta['closed'] = time();
            $meta['notes'] = json_encode(['notes' => $j['notes']]);
            put_meta($dir, $meta);
            foreach ($docs as $k => $d) @unlink("$dir/$k-{$d['v']}");
            foreach ($begun as $other) {
                if ($other !== $folder) drop_pending($other);
            }
            foreach (boxes() as $other => $m) {
                if (isset($m['closed']) && $m['closed'] < time() - CLOSED_FOR) remove_box($other);
            }
            answer(200, 'closed');

        case 'erase':
            flock($turn, LOCK_UN);
            remove_person((string) $meta['person']);
            answer(200, 'gone');
    }
    answer(400, 'bad');
}

/** The boxes being filled to take the place of this one: device => folder. */
function pending_of(array $meta): array {
    return is_array($meta['next'] ?? null) ? $meta['next'] : [];
}

/** Waits for what is just being saved there. */
function drop_pending(string $folder): void {
    $dir = DATA . '/boxes/' . $folder;
    if (!is_dir($dir)) return;
    $turn = lock("$dir/lock");
    remove_box($dir);
}

/** All of somebody's boxes, those closed earlier included. */
function remove_person(string $person): void {
    foreach (boxes() as $dir => $meta) {
        if ($meta['person'] === $person) {
            $turn = lock("$dir/lock");
            remove_box($dir);
        }
    }
}

// ---- the page for whoever runs the server ----

function h(string $s): string {
    return htmlspecialchars($s, ENT_QUOTES);
}

function size(int $bytes): string {
    return $bytes < 1000 * 1000 ? max(1, (int) round($bytes / 1000)) . ' KB' : round($bytes / 1000 / 1000, 1) . ' MB';
}

function page(string $body): void {
    header("Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'");
    answer(200, '<!DOCTYPE html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width"><meta name="robots" content="noindex"><title>Arion sync server</title><style>'
        . ':root{color-scheme:light dark}body{font:16px/1.5 system-ui,sans-serif;max-width:640px;margin:0 auto;padding:24px}h1{font-size:24px}h2{font-size:18px;margin-top:32px}'
        . 'input,button{font:inherit;padding:8px 12px;max-width:100%;box-sizing:border-box}li{margin:12px 0}ul{padding-left:20px}form{display:inline}code{font-size:20px;font-weight:700;overflow-wrap:anywhere}.box{border:1px solid #8888;border-radius:8px;padding:16px}.small{opacity:.7;font-size:14px}</style>'
        . '<h1>Arion sync server</h1>' . $body . '</html>', 'text/html; charset=utf-8');
}

/** Ten wrong passwords in a quarter of an hour, then this address waits. */
function may_try(bool $wrong): bool {
    $turn = lock(DATA . '/lock');
    $tries = read_json(DATA . '/tries.json') ?? [];
    if (($tries['at'] ?? 0) < time() - 900) $tries = ['at' => time(), 'salt' => bin2hex(random_bytes(16)), 'from' => []];
    $address = (string) @inet_pton($_SERVER['REMOTE_ADDR'] ?? '');
    if (strlen($address) === 16) $address = substr($address, 0, 8);
    $who = substr(hash_hmac('sha256', $address, $tries['salt']), 0, 16);
    if ($wrong) {
        $tries['from'][$who] = ($tries['from'][$who] ?? 0) + 1;
        save(DATA . '/tries.json', json_encode($tries));
    }
    return ($tries['from'][$who] ?? 0) < 10 && array_sum($tries['from']) < 300;
}

function admin(string $password): void {
    if (strlen($password) < 10) {
        page('<p>Almost there: open <b>config.php</b>, set a password of at least 10 characters and upload it again. Then reload this page.</p>');
    }
    prepare();
    $https = ($_SERVER['HTTPS'] ?? '') !== '' && $_SERVER['HTTPS'] !== 'off' || ($_SERVER['HTTP_X_FORWARDED_PROTO'] ?? '') === 'https';
    session_name('arion_sync');
    session_set_cookie_params(['lifetime' => 0, 'path' => '/', 'secure' => $https, 'httponly' => true, 'samesite' => 'Strict']);
    session_start();
    // Changing the password signs everybody out.
    $mark = hash('sha256', 'arion|' . $password);
    $post = $_SERVER['REQUEST_METHOD'] === 'POST';
    $field = static function (string $name): string {
        return is_string($_POST[$name] ?? null) ? trim($_POST[$name]) : '';
    };
    if (!hash_equals($mark, (string) ($_SESSION['in'] ?? ''))) {
        $note = '';
        if ($post) {
            if (!may_try(false)) {
                $note = '<p>Too many wrong passwords. Try again in 15 minutes.</p>';
            } elseif (is_string($_POST['password'] ?? null) && hash_equals($password, $_POST['password'])) {
                session_regenerate_id(true);
                $_SESSION['in'] = $mark;
                $_SESSION['form'] = bin2hex(random_bytes(16));
                header('Location: ?', true, 303);
                exit;
            } else {
                may_try(true);
                $note = '<p>Wrong password.</p>';
            }
        }
        page($note . '<form method="post"><p><label>Password<br><input type="password" name="password" autofocus autocomplete="current-password"></label></p><button>Sign in</button></form>');
    }
    $form = '<input type="hidden" name="form" value="' . h($_SESSION['form']) . '">';
    if ($post && hash_equals($_SESSION['form'], $field('form'))) {
        $turn = lock(DATA . '/lock');
        $invites = read_json(DATA . '/invites.json') ?? [];
        $save = static function (array $invites): void {
            if (!save(DATA . '/invites.json', json_encode($invites ?: new stdClass(), JSON_INVALID_UTF8_SUBSTITUTE))) answer(500, 'Could not save');
        };
        switch ($field('do')) {
            case 'invite':
                // Without letters and digits that look alike.
                $letters = '23456789ABCDEFGHJKMNPQRSTUVWXYZ';
                $code = '';
                for ($i = 0; $i < 16; $i++) $code .= $letters[random_int(0, strlen($letters) - 1)];
                $label = function_exists('mb_substr') ? mb_substr($field('label'), 0, 60) : substr($field('label'), 0, 60);
                $invites[hash('sha256', $code)] = ['label' => $label, 'made' => time()];
                $save($invites);
                $_SESSION['new'] = implode('-', str_split($code, 4));
                break;
            case 'withdraw':
                unset($invites[$field('id')]);
                $save($invites);
                break;
            case 'remove':
                remove_person($field('id'));
                break;
            case 'out':
                $_SESSION = [];
                session_destroy();
                break;
        }
        header('Location: ?', true, 303);
        exit;
    }

    $out = '';
    if (isset($_SESSION['new'])) {
        $address = ($https ? 'https://' : 'http://') . ($_SERVER['HTTP_HOST'] ?? '') . strtok($_SERVER['REQUEST_URI'] ?? '/', '?');
        $out .= '<div class="box"><p>New invite code. It is shown only this once and works for one person:</p><p><code>' . h($_SESSION['new']) . '</code></p>'
            . '<p>In Arion: open Sync in your library, then “Use a server”. The address is<br><b>' . h($address) . '</b></p></div>';
        unset($_SESSION['new']);
    }
    $out .= '<h2>Invite somebody</h2><p>Each person needs one code, for their first device. Their other devices join through that one.</p>'
        . '<form method="post">' . $form . '<input type="hidden" name="do" value="invite"><input name="label" maxlength="60" placeholder="Name, for you to remember" required> <button>Make a code</button></form>';
    $invites = read_json(DATA . '/invites.json') ?? [];
    if ($invites !== []) {
        $out .= '<h2>Open invites</h2><ul>';
        foreach ($invites as $id => $i) {
            $out .= '<li>' . h((string) $i['label']) . ' <span class="small">from ' . date('Y-m-d', $i['made']) . '</span> <form method="post">' . $form
                . '<input type="hidden" name="do" value="withdraw"><input type="hidden" name="id" value="' . h((string) $id) . '"><button>Withdraw</button></form></li>';
        }
        $out .= '</ul>';
    }
    $people = '';
    foreach (boxes() as $meta) {
        if (isset($meta['closed']) || isset($meta['pending'])) continue;
        $used = array_sum(array_column((array) $meta['docs'], 'size'));
        $people .= '<li><b>' . h((string) $meta['label']) . '</b><br><span class="small">' . size($used) . ' of ' . size(ROOM) . ', last used ' . date('Y-m-d', $meta['used']) . '</span><br>'
            . '<form method="post">' . $form . '<input type="hidden" name="do" value="remove"><input type="hidden" name="id" value="' . h((string) $meta['person']) . '">'
            . '<label class="small"><input type="checkbox" required> Delete the copy on this server. Their devices keep everything.</label> <button>Remove</button></form></li>';
    }
    if ($people !== '') $out .= '<h2>People</h2><ul>' . $people . '</ul>';
    if (!$https) $out .= '<p class="small">This page isn’t encrypted (no https). Arion only accepts that for a server in your own network.</p>';
    page($out . '<p><form method="post">' . $form . '<input type="hidden" name="do" value="out"><button>Sign out</button></form></p>');
}

if (isset($_GET['do'])) api(is_string($_GET['do']) ? $_GET['do'] : '');
admin((string) $config['password']);
