"""Offline signal diagnostics on the approved RECAL-64 pair. No recognition or playback."""

import argparse
import array
import hashlib
import io
import json
import math
from pathlib import Path
import resource
import sys
import time
import wave

sys.path.insert(0, str(Path(__file__).resolve().parent))
from verify_audio_replay import ordered

RATE = 16000
PINS = {
    "included.wav": "fbbf02b0d1dddfad4856a381edf0512bfc977491faeb3dbdf780a986837bf2f9",
    "allowed.wav": "587a006f5273aace5b3232d0b0b7c1996ac20ee9d0168c77f8f6adb104765264",
    "control.wav": "60decd46859acd1d167bf1ae7272e7bd2b6803dc00d46ae0001b8535d8aec584",
}


def dot(a, b):
    return math.fsum(x * y for x, y in zip(a, b))


def track(path):
    if path.resolve(strict=True) != path or not path.is_file() or path.stat().st_size > RATE * 40 + 4096:
        raise ValueError("Expected a direct synthetic fixture path")
    data = path.read_bytes()
    if hashlib.sha256(data).hexdigest() != PINS[path.name]:
        raise ValueError("Unexpected synthetic fixture")
    with wave.open(io.BytesIO(data)) as f:
        if f.getparams()[:3] != (1, 2, RATE):
            raise ValueError("Expected mono 16 kHz PCM16")
        pcm = array.array("h", f.readframes(f.getnframes()))
    if sys.byteorder != "little":
        pcm.byteswap()
    length = 3 * RATE // 4
    if len(pcm) < 4 * length:
        raise ValueError("Short fixture")
    out = []
    for i in range(4):
        start = (len(pcm) - length) * i // 3
        part = pcm[start:start + length]
        scale = 0.025 / math.sqrt(dot(part, part) / length)
        out.extend([0.0] * 1600 + [x * scale for x in part] + [0.0] * 2400)
    return tuple(out)


def lagged(samples, ms):
    offset = ms * 16
    return (0.0,) * offset + samples[:len(samples) - offset]


def mix(a, b, gain):
    return tuple(x + gain * y for x, y in zip(a, b))


def estimate(mic, reference):
    if reference is None:
        return mic, None, None
    if not any(reference):
        return mic, None, None
    coarse = reference[::4]
    observed = mic[::4]
    peaks = [dot(observed[i * 4:], coarse) for i in range(151)]
    delay = max(range(len(peaks)), key=lambda i: abs(peaks[i]))
    aligned = lagged(reference, delay)
    power = dot(aligned, aligned)
    if not power:
        return mic, None, None
    gain = dot(mic, aligned) / power
    return mix(mic, aligned, -gain), delay, round(gain, 4)


def cases(local, playback, nearby):
    silence = (0.0,) * len(local)
    yield "mic_only", local, silence, None
    yield "quiet", local, playback, 0.06
    yield "loud", local, playback, 1.2
    yield "reflection", local, playback, 0.45
    yield "no_reference", local, playback, 0.45
    yield "nearby", mix(local, nearby, 0.6), playback, 0.45
    bed = tuple(math.sin(2 * math.pi * 220 * i / RATE) * 0.012 for i in range(len(local)))
    yield "lyrics_proxy", local, mix(playback, bed, 1), 0.45
    yield "unrelated_reference", local, playback, 0.0
    yield "same_signal", lagged(playback, 72), playback, 0.45


def compare(name, target, playback, gain):
    delay = 20 if name == "quiet" else 140 if name == "loud" else 72
    echo = lagged(playback, delay)
    if name == "reflection":
        echo = mix(echo, lagged(playback, 119), 0.4)
    mic = mix(target, echo, gain or 0)
    if max(map(abs, mic)) >= 1:
        raise ValueError("Mixture exceeds PCM range")
    reference = None if name in ("mic_only", "no_reference") else playback

    def relative_error(output):
        error = mix(output, target, -1)
        return round(math.sqrt(dot(error, error) / dot(target, target)), 5)

    start, cpu = time.perf_counter(), time.process_time()
    result, lag, fitted = estimate(mic, reference)
    cpu_ms = round(1000 * (time.process_time() - cpu), 2)
    elapsed_ms = round(1000 * (time.perf_counter() - start), 2)
    return dict(case=name, echo_ms=delay if gain else None, echo_gain=gain, fit_ms=lag,
                fit_gain=fitted, raw_error=relative_error(mic), fit_error=relative_error(result),
                cpu_ms=cpu_ms, elapsed_ms=elapsed_ms)


def deduplicate(mic, playback):
    return [token for token, at in mic if not any(
        word == token and 0 <= at - start <= 150 for word, start in playback
    )]


def token_control():
    playback = [(i, 200 * i) for i in range(8)]
    observed = [(token, start + 90) for token, start in playback]
    retained = deduplicate(observed, playback)
    return dict(constructed_only=True, echo_left=len(retained),
                genuine_repeat_kept=ordered(list(range(8)), retained),
                original_count=len(observed))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    args = parser.parse_args()
    voices = [track(args.folder / name) for name in PINS]
    rows = [compare(*case) for case in cases(*voices)]
    print(json.dumps(dict(signal_only=rows, token_control=token_control(),
                          peak_rss_bytes=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
                          * (1 if sys.platform == "darwin" else 1024)),
                     allow_nan=False))


if __name__ == "__main__":
    main()
