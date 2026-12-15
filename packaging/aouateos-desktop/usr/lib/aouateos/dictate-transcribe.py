#!/usr/bin/env python3
"""Speech to text for aouateos-dictate, using faster-whisper on the CPU.
   dictate-transcribe.py FILE.wav [--model base.en] [--language en]
   dictate-transcribe.py --download [--model base.en]      (fetch the model once)
Prints the recognised text on stdout."""
import argparse
import os
import sys

MODELS = os.environ.get("AOUATEOS_DICT_MODELS", "/var/lib/aouateos/dictate-models")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("wav", nargs="?")
    ap.add_argument("--model", default="base.en")
    ap.add_argument("--language", default="")
    ap.add_argument("--download", action="store_true")
    a = ap.parse_args()
    try:
        from faster_whisper import WhisperModel
    except ImportError:
        print("faster-whisper is not installed", file=sys.stderr)
        return 3
    model = WhisperModel(a.model, device="cpu", compute_type="int8", download_root=MODELS,
                         cpu_threads=min(4, os.cpu_count() or 2))
    if a.download:
        return 0
    if not a.wav or not os.path.exists(a.wav):
        print("no recording", file=sys.stderr)
        return 2
    lang = a.language or ("en" if a.model.endswith(".en") else None)
    segs, _ = model.transcribe(a.wav, language=lang, vad_filter=True, beam_size=1)
    print(" ".join(s.text.strip() for s in segs).strip())
    return 0


if __name__ == "__main__":
    sys.exit(main())
