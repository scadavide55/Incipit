#!/usr/bin/env python3
"""Writes reference token numbers and scores from Hugging Face transformers,
which the MLX engine is tested against.

Needs torch and transformers in a temporary environment:
    make-parity.py <folder of model folders> <output.json>
"""
import json
import pathlib
import sys

import torch
from transformers import AutoModelForCausalLM, AutoTokenizer

PROMPTS = [
    "The capital of France is",
    "Once upon a time, in a small village by the sea, there lived an old fisherman who",
    "It's 1984; they'd said we'll never go back... weren't they right?\n\n\"No,\" she replied -- loudly!",
    "Café naïve façade: 42 € or $3.50 (roughly) 🌊  two  spaces",
    "def add(a, b):\n    return",
]
# Longer than one prompt chunk of the engine, for models that can hold it.
LONG = "The train left the station at dawn and ran along the coast for hours. " * 40


def main(models, output):
    result = {}
    for folder in sorted(pathlib.Path(models).iterdir()):
        if not (folder / "config.json").exists():
            continue
        tokenizer = AutoTokenizer.from_pretrained(folder)
        model = AutoModelForCausalLM.from_pretrained(folder, dtype=torch.float32).eval()
        context = getattr(model.config, "n_positions", None) or model.config.max_position_embeddings
        cases = []
        for text in PROMPTS + [LONG]:
            ids = tokenizer(text)["input_ids"]
            if len(ids) > context:
                continue
            with torch.no_grad():
                logits = model(torch.tensor([ids])).logits[0, -1]
            top = torch.topk(logits, 10).indices.tolist()
            sample = top + list(range(0, logits.numel(), max(1, logits.numel() // 200)))
            cases.append({"text": text, "ids": ids, "top": top,
                          "logits": [[i, round(logits[i].item(), 5)] for i in sample]})
        result[folder.name] = cases
        print(folder.name, len(cases), "cases")
    pathlib.Path(output).write_text(json.dumps(result, ensure_ascii=False, separators=(",", ":")))


if __name__ == "__main__":
    main(*sys.argv[1:3])
