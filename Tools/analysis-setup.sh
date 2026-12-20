#!/bin/bash
# Optional offline DJ tools. No argument means a read-only local audit.
set -eu
cd "$(dirname "$0")/.."
exec python3 -IB - "$@" <<'PY'
import argparse
import hashlib
from importlib import metadata
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tempfile

root = Path.cwd()
build = root / ".build"
tools = root / "Tools"
groups = ("stems", "beats", "sections", "speech", "timing", "multilingual")
p = argparse.ArgumentParser(prog="bash Tools/analysis-setup.sh",
    description="Check local DJ analysis tools. Only --install downloads or builds anything.")
mode = p.add_mutually_exclusive_group()
mode.add_argument("--check", action="store_true", help="verify installed packages, binaries and SHA-256 (default)")
mode.add_argument("--dry-run", action="store_true", help="show pins, paths and missing dependencies without writing")
mode.add_argument("--install", action="store_true", help="install the named components under .build")
p.add_argument("components", nargs="*", help="all, or a selection of " + ", ".join(groups))
args = p.parse_args()
if args.install and not args.components:
    p.error("name a component or explicitly request all")
if any(name not in groups + ("all",) for name in args.components):
    p.error("unknown component")
selected = set(groups if not args.components or "all" in args.components else args.components)
if "sections" in selected:
    selected.add("beats")
if "multilingual" in selected:
    selected.add("timing")
if selected - {"speech"}:
    selected.add("stems")
print("Selected", ", ".join(x for x in groups if x in selected), flush=True)
if "stems" in selected:
    print("HTDemucs weight licensing is unclear. See Tools/analysis-setup.md.")
if "multilingual" in selected:
    print("MMS_FA alignment weights are CC BY-NC 4.0 (noncommercial).")

# These targets are deliberately separate. The MPS port requires Torch >= 2.8.
envs, extras, weights = {}, {}, {}
if "stems" in selected:
    envs["stems"] = "torch==2.7.1 torchaudio==2.7.1 demucs==4.1.0 numpy==2.5.5 soundfile==0.14.0 einops==0.8.2"
    weights["stems/hub/checkpoints/955717e8-8726e21a.th"] = (
        "https://dl.fbaipublicfiles.com/demucs/hybrid_transformer/955717e8-8726e21a.th",
        "8726e21a993978c7ba086d3872e7608d7d5bfca646ca4aca459ffda844faa8b4")
if "beats" in selected:
    extras["beat-packages"] = "beat-this==1.1.0 rotary-embedding-torch==0.8.9 soxr==1.0.0"
    weights["beat-models/final0.ckpt"] = (
        "https://cloud.cp.jku.at/public.php/dav/files/7ik4RrBKTS273gp/final0.ckpt",
        "8c328b45f59d8dd3dff219253ff6a8d6482be57d0133a29140e2febbf8eb8331")
if "sections" in selected:
    envs["form"] = ("torch==2.8.0 torchaudio==2.8.0 all-in-one-mps==1.0.0 natten-mps==0.3.3 "
                    "numpy==2.3.5 scipy==1.18.1 soundfile==0.14.0 omegaconf==2.3.1 "
                    "demucs==4.1.0 librosa==1.0.1 numba==0.68.1")
    folds = json.loads((tools / "section-models.json").read_text())
    if len(folds) != 8:
        raise SystemExit("Expected eight section model pins")
    for i, (name, digest) in enumerate(folds):
        if not re.fullmatch(r"harmonix-fold%d-[a-z0-9]+\.pth" % i, name):
            raise SystemExit("Unexpected fold name")
        weights[f"section-models/fold{i}.pth"] = ("https://huggingface.co/taejunkim/allinone/resolve/main/" + name, digest)
if "speech" in selected:
    for target, digest in [
        ("speech/ggml-base.en.bin", "a03779c86df3323075f5e796cb2ce5029f00ec8869eee3fdfb897afe36c6d002"),
        ("speech/ggml-small.en.bin", "c6138d6d58ecc8322097e0f987c32f1be8bb0a18532a3f88f734d1bbf9c41e5d"),
        ("stems-audio/.tools/ggml-small.bin", "1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b")
    ]:
        weights[target] = ("https://huggingface.co/ggerganov/whisper.cpp/resolve/main/" + Path(target).name, digest)
if "timing" in selected:
    name = "wav2vec2_fairseq_base_ls960_asr_ls960.pth"
    weights["phonetics/" + name] = ("https://download.pytorch.org/torchaudio/models/" + name,
        "488fd4f16de84438ffc945334278c1b9fb9b7159a806c1080b16111a958c945d")
if "multilingual" in selected:
    extras["phonetics/python"] = "uroman==1.3.1.1 regex==2026.12.10"
    weights["phonetics/model.pt"] = (
        "https://dl.fbaipublicfiles.com/mms/torchaudio/ctc_alignment_mling_uroman/model.pt",
        "20ef12963ab4924bef49ac4fc7f58ad5da2ee43b2c11bc8c853c9b90ecdbc680")


def sha256(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def verify(path, digest):
    if not path.is_file() or path.is_symlink() or sha256(path) != digest:
        raise SystemExit(f"SHA-256 mismatch or invalid weight file at {path}. Existing files were preserved.")


def canonical(s):
    return re.sub(r"[-_.]+", "-", s).lower()


def missing(directory, specs):
    available = {canonical(d.metadata["Name"]): d.version
                 for d in metadata.distributions(path=[str(directory)])}
    result = []
    for pin in specs.split():
        name, version = pin.split("==")
        installed = available.get(canonical(name))
        if installed != version:
            result.append(pin)
            if installed and args.install:
                raise SystemExit(f"Found {name} {installed} in {directory}, expected {pin}. "
                                 "Preserve this environment and install in a clean checkout.")
    return result


def executable(path):
    return path.is_file() and os.access(path, os.X_OK)


def run(*cmd):
    subprocess.run(list(cmd), check=True)


def ensure_packages(folder, specs, extra):
    env = build / ("stems" if extra else folder)
    py = env / "bin/python"
    dest = build / folder if extra else env / "lib/python3.12/site-packages"
    need = missing(dest, specs)
    if args.dry_run:
        print("Packages", dest.relative_to(root), specs)
    if not extra and (not executable(py) or not (env / "pyvenv.cfg").is_file()):
        if not args.install:
            print("Missing Python environment", env.relative_to(root))
            return False
        if (env / "pyvenv.cfg").exists() or (env / "bin").exists():
            raise SystemExit(f"Broken environment at {env}. Use a clean checkout.")
        run("python3.12", "-IB", "-m", "venv", env)
    if not extra:
        valid = subprocess.run([py, "-IB", "-c",
            "import sys,platform;sys.exit(not (sys.version_info[:2]==(3,12) and "
            "platform.machine()=='arm64' and sys.prefix!=sys.base_prefix and sys.prefix==sys.argv[1]))",
            str(env)]).returncode == 0
        if not valid:
            print("Requires a local arm64 Python 3.12 venv", env)
            return False
    pip = [py, "-IB", "-m", "pip", "--isolated", "--disable-pip-version-check",
           "--no-cache-dir", "--require-virtualenv"]
    if need:
        print("Missing or wrong version", folder, *need, flush=True)
        if not args.install:
            return False
        # Never let pip fall through to the user's Python installation.
        target = ["--target", dest, "--no-deps"] if extra else []
        run(*pip, "install", *target, *(need if extra else specs.split()))
        if missing(dest, specs):
            return False
    if not extra and subprocess.run([*pip, "check"]).returncode:
        return False
    print("OK packages", folder)
    return True


def fetch(path, url, digest):
    path.parent.mkdir(parents=True, exist_ok=True)
    # Stage and check on the destination volume. Link only a complete,
    # verified file, without replacing an existing or concurrently added one.
    with tempfile.NamedTemporaryFile(dir=path.parent, prefix=".weight-") as tmp:
        run("curl", "-q", "--fail", "--location", "--proto", "=https", "--proto-redir",
            "=https", "--retry", "3", "--connect-timeout", "30", "--output", tmp.name, url)
        verify(Path(tmp.name), digest)
        os.link(tmp.name, path)


def main():
    cli = build / "speech/build/bin/whisper-cli"
    decoder = build / "stems-audio/.tools/decode"
    source = tools / "StemDecode.swift"
    needed = {"curl"}
    if envs:
        needed.update(["python3.12", "swiftc"])
    if "speech" in selected:
        needed.update(["cmake", "git", "ffmpeg", "clang"])
    problems = []
    if args.install:
        for item in [*weights, *envs, *extras, "speech", "stems-audio/.tools"]:
            if (build / item).resolve() != build / item:
                raise SystemExit(f"Refusing to install through a redirected path at .build/{item}")
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        problems.append("These pins target an Apple Silicon Mac with native Python.")
    for cmd in sorted(needed):
        if not shutil.which(cmd):
            problems.append("Missing tool " + cmd)
    todo = []
    for name, (url, digest) in weights.items():
        path = build / name
        if not re.fullmatch("[0-9a-f]{64}", digest):
            raise SystemExit("Invalid SHA-256 pin for " + name)
        if args.dry_run:
            print(name, digest, url)
        if path.exists() or path.is_symlink():
            verify(path, digest)
            print("OK SHA-256", name)
        else:
            todo.append((path, url, digest))
            print("Missing model", name)
    if args.install and problems:
        raise SystemExit("\n".join(problems))
    for extra, packages in [(False, envs), (True, extras)]:
        for folder, specs in packages.items():
            if not ensure_packages(folder, specs, extra):
                if args.install:
                    raise SystemExit("Unusable Python environment")
                problems.append("Incomplete packages at " + folder)
    if args.install:
        for item in todo:
            fetch(*item)
            print("Installed and verified", item[0].relative_to(root))
    if envs and (not executable(decoder) or decoder.stat().st_mtime < source.stat().st_mtime):
        if args.install:
            decoder.parent.mkdir(parents=True, exist_ok=True)
            with tempfile.TemporaryDirectory(dir=decoder.parent) as temp:
                target = Path(temp) / "decode"
                run("swiftc", "-O", "-module-cache-path", decoder.parent / "cache", source, "-o", target)
                target.replace(decoder)
        else:
            problems.append("Missing or stale Swift decoder")
    if "speech" in selected:
        # Reuse the project's pinned v1.7.6 build. Both English weights
        # have already passed the stronger preflight above.
        if args.install and not executable(cli):
            run("/bin/bash", tools / "transcribe-setup.sh", "--precise")
        head = build / "speech/whisper.cpp/.git/HEAD"
        if not head.is_file() or head.read_text().strip() != "a8d002cfd879315632a579e73f0148d06959de36":
            problems.append("Expected the detached whisper.cpp v1.7.6 checkout")
        if not executable(cli):
            problems.append("Missing whisper-cli")
    if not args.install and todo:
        problems.append(f"{len(todo)} weights missing")
    for issue in problems:
        print(issue)
    if args.dry_run:
        print("Dry run only. No changes.")
        return 0
    if problems:
        return 1
    print("Selected components verified. No music was processed.")
    return 0


try:
    sys.exit(main())
except (OSError, subprocess.CalledProcessError) as exc:
    sys.exit(str(exc))
PY
