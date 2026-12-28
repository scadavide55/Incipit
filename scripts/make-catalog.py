#!/usr/bin/env python3
"""Writes Incipit/Resources/catalog.json.

To add a model, add a line to MODELS and run this script. Sizes, hashes, revision,
license and the values used for the memory estimate all come from Hugging Face;
only the first part of each GGUF file is read, never the whole model.
"""
import json
import pathlib
import struct
import sys
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUTPUT = ROOT / "Incipit" / "Resources" / "catalog.json"
HUB = "https://huggingface.co"
# The default quantization comes first in `quants`; the others go in the card's menu.
# OpenAI's figures. The Hub counts GPT-2's shared weights twice, and for a repository
# holding several models it reports whichever file it looked at.
GPT2_PARAMETERS = {"gpt2-small": 124_439_808, "gpt2-medium": 354_823_168,
                   "gpt2-large": 774_030_080, "gpt2-xl": 1_557_611_200,
                   # The MLX files also count fixed attention masks, which are not parameters.
                   "gpt2-small-mlx": 124_439_808, "gpt1-mlx": 116_534_784}
OTHER_SMALL = ["Q8_0", "Q4_K_M", "Q5_K_M", "Q6_K"]
OTHER_LARGE = ["Q4_K_M", "Q5_K_M", "Q6_K", "Q8_0"]

MLX_FILES = ["config.json", "generation_config.json", "merges.txt", "model.safetensors",
             "tokenizer.json", "tokenizer_config.json", "vocab.json"]


def gguf(id, group, name, repo, stem, quants, summary, **extra):
    return dict(id=id, group=group, name=name, repo=repo, stem=stem, quants=quants,
                summary=summary, format="gguf", **extra)


def mlx(id, group, name, repo, summary, **extra):
    return dict(id=id, group=group, name=name, repo=repo, summary=summary, format="mlx", **extra)


MODELS = [
    mlx("gpt1-mlx", "classics", "GPT-1", "openai-community/openai-gpt",
        "The first GPT, from 2018. Writes in lowercase and remembers very little. A piece of history.",
        enabled=False),
    gguf("gpt2-small", "classics", "GPT-2 Small", "rgerganov/gpt-2-gguf", "gpt2-small-{}.gguf", ["f16"],
         "The smallest GPT-2. Very fast, and loses the thread quickly.",
         license="mit", licenseNote="License of OpenAI's original GPT-2 release; the converted file states none."),
    mlx("gpt2-small-mlx", "classics", "GPT-2 Small (MLX)", "openai-community/gpt2",
        "The smallest GPT-2, run with Apple's MLX instead of llama.cpp.", enabled=False),
    gguf("gpt2-medium", "classics", "GPT-2 Medium", "mradermacher/gpt2-medium-GGUF",
         "gpt2-medium.{}.gguf", ["Q8_0"], "A step up from Small, still very quick."),
    gguf("gpt2-large", "classics", "GPT-2 Large", "Alcoft/gpt2-large-GGUF",
         "gpt2-large_{}.gguf", ["Q8_0"], "Holds a paragraph together most of the time."),
    gguf("gpt2-xl", "classics", "GPT-2 XL", "ddh0/GPT-2-XL-GGUF", "GPT-2-XL-{}.gguf", ["q8_0"],
         "The largest GPT-2, famous for its odd, vivid stories. A good first choice.", recommended=True),
    gguf("pythia-1.4b", "classics", "Pythia 1.4B", "mradermacher/pythia-1.4b-GGUF",
         "pythia-1.4b.{}.gguf", OTHER_SMALL, "A research model trained on a documented collection of texts."),

    gguf("smollm2-135m", "small", "SmolLM2 135M", "QuantFactory/SmolLM2-135M-GGUF",
         "SmolLM2-135M.{}.gguf", OTHER_SMALL, "Tiny and instant. Good for seeing how a small model thinks."),
    gguf("smollm2-360m", "small", "SmolLM2 360M", "QuantFactory/SmolLM2-360M-GGUF",
         "SmolLM2-360M.{}.gguf", OTHER_SMALL, "Small and very fast, with surprisingly tidy sentences."),
    gguf("qwen3-0.6b", "small", "Qwen3 0.6B", "mradermacher/Qwen3-0.6B-Base-GGUF",
         "Qwen3-0.6B-Base.{}.gguf", OTHER_SMALL, "A compact recent model that knows many languages."),
    gguf("smollm2-1.7b", "small", "SmolLM2 1.7B", "Wusul/SmolLM2-1.7B-Q8_0-GGUF",
         "smollm2-1.7b-{}.gguf", ["q8_0"], "A modern small model. Clear English, more sensible than GPT-2."),
    gguf("qwen3.5-2b", "small", "Qwen3.5 2B", "mradermacher/Qwen3.5-2B-Base-GGUF",
         "Qwen3.5-2B-Base.{}.gguf", OTHER_SMALL, "Recent, multilingual and able to read very long texts."),

    gguf("smollm3-3b", "medium", "SmolLM3 3B", "mradermacher/SmolLM3-3B-Base-GGUF",
         "SmolLM3-3B-Base.{}.gguf", OTHER_LARGE, "Good all-round writing in a few European languages."),
    gguf("gemma3-4b", "medium", "Gemma 3 4B", "mradermacher/gemma-3-4b-pt-GGUF",
         "gemma-3-4b-pt.{}.gguf", OTHER_LARGE, "Google's small model. Fluent prose in many languages."),
    gguf("qwen3.5-4b", "medium", "Qwen3.5 4B", "mradermacher/Qwen3.5-4B-Base-GGUF",
         "Qwen3.5-4B-Base.{}.gguf", OTHER_LARGE, "Strong for its size, with a long memory."),
    gguf("mistral-7b", "medium", "Mistral 7B", "TheBloke/Mistral-7B-v0.1-GGUF",
         "mistral-7b-v0.1.{}.gguf", OTHER_LARGE, "A well-loved base model with a natural writing voice."),
    gguf("qwen3-8b", "medium", "Qwen3 8B", "mradermacher/Qwen3-8B-Base-GGUF",
         "Qwen3-8B-Base.{}.gguf", OTHER_LARGE, "Capable and knowledgeable."),
    gguf("qwen3.5-9b", "medium", "Qwen3.5 9B", "mradermacher/Qwen3.5-9B-Base-GGUF",
         "Qwen3.5-9B-Base.{}.gguf", OTHER_LARGE, "The most capable model in this group."),

    gguf("mistral-nemo-12b", "large", "Mistral Nemo 12B", "QuantFactory/Mistral-Nemo-Base-2407-GGUF",
         "Mistral-Nemo-Base-2407.{}.gguf", OTHER_LARGE, "Rich, expressive writing. Popular for stories."),
    gguf("mistral-small-24b", "large", "Mistral Small 24B", "mradermacher/Mistral-Small-24B-Base-2501-GGUF",
         "Mistral-Small-24B-Base-2501.{}.gguf", OTHER_LARGE, "A large model for Macs with plenty of memory."),
    gguf("qwen3-30b-a3b", "large", "Qwen3 30B A3B", "mradermacher/Qwen3-30B-A3B-Base-GGUF",
         "Qwen3-30B-A3B-Base.{}.gguf", OTHER_LARGE,
         "Large, but uses only part of itself for each word, so it stays fast."),
    gguf("qwen3.5-35b-a3b", "large", "Qwen3.5 35B A3B", "mradermacher/Qwen3.5-35B-A3B-Base-GGUF",
         "Qwen3.5-35B-A3B-Base.{}.gguf", OTHER_LARGE,
         "The most capable here. Needs a Mac with plenty of memory."),
]


def request(url, headers=None):
    all_headers = {"User-Agent": "catalog-script"}
    all_headers.update(headers or {})
    return urllib.request.urlopen(urllib.request.Request(url, headers=all_headers), timeout=60)


def gguf_header(repo, revision, name):
    """Key-value pairs that come before the tokenizer in a GGUF header."""
    data = request(f"{HUB}/{repo}/resolve/{revision}/{name}", {"Range": "bytes=0-262143"}).read()
    if data[:4] != b"GGUF":
        sys.exit(f"{name}: not a GGUF file")
    offset = 24
    pair_count = struct.unpack_from("<Q", data, 16)[0]
    formats = {0: "B", 1: "b", 2: "H", 3: "h", 4: "I", 5: "i", 6: "f", 7: "?", 10: "Q", 11: "q", 12: "d"}

    def value(kind):
        nonlocal offset
        if kind == 8:
            length = struct.unpack_from("<Q", data, offset)[0]
            text = data[offset + 8:offset + 8 + length].decode("utf-8", "replace")
            offset += 8 + length
            return text
        if kind == 9:
            element, count = struct.unpack_from("<IQ", data, offset)
            offset += 12
            return [value(element) for _ in range(count)]
        number = struct.unpack_from("<" + formats[kind], data, offset)[0]
        offset += struct.calcsize("<" + formats[kind])
        return number

    pairs = {}
    for _ in range(pair_count):
        key = value(8)
        if key.startswith("tokenizer."):
            break
        kind = struct.unpack_from("<I", data, offset)[0]
        offset += 4
        pairs[key] = value(kind)
    return pairs


def memory_values(pairs, parameters):
    """What the app needs to estimate context memory and speed."""
    arch = pairs["general.architecture"]
    get = lambda key, default=None: pairs.get(f"{arch}.{key}", default)
    blocks = get("block_count")
    heads = get("attention.head_count")
    width = get("embedding_length")
    experts, used = get("expert_count", 0), get("expert_used_count", 0)
    active = 1.0
    if experts and used:
        expert_weights = blocks * experts * 3 * width * get("expert_feed_forward_length")
        active = (parameters - expert_weights * (1 - used / experts)) / parameters
    # Hybrid models keep a growing cache only in some layers.
    interval = get("full_attention_interval", 1)
    return dict(
        architecture=arch,
        contextLength=get("context_length"),
        cacheLayers=blocks // interval,
        cacheHeads=get("attention.head_count_kv", heads),
        keyLength=get("attention.key_length", width // heads),
        valueLength=get("attention.value_length", width // heads),
        activeFraction=round(active, 4),
    )


def build(model):
    repo = model["repo"]
    info = json.load(request(f"{HUB}/api/models/{repo}?blobs=true"))
    if info.get("gated"):
        sys.exit(f"{repo} is gated")
    revision = info["sha"]
    files = {entry["rfilename"]: entry for entry in info["siblings"]}

    def file_record(name):
        entry = files.get(name)
        if not entry:
            sys.exit(f"{repo}: {name} is missing")
        record = {"name": name, "size": entry["size"]}
        if entry.get("lfs"):
            record["sha256"] = entry["lfs"]["sha256"]
        else:
            record["gitSha1"] = entry["blobId"]
        return record

    license = model.get("license") or (info.get("cardData") or {}).get("license")
    if not license:
        sys.exit(f"{repo}: no license")
    result = {key: model[key] for key in ("id", "group", "name", "summary", "format", "repo")}
    result.update(revision=revision, license=license)
    for key in ("licenseNote", "recommended", "enabled"):
        if key in model:
            result[key] = model[key]

    if model["format"] == "gguf":
        result["variants"] = [
            {"quant": quant.upper(), "files": [file_record(model["stem"].format(quant))]}
            for quant in model["quants"]
        ]
        parameters = GPT2_PARAMETERS.get(model["id"]) or info["gguf"]["total"]
        result["parameters"] = parameters
        first = result["variants"][0]["files"][0]["name"]
        result.update(memory_values(gguf_header(repo, revision, first), parameters))
    else:
        names = [name for name in MLX_FILES if name in files]
        result["variants"] = [{"quant": "F32", "files": [file_record(name) for name in names]}]
        config = json.load(request(f"{HUB}/{repo}/resolve/{revision}/config.json"))
        heads = config["n_head"]
        result.update(
            parameters=GPT2_PARAMETERS.get(model["id"]) or info["safetensors"]["total"], architecture=config["model_type"],
            contextLength=config["n_positions"], cacheLayers=config["n_layer"], cacheHeads=heads,
            keyLength=config["n_embd"] // heads, valueLength=config["n_embd"] // heads, activeFraction=1.0)
    print(f"{result['id']:20} {result['architecture']:10} {result['variants'][0]['files'][0]['size']:>12}")
    return result


if __name__ == "__main__":
    catalog = {"models": [build(model) for model in MODELS]}
    OUTPUT.write_text(json.dumps(catalog, indent=1) + "\n")
    print(f"{len(catalog['models'])} models written to {OUTPUT.relative_to(ROOT)}")
