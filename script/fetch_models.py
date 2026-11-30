#!/usr/bin/env python3
"""Fetch build-time resources pinned in models.lock.json. End users receive them inside the app."""
import argparse
import concurrent.futures
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
from urllib.parse import quote

ROOT = Path(__file__).resolve().parents[1]
LOCK = json.loads((ROOT / "Support" / "models.lock.json").read_text())


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def fetch(model, folder, name, expected, verify):
    target = folder / name
    if target.is_file() and sha256(target) == expected:
        return
    if verify:
        raise RuntimeError(f"Missing or incorrect model file: {target}")
    url = f"https://huggingface.co/{model['repository']}/resolve/{model['revision']}/{quote(name)}"
    with tempfile.NamedTemporaryFile(dir=folder, delete=False) as file:
        partial = Path(file.name)
    try:
        subprocess.run(["curl", "--fail", "--silent", "--show-error", "--location", "--retry", "3",
                        "--output", str(partial), url], check=True)
        if sha256(partial) != expected:
            raise RuntimeError(f"SHA-256 mismatch for {name} at {model['revision']}")
        partial.chmod(0o644)
        os.replace(partial, target)
    finally:
        partial.unlink(missing_ok=True)


def speech_tokenizer(folder):
    config = json.loads((folder / "tokenizer_config.json").read_text())
    vocab = json.loads((folder / "vocab.json").read_text())
    merges = [s for s in (folder / "merges.txt").read_text().splitlines() if s and not s.startswith("#")]
    added = [dict(id=int(index), **token) for index, token in
             sorted(config["added_tokens_decoder"].items(), key=lambda item: int(item[0]))]
    return {
        "version": "1.0", "truncation": None, "padding": None, "added_tokens": added,
        "normalizer": {"type": "NFC"},
        "pre_tokenizer": {"type": "Sequence", "pretokenizers": [
            {"type": "Split", "pattern": {"Regex": r"(?i:'s|'t|'re|'ve|'m|'ll|'d)|[^\r\n\p{L}\p{N}]?\p{L}+|\p{N}{1,3}| ?[^\s\p{L}\p{N}]+[\r\n]*|\s*[\r\n]+|\s+(?!\S)|\s+"},
             "behavior": "Isolated", "invert": False},
            {"type": "ByteLevel", "add_prefix_space": False, "trim_offsets": True, "use_regex": False}]},
        "post_processor": None,
        "decoder": {"type": "ByteLevel", "add_prefix_space": True, "trim_offsets": True, "use_regex": True},
        "model": {"type": "BPE", "dropout": None, "unk_token": None, "continuing_subword_prefix": "",
                  "end_of_word_suffix": "", "fuse_unk": False, "byte_fallback": False, "vocab": vocab, "merges": merges}}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--directory", type=Path, default=ROOT / "Models")
    parser.add_argument("--verify-only", action="store_true")
    args = parser.parse_args()
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        tasks = []
        for kind, model in LOCK.items():
            folder = args.directory / kind
            if not args.verify_only:
                folder.mkdir(parents=True, exist_ok=True)
            for name, checksum in model["files"].items():
                tasks.append(pool.submit(fetch, model, folder, name, checksum, args.verify_only))
        for task in tasks:
            task.result()
    folder = args.directory / "Speech"
    expected = speech_tokenizer(folder)
    canonical = json.dumps(expected, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
    if hashlib.sha256(canonical.encode()).hexdigest() != LOCK["Speech"]["tokenizer_semantic_sha256"]:
        raise RuntimeError("Speech tokenizer differs from the tested reference")
    tokenizer = folder / "tokenizer.json"
    if args.verify_only:
        if json.loads(tokenizer.read_text()) != expected:
            raise RuntimeError("Packaged speech tokenizer differs from the model configuration")
    else:
        temporary = tokenizer.with_suffix(".json.tmp")
        temporary.write_text(canonical)
        os.replace(temporary, tokenizer)
    print("Both offline models and the speech tokenizer verified.")


if __name__ == "__main__":
    main()
