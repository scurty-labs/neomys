#!/usr/bin/env python3
"""Generate V bindings for the Vulkan API from vk.xml.

Choices, all forced by V rather than taste:
  - No C headers: V declares its own structs, and `fn C.sym(...)` needs no prototype.
  - No global loader table: commands are thin wrappers over C symbols, linked with -lvulkan.
  - Types drop the `Vk` prefix, fields and commands are snake_case, enum members lose VK_ prefixes.
  - Unknown platform types (Display, HWND, ANativeWindow...) degrade to voidptr: we only pass them on.
  - Bitfields (ray-tracing instance structs) degrade to opaque u32 words with the same layout.
  - Regenerating is the supported edit path. Do not hand-patch vk.v.

Usage: python3 gen.py [--xml vk.xml] [--out vk.v]
"""

import argparse
import os
import re
import sys
import xml.etree.ElementTree as ET

# ---------------------------------------------------------------- naming ----

def snake(name: str) -> str:
    # maxImageDimension2D -> maxImageDimension_2D so digits stay with their unit
    s = re.sub(r"([A-Za-z])(\d)([A-Z])",
               lambda m: f"{m.group(1)}_{m.group(2)}{m.group(3).lower()}", name)
    s = re.sub(r"(?<=[a-z0-9])([A-Z])", r"_\1", s)
    s = re.sub(r"(?<=[A-Z])([A-Z][a-z])", r"_\1", s)
    s = s.replace("__", "_").lower().strip("_")
    if s and s[0].isdigit():
        s = "n" + s
    return s


def vtype_name(name: str) -> str:
    return name[2:] if name.startswith("Vk") else name


VENDOR_SUFFIX = re.compile(
    r"(KHR|EXT|NV|AMD|INTEL|ARM|VALVE|QCOM|HUAWEI|IMG|MESA|GOOGLE|KHX|MVK|NN|SEC|TERR|NXP|JUICE|"
    r"VIV|MTK|BRCM|ADRENO|FREEDRENO|COLLECTIVE|MSFT|ANDROID|FUCHSIA)$")


def member_prefix(enum_name: str) -> str:
    # VkPresentModeKHR contains VK_PRESENT_MODE_*, and VkSurfaceTransformFlagBitsKHR contains
    # VK_SURFACE_TRANSFORM_*: drop the vendor tag and the FlagBits noun before building the prefix.
    base = enum_name[2:] if enum_name.startswith("Vk") else enum_name
    trimmed = re.sub(r"(FlagBits2|FlagBits|Flags2|Flags)$", "", VENDOR_SUFFIX.sub("", base))
    base = trimmed or base
    return "VK_" + re.sub(r"(?<=[a-z0-9])([A-Z])", r"_\1", base).upper() + "_"


KEYWORDS = {
    "as", "assert", "atomic", "break", "const", "continue", "defer", "else", "enum",
    "false", "fn", "for", "go", "goto", "if", "import", "in", "interface", "is",
    "isreftype", "lock", "match", "module", "mut", "none", "or", "pub", "return",
    "rlock", "rshared", "select", "shared", "sizeof", "static", "struct", "true",
    "type", "typeof", "union", "unsafe", "volatile", "while", "__global",
}


def esc(name: str) -> str:
    """V keywords cannot be identifiers; a trailing underscore keeps the mapping obvious."""
    return name + "_" if name in KEYWORDS else name


def member_name(enum_name: str, raw: str) -> str:
    p = member_prefix(enum_name)
    if raw.startswith(p):
        return esc(snake(raw[len(p):]))
    if raw.startswith("VK_"):
        return esc(snake(raw[3:]))
    return esc(snake(raw))


# --------------------------------------------------------------- scalars ----

CTYPE = {
    "void": "voidptr",
    "char": "char",
    "float": "f32",
    "double": "f64",
    "int": "int",
    "unsigned int": "u32",
    "uint8_t": "u8",
    "uint16_t": "u16",
    "uint32_t": "u32",
    "uint64_t": "u64",
    "int8_t": "i8",
    "int16_t": "i16",
    "int32_t": "i32",
    "int64_t": "i64",
    "size_t": "uint",
    "VkBool32": "u32",
    "VkFlags": "u32",
    "VkFlags64": "u64",
    "VkDeviceSize": "u64",
    "VkDeviceAddress": "u64",
    "DWORD": "u32",
    "LPCWSTR": "&char",
    "HANDLE": "voidptr",
    "HINSTANCE": "voidptr",
    "HWND": "voidptr",
    "HMONITOR": "voidptr",
    "SECURITY_ATTRIBUTES": "voidptr",
    "Display": "voidptr",
    "VisualID": "u64",
    "RROutput": "u64",
    "xcb_connection_t": "voidptr",
    "xcb_window_t": "u32",
    "xcb_visualid_t": "u32",
    "Window": "u64",
    "ANativeWindow": "voidptr",
    "AHardwareBuffer": "voidptr",
    "CAMetalLayer": "voidptr",
    "IDirectFB": "voidptr",
    "IDirectFBSurface": "voidptr",
    "NvSciBufAttrList": "voidptr",
    "NvSciSyncAttrList": "voidptr",
    "NvSciSyncObj": "voidptr",
    "NvSciSyncFence": "voidptr",
    "zx_handle_t": "u32",
    "GgpStreamDescriptor": "u32",
    "GgpFrameToken": "u32",
    "OHNativeWindow": "voidptr",
    "QNXScreen": "voidptr",
    "_screen_window": "voidptr",
    "_screen_context": "voidptr",
    "_screen_buffer": "voidptr",
    "MTLDevice_id": "voidptr",
    "MTLCommandQueue_id": "voidptr",
    "MTLBuffer_id": "voidptr",
    "MTLTexture_id": "voidptr",
    "MTLSharedEvent_id": "voidptr",
    "IOSurfaceRef": "voidptr",
}


def resolve_scalar(base: str) -> str:
    base = " ".join(base.split())
    if base in CTYPE:
        return CTYPE[base]
    if base.startswith("Vk"):
        return vtype_name(base)
    if base.startswith("PFN_"):
        return base
    return "voidptr"


# ------------------------------------------------------------- constants ----

def eval_int(expr: str):
    e = expr.strip()
    e = e.replace("~0U", "0xFFFFFFFF").replace("~0ULL", "0xFFFFFFFFFFFFFFFF")
    e = re.sub(r"(0x[0-9A-Fa-f]+|\d+)[UuLl]+", r"\1", e)
    if not re.fullmatch(r"[0-9a-fA-FxX\s()<>|&+\-*/~]+", e):
        return None
    try:
        return int(eval(e, {"__builtins__": {}}, {}))  # noqa: S307 - digits only, guarded above
    except Exception:
        return None


class Gen:
    def __init__(self, xml_path: str):
        self.root = ET.parse(xml_path).getroot()
        self.consts = {}
        self.enums = {}
        self.bitmasks = {}
        self.bitmask_types = []
        self.bitmask_widths = {}
        self.enum_types = []
        self.basetypes = []
        self.aliases = []
        self.structs = []
        self.handles = []
        self.funcptrs = []
        self.commands = []
        self.lines = []
        self.warnings = []

    # ---- pass 1
    def collect_consts(self):
        for enums in self.root.findall("enums"):
            if enums.get("api") == "vulkansc":
                continue
            # only the API placeholder block: enum/bitmask members are emitted with their own type
            if enums.get("type") in ("enum", "bitmask"):
                continue
            for e in enums.findall("enum"):
                name, val = e.get("name"), e.get("value")
                if not name or val is None or e.get("api") == "vulkansc":
                    continue
                iv = eval_int(val)
                if iv is not None:
                    self.consts[name] = iv
        # features/extensions declare their own numeric constants (SPEC_VERSION and friends) in
        # <require>; string-valued entries (extension names) do not parse and are skipped.
        for container in self.containers():
            for e in container.iter("enum"):
                if e.get("extends") is not None or e.get("api") == "vulkansc":
                    continue
                name, val = e.get("name"), e.get("value")
                if not name or val is None:
                    continue
                iv = eval_int(val)
                if iv is not None and name not in self.consts:
                    self.consts[name] = iv

    def containers(self):
        ext_root = self.root.find("extensions")
        exts = ext_root.findall("extension") if ext_root is not None else []
        return [c for c in list(self.root.findall("feature")) + exts if c.get("api") != "vulkansc"]

    # ---- declaration parsing: pointers/arrays live in the element text ----
    def parse_decl(self, raw: str, name: str, is_param: bool) -> dict:
        s = raw
        s = re.sub(r"\b" + re.escape(name) + r"\b", " ", s, count=1)
        bitfield = None
        m = re.search(r":\s*(\d+)\s*$", s)
        if m:
            bitfield = int(m.group(1))
            s = s[: m.start()]
        dims = re.findall(r"\[([^\]]*)\]", s)
        s = re.sub(r"\[[^\]]*\]", " ", s)
        depth = s.count("*")
        base = " ".join(s.replace("*", " ").replace("const", " ").replace("struct", " ").split()).strip(" .;")
        t = resolve_scalar(base)
        if depth > 0:
            t = "voidptr" if t == "voidptr" else "&" * depth + t
        if dims:
            n = self.dim_value(dims[0])
            if is_param and not t.startswith("&"):
                t = "&" + t
            else:
                t = f"[{n}]{t}"
        return {"type": t, "bitfield": bitfield, "raw": name}

    def dim_value(self, raw: str) -> int:
        raw = raw.strip()
        if raw.isdigit():
            return int(raw)
        if raw in self.consts:
            return self.consts[raw]
        self.warnings.append(f"unresolved array size {raw!r}, using 64")
        return 64

    def element_text(self, el) -> str:
        """Declaration text without <comment> bodies, which are prose and break names."""
        parts = [el.text or ""]
        for ch in el:
            if ch.tag != "comment":
                parts.append(ch.text or "")
            parts.append(ch.tail or "")
        return " ".join("".join(parts).split())

    def parse_member(self, m) -> dict | None:
        if m.get("api") == "vulkansc":
            return None
        name_el = m.find("name")
        if name_el is None or not name_el.text:
            return None
        name = name_el.text.strip().split(":")[0]
        d = self.parse_decl(self.element_text(m), name, is_param=False)
        d["name"] = esc(snake(name))
        return d

    def parse_func(self, el) -> tuple[str, list[tuple[str, str]]]:
        proto = el.find("proto")
        if proto is None:
            return "void", []
        pname = proto.find("name").text.strip()
        ret = self.parse_decl(self.element_text(proto), pname, is_param=False)["type"]
        if ret == "voidptr" and "*" not in self.element_text(proto):
            ret = "void"
        params = []
        for p in el.findall("param"):
            if p.get("api") == "vulkansc":
                continue
            pn = p.find("name").text.strip()
            params.append((esc(snake(pn)), self.parse_decl(self.element_text(p), pn, is_param=True)["type"]))
        return ret, params

    # ---- pass 2
    def collect_types(self):
        types = self.root.find("types")
        for t in types.findall("type"):
            if t.get("api") == "vulkansc":
                continue
            cat = t.get("category")
            name_el = t.find("name")
            name = t.get("name") or (name_el.text if name_el is not None else None)
            if not name and cat == "funcpointer":
                pn = t.find("proto/name")
                name = pn.text.strip() if pn is not None and pn.text else None
            if not name:
                continue
            # aliased types have no body of their own: emit a V type alias instead
            if t.get("alias"):
                self.aliases.append((name, t.get("alias")))
                continue
            if cat == "handle":
                kind_el = t.find("type")
                kind = (kind_el.text or "") if kind_el is not None else ""
                self.handles.append((name, "DEFINE_HANDLE" in kind))
            elif cat == "basetype":
                self.basetypes.append((name, self.parse_basetype(t, name)))
            elif cat in ("struct", "union"):
                members = [x for x in (self.parse_member(m) for m in t.findall("member")) if x]
                self.structs.append((name, cat, members))
            elif cat == "funcpointer":
                ret, params = self.parse_func(t)
                self.funcptrs.append((name, ret, params))
            elif cat == "bitmask":
                width = "u64" if t.get("bitwidth") == "64" else "u32"
                self.bitmask_types.append((name, width))
                self.bitmask_widths[name] = width
            elif cat == "enum":
                self.enum_types.append(name)
        pending_aliases = []
        for enums in self.root.findall("enums"):
            if enums.get("api") == "vulkansc":
                continue
            name, kind = enums.get("name"), enums.get("type")
            if not name or name == "API Constants":
                continue
            entries = []
            for e in enums.findall("enum"):
                if e.get("api") == "vulkansc":
                    continue
                en = e.get("name")
                if not en:
                    continue
                iv, alias = self.enum_value(e)
                if alias:
                    # aliases resolve after every member is known, wherever it is declared
                    pending_aliases.append((name, en, alias))
                    continue
                if iv is None:
                    continue
                entries.append((en, member_name(name, en), iv))
            if kind == "enum":
                self.enums[name] = entries
            elif kind == "bitmask":
                self.bitmasks[name] = entries
        # Most of the API lives in extension/feature <require> blocks, which extend a base enum or
        # bitmask with <enum extends="VkFoo" ...>. Without this pass only core 1.0 members exist.
        for container in self.containers():
            extnumber = container.get("number")
            for e in container.iter("enum"):
                if e.get("api") == "vulkansc":
                    continue
                target, en = e.get("extends"), e.get("name")
                if not target or not en:
                    continue
                iv, alias = self.enum_value(e, extnumber)
                if alias:
                    pending_aliases.append((target, en, alias))
                elif iv is not None:
                    self.add_enum_entry(target, en, iv)
        for target, en, alias in pending_aliases:
            iv = self.lookup_enum_value(target, alias)
            if iv is not None:
                self.add_enum_entry(target, en, iv)

    def enum_value(self, e, extnumber=None):
        """(value, alias) for one <enum>: declared value, bit position, extension offset, or alias."""
        if e.get("value") is not None:
            return eval_int(e.get("value")), None
        if e.get("bitpos") is not None:
            return 1 << int(e.get("bitpos")), None
        if e.get("offset") is not None:
            num = int(e.get("extnumber") or extnumber or 1)
            v = 1000000000 + (num - 1) * 1000 + int(e.get("offset"))
            return (-v if e.get("dir") == "-" else v), None
        return None, e.get("alias")

    def add_enum_entry(self, block: str, raw: str, value: int):
        entries = self.enums.get(block)
        if entries is None:
            entries = self.bitmasks.get(block)
        if entries is None or any(en == raw for en, _, _ in entries):
            return
        entries.append((raw, member_name(block, raw), value))

    def lookup_enum_value(self, block: str, raw: str):
        for store in (self.enums, self.bitmasks):
            for en, _, val in store.get(block, []):
                if en == raw:
                    return val
        return self.consts.get(raw)

    def parse_basetype(self, t, name: str) -> str:
        txt = self.element_text(t).replace("typedef", " ").replace(";", " ")
        txt = re.sub(r"\b" + re.escape(name) + r"\b", " ", txt)
        depth = txt.count("*")
        base = " ".join(txt.replace("*", " ").replace("struct", " ").split()).strip(" .;")
        mapped = resolve_scalar(base)
        if depth:
            # opaque C structs (struct VkInternalObjectNV*) are pointers we never dereference
            mapped = "voidptr" if (mapped == "voidptr" or base.startswith("Vk")) else "&" * depth + mapped
        return mapped

    def collect_commands(self):
        for cmd in self.root.find("commands").findall("command"):
            if cmd.get("api") == "vulkansc":
                continue
            name = cmd.get("name") or cmd.find("proto").find("name").text
            ret, params = self.parse_func(cmd)
            self.commands.append((name, ret, params))

    # ---- emit
    def w(self, s=""):
        self.lines.append(s)

    def emit_header(self):
        self.w("// Generated by gen/gen.py from vk.xml — DO NOT EDIT BY HAND.")
        self.w("// Full Vulkan API surface in V: no headers, no loader table, no globals.")
        self.w("// Regenerate with: python3 gen/gen.py")
        self.w("module vulkan")
        self.w()
        self.w("#flag -lvulkan")
        self.w()

    def emit_handles(self):
        self.w("// ---- handles ----")
        for name, dispatchable in self.handles:
            self.w(f"pub type {vtype_name(name)} = {'voidptr' if dispatchable else 'u64'}")
        self.w()

    def emit_consts(self):
        self.w("// ---- constants ----")
        for raw, val in sorted(self.consts.items()):
            name = snake(raw[3:] if raw.startswith("VK_") else raw)
            if name in ("true", "false"):
                name = "vk_" + name
            if val < 0:
                self.w(f"pub const {name} = i64({val})")
            elif val > 0xFFFFFFFF:
                self.w(f"pub const {name} = u64(0x{val:X})")
            else:
                self.w(f"pub const {name} = u32(0x{val:X})")
        self.w()

    def emit_aliases(self):
        if not self.aliases:
            return
        self.w("// ---- aliases (same type under an extension name) ----")
        for alias, target in self.aliases:
            self.w(f"pub type {vtype_name(alias)} = {vtype_name(target)}")
        self.w()

    def emit_basetypes(self):
        if not self.basetypes:
            return
        self.w("// ---- typedef scalars ----")
        for name, mapped in self.basetypes:
            self.w(f"pub type {vtype_name(name)} = {mapped}")
        self.w()

    def emit_enums(self):
        self.w("// ---- enums ----")
        for name, entries in self.enums.items():
            vname = vtype_name(name)
            # V rejects repeated enum values, so aliases that resolve to an existing value keep
            # the first spelling (usually the core name). Bit flags are consts and keep all aliases.
            members, seen_names, seen_values = [], set(), set()
            for _, ename, val in entries:
                if ename in seen_names or val in seen_values:
                    continue
                seen_names.add(ename)
                seen_values.add(val)
                members.append((ename, val))
            if not members:
                self.w(f"pub type {vname} = i32 // registry exposed no usable members")
                self.w()
                continue
            self.w(f"pub enum {vname} {{")
            for ename, val in members:
                self.w(f"\t{ename} = {val}")
            self.w("}")
            self.w()
        # enum types with no members block still need a name to exist (reserved extension enums)
        defined = (set(self.enums) | set(self.bitmasks)
                   | {a for a, _ in self.aliases} | {t for t, _ in self.bitmask_types})
        for name in self.enum_types:
            if name not in defined:
                self.w(f"pub type {vtype_name(name)} = i32 // registry declares no members")
                self.w()

    def emit_bitmasks(self):
        self.w("// ---- bit flags: plain integers + consts, since V has no 64-bit flag enum ----")
        for name, width in self.bitmask_types:
            self.w(f"pub type {vtype_name(name)} = {width}")
        self.w()
        emitted = set()  # the same flag bit appears in both *FlagBits and *Flags groups
        for name, entries in self.bitmasks.items():
            vname = vtype_name(name)
            # extension-only 64-bit groups arrive under an alias name, so trust the values when
            # the base type declaration is not the one carrying this block's name.
            width = self.bitmask_widths.get(name)
            if width is None:
                width = "u64" if any(val > 0xFFFFFFFF for _, _, val in entries) else "u32"
            self.w(f"pub type {vname} = {width}")
            for raw, _, val in entries:
                cname = snake(raw[3:] if raw.startswith("VK_") else raw)
                if cname in emitted:
                    continue
                emitted.add(cname)
                self.w(f"pub const {cname} = {width}(0x{val:X})")
            self.w()

    def emit_structs(self):
        self.w("// ---- structs and unions ----")
        for name, kind, members in self.structs:
            self.w(f"pub {kind} {vtype_name(name)} {{")
            self.w("pub mut:")
            words = 0
            bits = 0

            def flush_bits(word: int):
                self.w(f"\tbitfield_{word} u32 // packed bitfield word, layout preserved")

            for m in members:
                if m["bitfield"] is not None:
                    w = m["bitfield"] or 32
                    if bits + w > 32:
                        flush_bits(words)
                        words += 1
                        bits = 0
                    bits += w
                    if bits >= 32:
                        flush_bits(words)
                        words += 1
                        bits = 0
                    continue
                if bits:
                    flush_bits(words)
                    words += 1
                    bits = 0
                # V requires reference/fn fields to be explicitly initialized; Vulkan uses null
                # for every optional pointer, so nil is the correct default.
                init = " = unsafe { nil }" if m["type"].startswith("&") or m["type"].startswith("PFN_") else ""
                self.w(f"\t{m['name']} {m['type']}{init}")
            if bits:
                flush_bits(words)
            self.w("}")
            self.w()

    def emit_funcptrs(self):
        self.w("// ---- callbacks ----")
        for name, ret, params in self.funcptrs:
            ps = ", ".join(f"{p} {t}" for p, t in params)
            r = "" if ret == "void" else f" {ret}"
            self.w(f"pub type {name} = fn ({ps}){r}")
        self.w()

    def emit_commands(self):
        self.w("// ---- commands ----")
        for name, ret, params in self.commands:
            cname = snake(name[2:] if name.startswith("vk") else name)
            ps = ", ".join(f"{p} {t}" for p, t in params)
            call = ", ".join(p for p, _ in params)
            if ret == "void":
                self.w(f"fn C.{name}({ps})")
                self.w(f"pub fn {cname}({ps}) {{")
                self.w(f"\tC.{name}({call})")
            else:
                self.w(f"fn C.{name}({ps}) {ret}")
                self.w(f"pub fn {cname}({ps}) {ret} {{")
                self.w(f"\treturn C.{name}({call})")
            self.w("}")
            self.w()

    def run(self, out_path: str):
        self.collect_consts()
        self.collect_types()
        self.collect_commands()
        self.emit_header()
        self.emit_handles()
        self.emit_basetypes()
        self.emit_aliases()
        self.emit_consts()
        self.emit_enums()
        self.emit_bitmasks()
        self.emit_structs()
        self.emit_funcptrs()
        self.emit_commands()
        with open(out_path, "w", encoding="utf-8") as f:
            f.write("\n".join(self.lines))
        for w in self.warnings[:20]:
            print("warning:", w, file=sys.stderr)
        print(f"wrote {out_path}: {len(self.lines)} lines, {len(self.handles)} handles, "
              f"{len(self.enums)} enums, {len(self.bitmask_types)}+{len(self.bitmasks)} bitmask groups, "
              f"{len(self.structs)} structs, {len(self.funcptrs)} callbacks, {len(self.commands)} commands")


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    ap = argparse.ArgumentParser()
    ap.add_argument("--xml", default=os.path.join(here, "..", "vk.xml"))
    ap.add_argument("--out", default=os.path.join(here, "..", "vk.v"))
    args = ap.parse_args()
    Gen(args.xml).run(args.out)


if __name__ == "__main__":
    main()
