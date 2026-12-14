#!/usr/bin/env python3
"""
PyREN CLIP Database Sensor Extractor for ClioTelemetryApp (Clio IV Ph2 / X98 K9K 628 EDC17C84).

Reads Renault CLIP session files (FG*.xml + obfuscated SG*.xml) and Turkish localization
(DiagOnCan_tuerk.bqm) from the local PyREN installation, converts verified read-only
UDS 22xxxx / 21xx Parameters (PR) and States (ET) into FormulaEvaluator.swift-compatible
equations, deduplicates against existing SensorCatalog Swift files, and validates syntax.

Usage:
    python scripts/extract_pyren_sensors.py --dump
    python scripts/extract_pyren_sensors.py --verify-catalog
"""

from __future__ import annotations

import argparse
import json
import math
import os
import re
import struct
import sys
import xml.etree.ElementTree as ET
from dataclasses import dataclass, field
from pathlib import Path
from typing import Dict, List, Optional, Set, Tuple

DEFAULT_PYREN_DIR = Path(r"C:\Program Files (x86)\PyREN")
APP_ROOT = Path(__file__).resolve().parent.parent
MODELS_DIR = APP_ROOT / "Sources" / "Models"

# Clio IV Ph2 (TCOM_155.xml -> Uces.xml) verified ECU session files
X98_ECU_SESSIONS: Dict[str, Tuple[str, str, str]] = {
    # ecu_case: (FG_file, SG_file, description)
    "ecm":     ("FG0111733.xml", "SG0111733.xml", "EDC17C84_170C_K9K"),
    "abs":     ("FG0211469.xml", "SG0211469.xml", "ESC BOSCH 9.1 Vdiag09"),
    "cluster": ("FG0311121.xml", "SG0311121.xml", "TDB_X98_X87"),
    "bcm":     ("FG0411335.xml", "SG0411335.xml", "UCH_BCM_T4VS Ph2"),
    "emm":     ("FG2011137.xml", "SG2011137.xml", "EMM_X98_X87_X82"),
    "eps":     ("FG1811135.xml", "SG1811135.xml", "DAE_X98_X87"),
    "caman":   ("FG0811120.xml", "SG0811120.xml", "CAMAN 98 87"),
    "park":    ("FG4111293.xml", "SG4111293.xml", "USA_CMF1_V7.0"),
    "hfm":     ("FG9911360.xml", "SG9911360.xml", "HFM_T4VS"),
    "airbag":  ("FG0511587.xml", "SG0511587.xml", "ABG_T4FL_ACU"),
}


# ---------------------------------------------------------------------------
# 1. PyREN OptFile (.bqm / SG*.xml) Python 3 Reader
# ---------------------------------------------------------------------------

class OptFile:
    """Python 3 port of PyREN pyren/mod_optfile.py."""

    def __init__(self, path: Path) -> None:
        self.dict: Dict[str, str] = {}
        self.obf: bool = True
        with open(path, "rb") as lf:
            self._read(lf)

    def _get_string(self, lf, length: int) -> str:
        i = lf.tell()
        raw = lf.read(2 * length)
        chars: List[str] = []
        for j in range(0, length * 2, 2):
            x = struct.unpack("<H", raw[j : j + 2])[0]
            if self.obf:
                x = x ^ (i & 0xFFFF) ^ 0x5555
            i += 2
            chars.append(chr(x))
        return "".join(chars)

    def _get_2_bytes(self, lf) -> int:
        i = lf.tell()
        raw = lf.read(2)
        x = struct.unpack("<H", raw)[0]
        if not self.obf:
            return x
        return x ^ (i & 0xFFFF) ^ 0x5555

    def _get_4_bytes(self, lf) -> int:
        return self._get_2_bytes(lf) + (self._get_2_bytes(lf) << 16)

    def _read(self, lf) -> None:
        fb = lf.read(1)[0]
        if fb != 0x55 and fb != 0xBD:
            self.obf = False

        lf.seek(0x14)
        protlen = self._get_4_bytes(lf)
        lf.seek(0x18 + protlen * 2)
        keyoff = self._get_4_bytes(lf)

        lf.seek(keyoff - 8)
        tb = self._get_4_bytes(lf)
        i = keyoff

        while i < tb:
            lf.seek(i)
            addr = self._get_4_bytes(lf)
            strl = self._get_4_bytes(lf)
            keyl = self._get_4_bytes(lf)

            key = self._get_string(lf, keyl)
            lf.seek(addr)
            line = self._get_string(lf, strl)
            line = line.strip().strip("\n").replace("\xab", '"').replace("\xbb", '"')
            self.dict[key] = line
            i = i + 12 + keyl * 2


# ---------------------------------------------------------------------------
# 2. FormulaEvaluator.swift Strict Validator (Python Mirror)
# ---------------------------------------------------------------------------

class FormulaValidationError(Exception):
    pass


def byte_symbol(index: int) -> str:
    """0 -> 'A', 25 -> 'Z', 26 -> 'AA', 27 -> 'AB', ..."""
    if index < 0:
        raise ValueError(f"Negative byte index: {index}")
    if index < 26:
        return chr(ord("A") + index)
    high = (index // 26) - 1
    low = index % 26
    if high >= 26:
        raise ValueError(f"Byte index too large for 2-letter symbol: {index}")
    return chr(ord("A") + high) + chr(ord("A") + low)


def byte_index_from_symbol(symbol: str) -> Optional[int]:
    s = symbol.upper()
    if not s or len(s) > 2:
        return None
    if not all("A" <= c <= "Z" for c in s):
        return None
    if len(s) == 1:
        return ord(s[0]) - ord("A")
    return (ord(s[0]) - ord("A") + 1) * 26 + (ord(s[1]) - ord("A"))


def validate_formula_swift(equation: str) -> int:
    """
    Validates equation against FormulaEvaluator.swift grammar:
    A..Z, AA..AZ, SIGNED(x), INT(x), ABS(x), +, -, *, /, ().
    Returns the max byte index referenced (or -1 if none).
    """
    tokens: List[Tuple[str, object]] = []
    i = 0
    n = len(equation)
    while i < n:
        c = equation[i]
        if c.isspace():
            i += 1
            continue
        if c.isdigit() or (c == "." and i + 1 < n and equation[i + 1].isdigit()):
            start = i
            has_dot = False
            while i < n and (equation[i].isdigit() or (equation[i] == "." and not has_dot)):
                if equation[i] == ".":
                    has_dot = True
                i += 1
            float(equation[start:i])
            tokens.append(("NUM", float(equation[start:i])))
            continue
        if c.isalpha():
            start = i
            while i < n and equation[i].isalpha():
                i += 1
            tokens.append(("ID", equation[start:i].upper()))
            continue
        if c in "+-*/()":
            tokens.append((c, c))
            i += 1
            continue
        raise FormulaValidationError(f"Unknown character '{c}' in '{equation}'")

    pos = 0
    max_byte = -1

    def peek() -> Optional[Tuple[str, object]]:
        return tokens[pos] if pos < len(tokens) else None

    def parse_expr():
        parse_term()
        while peek() and peek()[0] in ("+", "-"):
            nonlocal pos
            pos += 1
            parse_term()

    def parse_term():
        parse_unary()
        while peek() and peek()[0] in ("*", "/"):
            nonlocal pos
            pos += 1
            parse_unary()

    def parse_unary():
        nonlocal pos
        if peek() and peek()[0] in ("+", "-"):
            pos += 1
            parse_unary()
            return
        parse_primary()

    def parse_primary():
        nonlocal pos, max_byte
        tok = peek()
        if tok is None:
            raise FormulaValidationError(f"Unexpected end of formula: '{equation}'")
        kind, val = tok
        if kind == "NUM":
            pos += 1
            return
        if kind == "ID":
            pos += 1
            if peek() and peek()[0] == "(":
                if val not in ("SIGNED", "INT", "ABS"):
                    raise FormulaValidationError(f"Unsupported function '{val}' in '{equation}'")
                pos += 1
                parse_expr()
                if not peek() or peek()[0] != ")":
                    raise FormulaValidationError(f"Missing ')' for {val}(...) in '{equation}'")
                pos += 1
                return
            bidx = byte_index_from_symbol(str(val))
            if bidx is None:
                raise FormulaValidationError(f"Unknown identifier '{val}' in '{equation}'")
            max_byte = max(max_byte, bidx)
            return
        if kind == "(":
            pos += 1
            parse_expr()
            if not peek() or peek()[0] != ")":
                raise FormulaValidationError(f"Missing ')' in '{equation}'")
            pos += 1
            return
        raise FormulaValidationError(f"Unexpected token {tok} in '{equation}'")

    parse_expr()
    if pos != len(tokens):
        raise FormulaValidationError(f"Trailing tokens at {pos} in '{equation}'")
    return max_byte


# ---------------------------------------------------------------------------
# 3. PyREN Session Parser (FG*.xml + SG*.xml)
# ---------------------------------------------------------------------------

@dataclass
class MnemonicInfo:
    name: str
    request: str
    positive: str
    start_byte: int  # 1-based in full response (including 62 XX YY or 61 XX)
    start_bit: int   # 0..7 MSB-first (Renault CLIP convention)
    bits_length: int
    mtype: str       # UNUM8, SNUM8, UNUM16, SNUM16, UNUM32, SNUM32, etc.
    little_endian: bool


@dataclass
class ExtractedItem:
    ecu: str
    kind: str  # "PR" or "ET"
    name: str
    code_mr: str
    label_tr: str
    label_default: str
    unit: str
    mode_and_pid: str
    equation: str
    raw_computation: str
    min_val: str
    max_val: str
    requires_flow_control: bool
    max_byte_index: int
    states: Dict[str, str] = field(default_factory=dict)


def build_mnemonic_expr(m: MnemonicInfo) -> Optional[str]:
    """
    Convert a PyREN mnemonic (startByte, startBit, bitsLength, type, littleEndian)
    into a FormulaEvaluator.swift expression over payload bytes A, B, C, ...
    """
    req = m.request.upper().replace(" ", "")
    if not (req.startswith("22") and len(req) == 6) and not (req.startswith("21") and len(req) == 4):
        return None

    prefix_len = len(req) // 2  # 3 for 22xxxx, 2 for 21xx
    payload_start = m.start_byte - 1 - prefix_len
    if payload_start < 0:
        return None

    bits = m.bits_length
    sbit = m.start_bit
    if bits <= 0 or bits > 32:
        return None

    num_bytes = (bits + sbit - 1) // 8 + 1
    rshift = ((num_bytes + 1) * 8 - (bits + sbit)) % 8

    # Check bounds for 2-letter byte symbols
    if payload_start + num_bytes - 1 >= 26 * 27:
        return None

    syms = [byte_symbol(payload_start + k) for k in range(num_bytes)]
    if m.little_endian and num_bytes > 1 and rshift == 0 and sbit == 0 and bits % 8 == 0:
        syms = list(reversed(syms))
    elif m.little_endian and (rshift != 0 or sbit != 0 or bits % 8 != 0):
        return None  # complex unaligned little-endian bitfield

    is_signed = m.mtype.upper().startswith("SNUM")

    # Case 1: Byte-aligned 1..4 bytes
    if sbit == 0 and bits in (8, 16, 24, 32) and rshift == 0:
        if num_bytes == 1:
            return f"SIGNED({syms[0]})" if is_signed else syms[0]
        if num_bytes == 2:
            hi = f"SIGNED({syms[0]})" if is_signed else syms[0]
            return f"(({hi}*256)+{syms[1]})"
        if num_bytes == 3:
            if is_signed:
                return None
            return f"(({syms[0]}*65536)+({syms[1]}*256)+{syms[2]})"
        if num_bytes == 4:
            if is_signed:
                return None
            return f"(({syms[0]}*16777216)+({syms[1]}*65536)+({syms[2]}*256)+{syms[3]})"

    # Case 2: Bitfield within a single byte (most ET states and bit-packed PRs)
    if num_bytes == 1 and not is_signed:
        sym = syms[0]
        low_div = 1 << rshift
        high_div = 1 << (rshift + bits)
        mask_mult = 1 << bits
        if rshift == 0:
            if bits == 8:
                return sym
            return f"({sym}-(INT({sym}/{high_div})*{mask_mult}))"
        else:
            if rshift + bits == 8:
                return f"INT({sym}/{low_div})"
            return f"(INT({sym}/{low_div})-(INT({sym}/{high_div})*{mask_mult}))"

    # Case 3: Bitfield spanning 2 bytes (unsigned)
    if num_bytes == 2 and not is_signed:
        raw_expr = f"(({syms[0]}*256)+{syms[1]})"
        low_div = 1 << rshift
        high_div = 1 << (rshift + bits)
        mask_mult = 1 << bits
        if rshift == 0:
            if bits == 16:
                return raw_expr
            return f"({raw_expr}-(INT({raw_expr}/{high_div})*{mask_mult}))"
        else:
            if rshift + bits == 16:
                return f"INT({raw_expr}/{low_div})"
            return f"(INT({raw_expr}/{low_div})-(INT({raw_expr}/{high_div})*{mask_mult}))"

    return None


def translate_computation(comp: str, mnemos: Dict[str, MnemonicInfo], mnemolist: List[str]) -> Optional[Tuple[str, str, int]]:
    """
    Substitute PyREN mnemonic names in `comp` with FormulaEvaluator expressions.
    Only supports pure arithmetic computations (no ternary/bitwise/hex literals).
    Returns (mode_and_pid, swift_equation, max_byte_index) or None.
    """
    comp_clean = comp.replace(" ", "").replace("&amp;", "&")
    # Reject conditional / comparison / bitwise / hex expressions that FormulaEvaluator doesn't support
    if any(op in comp_clean for op in ("?", ":", "=", "<", ">", "&", "|", "^", "~", "!", "0x", "0X", ",")):
        return None

    requests: Set[str] = set()
    expr = comp_clean

    for mname in sorted(mnemolist, key=len, reverse=True):
        if mname not in mnemos:
            return None
        m = mnemos[mname]
        req = m.request.upper().replace(" ", "")
        if not (req.startswith("22") and len(req) == 6) and not (req.startswith("21") and len(req) == 4):
            return None
        requests.add(req)
        m_expr = build_mnemonic_expr(m)
        if m_expr is None:
            return None
        expr = expr.replace(mname, m_expr)

    # All mnemonics in one sensor must come from the same UDS request
    if len(requests) != 1:
        return None
    req = next(iter(requests))

    # Strip redundant outer parens if safe
    while expr.startswith("(") and expr.endswith(")"):
        depth = 0
        balanced = True
        for idx, ch in enumerate(expr):
            if ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
                if depth == 0 and idx < len(expr) - 1:
                    balanced = False
                    break
        if balanced:
            expr = expr[1:-1]
        else:
            break

    try:
        max_b = validate_formula_swift(expr)
    except FormulaValidationError:
        return None

    return req, expr, max_b


def parse_ecu_session(ecu: str, fg_path: Path, sg_path: Path, tran: Dict[str, str]) -> List[ExtractedItem]:
    opt = OptFile(sg_path).dict

    # 1. Parse all Mnemonics from SG optfile
    mnemos: Dict[str, MnemonicInfo] = {}
    for k, xmlstr in opt.items():
        if not k.startswith("Mnemonic\\"):
            continue
        try:
            odoc = ET.fromstring(xmlstr.encode("utf-8"))
        except ET.ParseError:
            continue
        mname = odoc.attrib.get("name", "")
        md = odoc.find("MnemoDatas")
        if md is None:
            continue
        little_endian = md.attrib.get("littleEndian", "0") == "1"
        mtype = md.attrib.get("type", "UNUM8")
        bits_str = md.attrib.get("bitsLength", "")
        if not bits_str.isdigit():
            continue
        bits_length = int(bits_str)

        # Find associated ServiceID
        req = ""
        positive = ""
        start_byte = 1
        start_bit = 0
        for sid_el in odoc.findall(".//ServiceID"):
            sid = sid_el.attrib.get("name", "")
            srv_xml = opt.get(f"Service\\{sid}")
            if not srv_xml:
                continue
            try:
                sdoc = ET.fromstring(srv_xml.encode("utf-8"))
            except ET.ParseError:
                continue
            req_el = sdoc.find(".//Start/Request")
            if req_el is not None:
                req = req_el.attrib.get("val", "")
            for loc in sdoc.findall(".//MnemoLocation"):
                if loc.attrib.get("name") == mname:
                    sb = loc.attrib.get("startByte", "")
                    sbit = loc.attrib.get("startBit", "")
                    if sb.isdigit():
                        start_byte = int(sb)
                    if sbit.isdigit():
                        start_bit = int(sbit)
            simp = sdoc.find(".//Simple")
            if simp is not None:
                positive = simp.attrib.get("val", "")
            else:
                rep = sdoc.find(".//RepeatInProgress")
                if rep is not None:
                    positive = rep.attrib.get("val", "")

        if req:
            mnemos[mname] = MnemonicInfo(
                name=mname,
                request=req,
                positive=positive,
                start_byte=start_byte,
                start_bit=start_bit,
                bits_length=bits_length,
                mtype=mtype,
                little_endian=little_endian,
            )

    # 2. Parse FG XML for Parameters (PR) and States (ET)
    tree = ET.parse(fg_path)
    root = tree.getroot()
    items: List[ExtractedItem] = []

    def resolve_text(el: Optional[ET.Element]) -> Tuple[str, str]:
        if el is None:
            return "", ""
        ct = el.attrib.get("codetext", "")
        dt = el.attrib.get("defaultText", "")
        tr = tran.get(ct, dt) if ct else dt
        return tr.strip(), dt.strip()

    # Parameters
    for pr in root.findall(".//Parameter"):
        name = pr.attrib.get("name", "")
        code_mr = pr.attrib.get("codeMR", "")
        label_tr, label_def = resolve_text(pr.find("Label"))
        unit_tr, unit_def = resolve_text(pr.find("Unit"))
        unit = unit_tr or unit_def

        limits = pr.find("Limits")
        min_v = limits.attrib.get("min", "0") if limits is not None else "0"
        max_v = limits.attrib.get("max", "0") if limits is not None else "0"

        pxml = opt.get(f"Parameter\\{name}")
        if not pxml:
            continue
        try:
            pdoc = ET.fromstring(pxml.encode("utf-8"))
        except ET.ParseError:
            continue

        comp_el = pdoc.find(".//Computation")
        if comp_el is None:
            continue
        val_el = comp_el.find("Value")
        if val_el is None or not val_el.text:
            continue
        raw_comp = val_el.text.strip()
        mlist = [m.attrib.get("name", "") for m in comp_el.findall(".//Mnemo")]

        res = translate_computation(raw_comp, mnemos, mlist)
        if res is None:
            continue
        pid, eq, max_b = res
        # Multi-frame heuristic: 21xx or payload byte > 4 bytes (single CAN frame holds 7 bytes = 3 header + 4 data for 22xxxx)
        req_fc = pid.startswith("21") or max_b >= 4

        items.append(ExtractedItem(
            ecu=ecu,
            kind="PR",
            name=name,
            code_mr=code_mr,
            label_tr=label_tr,
            label_default=label_def,
            unit=unit,
            mode_and_pid=pid,
            equation=eq,
            raw_computation=raw_comp,
            min_val=min_v,
            max_val=max_v,
            requires_flow_control=req_fc,
            max_byte_index=max_b,
        ))

    # States
    for st in root.findall(".//State"):
        name = st.attrib.get("name", "")
        code_mr = st.attrib.get("codeMR", "")
        label_tr, label_def = resolve_text(st.find("Label"))

        states_map: Dict[str, str] = {}
        for cor in st.findall(".//Interpretation/Correspondance"):
            iv = cor.attrib.get("value", "")
            ct = cor.attrib.get("codetext", "")
            dt = cor.attrib.get("defaultText", "")
            states_map[iv] = tran.get(ct, dt) if ct else dt

        sxml = opt.get(f"State\\{name}")
        if not sxml:
            continue
        try:
            sdoc = ET.fromstring(sxml.encode("utf-8"))
        except ET.ParseError:
            continue

        comp_el = sdoc.find(".//Computation")
        if comp_el is None:
            continue
        val_el = comp_el.find("Value")
        if val_el is None or not val_el.text:
            continue
        raw_comp = val_el.text.strip()
        mlist = [m.attrib.get("name", "") for m in comp_el.findall(".//Mnemo")]

        res = translate_computation(raw_comp, mnemos, mlist)
        if res is None and len(mlist) == 1 and mlist[0] in mnemos:
            # Renault CLIP States wrap a single mnemonic in ternary mapping expressions.
            # Extract the raw bitfield/byte value expression directly for FormulaEvaluator.
            m = mnemos[mlist[0]]
            req = m.request.upper().replace(" ", "")
            m_expr = build_mnemonic_expr(m)
            if m_expr is not None:
                # Strip redundant outer parens
                if m_expr.startswith("(") and m_expr.endswith(")"):
                    try:
                        validate_formula_swift(m_expr[1:-1])
                        m_expr = m_expr[1:-1]
                    except FormulaValidationError:
                        pass
                try:
                    max_b = validate_formula_swift(m_expr)
                    res = (req, m_expr, max_b)
                except FormulaValidationError:
                    res = None
        if res is None:
            continue
        pid, eq, max_b = res
        req_fc = pid.startswith("21") or max_b >= 4

        items.append(ExtractedItem(
            ecu=ecu,
            kind="ET",
            name=name,
            code_mr=code_mr,
            label_tr=label_tr,
            label_default=label_def,
            unit="",
            mode_and_pid=pid,
            equation=eq,
            raw_computation=raw_comp,
            min_val="0",
            max_val=str(max((int(k) for k in states_map if k.isdigit()), default=1)),
            requires_flow_control=req_fc,
            max_byte_index=max_b,
            states=states_map,
        ))

    return items


# ---------------------------------------------------------------------------
# 4. Existing Swift Catalog Scanner (for Deduplication & Full Validation)
# ---------------------------------------------------------------------------

def _iter_sensor_definition_bodies(text: str):
    """Yield the balanced-parentheses body of every SensorDefinition(...) call."""
    token = "SensorDefinition("
    idx = 0
    n = len(text)
    while True:
        start = text.find(token, idx)
        if start == -1:
            break
        pos = start + len(token)
        depth = 1
        in_str = False
        esc = False
        while pos < n and depth > 0:
            ch = text[pos]
            if in_str:
                if esc:
                    esc = False
                elif ch == "\\":
                    esc = True
                elif ch == '"':
                    in_str = False
            else:
                if ch == '"':
                    in_str = True
                elif ch == "(":
                    depth += 1
                elif ch == ")":
                    depth -= 1
            pos += 1
        if depth == 0:
            yield text[start + len(token) : pos - 1]
        idx = pos


def parse_existing_swift_sensors(files: List[Path]) -> List[Dict[str, str]]:
    results: List[Dict[str, str]] = []
    for f in files:
        if not f.exists():
            continue
        text = f.read_text(encoding="utf-8")
        for body in _iter_sensor_definition_bodies(text):
            entry: Dict[str, str] = {"file": f.name}
            for field_name in ("id", "name", "shortName", "modeAndPID", "equation", "unit"):
                fm = re.search(rf'\b{field_name}\s*:\s*"([^"]*)"', body)
                if fm:
                    entry[field_name] = fm.group(1)
            em = re.search(r'\becu\s*:\s*\.(\w+)', body)
            if em:
                entry["ecu"] = em.group(1)
            if "id" in entry:
                results.append(entry)
    return results


def verify_all_swift_catalogs() -> int:
    existing_files = [
        MODELS_DIR / "SensorCatalog.swift",
        MODELS_DIR / "SensorCatalog+Packages.swift",
    ]
    pyren_file = MODELS_DIR / "SensorCatalog+PyREN.swift"
    catalog_files = existing_files + [pyren_file]

    existing_sensors = parse_existing_swift_sensors(existing_files)
    pyren_sensors = parse_existing_swift_sensors([pyren_file])
    sensors = existing_sensors + pyren_sensors

    existing_ecu_pids: Set[Tuple[str, str]] = {
        (s.get("ecu", ""), s.get("modeAndPID", "").upper()) for s in existing_sensors
    }

    seen_ids: Dict[str, str] = {}
    seen_pyren_ecu_pids: Set[Tuple[str, str]] = set()
    ecu_counts: Dict[str, int] = {}
    errors = 0

    for s in sensors:
        sid = s["id"]
        if sid in seen_ids:
            print(f"[ERROR] Duplicate sensor id '{sid}' in {s['file']} (already in {seen_ids[sid]})")
            errors += 1
        seen_ids[sid] = s["file"]

        pid = s.get("modeAndPID", "").upper()
        if not ((pid.startswith("22") and len(pid) == 6) or (pid.startswith("21") and len(pid) == 4)):
            print(f"[ERROR] Non read-only or malformed PID '{pid}' for sensor '{sid}' in {s['file']}")
            errors += 1

        eq = s.get("equation", "")
        try:
            validate_formula_swift(eq)
        except FormulaValidationError as ex:
            print(f"[ERROR] Invalid formula for '{sid}' ({s['file']}): {ex}")
            errors += 1

    for s in pyren_sensors:
        ecu = s.get("ecu", "")
        pid = s.get("modeAndPID", "").upper()
        ecu_counts[ecu] = ecu_counts.get(ecu, 0) + 1
        if (ecu, pid) in existing_ecu_pids:
            print(f"[ERROR] PyREN sensor '{s['id']}' duplicates existing ({ecu}, {pid})")
            errors += 1
        if (ecu, pid) in seen_pyren_ecu_pids:
            print(f"[ERROR] PyREN sensor '{s['id']}' duplicates another PyREN sensor ({ecu}, {pid})")
            errors += 1
        seen_pyren_ecu_pids.add((ecu, pid))

    print(
        f"Verified {len(sensors)} total sensors ({len(existing_sensors)} existing + {len(pyren_sensors)} PyREN). "
        f"PyREN by ECU: {ecu_counts}. Errors: {errors}"
    )
    return errors


# ---------------------------------------------------------------------------
# 5. CLI
# ---------------------------------------------------------------------------

def main() -> int:
    parser = argparse.ArgumentParser(description="Extract verified Clio IV Ph2 sensors from PyREN CLIP DB.")
    parser.add_argument("--pyren-dir", type=Path, default=DEFAULT_PYREN_DIR)
    parser.add_argument("--ecu", type=str, default=None, help="Filter single ECU (e.g. ecm, bcm, emm, abs, eps, cluster, caman)")
    parser.add_argument("--dump", action="store_true", help="Dump non-duplicate extracted PR/ET sensors")
    parser.add_argument("--dump-json", type=Path, default=None, help="Write full extracted non-duplicate JSON to path")
    parser.add_argument("--verify-catalog", action="store_true", help="Validate all SensorCatalog*.swift IDs, PIDs, and formulas")
    args = parser.parse_args()

    if args.verify_catalog:
        return 1 if verify_all_swift_catalogs() > 0 else 0

    bqm_path = args.pyren_dir / "Location" / "DiagOnCan_tuerk.bqm"
    sessions_dir = args.pyren_dir / "EcuRenault" / "Sessions"
    if not bqm_path.exists():
        print(f"ERROR: Turkish BQM not found at {bqm_path}", file=sys.stderr)
        return 1

    tran = OptFile(bqm_path).dict
    existing = parse_existing_swift_sensors([
        MODELS_DIR / "SensorCatalog.swift",
        MODELS_DIR / "SensorCatalog+Packages.swift",
    ])
    existing_ecu_pids: Set[Tuple[str, str]] = {
        (s.get("ecu", ""), s.get("modeAndPID", "").upper()) for s in existing
    }

    target_ecus = [args.ecu] if args.ecu else list(X98_ECU_SESSIONS.keys())
    all_new: List[ExtractedItem] = []

    for ecu in target_ecus:
        if ecu not in X98_ECU_SESSIONS:
            print(f"Unknown ECU: {ecu}", file=sys.stderr)
            return 1
        fg_name, sg_name, desc = X98_ECU_SESSIONS[ecu]
        fg_path = sessions_dir / fg_name
        sg_path = sessions_dir / sg_name
        if not fg_path.exists() or not sg_path.exists():
            print(f"[SKIP] Missing session files for {ecu}: {fg_name}/{sg_name}")
            continue

        items = parse_ecu_session(ecu, fg_path, sg_path, tran)
        # Deduplicate repeated screen references within the same FG XML
        seen_local: Set[Tuple[str, str, str]] = set()
        unique_items: List[ExtractedItem] = []
        for it in items:
            key = (it.mode_and_pid.upper(), it.equation, it.code_mr)
            if key in seen_local:
                continue
            seen_local.add(key)
            unique_items.append(it)
        non_dup = [it for it in unique_items if (it.ecu, it.mode_and_pid.upper()) not in existing_ecu_pids]
        all_new.extend(non_dup)
        print(f"[{ecu.upper():7s}] {desc:24s} -> total unique: {len(unique_items):4d}, non-duplicate PIDs: {len(non_dup):4d}")

        if args.dump:
            for it in non_dup:
                st_info = f" states={it.states}" if it.states else ""
                print(
                    f"  {it.kind} {it.code_mr:6s} | {it.mode_and_pid:6s} | eq={it.equation:36s} | "
                    f"unit={it.unit:8s} | {it.label_tr} [{it.label_default}]{st_info}"
                )

    if args.dump_json:
        payload = [it.__dict__ for it in all_new]
        args.dump_json.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
        print(f"Wrote {len(payload)} non-duplicate items to {args.dump_json}")

    return 0


if __name__ == "__main__":
    sys.exit(main())
