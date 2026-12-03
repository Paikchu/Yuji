#!/usr/bin/env python3
"""Train and calibrate the six offline voters used for direct dictation."""

import csv
import hashlib
import json
import math
import re
import unicodedata
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CORPUS = ROOT / "script/dictation-router"
OUTPUT = ROOT / "Support/DictationRouter.json"


def normalized(text):
    return " ".join(unicodedata.normalize("NFKC", text).lower().split())


def features(text):
    length = len(text)
    length_band = next(
        name for limit, name in ((12, "#len<=12"), (32, "#len13-32"),
                                 (64, "#len33-64"), (math.inf, "#len65+"))
        if length <= limit
    )
    result = {text[start:start + size] for size in (1, 2, 3)
              for start in range(length - size + 1)}
    result.add(length_band)
    clauses = [part for part in re.split(r"[,.;:!?、。…—]", text) if part.strip()]
    result.add(("#parts1", "#parts2", "#parts3+")[max(1, min(len(clauses), 3)) - 1])
    words = [re.findall(r"[a-z]+|[\u3400-\u9fff]", clause) for clause in clauses]
    if any(len(a) >= 2 and len(b) >= 2 and a[0] == b[0] for a, b in zip(words, words[1:])):
        result.add("#restart")
    tokens = [token for clause in words for token in clause]
    bigrams = list(zip(tokens, tokens[1:]))
    if any(bigrams[i] in bigrams[i+3:i+6] for i in range(len(bigrams))):
        result.add("#nearEcho")
    has_han = any(token[0] >= "\u3400" for token in tokens)
    has_latin = any("a" <= token[0] <= "z" for token in tokens)
    if has_han or has_latin:
        result.add("#scriptMixed" if has_han and has_latin else "#scriptHan" if has_han else "#scriptLatin")
    for n in range(1, 9):
        for start in range(len(tokens) - 2*n + 1):
            block = tokens[start:start+n]
            if block == tokens[start+n:start+2*n]:
                result.add("#repeat2")
                if block == tokens[start+2*n:start+3*n]:
                    result.add("#repeat3")
    return result


def read_split(name):
    with (CORPUS / f"{name}.tsv").open(encoding="utf-8", newline="") as stream:
        return [(row["family"], {"direct": 1, "writer": 0}[row["route"]], normalized(row["text"]))
                for row in csv.DictReader(stream, delimiter="\t")]


def fit(train):
    # ASR may omit sentence-final punctuation. Teach both forms the same action.
    examples = [(features(form), label) for _, label, text in train
                for form in dict.fromkeys((text, text.rstrip("。.!?"),
                                           text.translate(str.maketrans("", "", ",;:、。.!?"))))]
    frequency = Counter(feature for _, _, text in train for feature in features(text))
    vocabulary = sorted(key for key, count in frequency.items() if count >= 2)
    index = {key: position for position, key in enumerate(vocabulary)}
    encoded = [(sorted(index[key] for key in row if key in index), label)
               for row, label in examples]
    weights = [0.] * len(vocabulary)
    bias = -1.
    for _ in range(300):
        gradient = [0.] * len(weights)
        bias_gradient = 0.
        for row, label in encoded:
            score = bias + sum(weights[j] for j in row)
            residual = label - 1 / (1 + math.exp(-score))
            bias_gradient += residual
            for j in row:
                gradient[j] += residual
        bias += 0.5 * bias_gradient / len(examples)
        weights = [w + 0.5 * (g / len(examples) - 0.002 * w)
                   for w, g in zip(weights, gradient)]
    return round(bias, 6), {key: round(w, 6) for key, w in zip(vocabulary, weights) if round(w, 6)}


def score(text, bias, weights):
    return bias + sum(weights.get(key, 0.) for key in sorted(features(text)))


def cutoff(calibration, bias, weights):
    unsafe = [score(form, bias, weights)
              for _, label, text in calibration if not label
              for form in (text, text.rstrip("。.!?"))]
    return round(max(0., max(unsafe)) + 0.15, 6)


def main():
    train, calibration = (read_split(name) for name in ("train", "calibration"))
    if {row[0] for row in train} & {row[0] for row in calibration}:
        raise ValueError("Training and calibration share an expression family")
    texts = [row[2] for row in train + calibration]
    if len(set(texts)) != len(texts):
        raise ValueError("Duplicate normalized transcript in the corpus")

    families = sorted({row[0] for row in train}, key=lambda name: hashlib.sha256(name.encode()).digest())
    folds = {family: i % 5 for i, family in enumerate(families)}
    members = []
    for excluded in [0, 1, 2, 3, 4, None]:
        subset = [row for row in train if folds[row[0]] != excluded]
        bias, weights = fit(subset)
        threshold = cutoff(calibration, bias, weights)
        members.append({"bias": bias, "threshold": threshold, "weights": weights})

    passed = [label for _, label, text in calibration
              if all(score(text, model["bias"], model["weights"]) >= model["threshold"] for model in members)]
    if not passed or not all(passed):
        raise ValueError("Calibration must allow direct transcripts with zero false releases")

    model = {"version": 4, "models": members}
    OUTPUT.write_text(json.dumps(model, ensure_ascii=False, separators=(",", ":")) + "\n", encoding="utf-8")
    direct = sum(label for _, label, _ in calibration)
    print(f"train={len(train)} families={len(families)}, "
          f"calibration={len(calibration)} families={len({r[0] for r in calibration})}, "
          f"eligible released={len(passed)}/{direct}, false releases=0/{len(calibration) - direct}")


if __name__ == "__main__":
    main()
