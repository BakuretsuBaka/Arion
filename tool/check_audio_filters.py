"""Plays a quiet tone through a libmpv with Arion's audio filters.

    python3 tool/check_audio_filters.py <libmpv, or Arion.app/Contents/Frameworks>
    python3 tool/check_audio_filters.py --names <libmpv.so for another CPU>

The graphs below are the ones audioFilterGraph() builds (lib/services/player.dart;
test/offline_playback_test.dart holds both to the same text).
"""

import ctypes
import glob
import math
import os
import struct
import sys
import tempfile
import wave

EQ = 'format=format=floatp:srate=48000,lavfi=[equalizer=f=230:t=o:w=1.5:g=12]'
# lib/services/loudness.dart measures songs with this one, and asks the filter
# for its figures: log lines only reach one player in a process.
# "verbose", not "quiet", which ffmpeg before 6 (Ubuntu 22.04) refuses.
# A remix in Audio Lab: higher by four semitones, more bass, and reverb.
REMIX = ('format=format=floatp:srate=48000,lavfi=[asetpts=PTS*1.259921,asetrate=60476,aresample=48000,atempo=0.793701,'
         'equalizer=f=100:t=o:w=2:g=6,aecho=0.750:0.9:35|56|85|124|179|253|352:0.250|0.181|0.131|0.095|0.069|0.050|0.036]')
NORMALIZE = '@meter:lavfi=[ebur128=peak=sample:metadata=1:framelog=verbose]'


class Event(ctypes.Structure):
    _fields_ = [('id', ctypes.c_int), ('error', ctypes.c_int), ('ud', ctypes.c_uint64), ('data', ctypes.c_void_p)]


class Log(ctypes.Structure):
    _fields_ = [('prefix', ctypes.c_char_p), ('level', ctypes.c_char_p), ('text', ctypes.c_char_p)]


def load(path):
    if os.path.isdir(path):  # the frameworks inside a macOS app
        libs = [f'{f}/{os.path.basename(f)[:-10]}' for f in glob.glob(f'{path}/*.framework')]
        mpv = next(l for l in libs if l.endswith('/Mpv'))
        for _ in range(len(libs)):  # in whatever order their dependencies allow
            for lib in libs:
                try:
                    ctypes.CDLL(lib, mode=ctypes.RTLD_GLOBAL)
                except OSError:
                    pass
        # Mpv leaves some subtitle symbols to be found only when used (never,
        # for audio), so it has to be loaded lazily, which ctypes won't do.
        libc = ctypes.CDLL(None)
        libc.dlopen.restype = ctypes.c_void_p
        libc.dlerror.restype = ctypes.c_char_p
        handle = libc.dlopen(mpv.encode(), os.RTLD_LAZY | os.RTLD_GLOBAL)
        if not handle:
            sys.exit(libc.dlerror().decode())
        return ctypes.CDLL(mpv, handle=handle)
    if os.name == 'nt':
        os.add_dll_directory(os.path.dirname(os.path.abspath(path)))
        return ctypes.CDLL(os.path.abspath(path), winmode=0)
    return ctypes.CDLL(path)


def tone(path, rate):
    with wave.open(path, 'wb') as w:
        w.setnchannels(2)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(b''.join(
            struct.pack('<hh', *(2 * [int(600 * math.sin(2 * math.pi * 230 * i / rate))])) for i in range(rate * 8)))


def level(path):
    data = open(path, 'rb').read()[44:]
    samples = struct.unpack(f'<{len(data) // 2}h', data[:len(data) // 2 * 2])
    return 20 * math.log10(max(1e-9, math.sqrt(sum(x * x for x in samples) / max(1, len(samples))) / 32768))


def get(mpv, h, name):
    value = mpv.mpv_get_property_string(h, name)
    if not value:
        return ''
    text = ctypes.string_at(value).decode(errors='replace')
    mpv.mpv_free(ctypes.c_void_p(value))
    return text


def play(mpv, source, out, graph, ask=None):
    """Plays [source] into [out]. Returns the errors logged, or, with [ask],
    that property as it is once the file has ended."""
    h = ctypes.c_void_p(mpv.mpv_create())
    options = [('config', 'no'), ('vo', 'null'), ('ao', 'pcm'), ('ao-pcm-file', out), ('audio-format', 's16'), ('audio-samplerate', '48000')]
    if ask:
        options.append(('keep-open', 'yes'))
    for k, v in options:
        mpv.mpv_set_option_string(h, k.encode(), v.encode())
    mpv.mpv_initialize(h)
    mpv.mpv_request_log_messages(h, b'error')
    if graph:
        mpv.mpv_set_property_string(h, b'af', graph.encode())
    mpv.mpv_command(h, (ctypes.c_char_p * 3)(b'loadfile', source.encode(), None))
    errors = []
    answer = ''
    for _ in range(200):
        event = mpv.mpv_wait_event(h, 0.1 if ask else 0.5).contents
        if event.id == 2:  # log message
            errors.append(ctypes.cast(event.data, ctypes.POINTER(Log)).contents.text.decode(errors='replace').strip())
        if event.id == 7:  # end of file
            break
        if ask and get(mpv, h, b'eof-reached') == 'yes':
            answer = get(mpv, h, ask)
            break
    mpv.mpv_terminate_destroy(h)
    return answer if ask else errors


def writes_flac(mpv, source):
    """Renders a remix into a file, as lib/services/remix_render.dart does."""
    h = ctypes.c_void_p(mpv.mpv_create())
    options = [('config', 'no'), ('vid', 'no'), ('o', 'render.flac'), ('oac', 'flac'), ('audio-format', 's16'),
               ('speed', '1.25'), ('audio-pitch-correction', 'no'), ('start', '1'), ('end', '6'),
               ('af', 'format=format=floatp:srate=48000,lavfi=[afade=t=in:st=1.000:d=1.000,afade=t=out:st=5.000:d=1.000]')]
    for k, v in options:
        mpv.mpv_set_option_string(h, k.encode(), v.encode())
    mpv.mpv_initialize(h)
    mpv.mpv_command(h, (ctypes.c_char_p * 3)(b'loadfile', source.encode(), None))
    for _ in range(100):
        if mpv.mpv_wait_event(h, 0.5).contents.id == 7:  # end of file
            break
    mpv.mpv_terminate_destroy(h)
    data = open('render.flac', 'rb').read() if os.path.exists('render.flac') else b''
    return data[:4] == b'fLaC' and len(data) > 1000


def main():
    if sys.argv[1] == '--names':
        data = open(sys.argv[2], 'rb').read()
        missing = [n for n in (b'ebur128', b'equalizer', b'asetpts', b'asetrate', b'atempo', b'aecho', b'afade') if n not in data]
        sys.exit(f'missing filters: {missing}' if missing else 0)
    mpv = load(sys.argv[1])
    mpv.mpv_create.restype = ctypes.c_void_p
    mpv.mpv_get_property_string.restype = ctypes.c_void_p
    mpv.mpv_get_property_string.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
    mpv.mpv_wait_event.restype = ctypes.POINTER(Event)
    mpv.mpv_wait_event.argtypes = [ctypes.c_void_p, ctypes.c_double]
    failed = False
    os.chdir(tempfile.mkdtemp())
    for rate in (44100, 22050):
        tone('tone.wav', rate)
        results = {}
        for name, graph in [('off', ''), ('equalizer', EQ)]:
            out = f'{name}.wav'
            if os.path.exists(out):
                os.remove(out)
            errors = play(mpv, 'tone.wav', out, graph)
            results[name] = level(out) if os.path.exists(out) and os.path.getsize(out) > 44 else -999
            print(f'{rate} Hz {name:10} {results[name]:7.1f} dBFS', *errors[:4], sep='\n    ' if errors else ' ')
        out = 'remix.wav'
        errors = play(mpv, 'tone.wav', out, REMIX)
        remixed = level(out) if os.path.exists(out) and os.path.getsize(out) > 44 else -999
        print(f'{rate} Hz remix      {remixed:7.1f} dBFS', *errors[:4])
        failed |= bool(errors) or remixed < -60
        os.remove(out)
        # The tone is far quieter than the target, and +12 dB sits right on it.
        failed |= not results['equalizer'] - results['off'] > 9
        figures = play(mpv, 'tone.wav', 'measure.wav', NORMALIZE, b'af-metadata/meter')
        print(f'{rate} Hz measure   ', figures or 'nothing')
        failed |= 'lavfi.r128.I' not in figures or 'lavfi.r128.sample_peak' not in figures
    written = writes_flac(mpv, 'tone.wav')
    print('writes FLAC', written)
    failed |= not written
    sys.exit('the audio filters do not work' if failed else 0)


main()
