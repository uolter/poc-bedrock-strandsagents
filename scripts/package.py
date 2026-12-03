#!/usr/bin/env python3
"""Build the AgentCore "direct code deploy" zip for agent/main.py.

AgentCore always runs on Linux ARM64, so dependencies are cross-installed as
manylinux aarch64 wheels with uv (no Docker required). The resulting zip contains
the dependencies at its root and the agent sources on top, which is the layout
AgentCore expects for code-based deployment.

Usage: python scripts/package.py
Output: build/agent.zip
"""

from __future__ import annotations

import os
import shutil
import stat
import subprocess
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
AGENT_DIR = ROOT / "agent"
BUILD_DIR = ROOT / "build"
DEPS_DIR = BUILD_DIR / "deps"
OUTPUT_ZIP = BUILD_DIR / "agent.zip"

RUNTIME_PYTHON = "3.13"  # must match the runtime value in terraform/main.tf
PLATFORM = "aarch64-manylinux2014"
SKIP_DIRS = {"__pycache__", ".pytest_cache"}
SKIP_FILES = {".DS_Store"}


def run(cmd: list[str]) -> None:
    print("$", " ".join(cmd))
    subprocess.run(cmd, check=True)


def build() -> None:
    if shutil.which("uv") is None:
        sys.exit("uv is required: https://docs.astral.sh/uv/getting-started/installation/")

    if BUILD_DIR.exists():
        shutil.rmtree(BUILD_DIR)
    DEPS_DIR.mkdir(parents=True)

    run(
        [
            "uv",
            "pip",
            "install",
            "--target",
            str(DEPS_DIR),
            "--python-version",
            RUNTIME_PYTHON,
            "--python-platform",
            PLATFORM,
            "--only-binary",
            ":all:",
            "--upgrade",
            "-r",
            str(AGENT_DIR / "requirements.txt"),
        ]
    )

    _fix_bin_scripts(DEPS_DIR)
    os.chmod(AGENT_DIR / "main.py", 0o755)

    print(f"Writing {OUTPUT_ZIP}")
    with zipfile.ZipFile(OUTPUT_ZIP, "w", zipfile.ZIP_DEFLATED) as zf:
        # Layer 1: dependencies
        for path in DEPS_DIR.rglob("*"):
            if path.is_dir() or _skip(path):
                continue
            zf.write(path, path.relative_to(DEPS_DIR))

        # Layer 2: agent code (overrides anything with the same name)
        for path in AGENT_DIR.rglob("*"):
            if path.is_dir() or _skip(path):
                continue
            zf.write(path, path.relative_to(AGENT_DIR))

    size_mb = OUTPUT_ZIP.stat().st_size / (1024 * 1024)
    print(f"Done: {OUTPUT_ZIP} ({size_mb:.1f} MB compressed)")
    if size_mb > 250:
        print("WARNING: zip is larger than 250 MB, AgentCore may reject it.", file=sys.stderr)


def _fix_bin_scripts(deps_dir: Path) -> None:
    """Make console scripts portable inside the AgentCore sandbox.

    `uv pip install --target` rewrites the shebang of every script in bin/ to the
    absolute interpreter path of the installing machine, which does not exist on
    AgentCore. Replace it with a portable shebang and ensure it is executable.
    """
    bin_dir = deps_dir / "bin"
    if not bin_dir.is_dir():
        return

    for entry in bin_dir.iterdir():
        if not entry.is_file():
            continue
        try:
            text = entry.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        if not text.startswith("#!"):
            continue
        first_line, _, rest = text.partition("\n")
        if "python" not in first_line.lower():
            continue
        entry.write_text("#!/usr/bin/env python3\n" + rest, encoding="utf-8")
        entry.chmod(entry.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


def _skip(path: Path) -> bool:
    return path.name in SKIP_FILES or any(part in SKIP_DIRS for part in path.parts)


if __name__ == "__main__":
    build()
