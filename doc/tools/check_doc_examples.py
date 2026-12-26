#!/usr/bin/env python3
"""Compile every complete example in the README and documentation, plus every tutorial program.

A block counts as a complete example when it starts with `module main` and defines `fn main`.
Fragments and API snippets are skipped on purpose: many of them reference scene state that only
exists inside a larger program. The README must contain the complete rotating-cube example so its
first copy-and-run program stays tested. Every standalone tutorial program under
`tutorials/files/` (a `.v` file that starts with `module main` and defines `fn main`) is compiled
in place.

Run from the neomys directory:

    python3 doc/tools/check_doc_examples.py

Generated documentation sources go to `.doccheck/`; binaries go to the system temp directory.
Exit status is 1 when any example fails to build.
"""

from __future__ import annotations

import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / ".doccheck"
BLOCK = re.compile(r"```v\n(.*?)```", re.S)


def is_program(text: str) -> bool:
    return text.lstrip().startswith("module main") and "fn main(" in text


def output_name(md: Path, index: int) -> str:
    stem = "_".join(md.relative_to(ROOT).with_suffix("").parts)
    return f"{stem}_{index}.v"


def main() -> int:
    shutil.rmtree(OUT, ignore_errors=True)
    OUT.mkdir()
    targets: list[tuple[str, Path]] = []
    pages = [ROOT / "README.md", *sorted((ROOT / "doc").glob("*.md"))]
    readme_examples = 0
    readme_cube = False
    for md in pages:
        for i, block in enumerate(BLOCK.findall(md.read_text())):
            if not is_program(block):
                continue
            name = output_name(md, i)
            src = OUT / name
            src.write_text(block)
            targets.append((name, src))
            if md == ROOT / "README.md":
                readme_examples += 1
                if "create_sdl_window(" in block and "cube_mesh(" in block:
                    readme_cube = True

    if readme_examples == 0:
        print("error: README.md has no complete example", file=sys.stderr)
        return 1
    if not readme_cube:
        print("error: README.md rotating-cube example is missing or incomplete", file=sys.stderr)
        return 1

    tutorials = []
    for src in sorted((ROOT / "tutorials" / "files").rglob("*.v")):
        if is_program(src.read_text()):
            tutorials.append(src)
    if not tutorials:
        print("error: no tutorial source files found", file=sys.stderr)
        return 1
    for src in tutorials:
        targets.append((str(src.relative_to(ROOT)), src))

    doc_examples = len(targets) - len(tutorials)
    failures = 0
    with tempfile.TemporaryDirectory() as tmp:
        for i, (label, src) in enumerate(sorted(targets)):
            binary = Path(tmp) / f"example_{i}"
            result = subprocess.run(
                ["v", "-o", str(binary), str(src)],
                cwd=ROOT,
                capture_output=True,
                text=True,
            )
            if result.returncode == 0:
                print(f"ok   {label}")
                continue
            failures += 1
            print(f"fail {label}")
            print("\n".join(result.stdout.splitlines()[:12]))
            print("\n".join(result.stderr.splitlines()[:12]))
    print(f"{doc_examples} doc/README examples and {len(tutorials)} tutorial files, {failures} failures")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
