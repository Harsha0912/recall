"""Download the recordings and cut the test clips the benchmark uses.

Two sources, both free to download without an account and both licensed
CC BY 4.0:

AMI Meeting Corpus. Four people in a meeting room who often talk over each
other. We use the "headset mix" audio (all four headset microphones mixed into
one track, so it sounds like one recording of the whole room) and the
hand-made word-level transcripts from the annotation zip. Meeting ES2004a is
the scored clip. Meeting ES2002a is a "dev" clip: run_diarization.sh tunes
the sherpa-onnx clustering threshold on it, so that tuning never sees the
scored audio.

LibriSpeech test-clean. Audiobook chapters read by one person at a time in a
quiet room. We join the first two speakers' recordings, in order, into about
10 minutes. It is the easy case next to AMI's hard one.

For each clip this writes, into bench/.cache/clips/:
  <name>.wav   16 kHz mono audio, the format every engine accepts
  <name>.txt   reference transcript (what people really said)
AMI clips also get:
  <name>.rttm  reference speaker turns, for the diarization benchmark
  <name>.words.tsv  one line per reference word with its time, its speaker
               and whether someone else was talking at the same moment

Run it with:  uv run python prepare_data.py
"""

import struct
import subprocess
import tarfile
import wave
import xml.etree.ElementTree as ET
import zipfile
from pathlib import Path

SPEAKERS = ["A", "B", "C", "D"]

AMI_AUDIO_URL = (
    "https://groups.inf.ed.ac.uk/ami/AMICorpusMirror/amicorpus/"
    "{meeting}/audio/{meeting}.Mix-Headset.wav"
)
ANNOTATIONS_URL = (
    "https://groups.inf.ed.ac.uk/ami/AMICorpusAnnotations/ami_public_manual_1.6.2.zip"
)
LIBRISPEECH_URL = "https://www.openslr.org/resources/12/test-clean.tar.gz"

# Fixed AMI windows: (meeting, start second, length in seconds). Fixed numbers
# make every run score against exactly the same audio. We skip the first two
# minutes, which are mostly people settling in. The 10 second clip is only for
# the warm-up run that downloads and compiles each model before timing starts.
CLIPS = {
    "ami_10min": ("ES2004a", 120.0, 600.0),
    "ami_60s": ("ES2004a", 120.0, 60.0),
    "ami_10s_warmup": ("ES2004a", 120.0, 10.0),
    "ami_dev_10min": ("ES2002a", 120.0, 600.0),
}

# The LibriSpeech clip: these speakers' utterances in file order, stopping
# before the total would pass this length, with a short pause between them.
LIBRISPEECH_CLIP = "librispeech_10min"
LIBRISPEECH_SPEAKERS = 2
LIBRISPEECH_SECONDS = 600.0
LIBRISPEECH_PAUSE_SECONDS = 0.3

# AMI writes XML ids with this namespace prefix ("nite:id").
NITE = "{http://nite.sourceforge.net/}"

BENCH_DIR = Path(__file__).resolve().parent
CACHE_DIR = BENCH_DIR / ".cache"
DOWNLOAD_DIR = CACHE_DIR / "ami"
LIBRISPEECH_DIR = CACHE_DIR / "librispeech"
CLIPS_DIR = CACHE_DIR / "clips"


def download(url: str, target: Path) -> None:
    """Download a file once. Later runs reuse the copy in the cache."""
    if target.exists():
        print(f"already have {target.name}")
        return
    print(f"downloading {url}")
    partial = target.with_suffix(target.suffix + ".part")
    # The AMI server sometimes answers "403 Forbidden" for a few seconds and
    # then works again, so curl retries on every error, not only server errors.
    # "--continue-at -" resumes a half-finished download instead of restarting.
    subprocess.run(
        ["curl", "--fail", "--location", "--continue-at", "-",
         "--retry", "20", "--retry-all-errors", "--retry-delay", "3",
         "--output", str(partial), url],
        check=True,
    )
    # Rename only after the download finished, so a half file never looks done.
    partial.rename(target)


def read_annotation(zip_path: Path, member: str) -> ET.Element:
    """Parse one XML file straight out of the annotation zip."""
    with zipfile.ZipFile(zip_path) as archive:
        with archive.open(member) as handle:
            return ET.parse(handle).getroot()


def load_words(zip_path: Path, meeting: str) -> list[tuple[float, float, str, str]]:
    """Return every spoken word in the meeting as (start, end, speaker, word).

    The XML also holds punctuation (punc="true") and non-speech events such as
    laughter, coughs and pauses. Those are separate tags, not <w>, so keeping
    only <w> tags without the punc flag leaves the real words.
    """
    words = []
    for speaker in SPEAKERS:
        root = read_annotation(zip_path, f"words/{meeting}.{speaker}.words.xml")
        for element in root.iter("w"):
            if element.get("punc") == "true" or "starttime" not in element.attrib:
                continue
            text = (element.text or "").strip()
            if text:
                start = float(element.get("starttime"))
                end = float(element.get("endtime"))
                words.append((start, end, speaker, text))
    # Sort by start time only, so words that start together keep speaker order.
    words.sort(key=lambda word: word[0])
    return words


def load_turns(zip_path: Path, meeting: str) -> list[tuple[float, float, str]]:
    """Return every speaker turn as (start, end, speaker letter)."""
    turns = []
    for speaker in SPEAKERS:
        root = read_annotation(zip_path, f"segments/{meeting}.{speaker}.segments.xml")
        for segment in root.iter("segment"):
            start = float(segment.get("transcriber_start"))
            end = float(segment.get("transcriber_end"))
            turns.append((start, end, speaker))
    turns.sort()
    return turns


def cut_audio(source: Path, target: Path, start: float, length: float) -> None:
    """Cut a window and convert it to 16 kHz mono 16-bit WAV with ffmpeg."""
    subprocess.run(
        [
            "ffmpeg", "-y", "-loglevel", "error",
            "-ss", str(start), "-t", str(length), "-i", str(source),
            "-ac", "1", "-ar", "16000", "-sample_fmt", "s16",
            str(target),
        ],
        check=True,
    )


def write_reference_text(words, target: Path, start: float, length: float) -> int:
    """Keep the words that start inside the window. Returns the word count."""
    end = start + length
    kept = [text for begin, _, _, text in words if start <= begin < end]
    target.write_text(" ".join(kept) + "\n")
    return len(kept)


def write_reference_words(words, target: Path, start: float, length: float) -> int:
    """Write the clip's words with timing, speaker and an overlap flag.

    A word counts as overlapped when another speaker has a word that is being
    said at the same moment, by the AMI word timings. score_wer.py uses this
    file to report WER separately for words said while nobody else talked.
    Returns how many words are overlapped.
    """
    end = start + length
    kept = [word for word in words if start <= word[0] < end]
    lines = ["start\tend\tspeaker\toverlapped\tword"]
    overlapped_count = 0
    for begin, finish, speaker, text in kept:
        overlapped = any(
            other_speaker != speaker and other_begin < finish and begin < other_finish
            for other_begin, other_finish, other_speaker, _ in kept
        )
        overlapped_count += overlapped
        lines.append(f"{begin - start:.2f}\t{finish - start:.2f}\t{speaker}\t{int(overlapped)}\t{text}")
    target.write_text("\n".join(lines) + "\n")
    return overlapped_count


def write_reference_rttm(turns, target: Path, start: float, length: float) -> int:
    """Write speaker turns clipped to the window, with times relative to it.

    RTTM is the standard text format for "who spoke when". Each line is:
    SPEAKER <file> 1 <start> <duration> <NA> <NA> <speaker> <NA> <NA>
    """
    end = start + length
    lines = []
    for turn_start, turn_end, speaker in turns:
        clipped_start = max(turn_start, start)
        clipped_end = min(turn_end, end)
        if clipped_end <= clipped_start:
            continue
        offset = clipped_start - start
        duration = clipped_end - clipped_start
        lines.append(
            f"SPEAKER {target.stem} 1 {offset:.3f} {duration:.3f} "
            f"<NA> <NA> {speaker} <NA> <NA>"
        )
    target.write_text("\n".join(lines) + "\n")
    return len(lines)


def flac_seconds(data: bytes) -> float:
    """Length of a FLAC file in seconds, read from its header.

    Every FLAC file starts with "fLaC" and a STREAMINFO block that stores the
    sample rate (20 bits) and the total number of samples (36 bits), packed
    into the eight bytes that start 18 bytes into the file.
    """
    packed = struct.unpack(">Q", data[18:26])[0]
    sample_rate = packed >> 44
    total_samples = packed & ((1 << 36) - 1)
    return total_samples / sample_rate


def decode_flac(data: bytes) -> bytes:
    """Decode FLAC bytes to raw 16 kHz mono 16-bit samples with ffmpeg."""
    return subprocess.run(
        ["ffmpeg", "-loglevel", "error", "-i", "pipe:0",
         "-ac", "1", "-ar", "16000", "-f", "s16le", "pipe:1"],
        input=data, capture_output=True, check=True,
    ).stdout


def write_librispeech_clip(tar_path: Path) -> None:
    """Join LibriSpeech utterances into one clip with its reference text."""
    with tarfile.open(tar_path) as archive:
        members = {member.name: member for member in archive.getmembers() if member.isfile()}
        # Paths look like LibriSpeech/test-clean/<speaker>/<chapter>/<file>.
        speakers = sorted({name.split("/")[2] for name in members if name.count("/") == 4})
        chosen = speakers[:LIBRISPEECH_SPEAKERS]
        transcripts = {}
        for name, member in members.items():
            if name.endswith(".trans.txt") and name.split("/")[2] in chosen:
                for line in archive.extractfile(member).read().decode().splitlines():
                    utterance, text = line.split(" ", 1)
                    transcripts[utterance] = text

        pause = b"\x00\x00" * int(16000 * LIBRISPEECH_PAUSE_SECONDS)
        audio = bytearray()
        texts = []
        total = 0.0
        for utterance in sorted(transcripts):
            speaker, chapter, _ = utterance.split("-")
            data = archive.extractfile(
                members[f"LibriSpeech/test-clean/{speaker}/{chapter}/{utterance}.flac"]).read()
            seconds = flac_seconds(data) + LIBRISPEECH_PAUSE_SECONDS
            if total + seconds > LIBRISPEECH_SECONDS:
                break
            audio += decode_flac(data) + pause
            texts.append(transcripts[utterance])
            total += seconds

    with wave.open(str(CLIPS_DIR / f"{LIBRISPEECH_CLIP}.wav"), "wb") as out:
        out.setnchannels(1)
        out.setsampwidth(2)
        out.setframerate(16000)
        out.writeframes(bytes(audio))
    (CLIPS_DIR / f"{LIBRISPEECH_CLIP}.txt").write_text(" ".join(texts) + "\n")
    words = sum(len(text.split()) for text in texts)
    print(f"{LIBRISPEECH_CLIP}: {total:.0f} s, {words} reference words, "
          f"{len(texts)} utterances from speakers {', '.join(chosen)}")


def main() -> None:
    DOWNLOAD_DIR.mkdir(parents=True, exist_ok=True)
    LIBRISPEECH_DIR.mkdir(parents=True, exist_ok=True)
    CLIPS_DIR.mkdir(parents=True, exist_ok=True)

    zip_path = DOWNLOAD_DIR / "ami_public_manual_1.6.2.zip"
    download(ANNOTATIONS_URL, zip_path)

    for name, (meeting, start, length) in CLIPS.items():
        audio_path = DOWNLOAD_DIR / f"{meeting}.Mix-Headset.wav"
        download(AMI_AUDIO_URL.format(meeting=meeting), audio_path)
        words = load_words(zip_path, meeting)
        turns = load_turns(zip_path, meeting)
        cut_audio(audio_path, CLIPS_DIR / f"{name}.wav", start, length)
        word_count = write_reference_text(words, CLIPS_DIR / f"{name}.txt", start, length)
        overlapped = write_reference_words(words, CLIPS_DIR / f"{name}.words.tsv", start, length)
        turn_count = write_reference_rttm(turns, CLIPS_DIR / f"{name}.rttm", start, length)
        print(f"{name}: {meeting}, {length:.0f} s, {word_count} reference words "
              f"({overlapped} overlapped), {turn_count} speaker turns")

    tar_path = LIBRISPEECH_DIR / "test-clean.tar.gz"
    download(LIBRISPEECH_URL, tar_path)
    write_librispeech_clip(tar_path)


if __name__ == "__main__":
    main()
