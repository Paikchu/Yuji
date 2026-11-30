#!/usr/bin/env python3
"""Describe the model set shared by full installers and small in-app updates."""
import hashlib
import json
import sys
from pathlib import Path

root, output = map(Path, sys.argv[1:])
lock = json.loads((Path(__file__).resolve().parents[1] / "Support/models.lock.json").read_text())
entries = []
for kind, spec in sorted(lock.items()):
    for name, digest in sorted(spec["files"].items()):
        file = root / kind / name
        entries.append(dict(path=f"{kind}/{name}", sha256=digest, bytes=file.stat().st_size,
                            url=f"https://huggingface.co/{spec['repository']}/resolve/{spec['revision']}/{name}"))
tokenizer = root / "Speech/tokenizer.json"
entries.append(dict(path="Speech/tokenizer.json", sha256=hashlib.sha256(tokenizer.read_bytes()).hexdigest(),
                    bytes=tokenizer.stat().st_size))
output.write_bytes(json.dumps({"schema": 1, "files": entries}, sort_keys=True, separators=(',', ':')).encode())
