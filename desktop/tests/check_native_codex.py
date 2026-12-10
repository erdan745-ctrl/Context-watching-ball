"""Check the native Codex build against a fixture stored in a compressed rollout."""

import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

app = Path("context-orb/CodexContextOrb.app/Contents/MacOS").resolve()
with TemporaryDirectory() as temp:
    day = Path(temp) / "sessions" / "2026" / "12" / "10"
    day.mkdir(parents=True)
    log_path = day / "rollout-2026-12-10-11111111-2222-3333-4444-555555555555.jsonl.zst"
    event = {
        "type": "event_msg",
        "payload": {
            "type": "token_count",
            "info": {
                "last_token_usage": {"input_tokens": 119_900, "total_tokens": 120_000},
                "total_token_usage": {"total_tokens": 900_000},
                "model_context_window": 240_000,
            },
        },
    }
    subprocess.run(
        [app / "zstd", "-q", "-o", log_path],
        input=(json.dumps(event) + "\n").encode(),
        check=True,
    )
    output = subprocess.check_output(
        [app / "CodexContextOrb", "--test-telemetry"],
        env={**os.environ, "CODEX_HOME": temp},
        text=True,
    )
    if "used=120000 " not in output or "win=50.0%" not in output or "CONVS: 1" not in output:
        raise RuntimeError(output)
