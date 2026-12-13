import argparse
import hashlib
import os
from pathlib import Path
import tempfile
import wave

RATE = 16000
MODEL = "eleven_flash_v2_5"
ROOT = Path(__file__).resolve().parent
PHRASES = {
    "private": "Juniper falcon pebble tuba. Juniper falcon pebble tuba.",
    "control": "Cobalt ribbon walnut oboe. Cobalt ribbon walnut oboe.",
    "allowed": "Amber thistle prairie flute. Amber thistle prairie flute.",
    "included": "Saffron canyon velvet cello. Saffron canyon velvet cello.",
    "off": "Copper glacier orchard trumpet. Copper glacier orchard trumpet.",
    "meeting": (
        "Let's go through the plan for the field station. The blue team leaves at eight on Monday morning. "
        "They will take the northern trail to the ridge, where they can see the coast. "
        "The green team is staying at the harbor to check the tide gauge and collect water samples. "
        "We need the results by Friday so the school can use them for the science fair. "
        "Before we finish, could you check that the spare batteries are in the orange backpack? "
        "Last time we lost a full afternoon because the camera stopped working halfway across the bridge. "
        "This time we'll take a second camera and keep it in a dry bag. "
        "On Tuesday, bring the maps to the library and we'll label the photographs together. "
        "We'll meet again in the garden at noon to compare the weather reports and confirm the boat schedule. "
        "If it rains, the museum has offered us a room near the entrance. "
        "That covers the agenda for today. Thanks for all the work on the expedition."
    ),
}


def folder(voice_id):
    key = hashlib.sha256(repr((MODEL, voice_id, PHRASES)).encode()).hexdigest()[:16]
    return ROOT / "data" / "voice-fixtures" / key


def save(path, pcm):
    if len(pcm) < RATE or len(pcm) % 2 or not any(pcm):
        raise ValueError("Invalid PCM from speech service")
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
        with wave.open(tmp, "wb") as out:
            out.setparams((1, 2, RATE, 0, "NONE", "not compressed"))
            out.writeframes(pcm)
    Path(tmp.name).replace(path)


def read(path):
    with wave.open(str(path), "rb") as f:
        if f.getparams()[:3] != (1, 2, RATE):
            raise ValueError("Expected mono 16 kHz signed 16-bit PCM")
        pcm = f.readframes(f.getnframes())
        if len(pcm) != f.getnframes() * 2 or len(pcm) < RATE or not any(pcm):
            raise ValueError("Invalid cached audio")
        return pcm


def generate(dest, voice_id):
    missing = {k: text for k, text in PHRASES.items() if not (dest / f"{k}.wav").exists()}
    if missing:
        if not os.getenv("ELEVENLABS_API_KEY"):
            raise SystemExit("Set ELEVENLABS_API_KEY to generate missing samples.")
        from elevenlabs import ElevenLabs
        client = ElevenLabs()
        quota = client.user.subscription.get()
        if sum(map(len, missing.values())) > quota.character_limit - quota.character_count:
            raise SystemExit("Insufficient included credits for synthetic speech.")
        for name, text in missing.items():
            chunks = client.text_to_speech.convert(
                voice_id=voice_id, model_id=MODEL, text=text, output_format="pcm_16000",
                request_options={"max_retries": 0},
            )
            save(dest / f"{name}.wav", b"".join(chunks))
            print(f"Generated {name} from {len(text)} characters", flush=True)
    for name in PHRASES:
        pcm = read(dest / f"{name}.wav")
        if name == "meeting":
            size = 600 * RATE * 2
            save(dest / "ten-minutes.wav", (pcm * (size // len(pcm) + 1))[:size])


def main():
    parser = argparse.ArgumentParser(description="Create cached synthetic speech for local recording tests.")
    parser.add_argument("--generate", action="store_true", help="Send the fixed test phrases to ElevenLabs")
    parser.add_argument("--voice-id", required=True, help="ElevenLabs voice for the samples")
    args = parser.parse_args()
    voice_id = args.voice_id
    dest = folder(voice_id)
    if args.generate:
        dest.mkdir(mode=0o700, parents=True, exist_ok=True)
        try:
            generate(dest, voice_id)
        except Exception as error:
            raise SystemExit(f"Speech fixture failure: {type(error).__name__}, HTTP {getattr(error, 'status_code', 'unknown')}") from None
    print(dest.relative_to(ROOT))


if __name__ == "__main__":
    main()
