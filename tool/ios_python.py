#!/usr/bin/env python3
"""Puts the Python that runs yt-dlp on iOS into the iOS project: the
interpreter into ios/Python.xcframework, the packages into
ios/python/app_packages. Everything is pinned and checked."""
import hashlib
import io
import json
import shutil
import subprocess
import sys
import tarfile
import urllib.request
import zipfile
from pathlib import Path

IOS = Path(__file__).resolve().parent.parent / 'ios'
SUPPORT = 'https://github.com/beeware/Python-Apple-support/releases/download/3.13-b20/Python-3.13-iOS-support.b20.tar.gz'
SUPPORT_SHA256 = '817b564fc4cc89be39ae1b165c8e1840efcbbfa3dfdd4e66dc2937319ce229a5'
PACKAGES = {
    'yt-dlp': '2026.12.12',
    'yt-dlp-ejs': '0.9.0',
    # Solves YouTube's JavaScript with the system's WebKit.
    'yt-dlp-apple-webkit-jsi': '0.1.1',
    'certifi': '2026.11.20',
}


def get(url):
    with urllib.request.urlopen(url, timeout=120) as response:
        return response.read()


def check(data, digest, name):
    if hashlib.sha256(data).hexdigest() != digest:
        sys.exit(f'{name} does not match its checksum')


def main():
    support = get(SUPPORT)
    check(support, SUPPORT_SHA256, 'the Python support package')
    shutil.rmtree(IOS / 'Python.xcframework', ignore_errors=True)
    # The system's tar keeps the symlinks a framework is made of.
    archive = IOS / 'python-support.tar.gz'
    archive.write_bytes(support)
    subprocess.run(['tar', '-xzf', archive, '-C', IOS, 'Python.xcframework'], check=True)
    archive.unlink()

    packages = IOS / 'python' / 'app_packages'
    shutil.rmtree(packages, ignore_errors=True)
    for name, version in PACKAGES.items():
        info = json.loads(get(f'https://pypi.org/pypi/{name}/{version}/json'))
        wheel = next(f for f in info['urls'] if f['filename'].endswith('-py3-none-any.whl'))
        data = get(wheel['url'])
        check(data, wheel['digests']['sha256'], name)
        zipfile.ZipFile(io.BytesIO(data)).extractall(packages)

    # Compiled ahead: nothing can be written beside them in the app, so
    # yt-dlp would be compiled again at every start. Only a 3.13 can do it.
    if sys.version_info[:2] == (3, 13):
        import compileall
        import py_compile
        # The standard library too, which is inside the framework.
        for folder in (packages, IOS / 'python' / 'app', IOS / 'Python.xcframework'):
            compileall.compile_dir(folder, quiet=2, invalidation_mode=py_compile.PycInvalidationMode.UNCHECKED_HASH)
    else:
        print('Not Python 3.13: the packages are left uncompiled')


if __name__ == '__main__':
    main()
