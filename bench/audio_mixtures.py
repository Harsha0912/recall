import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import resource
import subprocess
import sys
import tempfile
import time

for backend in ('OPENBLAS_NUM_THREADS', 'OMP_NUM_THREADS', 'VECLIB_MAXIMUM_THREADS', 'MKL_NUM_THREADS'):
    os.environ[backend] = '1'

sys.path.insert(0, str(Path(__file__).resolve().parent))
from voice_fixtures import PHRASES, RATE, read, save


def delayed(samples, lag):
    import numpy as np

    return np.pad(samples, (lag, 0))[:len(samples)]


def cancel(samples, playback):
    import numpy as np
    from scipy import signal

    if playback is None or not playback.any():
        return samples
    correlation = signal.correlate(samples, playback, method="fft")
    start = len(playback) - 1
    lag = int(np.argmax(np.abs(correlation[start:start + RATE // 4])))
    aligned = delayed(playback, lag)
    power = np.sum(aligned ** 2)
    peak = correlation[start + lag]
    if not power or abs(peak) < 0.1 * np.sqrt(power * np.sum(samples ** 2)):
        return samples
    return samples - aligned * (peak / power)


def multipath(samples, playback):
    import numpy as np
    from scipy import signal

    if playback is None or not playback.any():
        return samples
    residual = samples
    taps = []
    start = len(playback) - 1
    for _ in range(6):
        correlation = signal.correlate(residual, playback, method="fft")
        peaks = np.abs(correlation[start:start + RATE // 4])
        lag = int(np.argmax(peaks))
        aligned = delayed(playback, lag)
        scale = np.sqrt(np.sum(aligned ** 2) * np.sum(residual ** 2))
        threshold = 0.06 if taps else 0.15
        if not scale or peaks[lag] < threshold * scale:
            break
        taps.append(aligned)
        design = np.column_stack(taps)
        gains = np.linalg.lstsq(design, samples, rcond=None)[0]
        residual = samples - design @ gains
    return residual


def enhance(samples):
    import numpy as np
    from scipy import signal

    _, _, spectrum = signal.stft(samples, RATE, nperseg=512, noverlap=384)
    power = np.abs(spectrum) ** 2
    floor = np.percentile(power, 40, axis=1, keepdims=True)
    gain = np.maximum(0.08, 1 - 2 * floor / (power + 1e-12))
    _, audio = signal.istft(spectrum * gain, RATE, nperseg=512, noverlap=384)
    return audio[:len(samples)]


def music(size):
    import numpy as np

    t = np.arange(size) / RATE
    beat = np.floor(2 * t).astype(int)
    pitch = np.array([220, 330, 440, 392, 294, 349, 262, 330])[beat % 8]
    phase = np.cumsum(pitch) * (2 * np.pi / RATE)
    envelope = np.exp(-3 * (t % 0.5))
    return envelope * (np.sin(phase) + 0.5 * np.sin(phase * 1.5) + 0.3 * np.sin(phase * 3))


def mixtures(voices):
    import numpy as np

    def voice(name):
        pcm = np.frombuffer(read(voices / f"{name}.wav"), dtype="<i2").astype(float)
        return 0.4 * pcm / np.max(np.abs(pcm))

    local = voice("control")
    remote = voice("included")
    size = max(len(local), len(remote)) + RATE
    local = np.pad(local, (0, size - len(local)))
    remote = np.pad(remote, (0, size - len(remote)))
    bed = 0.1 * music(size)
    quiet = np.zeros(size)
    yield "clean", local, "control", None, ""
    yield "ambient_music", bed, "", None, ""
    yield "ambient_speech", local + bed, "control", None, ""
    yield "ambient_lyrics_proxy", remote + bed, "", None, ""
    yield "speaker_music", quiet, "", bed, ""
    yield "speaker_speech", local, "control", bed, ""
    yield "speaker_lyrics_proxy", local, "control", remote + bed, ""
    yield "call", quiet, "", remote, "included"
    yield "overlap", local, "control", remote, "included"
    podcast = voice("meeting")
    yield "podcast", np.zeros_like(podcast), "", podcast, "meeting"


def generate(voices, folder, extend_from=None):
    import numpy as np

    folder.mkdir(mode=0o700, parents=True)
    enhance(np.zeros(RATE))
    rows = []
    for case, local, wanted, playback, source in mixtures(voices):
        mic = local + np.random.default_rng(72).normal(0, 0.0003, len(local))
        if playback is not None:
            mic += 0.45 * delayed(playback, 1152) + 0.06 * delayed(playback, 1391)
        for variant in ("baseline", "echo", "enhance", "multipath"):
            for channel, samples, target in (("mic", mic, wanted), ("direct", playback, source)):
                if samples is None:
                    continue
                wall = time.perf_counter()
                cpu = time.process_time()
                output = samples
                if variant == "echo" and channel == "mic":
                    output = cancel(samples, playback)
                if variant == "multipath" and channel == "mic":
                    output = multipath(samples, playback)
                if variant == "enhance":
                    output = enhance(samples)
                cpu_ms = 1000 * (time.process_time() - cpu)
                wall_ms = 1000 * (time.perf_counter() - wall)
                if not np.isfinite(output).all() or np.max(np.abs(output)) >= 1:
                    raise ValueError(f"Invalid or clipped signal in {case} {channel} {variant}")
                pcm = np.rint(output * 32767).astype("<i2").tobytes()
                key = hashlib.sha256(pcm).hexdigest()
                path = folder / f"{key}.wav"
                if not path.exists():
                    save(path, pcm)
                rows.append(dict(case=case, channel=channel, variant=variant, target=target,
                                 key=key, seconds=len(output) / RATE,
                                 filter_wall_ms=wall_ms, filter_cpu_ms=cpu_ms))
    if extend_from:
        original = json.loads((extend_from / "manifest.json").read_text())
        existing = [r for r in rows if r["variant"] != "multipath"]
        for old, new in zip(original, existing, strict=True):
            for field in ("case", "channel", "variant", "target", "key", "seconds"):
                if old[field] != new[field]:
                    raise ValueError(f"Original mixture differs in {field}")
        rows = original + [r for r in rows if r["variant"] == "multipath"]
    (folder / "manifest.json").write_text(json.dumps(rows, indent=2))
    print(f"{len(rows)} rows, {len(set(row['key'] for row in rows))} distinct clips")


def child_cpu():
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    return usage.ru_utime + usage.ru_stime


def transcribe(folder, rows, cli, model, version, limit):
    if not model.is_dir() or not any(model.iterdir()):
        raise ValueError("Supply an existing local model directory")
    config = folder / "engine.json"
    identity = dict(cli=str(cli.resolve()), model=str(model.resolve()), version=version)
    if config.exists() and json.loads(config.read_text()) != identity:
        raise ValueError("Use a fresh folder for a different engine")
    config.write_text(json.dumps(identity))
    pending = [key for key in dict.fromkeys(row["key"] for row in rows)
               if not (folder / f"{key}.json").exists()]
    for key in pending[:limit]:
        with tempfile.TemporaryDirectory(dir=folder) as scratch:
            raw = Path(scratch) / "output.json"
            wall = time.perf_counter()
            cpu = child_cpu()
            with (Path(scratch) / "cli.log").open("wb") as log:
                subprocess.run([cli.resolve(), "transcribe", folder / f"{key}.wav",
                                "--model-version", version, "--local-model-dir", model, "--output-json", raw],
                               stdout=subprocess.DEVNULL, stderr=log,
                               check=True, timeout=180)
            cpu_ms = 1000 * (child_cpu() - cpu)
            wall_ms = 1000 * (time.perf_counter() - wall)
            text = json.loads(raw.read_text())["text"]
            if not isinstance(text, str):
                raise ValueError("Expected a transcript string")
            raw.write_text(json.dumps(dict(text=text, asr_wall_ms=wall_ms, asr_cpu_ms=cpu_ms)))
            raw.replace(folder / f"{key}.json")
    print(f"{len(pending) - len(pending[:limit])} clips remaining")


def words(text):
    return re.findall("[a-z0-9]+", text.lower().replace("'", "").replace("’", ""))


def matches(expected, heard):
    lengths = [0] * (len(heard) + 1)
    for word in expected:
        previous = lengths
        lengths = [0]
        for index, other in enumerate(heard):
            lengths.append(previous[index] + 1 if word == other else max(lengths[-1], previous[index + 1]))
    return lengths[-1]


def pairs(tokens):
    return set(zip(tokens, tokens[1:]))


def score(rows, results):
    heard = {(row["case"], row["variant"], row["channel"]): words(results[row["key"]]["text"])
             for row in rows}
    report = []
    for row in rows:
        case, variant, channel = row["case"], row["variant"], row["channel"]
        tokens = heard[case, variant, channel]
        expected = words(PHRASES[row["target"]]) if row["target"] else []
        kept = matches(expected, tokens)
        item = dict(case=case, channel=channel, variant=variant)
        for source, fields in ((row, ("seconds", "filter_wall_ms", "filter_cpu_ms")),
                               (results[row["key"]], ("asr_wall_ms", "asr_cpu_ms"))):
            for field in fields:
                if field in source:
                    item[field] = float(source[field])
        item.update(wanted_words=len(expected), retained_words=kept, false_words=len(tokens) - kept)
        if channel == "mic" and (case, variant, "direct") in heard:
            item["duplicate_hits"] = len(pairs(tokens) & pairs(heard[case, variant, "direct"]))
        report.append(item)
    return report


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="action", required=True)
    make = commands.add_parser("generate")
    make.add_argument("voices", type=Path)
    make.add_argument("folder", type=Path)
    make.add_argument("--extend-from", type=Path)
    run = commands.add_parser("transcribe")
    run.add_argument("folder", type=Path)
    run.add_argument("cli", type=Path)
    run.add_argument("model", type=Path)
    run.add_argument("version", choices=["v2", "v3"])
    run.add_argument("--limit", type=int)
    commands.add_parser("score").add_argument("folder", type=Path)
    args = parser.parse_args()
    folder = args.folder.resolve()
    if folder.is_relative_to(Path(__file__).resolve().parents[1]):
        parser.error("Keep mixtures outside the checkout")
    if args.action == "generate":
        return generate(args.voices, folder, args.extend_from)
    rows = json.loads((folder / "manifest.json").read_text())
    for key in {row["key"] for row in rows}:
        if not re.fullmatch("[0-9a-f]{64}", key):
            parser.error("Invalid clip digest")
        if hashlib.sha256(read(folder / f"{key}.wav")).hexdigest() != key:
            parser.error("Clip has changed since generation")
    if args.action == "transcribe":
        if args.limit is not None and args.limit < 1:
            parser.error("Provide a positive limit")
        return transcribe(folder, rows, args.cli, args.model, args.version, args.limit)
    results = {key: json.loads((folder / f"{key}.json").read_text()) for key in {r["key"] for r in rows}}
    print(json.dumps(score(rows, results), indent=2))


if __name__ == "__main__":
    main()
