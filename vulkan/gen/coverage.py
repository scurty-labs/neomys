#!/usr/bin/env python3
"""Parity gate: registry vs vk.v, at the type, enum/flag-member and value level.

Exit code 1 when anything usable from the registry is missing or carries the wrong number, so CI
can enforce full parity. Enum members cannot always keep their own V name (V rejects repeated enum
values), so an enum member passes when either its V name exists or another member of the same enum
carries its value; when the name exists, its value must match the registry exactly. Bit flags and
API constants are V constants, so every one must keep its own full name and value.
"""

import os
import re
import sys
import xml.etree.ElementTree as ET

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from gen import esc, eval_int, member_name, snake, vtype_name  # noqa: E402

EXT_BASE = 1000000000


def containers(root):
    ext_root = root.find("extensions")
    exts = ext_root.findall("extension") if ext_root is not None else []
    return [c for c in list(root.findall("feature")) + exts if c.get("api") != "vulkansc"]


def enum_value(e, extnumber=None):
    """(value, alias) for one <enum>, exactly as the registry encodes it."""
    if e.get("value") is not None:
        return eval_int(e.get("value")), None
    if e.get("bitpos") is not None:
        return 1 << int(e.get("bitpos")), None
    if e.get("offset") is not None:
        num = int(e.get("extnumber") or extnumber or 1)
        val = EXT_BASE + (num - 1) * 1000 + int(e.get("offset"))
        return (-val if e.get("dir") == "-" else val), None
    return None, e.get("alias")


def collect_members(root):
    """Return (groups, unresolved aliases, extension member count)."""
    groups = {}
    aliases = []
    extension_members = 0

    for enums in root.findall("enums"):
        if enums.get("api") == "vulkansc":
            continue
        name = enums.get("name")
        if not name or name == "API Constants":
            continue
        group = groups.setdefault(name, {"kind": enums.get("type"), "values": {}})
        for e in enums.findall("enum"):
            if e.get("api") == "vulkansc":
                continue
            raw = e.get("name")
            if not raw:
                continue
            val, alias = enum_value(e)
            if alias:
                aliases.append((name, raw, alias))
            elif val is not None:
                group["values"][raw] = val

    for c in containers(root):
        extnumber = c.get("number")
        for e in c.iter("enum"):
            if e.get("api") == "vulkansc":
                continue
            target, raw = e.get("extends"), e.get("name")
            if not target or not raw:
                continue
            val, alias = enum_value(e, extnumber)
            if val is None and not alias:
                continue
            extension_members += 1
            if alias:
                aliases.append((target, raw, alias))
            else:
                groups.setdefault(target, {"kind": None, "values": {}})
                groups[target]["values"][raw] = val

    # Alias targets can be declared in another block or added by a later extension.
    known = {raw: val for g in groups.values() for raw, val in g["values"].items()}
    for _ in range(8):
        pending = []
        for target, raw, alias in aliases:
            if alias in known:
                groups[target]["values"][raw] = known[alias]
                known[raw] = known[alias]
            else:
                pending.append((target, raw, alias))
        aliases = pending
        if not aliases:
            break
    return groups, aliases, extension_members


def expected_constants(root):
    """Numeric API/extension constants the registry exposes as top-level <enum>s."""
    expected = {}

    def note(e):
        raw, value = e.get("name"), e.get("value")
        if not raw or value is None:
            return
        val = eval_int(value)
        if val is not None and raw not in expected:
            expected[raw] = val

    for enums in root.findall("enums"):
        if enums.get("api") == "vulkansc" or enums.get("type") in ("enum", "bitmask"):
            continue
        for e in enums.findall("enum"):
            if e.get("api") != "vulkansc":
                note(e)
    for c in containers(root):
        for e in c.iter("enum"):
            if e.get("extends") is None and e.get("api") != "vulkansc":
                note(e)
    return expected



def element_text(el) -> str:
    parts = [el.text or ""]
    for ch in el:
        if ch.tag != "comment":
            parts.append(ch.text or "")
        parts.append(ch.tail or "")
    return " ".join("".join(parts).split())


def bitfield_layout(members):
    """Mirror gen.emit_structs: names in order, with bitfields packed into u32 words."""
    fields, words, bits = [], 0, 0
    for name, width in members:
        if width is None:
            if bits:
                fields.append(f"bitfield_{words}")
                words += 1
                bits = 0
            fields.append(name)
            continue
        w = width or 32
        if bits + w > 32:
            fields.append(f"bitfield_{words}")
            words += 1
            bits = 0
        bits += w
        if bits >= 32:
            fields.append(f"bitfield_{words}")
            words += 1
            bits = 0
    if bits:
        fields.append(f"bitfield_{words}")
    return fields


def parse_struct_blocks(src):
    blocks = {}
    for m in re.finditer(r"^pub (?:struct|union) (\w+) \{\n(.*?)^\}", src, re.M | re.S):
        fields = []
        for line in m.group(2).splitlines():
            mm = re.match(r"\t(\w+) ", line)
            if mm:
                fields.append(mm.group(1))
        blocks[m.group(1)] = fields
    return blocks


def split_params(text):
    parts, depth, cur = [], 0, []
    for ch in text:
        if ch in "([":
            depth += 1
        elif ch in ")]":
            depth -= 1
        if ch == "," and depth == 0:
            parts.append("".join(cur).strip())
            cur = []
        else:
            cur.append(ch)
    if "".join(cur).strip():
        parts.append("".join(cur).strip())
    return parts


def parse_command_params(src):
    """Map V wrapper name -> parameter names, scanning balanced parentheses."""
    sigs = {}
    for m in re.finditer(r"^pub fn (\w+)\(", src, re.M):
        start = m.end()
        depth, i = 1, start
        while i < len(src) and depth:
            if src[i] == "(":
                depth += 1
            elif src[i] == ")":
                depth -= 1
            i += 1
        text = src[start:i - 1]
        names = []
        for part in split_params(text):
            names.append(part.split()[0] if part else "")
        sigs[m.group(1)] = names
    return sigs


def parse_enum_blocks(src):
    blocks = {}
    for m in re.finditer(r"^pub enum (\w+) \{\n(.*?)^\}", src, re.M | re.S):
        members = {}
        for line in m.group(2).splitlines():
            mm = re.match(r"^\t(\w+)\s*=\s*(-?\d+)\s*$", line)
            if mm:
                members[mm.group(1)] = int(mm.group(2))
        blocks[m.group(1)] = members
    return blocks


def main() -> int:
    xml_path = os.path.join(HERE, "..", "vk.xml")
    vk_path = os.path.join(HERE, "..", "vk.v")
    if not os.path.exists(vk_path):
        print("vk.v missing: run gen/gen.py first", file=sys.stderr)
        return 2

    root = ET.parse(xml_path).getroot()
    src = open(vk_path, encoding="utf-8").read()

    commands = set(re.findall(r"^pub fn (\w+)\(", src, re.M))
    structs = set(re.findall(r"^pub struct (\w+)", src, re.M))
    unions = set(re.findall(r"^pub union (\w+)", src, re.M))
    all_types = set(re.findall(r"^pub type (\w+) =", src, re.M))
    consts = {
        name: int(value, 0)
        for name, value in re.findall(
            r"^pub const (\w+) = (?:u32|u64|i64)\((0x[0-9A-Fa-f]+|-?\d+)\)", src, re.M
        )
    }
    enum_blocks = parse_enum_blocks(src)
    struct_blocks = parse_struct_blocks(src)
    command_sigs = parse_command_params(src)
    enum_types = set(enum_blocks) | all_types

    missing_cmds, missing_types = [], []
    alias_count = 0
    for cmd in root.find("commands").findall("command"):
        if cmd.get("api") == "vulkansc":
            continue
        name = cmd.get("name") or cmd.find("proto").find("name").text
        if snake(name[2:]) not in commands:
            missing_cmds.append(name)

    for t in root.find("types").findall("type"):
        if t.get("api") == "vulkansc":
            continue
        cat = t.get("category")
        name = t.get("name")
        if not name:
            pn = t.find("proto/name")
            name = pn.text.strip() if pn is not None and pn.text else None
        if not name:
            continue
        if t.get("alias"):
            alias_count += 1
            if vtype_name(name) not in all_types:
                missing_types.append(f"{name} (alias)")
            continue
        if cat in ("struct", "union"):
            pool = structs if cat == "struct" else unions
            if vtype_name(name) not in pool:
                missing_types.append(f"{name} ({cat})")
        elif cat == "enum":
            if vtype_name(name) not in enum_types:
                missing_types.append(f"{name} (enum)")
        elif cat in ("bitmask", "handle", "basetype", "funcpointer"):
            if vtype_name(name) not in all_types:
                missing_types.append(f"{name} ({cat})")

    shape_errors = []
    struct_field_total = 0
    for t in root.find("types").findall("type"):
        if t.get("api") == "vulkansc" or t.get("alias") or t.get("category") not in ("struct", "union"):
            continue
        name = t.get("name")
        if not name:
            continue
        members = []
        for m in t.findall("member"):
            if m.get("api") == "vulkansc":
                continue
            ne = m.find("name")
            if ne is None or not ne.text:
                continue
            raw = ne.text.strip().split(":")[0]
            bm = re.search(r":\s*(\d+)\s*$", element_text(m))
            members.append((esc(snake(raw)), int(bm.group(1)) if bm else None))
        expected = bitfield_layout(members)
        struct_field_total += len(expected)
        actual = struct_blocks.get(vtype_name(name))
        if actual is None:
            continue  # already reported as a missing type
        if actual != expected:
            shape_errors.append(f"{name}: expected {expected}, vk.v has {actual}")

    param_total = 0
    for cmd in root.find("commands").findall("command"):
        if cmd.get("api") == "vulkansc":
            continue
        name = cmd.get("name") or cmd.find("proto").find("name").text
        expected = []
        for p in cmd.findall("param"):
            if p.get("api") == "vulkansc":
                continue
            pn = p.find("name")
            if pn is not None and pn.text:
                expected.append(esc(snake(pn.text.strip())))
        param_total += len(expected)
        actual = command_sigs.get(snake(name[2:]))
        if actual is None:
            continue  # already reported as a missing command
        if actual != expected:
            shape_errors.append(f"{name}: expected params {expected}, vk.v has {actual}")

    groups, unresolved, extension_members = collect_members(root)
    missing_members, value_errors, member_total = [], [], 0
    for name, group in groups.items():
        values = group["values"]
        if group["kind"] == "bitmask":
            for raw, val in values.items():
                member_total += 1
                cname = snake(raw[3:] if raw.startswith("VK_") else raw)
                if cname not in consts:
                    missing_members.append(f"{name}.{raw}")
                elif consts[cname] != val:
                    value_errors.append(f"{name}.{raw}: registry {val}, vk.v {consts[cname]}")
            continue
        members = enum_blocks.get(vtype_name(name))
        if members is None:
            if values:
                missing_members.append(f"{name} (enum block missing)")
            continue
        present_values = set(members.values())
        for raw, val in values.items():
            member_total += 1
            vname = member_name(name, raw)
            if vname in members:
                if members[vname] != val:
                    value_errors.append(f"{name}.{raw}: registry {val}, vk.v {members[vname]}")
            elif val not in present_values:
                missing_members.append(f"{name}.{raw}")
    for target, raw, alias in unresolved:
        missing_members.append(f"{target}.{raw} (unresolved alias {alias})")

    missing_consts = []
    registry_consts = expected_constants(root)
    for raw, val in registry_consts.items():
        cname = snake(raw[3:] if raw.startswith("VK_") else raw)
        if cname in ("true", "false"):
            cname = "vk_" + cname
        if cname not in consts:
            missing_consts.append(raw)
        elif consts[cname] != val:
            value_errors.append(f"{raw}: registry {val}, vk.v {consts[cname]}")

    print(f"commands {len(commands)} exposed / {len(commands) + len(missing_cmds)} registry")
    print(f"structs  {len(structs)} + {len(unions)} unions")
    print(f"enums    {len(enum_blocks)} blocks, {len(all_types)} type aliases")
    print(f"members  {member_total} enum/flag members ({extension_members} from extension blocks)")
    print(f"values   {member_total} members + {len(registry_consts)} constants checked")
    print(f"shapes   {struct_field_total} struct/union fields + {param_total} command params checked")
    print(f"aliases  {alias_count} registry type aliases")

    for label, items in (
        ("commands", missing_cmds),
        ("types", missing_types),
        ("members", missing_members),
        ("constants", missing_consts),
        ("VALUES", value_errors),
        ("SHAPES", shape_errors),
    ):
        if items:
            print(f"MISSING {label} ({len(items)}): {', '.join(items[:20])}")
    if missing_cmds or missing_types or missing_members or missing_consts or value_errors or shape_errors:
        return 1
    print("parity   full registry coverage, values exact")
    return 0


if __name__ == "__main__":
    sys.exit(main())
