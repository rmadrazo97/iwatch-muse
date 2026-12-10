"""Long-lived speech worker for the iwatch-muse relay (Apple Silicon, MLX).

One process holds both local models, so they share the GPU instead of two
processes fighting over it (measured: 0.6-1.6 s per step with two processes,
0.2-0.6 s with one):

  - speech to text: Parakeet TDT 0.6B v3 via parakeet-mlx  (MUSE_STT_MODEL)
  - text to speech: Kokoro-82M via mlx-audio                 (MUSE_TTS_MODEL)

Either can be turned off by leaving its variable empty. Protocol, one JSON
object per line:

  stdout, once ready:  {"ready": true, "stt": "<id>", "tts": "<id>"}
  stdin:  {"id": 1, "op": "stt", "path": "/tmp/.../clip.m4a"}
  stdout: {"id": 1, "text": "..."}
  stdin:  {"id": 2, "op": "tts", "text": "...", "voice": "af_heart", "speed": 1.0, "out": "/tmp/.../reply.wav"}
  stdout: {"id": 2, "seconds": 5.2}
  errors: {"id": n, "error": "..."}

Nothing the user said, or the reply, is written to stderr or kept on disk.
Setup: see relay/README.md ("Local speech").
"""

import json
import os
import sys


def main() -> None:
    stt_id = os.environ.get("MUSE_STT_MODEL", "")
    tts_id = os.environ.get("MUSE_TTS_MODEL", "")
    try:
        import numpy as np
        import soundfile as sf

        stt = tts = None
        if stt_id:
            from parakeet_mlx import from_pretrained

            stt = from_pretrained(stt_id)
        if tts_id:
            from mlx_audio.tts.utils import load_model

            tts = load_model(tts_id)
    except ImportError as exc:  # setup problem
        print(f"speech packages are not installed: {exc}", file=sys.stderr, flush=True)
        sys.exit(2)

    sample_rate = getattr(tts, "sample_rate", 24000)
    print(json.dumps({"ready": True, "stt": stt_id, "tts": tts_id}), flush=True)

    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        req_id = None
        try:
            req = json.loads(line)
            req_id = req.get("id")
            op = req.get("op")
            if op == "stt":
                if stt is None:
                    raise RuntimeError("speech to text is off")
                out = {"id": req_id, "text": stt.transcribe(req["path"]).text.strip()}
            elif op == "tts":
                if tts is None:
                    raise RuntimeError("text to speech is off")
                voice = req.get("voice") or "af_heart"
                # Kokoro voice ids start with a language letter: a = US English, b = UK English.
                lang = voice[0] if voice[:1] in ("a", "b") else "a"
                chunks = [
                    np.asarray(r.audio, dtype=np.float32)
                    for r in tts.generate(text=req["text"], voice=voice, speed=float(req.get("speed", 1.0)), lang_code=lang)
                ]
                audio = np.concatenate(chunks) if chunks else np.zeros(0, dtype=np.float32)
                sf.write(req["out"], audio, sample_rate, subtype="PCM_16")
                out = {"id": req_id, "seconds": round(len(audio) / sample_rate, 2)}
            else:
                raise ValueError(f"unknown op {op!r}")
        except Exception as exc:  # report and keep serving
            out = {"id": req_id, "error": f"{type(exc).__name__}: {exc}"}
        print(json.dumps(out), flush=True)


if __name__ == "__main__":
    main()
