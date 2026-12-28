#!/usr/bin/env python3
"""Writes THIRD_PARTY_NOTICES.md: the license of everything compiled into Incipit.

Swift package licenses come from the checkouts of the last build, the llama.cpp
ones from its repository at the bundled tag (needs the `gh` command). Run it
again after changing a dependency or the llama.cpp version.
"""
import glob
import json
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
TAG = re.search(r"^TAG=(\S+)", (ROOT / "scripts/fetch-llama.sh").read_text(), re.M).group(1)
BORINGSSL = "0.20261208.0"  # vendor/cpp-httplib/CMakeLists.txt at that tag

found = glob.glob(str(pathlib.Path.home() / "Library/Developer/Xcode/DerivedData/Incipit-*/SourcePackages/checkouts"))
if not found:
    sys.exit("Build the app once first, so the package sources are there.")
CHECKOUTS = pathlib.Path(found[0])
VERSIONS = {
    pin["identity"].lower(): pin["state"].get("version", pin["state"]["revision"][:12])
    for pin in json.loads(
        (ROOT / "Incipit.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved").read_text())["pins"]
}


def remote(repo, path, ref):
    return subprocess.run(
        ["gh", "api", f"repos/{repo}/contents/{path}?ref={ref}", "-H", "Accept: application/vnd.github.raw"],
        check=True, capture_output=True, text=True).stdout


def llama(path):
    return remote("ggml-org/llama.cpp", path, TAG)


def local(path):
    return (CHECKOUTS / path).read_text()


sections = []


def add(name, note, *texts):
    body = "\n\n".join(f"```text\n{text.strip()}\n```" for text in texts)
    sections.append(f"## {name}\n\n{note}\n\n{body}\n")


# The model engine for GGUF: llama-server and its libraries.
add("llama.cpp and ggml", f"Release {TAG}, bundled as `llama-server` and its libraries. MIT. "
    "https://github.com/ggml-org/llama.cpp", llama("LICENSE"))
add("cpp-httplib", "Part of the llama.cpp build. MIT.", llama("vendor/cpp-httplib/LICENSE"))
add("nlohmann/json", "Part of the llama.cpp and MLX builds. MIT.", llama("licenses/LICENSE-jsonhpp"))
add("BoringSSL", f"Version {BORINGSSL}, linked into llama.cpp.",
    remote("google/boringssl", "LICENSE", BORINGSSL))
miniaudio = llama("vendor/miniaudio/miniaudio.h")
add("miniaudio", "Part of the llama.cpp build. Public domain or MIT No Attribution.",
    miniaudio[miniaudio.rindex("This software is available as a choice"):].replace("*/", ""))
add("Wuffs", "Part of the llama.cpp build. Apache 2.0 or MIT.", llama("vendor/wuffs/LICENSE"))
subprocess_h = llama("vendor/sheredom/subprocess.h")
add("subprocess.h", "Part of the llama.cpp build. Unlicense.", subprocess_h[:subprocess_h.index("#ifndef")].strip("/* \n"))
add("xxHash", "Part of the llama.cpp build. BSD 2-Clause.", llama("vendor/hash/xxhash/LICENSE"))
add("SHA-1, SHA-256 and rotate-bits", "Small hashing sources in the llama.cpp build.",
    llama("vendor/hash/sha1/sha1.c")[:600].split("#include")[0],
    llama("vendor/hash/sha256/LICENSE"), llama("vendor/hash/rotate-bits/LICENSE.md"))

# The MLX engine and what it compiles.
cmlx = "mlx-swift/Source/Cmlx"
add("MLX Swift", f"Version {VERSIONS['mlx-swift']}. MIT. https://github.com/ml-explore/mlx-swift",
    local("mlx-swift/LICENSE"))
add("MLX and MLX-C", "Compiled into MLX Swift. MIT.", local(f"{cmlx}/mlx/LICENSE"), local(f"{cmlx}/mlx-c/LICENSE"))
third = local(f"{cmlx}/mlx/ACKNOWLEDGMENTS.md")
add("Third-party code inside MLX", "As listed by MLX.", third[third.index("# Third-Party Software"):].replace("```", ""))
add("metal-cpp", "Compiled into MLX. Apache 2.0.", local(f"{cmlx}/metal-cpp/LICENSE.txt"))
add("{fmt}", "Compiled into MLX. MIT with an exception.", local(f"{cmlx}/fmt/LICENSE"))

# Swift packages linked into the app.
for folder, note in [
    ("mlx-swift-lm", "MIT"), ("swift-transformers", "Apache 2.0"), ("swift-jinja", "Apache 2.0"),
    ("swift-huggingface", "Apache 2.0"), ("EventSource", "MIT"), ("yyjson", "MIT"),
    ("swift-collections", "Apache 2.0 with Runtime Library Exception"),
    ("swift-numerics", "Apache 2.0 with Runtime Library Exception"), ("swift-crypto", "Apache 2.0"),
]:
    files = [f for f in ("LICENSE", "LICENSE.txt", "LICENSE.md", "NOTICE.txt") if (CHECKOUTS / folder / f).exists()]
    add(folder, f"Version {VERSIONS[folder.lower()]}. {note}.", *[local(f"{folder}/{f}") for f in files])

header = """# Third-party notices

Incipit includes the software below. Each part keeps its own license.
Models are not included: each one you download has its own license, shown in the library.
"""
(ROOT / "THIRD_PARTY_NOTICES.md").write_text(header + "\n" + "\n".join(sections))
print(f"{len(sections)} sections")
