"""Runs yt-dlp inside Arion on iOS, where no other program can be started.

`handle` takes and returns JSON, and never raises: it answers
{"value": ...} or {"error": "..."}.
"""
import ctypes
import hashlib
import io
import json
import os
import shutil
import sys
import threading
import traceback
import urllib.request
import zipfile

_local = threading.local()
# The thread each call that can be cancelled runs on, by its id.
_calls = {}
_lock = threading.Lock()


class _Router(io.TextIOBase):
    """Gives each thread's output to the call running on it."""

    def __init__(self, name, fallback):
        self._name = name
        self._fallback = fallback

    encoding = 'utf-8'

    def writable(self):
        return True

    def write(self, text):
        target = getattr(_local, self._name, None)
        if target is None:
            target = self._fallback
        if target is not None:
            target.write(text)
        return len(text)

    def flush(self):
        pass


class Cancelled(BaseException):
    pass


sys.stdout = _Router('out', sys.__stdout__)
sys.stderr = _Router('err', sys.__stderr__)


def _version_key(text):
    return tuple(int(part) for part in text.split('.') if part.isdigit())


def _installed(folder):
    try:
        names = os.listdir(folder)
    except OSError:
        return None
    for name in names:
        if name.startswith('yt_dlp-') and name.endswith('.dist-info'):
            return name[len('yt_dlp-'):-len('.dist-info')]
    return None


# The downloaded version in use, which stays until the next start.
_running = None


def _setup(support):
    """An update downloaded earlier goes ahead of the copy in the app, unless
    a newer app has since brought a newer one."""
    bundled = next((_installed(p) for p in sys.path if _installed(p)), None)
    try:
        with open(os.path.join(support, 'current')) as f:
            updated = os.path.join(support, f.read().strip())
    except OSError:
        return
    version = _installed(updated)
    if version and (bundled is None or _version_key(version) > _version_key(bundled)):
        sys.path.insert(0, updated)
        global _running
        _running = os.path.basename(updated)


def _certificates():
    import certifi
    os.environ['SSL_CERT_FILE'] = certifi.where()


def _version():
    from yt_dlp.version import __version__
    return __version__


def _warm():
    """Loads what the first song needs, before one is asked for."""
    try:
        import yt_dlp
        yt_dlp.YoutubeDL({'quiet': True}).get_info_extractor('Youtube')
    except Exception:
        pass  # the first run says what is wrong


def _run(args, cache, process_id):
    import yt_dlp
    out, err = io.StringIO(), io.StringIO()
    _local.out, _local.err = out, err
    code = 0
    try:
        if process_id:
            with _lock:
                _calls[process_id] = threading.get_ident()
        try:
            yt_dlp.main(['--ignore-config', '--cache-dir', cache, *args])
        except SystemExit as e:
            code = e.code if isinstance(e.code, int) else (0 if e.code is None else 1)
            if isinstance(e.code, str):
                err.write('ERROR: ' + e.code)
    except Cancelled:
        return {'error': 'ERROR: Request cancelled'}
    finally:
        _local.out = _local.err = None
        if process_id:
            with _lock:
                _calls.pop(process_id, None)
    # As on Android: with --ignore-errors, one song that can't be had doesn't
    # lose the rest of a list.
    if code != 0 and not ('--ignore-errors' in args and out.getvalue().strip()):
        lines = err.getvalue().strip().split('\n')
        errors = [line for line in lines if line.startswith('ERROR')]
        return {'error': '\n'.join(errors or lines[-5:])}
    return {'value': out.getvalue()}


def _cancel(process_id):
    with _lock:
        ident = _calls.get(process_id)
        if ident is not None:
            ctypes.pythonapi.PyThreadState_SetAsyncExc(ctypes.c_ulong(ident), ctypes.py_object(Cancelled))
    return {'value': None}


def _json(url):
    with urllib.request.urlopen(url, timeout=30) as response:
        return json.load(response)


def _wheel(package, version, folder):
    """Downloads one pure-Python package and unpacks it into [folder], only
    when it matches the checksum PyPI publishes."""
    info = _json(f'https://pypi.org/pypi/{package}/{version}/json')
    for file in info['urls']:
        if file['filename'].endswith('-py3-none-any.whl'):
            with urllib.request.urlopen(file['url'], timeout=60) as response:
                data = response.read()
            if hashlib.sha256(data).hexdigest() != file['digests']['sha256']:
                raise ValueError(f'{package} does not match its checksum')
            zipfile.ZipFile(io.BytesIO(data)).extractall(folder)
            return info
    raise ValueError(f'{package} {version} has no package to install')


def _update(support):
    """Fetches a newer yt-dlp. It is used from the next start of Arion."""
    latest = _json('https://pypi.org/pypi/yt-dlp/json')['info']['version']
    have = _version()
    try:
        with open(os.path.join(support, 'current')) as f:
            waiting = f.read().strip()
    except OSError:
        waiting = ''
    if _version_key(latest) <= max(_version_key(have), _version_key(waiting)):
        return {'value': have}
    target = os.path.join(support, latest)
    staging = target + '.new'
    shutil.rmtree(staging, ignore_errors=True)
    info = _wheel('yt-dlp', latest, staging)
    # The solver scripts yt-dlp was made with.
    for requirement in info['info'].get('requires_dist') or []:
        if requirement.startswith('yt-dlp-ejs=='):
            _wheel('yt-dlp-ejs', requirement.split('==')[1].split(';')[0].strip(), staging)
            break
    shutil.rmtree(target, ignore_errors=True)
    os.rename(staging, target)
    with open(os.path.join(support, 'current.new'), 'w') as f:
        f.write(latest)
    os.replace(os.path.join(support, 'current.new'), os.path.join(support, 'current'))
    for name in os.listdir(support):
        if name not in (latest, 'current', _running):
            shutil.rmtree(os.path.join(support, name), ignore_errors=True)
    return {'value': have}


def handle(method, request):
    try:
        data = json.loads(request)
        if method == 'init':
            os.makedirs(data['support'], exist_ok=True)
            _setup(data['support'])
            _certificates()
            _warm()
            answer = {'value': _version()}
        elif method == 'run':
            answer = _run(data['args'], data['cache'], data.get('processId'))
        elif method == 'cancel':
            answer = _cancel(data.get('processId'))
        elif method == 'update':
            answer = _update(data['support'])
        else:
            answer = {'error': f'Unknown method {method}'}
    except BaseException as e:  # nothing may reach the app as a crash
        answer = {'error': ''.join(traceback.format_exception_only(type(e), e)).strip()}
    return json.dumps(answer)
