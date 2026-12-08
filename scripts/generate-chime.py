#!/usr/bin/env python3
"""Makes the soft chime the recorder plays when it starts listening (App/Resources/Prompts/chime.wav).

Two gentle rising notes (E5 then A5) with soft starts and quick fades, under half a second,
well below full volume. Standard library only; run again after changing the sound below.

    python3 scripts/generate-chime.py
"""

import math
import pathlib
import struct
import wave

RATE = 44_100
LENGTH = 0.45          # seconds, including the fade-out; short so recording starts right after
VOLUME = 0.28          # of full scale: soft, not startling
NOTES = [              # (start in seconds, frequency in Hz)
    (0.00, 659.25),    # E5
    (0.10, 880.00),    # A5
]

OUT = pathlib.Path(__file__).resolve().parent.parent / "App" / "Resources" / "Prompts" / "chime.wav"


def note(t: float, freq: float) -> float:
    if t < 0:
        return 0.0
    attack = min(1.0, t / 0.012)                  # 12 ms fade-in, so there's no click
    decay = math.exp(-t * 12.0)                   # quick bell-like fade
    tone = math.sin(2 * math.pi * freq * t)
    tone += 0.25 * math.sin(2 * math.pi * freq * 2 * t)   # a little shimmer
    tone += 0.08 * math.sin(2 * math.pi * freq * 3 * t)
    return attack * decay * tone / 1.33


def main() -> None:
    frames = bytearray()
    total = int(RATE * LENGTH)
    for i in range(total):
        t = i / RATE
        sample = sum(note(t - start, freq) for start, freq in NOTES) / len(NOTES)
        tail = min(1.0, (total - i) / (RATE * 0.05))       # last 50 ms to silence
        frames += struct.pack("<h", int(max(-1.0, min(1.0, sample * VOLUME * 2 * tail)) * 32767))
    OUT.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(OUT), "wb") as out:
        out.setnchannels(1)
        out.setsampwidth(2)
        out.setframerate(RATE)
        out.writeframes(bytes(frames))
    print(f"chime: {len(frames)} bytes -> {OUT}")


if __name__ == "__main__":
    main()
