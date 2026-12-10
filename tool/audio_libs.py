"""Swaps in audio libraries that have the filters Arion needs.

media_kit ships libmpv with only an equalizer filter, so "Normalize volume"
(loudnorm, aresample) can't work with it. Run after `flutter pub get` and
before building:

    python3 tool/audio_libs.py macos
    python tool/audio_libs.py windows
    python3 tool/audio_libs.py android <folder with the jars from build_android_audio.sh>

It edits the downloaded media_kit packages in the pub cache.
"""

import hashlib
import json
import pathlib
import re
import shutil
import sys
import urllib.parse
import urllib.request

# The macOS build with every filter, from the same release media_kit uses.
MACOS_SHA256 = ''


def package(name):
    config = pathlib.Path('.dart_tool/package_config.json').resolve()
    for p in json.loads(config.read_text())['packages']:
        if p['name'] == name:
            root = urllib.parse.urljoin(config.as_uri(), p['rootUri'] + '/')
            return pathlib.Path(urllib.request.url2pathname(urllib.parse.urlparse(root).path))
    sys.exit(f'{name} not found; run flutter pub get first')


def macos():
    folder = package('media_kit_libs_macos_audio') / 'macos'
    global MACOS_SHA256
    url = 'https://github.com/media-kit/libmpv-darwin-build/releases/download/v0.6.0/libmpv-xcframeworks_v0.6.0_macos-universal-audio-encodersgpl.tar.gz'
    MACOS_SHA256 = hashlib.sha256(urllib.request.urlopen(url).read()).hexdigest()
    print('MACOS_SHA256', MACOS_SHA256)
    makefile = folder / 'Makefile'
    text = makefile.read_text().replace('audio-default', 'audio-encodersgpl')
    text, n = re.subn(r'(MPV_XCFRAMEWORKS_SHA256SUM=)\w*', r'\g<1>' + MACOS_SHA256, text)
    assert n == 1 and 'audio-encodersgpl' in text, 'media_kit changed its Makefile'
    makefile.write_text(text)
    # Anything fetched before would be used instead.
    for old in ('.cache', 'Frameworks'):
        shutil.rmtree(folder / old, ignore_errors=True)


def windows():
    # media_kit's video build of libmpv: the same library with FFmpeg's filters.
    cmake = package('media_kit_libs_windows_audio') / 'windows' / 'CMakeLists.txt'
    text = cmake.read_text(encoding='utf-8')
    for pattern, new in [
        (r'(set\(LIBMPV ")[^"]*', 'mpv-dev-x86_64-20241021-git-0f78584.7z'),
        (r'(set\(LIBMPV_URL ")[^"]*', 'https://github.com/media-kit/libmpv-win32-video-cmake/releases/download/20241021/${LIBMPV}'),
        (r'(set\(LIBMPV_MD5 ")[^"]*', '6ecf18e85b093c3f7edb16f3ee6603f3'),
    ]:
        text, n = re.subn(pattern, lambda m: m[1] + new, text)
        assert n == 1, 'media_kit changed its CMakeLists.txt'
    cmake.write_text(text, encoding='utf-8')


def android(jars):
    gradle = package('media_kit_libs_android_audio') / 'android' / 'build.gradle'
    text = gradle.read_text()
    for abi in ('arm64-v8a', 'armeabi-v7a', 'x86_64', 'x86'):
        jar = (pathlib.Path(jars) / f'default-{abi}.jar').resolve()
        md5 = hashlib.md5(jar.read_bytes()).hexdigest()
        text, n = re.subn(
            rf'"url": "[^"]*/default-{abi}\.jar", "md5": "\w+"',
            lambda _: f'"url": "{jar.as_uri()}", "md5": "{md5}"',
            text,
        )
        assert n == 1, f'media_kit changed its build.gradle ({abi})'
    gradle.write_text(text)


if __name__ == '__main__':
    {'macos': macos, 'windows': windows, 'android': android}[sys.argv[1]](*sys.argv[2:])
