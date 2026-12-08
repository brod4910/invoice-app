#!/usr/bin/env python3
"""Generates the recorder's spoken questions with Inworld TTS and saves them into the app.

The app plays these bundled MP3s when Dad taps "Record job", so no API key ships in the app
and the questions play instantly with no signal. Clips that already exist are skipped, so
running it again only makes the new ones. After changing a clip's text below (keep it the same
as in RecordingView), name it to make it again:

    INWORLD_API_KEY=... python3 scripts/generate-voice-prompts.py              # only missing clips
    INWORLD_API_KEY=... python3 scripts/generate-voice-prompts.py fix-client   # remake this clip
    INWORLD_API_KEY=... python3 scripts/generate-voice-prompts.py --all        # remake every clip
"""

import base64
import json
import os
import pathlib
import sys
import urllib.error
import urllib.request

# File name (without .mp3) -> what is said. Matches RecordingView.Step.clipName / .spoken and .fixSpoken.
PROMPTS = {
    "prompt-client": "Who is the client? Say their name, then tap Next.",
    "prompt-address": "What is the address? Then tap Next.",
    "prompt-job": "Now explain the job. Say what you did, and what each part costs. Tap Stop when you're done.",
    # Saying the client or address again from the job screen. Matches RecordingView.fixSpoken.
    "fix-client": "Who is the client? Say their name, then tap Stop.",
    "fix-address": "What is the address? Say it, then tap Stop.",
    "fix-item": "Say the item and its price again, or just the new price. Then tap Stop.",
    # Asked when the client, address or an item is tapped on the job screen. Matches ChangeFlowView.question.
    "ask-client": "Do you want to change the client?",
    "ask-address": "Do you want to change the address?",
    "ask-item": "Do you want to change this item?",
}

OUT_DIR = pathlib.Path(__file__).resolve().parent.parent / "App" / "Resources" / "Prompts"


def synthesize(text: str, key: str) -> bytes:
    body = {
        "text": text,
        "voiceId": "Ashley",
        "modelId": "inworld-tts-2",
        "audioConfig": {"audioEncoding": "MP3", "speakingRate": 1},
        "deliveryMode": "STABLE",
        "language": "en-US",
    }
    request = urllib.request.Request(
        "https://api.inworld.ai/tts/v1/voice",
        data=json.dumps(body).encode(),
        headers={"Authorization": f"Basic {key}", "Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(request, timeout=60) as response:
        return base64.b64decode(json.load(response)["audioContent"])


def main() -> int:
    args = sys.argv[1:]
    remake_all = "--all" in args
    named = [a for a in args if a != "--all"]
    unknown = [n for n in named if n not in PROMPTS]
    if unknown:
        print(f"Unknown clip: {', '.join(unknown)}. Clips: {', '.join(PROMPTS)}", file=sys.stderr)
        return 1

    todo = {}
    for name, text in PROMPTS.items():
        if remake_all or name in named or not (OUT_DIR / f"{name}.mp3").exists():
            todo[name] = text
        else:
            print(f"{name}: already there, skipped")
    if not todo:
        print("Nothing to make.")
        return 0

    key = os.environ.get("INWORLD_API_KEY", "").strip()
    if not key:
        print("Set INWORLD_API_KEY in your environment first.", file=sys.stderr)
        return 1
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    for name, text in todo.items():
        try:
            audio = synthesize(text, key)
        except urllib.error.HTTPError as error:
            # The response body explains the error; it never contains the key.
            print(f"{name}: HTTP {error.code} {error.read().decode(errors='replace')}", file=sys.stderr)
            return 1
        path = OUT_DIR / f"{name}.mp3"
        path.write_bytes(audio)
        print(f"{name}: {len(audio)} bytes -> {path.relative_to(OUT_DIR.parent.parent.parent)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
