"""Swaps in audio libraries that have the filters Arion needs.

media_kit ships libmpv with only an equalizer filter, so "Normalize volume"
(which measures songs with ebur128) can't work with it. Run after `flutter pub get` and
before building:

    python3 tool/audio_libs.py macos
    python3 tool/audio_libs.py ios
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
MACOS_SHA256 = '56b83f14b795a9c7557f5469ea1903e53c94380bd8631180c47de33134397731'
IOS_SHA256 = 'ad9c9468814b9f04c5418fcfb75f7f65bf8e4b7746c082eb5ac078a0518bf4f8'


WINDOWS_SHA256 = '9f7cb0c52e4e1297aa5ab2e33fe59273b81646a8d93b9361042d8d4c875d3af5'


def package(name):
    config = pathlib.Path('.dart_tool/package_config.json').resolve()
    for p in json.loads(config.read_text())['packages']:
        if p['name'] == name:
            root = urllib.parse.urljoin(config.as_uri(), p['rootUri'] + '/')
            return pathlib.Path(urllib.request.url2pathname(urllib.parse.urlparse(root).path))
    sys.exit(f'{name} not found; run flutter pub get first')


def macos():
    darwin('macos', MACOS_SHA256)


def ios():
    darwin('ios', IOS_SHA256)


def darwin(system, sha256):
    folder = package(f'media_kit_libs_{system}_audio') / system
    makefile = folder / 'Makefile'
    text = makefile.read_text().replace('audio-default', 'audio-encodersgpl')
    text, n = re.subn(r'(MPV_XCFRAMEWORKS_SHA256SUM=)\w*', r'\g<1>' + sha256, text)
    assert n == 1 and 'audio-encodersgpl' in text, 'media_kit changed its Makefile'
    makefile.write_text(text)
    # Anything fetched before would be used instead.
    for old in ('.cache', 'Frameworks'):
        shutil.rmtree(folder / old, ignore_errors=True)


def windows():
    # media_kit's builds for Windows, audio and video, leave ebur128 out. These
    # are the full builds that mpv.io links to for Windows.
    url = ('https://github.com/shinchiro/mpv-winbuild-cmake/releases/download/20261210/'
           'mpv-dev-x86_64-20261210-git-afd386480c.7z')
    data = urllib.request.urlopen(url).read()
    assert hashlib.sha256(data).hexdigest() == WINDOWS_SHA256, 'the Windows library is not the one expected'
    folder = package('media_kit_libs_windows_audio') / 'windows'
    archive = (folder / url.rsplit('/', 1)[1]).resolve()
    archive.write_bytes(data)
    cmake = folder / 'CMakeLists.txt'
    text = cmake.read_text(encoding='utf-8')
    for pattern, new in [
        (r'(set\(LIBMPV ")[^"]*', archive.name),
        (r'(set\(LIBMPV_URL ")[^"]*', archive.as_uri()),
        (r'(set\(LIBMPV_MD5 ")[^"]*', hashlib.md5(data).hexdigest()),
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
    {'macos': macos, 'ios': ios, 'windows': windows, 'android': android}[sys.argv[1]](*sys.argv[2:])
