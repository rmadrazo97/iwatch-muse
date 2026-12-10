"""Long-lived Parakeet speech-to-text worker for the iwatch-muse relay.

The relay starts this once (STT=parakeet) and keeps it running, so the model
is loaded a single time. Protocol, one JSON object per line:

  stdout, once ready:  {"ready": true, "model": "<id>"}
  stdin, per request:  {"id": 1, "path": "/tmp/.../clip.m4a"}
  stdout, per request: {"id": 1, "text": "..."}  or  {"id": 1, "error": "..."}

Audio decoding uses ffmpeg (parakeet-mlx calls it), so any format ffmpeg
reads works. Nothing the user said is written to stderr or to disk here.

Setup: see relay/README.md ("Speech to text").
"""

import json
import os
import sys


def main() -> None:
    model_id = os.environ.get("PARAKEET_MODEL", "mlx-community/parakeet-tdt-0.6b-v3")
    # Imported late so a missing install gives one clear line on stderr.
    try:
        from parakeet_mlx import from_pretrained
    except ImportError as exc:  # pragma: no cover - setup problem
        print(f"parakeet-mlx is not installed: {exc}", file=sys.stderr, flush=True)
        sys.exit(2)

    model = from_pretrained(model_id)
    print(json.dumps({"ready": True, "model": model_id}), flush=True)

    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        req_id = None
        try:
            req = json.loads(line)
            req_id = req.get("id")
            result = model.transcribe(req["path"])
            out = {"id": req_id, "text": result.text.strip()}
        except Exception as exc:  # report and keep serving
            out = {"id": req_id, "error": f"{type(exc).__name__}: {exc}"}
        print(json.dumps(out), flush=True)


if __name__ == "__main__":
    main()
