# Incipit

A Mac app for **base language models**: GPT-1, GPT-2 and other models that were never
taught to chat. You write the beginning of something in a text box and the model writes
what comes next, on your Mac.

![Incipit continuing a story with GPT-1](docs/incipit.png)

Base models continue text. They do not answer questions or follow instructions, and they
**can produce false, offensive or disturbing text**. Treat what they write as fiction.

## Features

- One text box. **Continue** (⌘↩) writes from the end of your text, **Stop** (Esc) stops.
- Generated words are tinted, and you can edit everything.
- Undo the last generation, or retry it.
- Click a generated word to see the other words the model considered, and pick one.
- A library of 22 base models you can download with one click, with a note on how well
  each runs on your Mac. Downloads pause, resume and are checked against Hugging Face.
- Add your own GGUF file or MLX model folder, by button or drag and drop.
- Creativity presets, plus temperature, top-p, top-k, min-p, repetition penalty, length,
  seed and stop sequences.
- History saved as you write, with Recently Deleted for 30 days.
- Export to `.txt` or `.md`, and a Markdown preview.
- No account, no API key, no telemetry. The network is used only to download models.

## Requirements

- A Mac with Apple Silicon.
- macOS 14 or later.
- Disk space and memory for the models you pick: from 140 MB to more than 20 GB.

## Installation

1. Download `Incipit-1.0.0.zip` from [Releases](../../releases).
2. Optional: compare it with the published checksum.
   ```bash
   shasum -a 256 Incipit-1.0.0.zip
   ```
3. Unzip it and move `Incipit.app` to your Applications folder.

### Opening it the first time

Incipit is **not notarized by Apple**: it is signed only locally, so macOS refuses to
open it at first and cannot check who made it. If you trust this download:

1. Open Incipit once and close the warning.
2. Go to **System Settings → Privacy & Security**, scroll down, and click **Open Anyway**.

If it still does not open, or a model fails to load afterwards, remove the download mark
from the app and everything inside it:

```bash
xattr -dr com.apple.quarantine /Applications/Incipit.app
```

## Supported models

| Kind | What works |
|---|---|
| GGUF | Base models supported by llama.cpp b13368, which is bundled |
| MLX | GPT-1 and GPT-2 (implemented in Incipit), and architectures supported by mlx-swift-lm 3.33.0 |

The library includes:

- **Classics:** GPT-1, GPT-2 Small, Medium, Large and XL, Pythia 1.4B
- **Small:** SmolLM2 135M, 360M and 1.7B, Qwen3 0.6B, Qwen3.5 2B
- **Medium:** SmolLM3 3B, Gemma 3 4B, Qwen3.5 4B and 9B, Mistral 7B, Qwen3 8B
- **Large:** Mistral Nemo 12B, Mistral Small 24B, Qwen3 30B A3B, Qwen3.5 35B A3B

Models are not part of this repository. Each has its own license, shown in the library.

## Building from source

You need Xcode with the Metal Toolchain, and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
xcodebuild -downloadComponent MetalToolchain
brew install xcodegen
git clone https://github.com/scadavide55/Incipit.git
cd Incipit
xcodegen generate
xcodebuild -project Incipit.xcodeproj -scheme Incipit -configuration Release \
  -destination 'platform=macOS,arch=arm64' build
```

The build downloads the llama.cpp release it bundles and checks its SHA-256.

Tests run with `scripts/test.sh`. Tests that need models are skipped without them; the MLX
ones look for `gpt2`, `openai-gpt` and `SmolLM2-135M` folders in
`TEST_RUNNER_INCIPIT_TEST_MODELS`.

## Limitations

- Apple Silicon only, and not notarized.
- Tested on one Mac: M5, 16 GB, macOS 27.3. Older versions of macOS are untested.
- Base models only: there is no chat.
- Small and old models repeat themselves and lose the thread. GPT-1 writes in lowercase.
- Speed and memory figures for models you have not run are estimates.
- MLX models with 16-bit weights can give scores slightly different from Hugging Face
  transformers.

## License

[MIT](LICENSE). Bundled software keeps its own licenses: see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
