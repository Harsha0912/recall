"""Transcribe a clip chunk by chunk, the way a live recorder would.

Usage:
  uv run python chunked.py <engine id> <clip> <chunking> <out dir>

  engine id  fluidaudio-parakeet-v2, fluidaudio-parakeet-v3,
             whisperkit-large-v3-turbo or whispercpp-large-v3-turbo
  clip       a clip name from prepare_data.py, such as ami_10min
  chunking   fixed15 or fixed30 (cut every 15 or 30 seconds), vad (cut at
             pauses found by the Silero voice activity detector, at most 30
             seconds per chunk, and audio the detector calls silence is
             skipped), or builtin (FluidAudio only: its own streaming mode,
             see below)

The whole-file runs in run_asr.sh hand each engine the full 10 minutes at
once. Recall cannot do that while a meeting is going on. It gets audio a
piece at a time and wants text soon after each piece. This script copies
that: it loads the model once, then gives it one chunk after another. Each
chunk is transcribed on its own and the texts are joined.

How the model stays loaded:
  FluidAudio and WhisperKit  chunked/ (a small Swift tool) loads the model
                             and transcribes every chunk in one process.
  whisper.cpp                whisper-server (part of brew's whisper-cpp)
                             loads the model once; each chunk is sent to it
                             with curl over localhost.

FluidAudio also has its own streaming mode (`fluidaudiocli transcribe
--streaming`, its SlidingWindowAsrManager). It feeds 11 second chunks with 2
seconds of audio on each side for context and fixes up words at the seams.
"builtin" runs that. It reports only the total processing time, so the
latency columns stay empty for it. WhisperKit's CLI has a similar
--stream-simulated option, but it plays the file back in real time (68
seconds for the 60 second clip) and printed no text when its output went to
a file, so we do not use it.

Latency is the time from the end of a chunk (the moment the recorder has
it) to the moment its text is ready. We play the clip back in our heads at
normal speed: chunk N is ready at its end time, the engine starts on it as
soon as it is free, and takes the processing time we measured. If the engine
is slower than the audio, chunks queue up and latency grows. This assumes
the engine does nothing else, so it is a best case.

Writes into <out dir>: chunks.tsv, engine_output.json, hypothesis.txt and
result.json (WER, latency median and 95th percentile, RTF).
"""

import argparse
import json
import re
import socket
import statistics
import subprocess
import tempfile
import time
import wave
from pathlib import Path

from score_wer import score, score_by_overlap

BENCH_DIR = Path(__file__).resolve().parent
CACHE_DIR = BENCH_DIR / ".cache"
CLIPS_DIR = CACHE_DIR / "clips"
MODELS_DIR = CACHE_DIR / "models"
SWIFT_TOOL = CACHE_DIR / "chunked-build" / "release" / "chunked-asr"
FLUIDAUDIO_CLI = CACHE_DIR / "src" / "FluidAudio-v0.18.3" / ".build" / "release" / "fluidaudiocli"
VAD_MODEL = MODELS_DIR / "whisper_cpp" / "ggml-silero-v5.1.2.bin"
VAD_MODEL_URL = "https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v5.1.2.bin"
WHISPER_SERVER_PORT = 8178
# Loading large-v3-turbo takes seconds. Give up if the server is not up long after that.
SERVER_START_TIMEOUT_SECONDS = 300
MAX_CHUNK_SECONDS = 30.0
SHORTEST_VAD_CHUNK_SECONDS = 1.0

# engine id: (how to run it, name passed to the Swift tool, model location)
ENGINES = {
    "fluidaudio-parakeet-v2": ("swift", "fluidaudio-v2", MODELS_DIR / "fluidaudio/parakeet-tdt-0.6b-v2"),
    "fluidaudio-parakeet-v3": ("swift", "fluidaudio-v3", MODELS_DIR / "fluidaudio/parakeet-tdt-0.6b-v3"),
    "whisperkit-large-v3-turbo": (
        "swift", "whisperkit",
        MODELS_DIR / "whisperkit/models/argmaxinc/whisperkit-coreml/openai_whisper-large-v3-v20240930_turbo",
    ),
    "whispercpp-large-v3-turbo": ("server", "", MODELS_DIR / "whisper_cpp/ggml-large-v3-turbo.bin"),
}


def clip_seconds(wav_path: Path) -> float:
    with wave.open(str(wav_path)) as audio:
        return audio.getnframes() / audio.getframerate()


def fixed_chunks(total: float, size: float) -> list[tuple[float, float]]:
    """Back-to-back chunks of `size` seconds. The last one may be shorter."""
    chunks = []
    start = 0.0
    while start < total:
        chunks.append((start, min(start + size, total)))
        start += size
    return chunks


def vad_chunks(wav_path: Path) -> list[tuple[float, float]]:
    """Chunks cut at pauses, using whisper.cpp's Silero voice activity detector.

    A pause of half a second or more ends a chunk, and no chunk runs past 30
    seconds. A piece shorter than a second joins the next one, because the
    engines do badly on tiny pieces. Silence between chunks is never sent.
    """
    if not VAD_MODEL.exists():
        subprocess.run(["curl", "--fail", "--location", "--silent", "--output",
                        str(VAD_MODEL), VAD_MODEL_URL], check=True)
    output = subprocess.run(
        ["whisper-vad-speech-segments", "--vad-model", str(VAD_MODEL), "--file", str(wav_path),
         "--vad-min-silence-duration-ms", "500",
         "--vad-max-speech-duration-s", str(int(MAX_CHUNK_SECONDS)),
         "--vad-speech-pad-ms", "100"],
        capture_output=True, text=True, check=True,
    ).stdout
    # The tool prints times in hundredths of a second:
    # "Speech segment 0: start = 16.00, end = 121.00"
    segments = [(float(start) / 100, float(end) / 100)
                for start, end in re.findall(r"start = ([\d.]+), end = ([\d.]+)", output)]
    chunks: list[tuple[float, float]] = []
    pending_start = None
    for start, end in segments:
        start = start if pending_start is None else pending_start
        if end - start < SHORTEST_VAD_CHUNK_SECONDS:
            pending_start = start
            continue
        chunks.append((start, end))
        pending_start = None
    if pending_start is not None:
        chunks.append((pending_start, segments[-1][1]))
    return chunks


def run_swift_tool(engine_name: str, model: Path, wav: Path, chunks_tsv: Path, out_json: Path) -> dict:
    """Transcribe every chunk with the Swift tool, one process, model loaded once."""
    if not SWIFT_TOOL.exists():
        subprocess.run(["swift", "build", "--package-path", str(BENCH_DIR / "chunked"),
                        "--scratch-path", str(CACHE_DIR / "chunked-build"), "-c", "release"],
                       check=True)
    subprocess.run([str(SWIFT_TOOL), engine_name, str(model), str(wav), str(chunks_tsv),
                    str(out_json)], check=True)
    return json.loads(out_json.read_text())


def server_ready() -> bool:
    with socket.socket() as probe:
        return probe.connect_ex(("127.0.0.1", WHISPER_SERVER_PORT)) == 0


def run_whisper_server(model: Path, wav: Path, chunks: list[tuple[float, float]]) -> dict:
    """Transcribe every chunk through whisper-server, which keeps the model loaded."""
    load_start = time.monotonic()
    server = subprocess.Popen(
        ["whisper-server", "--model", str(model), "--language", "en",
         "--port", str(WHISPER_SERVER_PORT)],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    try:
        deadline = load_start + SERVER_START_TIMEOUT_SECONDS
        while not server_ready():
            if server.poll() is not None or time.monotonic() > deadline:
                raise RuntimeError("whisper-server did not start listening")
            time.sleep(0.1)
        load_seconds = time.monotonic() - load_start
        with wave.open(str(wav)) as audio, tempfile.TemporaryDirectory() as folder:
            rate = audio.getframerate()

            def transcribe(start: float, end: float) -> str:
                chunk_path = Path(folder) / "chunk.wav"
                audio.setpos(int(start * rate))
                frames = audio.readframes(int((end - start) * rate))
                with wave.open(str(chunk_path), "wb") as out:
                    out.setnchannels(1)
                    out.setsampwidth(2)
                    out.setframerate(rate)
                    out.writeframes(frames)
                return subprocess.run(
                    ["curl", "--silent", "--fail", "--form", f"file=@{chunk_path}",
                     "--form", "response_format=text",
                     f"http://127.0.0.1:{WHISPER_SERVER_PORT}/inference"],
                    capture_output=True, text=True, check=True,
                ).stdout.strip()

            transcribe(*chunks[0])  # untimed warm-up, like the Swift tool
            results = []
            for start, end in chunks:
                begin = time.monotonic()
                text = transcribe(start, end)
                results.append({"start": start, "end": end,
                                "seconds": time.monotonic() - begin, "text": text})
        return {"engine": "whispercpp", "loadSeconds": load_seconds, "chunks": results}
    finally:
        server.terminate()
        server.wait()


def run_fluidaudio_streaming(engine_name: str, model: Path, wav: Path, out_json: Path) -> dict:
    """FluidAudio's own streaming mode, with its default chunk settings."""
    subprocess.run(
        [str(FLUIDAUDIO_CLI), "transcribe", str(wav), "--streaming",
         "--model-version", engine_name.removeprefix("fluidaudio-"),
         "--model-dir", str(model), "--output-json", str(out_json)],
        stdout=subprocess.DEVNULL, check=True,
    )
    return json.loads(out_json.read_text())


def latencies(chunks: list[dict]) -> list[float]:
    """Seconds from each chunk's end to its text, playing the clip in real time."""
    free_at = 0.0
    result = []
    for chunk in chunks:
        start = max(chunk["end"], free_at)
        free_at = start + chunk["seconds"]
        result.append(free_at - chunk["end"])
    return result


def percentile(values: list[float], share: float) -> float:
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, int(round(share * (len(ordered) - 1))))]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("engine", choices=sorted(ENGINES))
    parser.add_argument("clip")
    parser.add_argument("chunking", choices=["fixed15", "fixed30", "vad", "builtin"])
    parser.add_argument("out_dir", type=Path)
    args = parser.parse_args()

    wav = CLIPS_DIR / f"{args.clip}.wav"
    total = clip_seconds(wav)
    args.out_dir.mkdir(parents=True, exist_ok=True)
    how, engine_name, model = ENGINES[args.engine]
    reference = (CLIPS_DIR / f"{args.clip}.txt").read_text()
    words_tsv = CLIPS_DIR / f"{args.clip}.words.tsv"

    if args.chunking == "builtin":
        if not engine_name.startswith("fluidaudio"):
            parser.error("builtin streaming is only measured for FluidAudio")
        output = run_fluidaudio_streaming(engine_name, model, wav, args.out_dir / "engine_output.json")
        hypothesis = output["text"]
        (args.out_dir / "hypothesis.txt").write_text(hypothesis + "\n")
        result = {"engine": args.engine, "clip": args.clip, "chunking": args.chunking,
                  "chunks": None, "load_seconds": None}
        result.update(score(reference, hypothesis))
        if words_tsv.exists():
            result.update(score_by_overlap(words_tsv.read_text(), hypothesis))
        result.update({"latency_median_seconds": None, "latency_p95_seconds": None,
                       "rtf": round(output["processingTimeSeconds"] / total, 4)})
        (args.out_dir / "result.json").write_text(json.dumps(result, indent=2) + "\n")
        print(json.dumps(result))
        return

    if args.chunking == "vad":
        chunks = vad_chunks(wav)
    else:
        chunks = fixed_chunks(total, float(args.chunking.removeprefix("fixed")))

    chunks_tsv = args.out_dir / "chunks.tsv"
    chunks_tsv.write_text("".join(f"{start:.3f}\t{end:.3f}\n" for start, end in chunks))

    engine_json = args.out_dir / "engine_output.json"
    if how == "swift":
        output = run_swift_tool(engine_name, model, wav, chunks_tsv, engine_json)
    else:
        output = run_whisper_server(model, wav, chunks)
        engine_json.write_text(json.dumps(output, indent=2) + "\n")

    hypothesis = " ".join(chunk["text"].strip() for chunk in output["chunks"])
    (args.out_dir / "hypothesis.txt").write_text(hypothesis + "\n")
    result = {"engine": args.engine, "clip": args.clip, "chunking": args.chunking,
              "chunks": len(chunks), "load_seconds": round(output["loadSeconds"], 3)}
    result.update(score(reference, hypothesis))
    if words_tsv.exists():
        result.update(score_by_overlap(words_tsv.read_text(), hypothesis))
    waits = latencies(output["chunks"])
    processing = sum(chunk["seconds"] for chunk in output["chunks"])
    result.update({
        "latency_median_seconds": round(statistics.median(waits), 3),
        "latency_p95_seconds": round(percentile(waits, 0.95), 3),
        "rtf": round(processing / total, 4),
    })
    (args.out_dir / "result.json").write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result))


if __name__ == "__main__":
    main()
