#!/usr/bin/env python3
"""Generate neomys/doc/15-api-reference.md from the module sources.

Extracts public functions, structs, enums, interfaces, consts and type aliases, preserving their
doc comments, grouped by subsystem. Test-only hooks and private struct fields are excluded. The
output is meant to be a lookup table; the hand-written chapters explain when and why to use each
system.
"""
import os
import re

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
OUT = os.path.join(ROOT, "doc", "15-api-reference.md")

# mathx.v is a re-export facade; the declarations users call live in the bundled mathx submodule.
# Document the real source so the matrix type, Camera fields and its methods stay in the reference.
SOURCE_OVERRIDES = {"mathx.v": os.path.join("mathx", "mathx.v")}

GROUPS = [
    ("Core lifecycle", ["renderer.v", "view.v", "options.v", "memory.v", "neomys.v"]),
    ("Device, surfaces and frames", ["device.v", "null_backend.v", "surface_provider.v"]),
    ("Buffers, memory and staging", ["buffer.v", "buffer_allocator.v", "staging.v", "resource.v"]),
    ("Geometry", ["mesh.v", "cache.v", "lit.v", "obj.v", "model.v", "gltf.v", "meshopt.v", "sprite.v", "fracture.v", "clip.v"]),
    ("2D blending", ["blend.v"]),
    ("Textures, images and targets", ["texture.v", "image.v", "target.v", "ktx2.v"]),
    ("Fonts", ["font/font.v", "font/bitmap.v", "font/font_atlas.v", "font/text_font.v", "font/core/font.v"]),
    ("Lighting, shadows, sky and SSAO", ["lighting.v", "glow.v", "shadow.v", "shadow_atlas.v", "sky.v", "ssao.v"]),
    ("Global illumination", ["gi.v"]),
    ("Post processing", ["postfx.v"]),
    ("Compute, culling and the render graph", ["compute.v", "compute_job.v", "cull.v", "graph.v", "frame_recorder.v"]),
    ("PBR materials and environments", ["material.v", "pbr.v", "environment.v"]),
    ("Custom shaders and reflection", ["custom_pipeline.v", "spirv_reflect.v", "pipeline.v"]),
    ("Streaming and asynchronous uploads", ["stream.v", "upload_async.v"]),
    ("Windows, input and cameras", ["window_x11.v", "sdl3_window.v", "input.v", "camera_controller.v"]),
    ("Math", ["mathx.v"]),
    ("Metrics and diagnostics", ["metrics.v", "diagnostics.v"]),
]


def read(path):
    with open(path, "r", encoding="utf-8") as handle:
        return handle.read().splitlines()


def is_doc(line):
    stripped = line.strip()
    return stripped.startswith("//")


def doc_text(lines, index):
    """Collect the contiguous // block directly above lines[index], skipping V attributes."""
    collected = []
    cursor = index - 1
    # vfmt places attributes between the doc comment and the declaration.
    while cursor >= 0 and lines[cursor].strip().startswith("@["):
        cursor -= 1
    while cursor >= 0 and is_doc(lines[cursor]):
        collected.append(lines[cursor].strip())
        cursor -= 1
    if not collected:
        return ""
    collected.reverse()
    text = []
    for raw in collected:
        body = raw[2:]
        if body.startswith(" "):
            body = body[1:]
        if body.strip() == "":
            text.append("")
        else:
            text.append(body.rstrip())
    return "\n".join(text).strip()


def collect_signature(lines, index):
    """Join a declaration that may span lines until its opening brace or a bare line."""
    parts = [lines[index].strip()]
    cursor = index
    while not parts[-1].rstrip().endswith("{") and cursor + 1 < len(lines):
        cursor += 1
        parts.append(lines[cursor].strip())
        if cursor - index > 12:
            break
    joined = " ".join(parts)
    joined = re.sub(r"\s+", " ", joined).strip()
    if joined.endswith("{"):
        joined = joined[:-1].rstrip()
    return joined


def collect_block(lines, index):
    """Capture a struct/enum body from its opening line through the matching column-0 brace."""
    block = [lines[index].rstrip()]
    cursor = index
    depth = lines[index].count("{") - lines[index].count("}")
    while depth > 0 and cursor + 1 < len(lines):
        cursor += 1
        block.append(lines[cursor].rstrip())
        depth += lines[cursor].count("{") - lines[cursor].count("}")
    return "\n".join(block), cursor


def public_struct_block(block):
    """Keep only the public field sections of a struct block."""
    lines = block.splitlines()
    kept = [lines[0]]
    public = False
    for line in lines[1:]:
        marker = line.strip()
        if marker in ("pub:", "pub mut:"):
            public = True
            kept.append(line)
        elif marker == "mut:":
            public = False
        elif marker == "}":
            kept.append(line)
        elif public:
            kept.append(line)
    return "\n".join(kept)


def extract(path):
    lines = read(path)
    entries = []
    index = 0
    while index < len(lines):
        line = lines[index]
        if line.startswith("pub fn ") or line.startswith("pub fn ("):
            entries.append(("fn", doc_text(lines, index), collect_signature(lines, index)))
            # Skip the signature's continuation lines.
            while not lines[index].rstrip().endswith("{") and index + 1 < len(lines):
                index += 1
        elif line.startswith("pub struct ") or line.startswith("pub enum ") or line.startswith("pub interface "):
            block, last = collect_block(lines, index)
            if line.startswith("pub struct "):
                kind = "struct"
            elif line.startswith("pub enum "):
                kind = "enum"
            else:
                kind = "interface"
            entries.append((kind, doc_text(lines, index), block))
            index = last
        elif line.startswith("pub const ") or line.startswith("pub type "):
            entries.append(("const", doc_text(lines, index), line.strip()))
        index += 1
    return entries


def main():
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    out = []
    out.append("# Neomys API reference")
    out.append("")
    out.append("Every public function, struct, enum, interface, constant and type alias in the module,")
    out.append("grouped by subsystem. Signatures and public fields are copied from the sources and keep")
    out.append("the doc comments that sit above them, so this page doubles as the fastest way to check an")
    out.append("argument order or a default value. Private struct fields and the test-only hooks in")
    out.append("`testing.v` are left out.")
    out.append("")
    out.append("This file is generated from `neomys/*.v`, `neomys/font/*.v`, `neomys/font/core/*.v` and the `neomys.mathx` submodule. The")
    out.append("hand-written chapters explain the ideas; this page is the lookup table.")
    out.append("")
    out.append("## Contents")
    out.append("")
    for title, files in GROUPS:
        anchor = title.lower().replace(",", "").replace(" ", "-").replace("--", "-")
        out.append("- [" + title + "](#" + anchor + ")")
        for name in files:
            out.append("  - [`" + name + "`](#" + name.replace(".", "").replace("_", "-") + ")")
    out.append("")

    for title, files in GROUPS:
        out.append("## " + title)
        out.append("")
        for name in files:
            path = os.path.join(ROOT, SOURCE_OVERRIDES.get(name, name))
            if not os.path.exists(path):
                # Fall back to the facade when the submodule source is unavailable.
                path = os.path.join(ROOT, name)
            entries = extract(path)
            if name == "mathx.v":
                # mathx exports more than neomys re-exports. Keep only the matrix and Camera names
                # that neomys exposes in its own API.
                hidden = ("pub fn vec3_", "pub fn mat4_rotate_z", "pub fn mat4_mul_vec4",
                    "pub fn mat4_inverse", "pub fn mat4_transform_point",
                    "pub fn mat4_transform_direction")
                entries = [e for e in entries
                    if not (e[0] == "fn" and any(e[2].startswith(p) for p in hidden))]
                entries = [e for e in entries if e[0] != "const"]
            out.append("### " + name)
            out.append("")
            if not entries:
                out.append("_No public declarations._")
                out.append("")
                continue
            for kind, doc, body in entries:
                if kind == "struct":
                    body = public_struct_block(body)
                if doc:
                    for paragraph in doc.split("\n\n"):
                        out.append(paragraph.strip())
                        out.append("")
                out.append("```v")
                out.append(body)
                out.append("```")
                out.append("")
    with open(OUT, "w", encoding="utf-8") as handle:
        handle.write("\n".join(out).rstrip() + "\n")
    print("wrote", OUT, len(out), "lines")


if __name__ == "__main__":
    main()