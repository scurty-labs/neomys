#!/usr/bin/env python3
"""Print the API-surface numbers quoted by outlines/neomys/review/05-api-versatility.md.

The review is a decision document, so its counts must be reproducible rather than remembered. This
script counts the module sources in the reviewed tree and prints one line per number; run it from
anywhere and compare with the chapter and its appendix.

Definitions:
  public functions   every `pub fn` in neomys/*.v
  Renderer methods   functions whose receiver is a Renderer (the facade)
  Renderer helpers   other public functions that take `mut r Renderer` (graph, material, font)
  Renderer fields    field lines inside `pub struct Renderer`, private and public
  examples           runnable *.v under shrew/neomys/examples/ and shrew/neomys-examples/
  tests              active test rows in scripts/test-manifest.tsv
"""
import glob
import os
import re

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


def main():
    sources = {path: open(path, encoding="utf-8").read() for path in glob.glob(os.path.join(ROOT, "*.v"))}
    public_functions = sum(len(re.findall(r"^pub fn ", text, re.M)) for text in sources.values())
    methods = sum(len(re.findall(r"^pub fn \([^)]*Renderer[^)]*\) ", text, re.M)) for text in sources.values())
    helpers = 0
    for text in sources.values():
        for line in text.splitlines():
            if not line.startswith("pub fn (") or "Renderer" not in line:
                continue
            receiver = line[line.index("(") + 1:line.index(")")]
            if "Renderer" not in receiver:
                helpers += 1
    structs = sum(len(re.findall(r"^pub struct ", text, re.M)) for text in sources.values())
    enums = sum(len(re.findall(r"^pub enum ", text, re.M)) for text in sources.values())

    renderer = sources[os.path.join(ROOT, "renderer.v")]
    fields = 0
    for line in renderer[renderer.index("pub struct Renderer {"):].splitlines()[1:]:
        if line.startswith("}"):
            break
        if re.match(r"^\t[a-zA-Z_]\w*\s+[\[\]&\w]", line):
            fields += 1

    example_roots = [os.path.join(ROOT, "examples")]
    legacy_examples = os.path.join(ROOT, "..", "neomys-examples")
    if os.path.isdir(legacy_examples):
        example_roots.append(legacy_examples)
    examples = sum(
        len(glob.glob(os.path.join(root, "**", "*.v"), recursive=True)) for root in example_roots
    )

    manifest_path = os.path.join(ROOT, "scripts", "test-manifest.tsv")
    with open(manifest_path, encoding="utf-8") as manifest:
        tests = sum(
            1
            for line in manifest
            if line.strip()
            and not line.startswith("#")
            and line.split("\t")[0] == "test"
            and line.split("\t")[1] != "exclude"
        )

    print(f"public functions: {public_functions}")
    print(f"Renderer methods: {methods}")
    print(f"Renderer-taking helpers: {helpers}")
    print(f"Renderer fields: {fields}")
    print(f"public structs: {structs}")
    print(f"public enums: {enums}")
    print(f"examples: {examples} (grouped under shrew/neomys/examples/ and shrew/neomys-examples/)")
    print(f"suite tests: {tests}")


if __name__ == "__main__":
    main()
