#!/usr/bin/env python3
"""
Extracts official Renault CLIP Turkish DTC descriptions and UDS subtype (FTB / 1.DEF / 2.DEF)
descriptions from a local PyREN installation for Renault Clio IV Ph2 (X98) 1.5 dCi K9K 628
(EDC17C84 + 10 other Clio IV CAN ECUs), and generates:
    ClioTelemetryApp/Sources/Models/DTCDictionary+PyREN.swift

Usage:
    python ClioTelemetryApp/scripts/extract_pyren_dtc.py
    python ClioTelemetryApp/scripts/extract_pyren_dtc.py --pyren-dir "C:\\Program Files (x86)\\PyREN"
"""

from __future__ import annotations

import argparse
import os
import re
import struct
import sys
import xml.etree.ElementTree as ET
from collections import Counter, defaultdict
from dataclasses import dataclass, field
from pathlib import Path
from typing import Dict, List, Optional, Tuple


# ---------------------------------------------------------------------------
# PyREN OptFile decoder (Python 3 port of pyren/mod_optfile.py)
# ---------------------------------------------------------------------------

class OptFile:
    """Decodes PyREN obfuscated/plain .bqm and SG*.xml key-value archives."""

    def __init__(self, filename: str | Path) -> None:
        self.dict: Dict[str, str] = {}
        self.obf: bool = True
        with open(filename, "rb") as lf:
            self._read_dict(lf)

    def _get_2(self, lf) -> int:
        pos = lf.tell()
        raw = lf.read(2)
        val = struct.unpack("<H", raw)[0]
        if not self.obf:
            return val
        return val ^ (pos & 0xFFFF) ^ 0x5555

    def _get_4(self, lf) -> int:
        return self._get_2(lf) + (self._get_2(lf) << 16)

    def _get_str(self, lf, length: int) -> str:
        pos = lf.tell()
        raw = lf.read(2 * length)
        chars: List[str] = []
        for j in range(0, 2 * length, 2):
            val = struct.unpack("<H", raw[j : j + 2])[0]
            if self.obf:
                val = val ^ (pos & 0xFFFF) ^ 0x5555
            pos += 2
            chars.append(chr(val))
        return "".join(chars)

    def _read_dict(self, lf) -> None:
        first_byte = lf.read(1)[0]
        if first_byte not in (0x55, 0xBD):
            self.obf = False

        lf.seek(0x14)
        protlen = self._get_4(lf)
        lf.seek(0x18 + protlen * 2)
        keyoff = self._get_4(lf)

        lf.seek(keyoff - 8)
        table_end = self._get_4(lf)
        offset = keyoff

        while offset < table_end:
            lf.seek(offset)
            addr = self._get_4(lf)
            strl = self._get_4(lf)
            keyl = self._get_4(lf)
            key = self._get_str(lf, keyl)

            lf.seek(addr)
            line = self._get_str(lf, strl)
            line = (
                line.strip()
                .strip("\n")
                .replace("\xab", '"')
                .replace("\xbb", '"')
            )
            self.dict[key] = line
            offset += 12 + keyl * 2


# ---------------------------------------------------------------------------
# InfoComp C-style ternary expression evaluator for _DTCFAILURETYPE -> value
# ---------------------------------------------------------------------------

_TOKEN_RE = re.compile(
    r"\s*(0x[0-9A-Fa-f]+|\d+|==|!=|&&|\|\||[?:()]|[A-Za-z_][A-Za-z0-9_#]*)"
)


class _ExprParser:
    def __init__(self, tokens: List[str], env: Dict[str, int]) -> None:
        self.tokens = tokens
        self.pos = 0
        self.env = env

    def _peek(self) -> Optional[str]:
        return self.tokens[self.pos] if self.pos < len(self.tokens) else None

    def _consume(self, expected: Optional[str] = None) -> str:
        tok = self._peek()
        if tok is None:
            raise ValueError("Unexpected end of expression")
        if expected is not None and tok != expected:
            raise ValueError(f"Expected {expected!r}, got {tok!r}")
        self.pos += 1
        return tok

    def parse(self) -> int:
        return self._ternary()

    def _ternary(self) -> int:
        cond = self._or()
        if self._peek() == "?":
            self._consume("?")
            true_val = self._ternary()
            self._consume(":")
            false_val = self._ternary()
            return true_val if cond else false_val
        return cond

    def _or(self) -> int:
        left = self._and()
        while self._peek() == "||":
            self._consume("||")
            right = self._and()
            left = 1 if (left or right) else 0
        return left

    def _and(self) -> int:
        left = self._eq()
        while self._peek() == "&&":
            self._consume("&&")
            right = self._eq()
            left = 1 if (left and right) else 0
        return left

    def _eq(self) -> int:
        left = self._atom()
        while self._peek() in ("==", "!="):
            op = self._consume()
            right = self._atom()
            left = 1 if ((left == right) if op == "==" else (left != right)) else 0
        return left

    def _atom(self) -> int:
        tok = self._peek()
        if tok == "(":
            self._consume("(")
            val = self._ternary()
            self._consume(")")
            return val
        tok = self._consume()
        if tok.startswith(("0x", "0X")):
            return int(tok, 16)
        if tok.isdigit():
            return int(tok, 10)
        return self.env.get(tok, 0)


def eval_infocomp(expr: str, ftb: int) -> int:
    expr = expr.replace("&amp;", "&").strip()
    if not expr:
        return 0
    tokens = _TOKEN_RE.findall(expr)
    env = {
        "_DTCFAILURETYPE": ftb,
        "_STATUSOFDTC#0": 1,
        "_STATUSOFDTC#3": 1,
        "_STATUSOFDTC#5": 1,
        "_DTCSTATUS#0": 1,
        "_DTCSTATUS#3": 1,
        "_DTCSTATUS#5": 1,
    }
    try:
        return _ExprParser(tokens, env).parse()
    except Exception:
        return 0


# ---------------------------------------------------------------------------
# Clio IV Ph2 (X98) ECU mapping -> ECUModule cases in ECUModule.swift
# Primary ECU ID first (wins on key conflicts), fallback Clio IV variants after.
# ---------------------------------------------------------------------------

CLIO4_ECU_MAP: Dict[str, List[str]] = {
    "ecm": ["11733", "11743", "11624", "11418"],          # EDC17C84 K9K 628
    "cluster": ["11606", "11493", "11461", "11121"],      # TdB X98
    "bcm": ["11473", "11379", "11335", "11079"],          # UCH / BCM T4VS X98
    "emm": ["11265", "11137"],                            # EMM X98
    "abs": ["11469", "11094"],                            # ESC Bosch 9.1 / ABSESC X98
    "eps": ["11709", "11608", "11135"],                   # DAE X98
    "park": ["11293", "11102"],                           # USA / AAP Park Assist
    "caman": ["11211", "11582", "11314", "11120"],        # CAMAN / ClimBox X98
    "hfm": ["11360", "11124"],                            # HFM T4VS X98
    "airbag": ["11587", "11051"],                         # ACU T4FL / RSAT4
    "medianav": ["11741", "11627", "11605", "11157"],     # ULC MediaNav
}

# ISO 14229-1 standard Failure Type Byte (FTB) Turkish fallback descriptions
# Used when a subtype byte is not explicitly present in an ECU's CLIP XML.
ISO_14229_FTB_TR: Dict[int, str] = {
    0x01: "Genel elektriksel arıza",
    0x02: "Genel sinyal arızası",
    0x04: "Sistem iç arızası",
    0x05: "Sistem programlama arızası",
    0x06: "Algoritma tabanlı arıza",
    0x07: "Mekanik arıza",
    0x08: "Veri yolu sinyal / mesaj arızası",
    0x09: "Bileşen arızası",
    0x11: "Şaseye kısa devre",
    0x12: "Aküye (+12V) kısa devre",
    0x13: "Açık devre",
    0x14: "Şaseye kısa devre veya açık devre",
    0x15: "Aküye (+12V) kısa devre veya açık devre",
    0x16: "Devre voltajı eşik altında",
    0x17: "Devre voltajı eşik üstünde",
    0x18: "Devre akımı eşik altında",
    0x19: "Devre akımı eşik üstünde",
    0x1A: "Devre direnci eşik altında",
    0x1B: "Devre direnci eşik üstünde",
    0x1C: "Devre voltajı aralık dışında",
    0x1D: "Devre akımı aralık dışında",
    0x1E: "Devre direnci aralık dışında",
    0x1F: "Aralıklı devre arızası",
    0x21: "Sinyal genliği minimumun altında",
    0x22: "Sinyal genliği maksimumun üstünde",
    0x23: "Sinyal düşük seviyede takılı",
    0x24: "Sinyal yüksek seviyede takılı",
    0x25: "Sinyal dalga formu / durum arızası",
    0x26: "Sinyal değişim hızı eşiğin altında",
    0x27: "Sinyal değişim hızı eşiğin üstünde",
    0x28: "Sinyal sapma seviyesi aralık dışında",
    0x29: "Geçersiz sinyal",
    0x2F: "Düzensiz / olamayacak sinyal",
    0x31: "Sinyal yok",
    0x38: "Sinyal frekansı yanlış",
    0x41: "Genel sağlama toplamı (checksum) arızası",
    0x42: "Genel bellek arızası",
    0x43: "Özel bellek arızası",
    0x44: "Veri belleği arızası",
    0x45: "Program belleği arızası",
    0x46: "Kalibrasyon / parametre belleği arızası",
    0x47: "İzleme / güvenlik mikrodenetleyici arızası",
    0x48: "İzleme yazılımı arızası",
    0x49: "İç elektronik arıza",
    0x4A: "Yanlış bileşen takılı",
    0x4B: "Aşırı sıcaklık",
    0x51: "Programlanmamış",
    0x52: "Etkinleştirilmemiş",
    0x53: "Devre dışı bırakılmış",
    0x54: "Kalibrasyon eksik",
    0x55: "Yapılandırılmamış",
    0x56: "Geçersiz / uyumsuz yapılandırma",
    0x61: "Sinyal hesaplama arızası",
    0x62: "Sinyal karşılaştırma arızası",
    0x63: "Devre / bileşen koruma zaman aşımı",
    0x64: "Sinyal tutarlılık arızası",
    0x66: "Sinyalde çok fazla geçiş / darbe",
    0x67: "Olay sonrası sinyal yanlış",
    0x68: "Olay bilgisi",
    0x71: "Aktüatör takılı",
    0x72: "Aktüatör açık konumda takılı",
    0x73: "Aktüatör kapalı konumda takılı",
    0x74: "Aktüatör kayması",
    0x75: "Acil konum ulaşılamıyor",
    0x76: "Yanlış montaj konumu",
    0x77: "İstenen konum ulaşılamıyor",
    0x78: "Hizalama veya ayar hatalı",
    0x79: "Mekanik bağlantı arızası",
    0x7A: "Sıvı sızıntısı veya conta arızası",
    0x7B: "Sıvı seviyesi düşük",
    0x81: "Geçersiz seri veri alındı",
    0x82: "Canlılık / sayaç güncellenmedi",
    0x83: "Sinyal koruma hesaplaması yanlış",
    0x84: "Sinyal izin verilen aralığın altında",
    0x85: "Sinyal izin verilen aralığın üstünde",
    0x86: "Geçersiz sinyal",
    0x87: "Eksik mesaj",
    0x88: "Veri yolu kapalı (Bus Off)",
    0x91: "Parametrik arıza",
    0x92: "Performans veya yanlış çalışma",
    0x93: "Çalışma yok",
    0x94: "Beklenmeyen çalışma",
    0x95: "Yanlış montaj",
    0x96: "Bileşen iç arızası",
    0x97: "Bileşen veya sistem çalışması engellendi",
    0x98: "Bileşen veya sistem aşırı sıcaklığı",
}


def clean_text(text: str) -> str:
    """Normalizes whitespace, fixes known CLIP Turkish .bqm glitches, and strips control chars."""
    # Known legacy Renault CLIP Turkish .bqm encoding glitch (e.g. "DIª SICAKLIK" -> "DIŞ SICAKLIK")
    text = text.replace("\u00aa", "Ş")
    text = text.replace("\r", " ").replace("\n", " ").replace("\t", " ")
    text = re.sub(r"\s+", " ", text).strip()
    return text


def hex4_to_uds_code(code_dtc_dec: str) -> Optional[str]:
    """Converts decimal CLIP codeDTC (16-bit) to ISO 14229/OBD 5-char code (e.g. P0115)."""
    try:
        val = int(code_dtc_dec)
    except (ValueError, TypeError):
        return None
    if val <= 0 or val > 0xFFFF:
        return None
    hi = (val >> 8) & 0xFF
    mid = val & 0xFF
    systems = ("P", "C", "B", "U")
    sys_idx = (hi & 0xC0) >> 6
    d1 = (hi & 0x30) >> 4
    d2 = hi & 0x0F
    d3 = (mid & 0xF0) >> 4
    d4 = mid & 0x0F
    return f"{systems[sys_idx]}{d1:X}{d2:X}{d3:X}{d4:X}"


def swift_escape(s: str) -> str:
    return (
        s.replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("\n", "\\n")
        .replace("\r", "")
    )


@dataclass
class ExtractedECUData:
    ecu_key: str
    # code (e.g. "P0115") -> Turkish label (e.g. "SU SICAKLIK KAPTÖR DEVRESİ (DF001)")
    codes: Dict[str, str] = field(default_factory=dict)
    # "P0115-16" -> Turkish subtype text (e.g. "1.DEF: Asgari sınırın altında")
    subtypes: Dict[str, str] = field(default_factory=dict)
    source_ecus: List[str] = field(default_factory=list)


def extract_for_ecu(
    ecu_key: str,
    ecu_ids: List[str],
    uces_map: Dict[str, Tuple[str, str, str]],
    sessions_dir: Path,
    tr_dict: Dict[str, str],
    global_ftb_votes: Dict[int, Counter],
) -> ExtractedECUData:
    result = ExtractedECUData(ecu_key=ecu_key)

    for eid in ecu_ids:
        if eid not in uces_map:
            continue
        doc, model_id, opt_id = uces_map[eid]
        fg_path = sessions_dir / model_id
        sg_path = sessions_dir / opt_id
        if not fg_path.is_file() or not sg_path.is_file():
            continue

        result.source_ecus.append(f"{eid}:{doc}")
        fg_root = ET.parse(fg_path).getroot()
        sg_dict = OptFile(sg_path).dict

        for df in fg_root.findall(".//Default"):
            name = df.attrib.get("name", "")
            agcd_ref = clean_text(df.attrib.get("agcdRef", ""))
            sg_xml = sg_dict.get(name, "")
            if not sg_xml:
                continue

            try:
                sg_root = ET.fromstring(sg_xml.encode("utf-8"))
            except ET.ParseError:
                continue

            code_dtc = sg_root.attrib.get("codeDTC", "")
            uds_code = hex4_to_uds_code(code_dtc)
            if not uds_code:
                continue

            # Label in Turkish
            lbl_el = df.find("Label")
            label = ""
            if lbl_el is not None:
                ct = lbl_el.attrib.get("codetext", "")
                dt = lbl_el.attrib.get("defaultText", "")
                label = clean_text(tr_dict.get(ct, dt))
            if not label:
                continue

            # Include official Renault DF reference if present (e.g. "DF001")
            full_label = f"{label} ({agcd_ref})" if agcd_ref and agcd_ref not in label else label
            if uds_code not in result.codes:
                result.codes[uds_code] = full_label

            # Parse Caracterisation value -> tag (e.g. "2" -> "1.DEF", "CC.0", "CO")
            caracter: Dict[str, str] = {}
            for co in df.findall(".//Caracterisation/Correspondance"):
                val = co.attrib.get("value", "")
                cct = co.attrib.get("codetext", "")
                cdt = co.attrib.get("defaultText", "")
                tag = clean_text(tr_dict.get(cct, cdt))
                if val and tag:
                    caracter[val] = tag

            # Parse Helps lines -> tag -> Turkish explanation
            helps_by_tag: Dict[str, str] = {}
            for ln in df.findall(".//Helps/Line"):
                parts = []
                for la in ln.findall("Label"):
                    lct = la.attrib.get("codetext", "")
                    ldt = la.attrib.get("defaultText", "")
                    parts.append(tr_dict.get(lct, ldt))
                line = clean_text("".join(parts))
                if ":" in line:
                    tag_part, desc_part = line.split(":", 1)
                    tag_part = clean_text(tag_part)
                    desc_part = clean_text(desc_part).rstrip(".")
                    if tag_part and desc_part and tag_part not in helps_by_tag:
                        helps_by_tag[tag_part] = desc_part

            # Extract _DTCFAILURETYPE bytes from InfoComp (or Computation)
            infocomp_expr = ""
            for itp in sg_root.findall(".//Interpretation"):
                if itp.attrib.get("name") == "InfoComp":
                    val_el = itp.find("Value")
                    if val_el is not None and val_el.text:
                        infocomp_expr = val_el.text
                        break

            if not infocomp_expr:
                continue

            ftb_hex_list = sorted(
                set(re.findall(r"_DTCFAILURETYPE\s*==\s*0x([0-9A-Fa-f]+)", infocomp_expr))
            )
            for ftb_hex in ftb_hex_list:
                ftb = int(ftb_hex, 16)
                if ftb <= 0 or ftb > 0xFF:
                    continue
                ic_val = eval_infocomp(infocomp_expr, ftb)
                tag = caracter.get(str(ic_val), "")
                help_desc = helps_by_tag.get(tag, "")

                if tag and help_desc:
                    subtype_text = f"{tag}: {help_desc}"
                    global_ftb_votes[ftb][help_desc] += 1
                elif help_desc:
                    subtype_text = help_desc
                    global_ftb_votes[ftb][help_desc] += 1
                elif tag:
                    subtype_text = tag
                else:
                    continue

                sub_key = f"{uds_code}-{ftb:02X}"
                if sub_key not in result.subtypes:
                    result.subtypes[sub_key] = subtype_text

    return result


def generate_swift(
    ecu_data: Dict[str, ExtractedECUData],
    ftb_fallback: Dict[int, str],
) -> str:
    lines: List[str] = []
    lines.append("// AUTO-GENERATED by ClioTelemetryApp/scripts/extract_pyren_dtc.py")
    lines.append("// Source: Local Renault CLIP / PyREN Database (DiagOnCan_tuerk.bqm + Clio IV X98 FG/SG XML)")
    lines.append("// Do not edit manually; re-run the extractor script to update.")
    lines.append("")
    lines.append("import Foundation")
    lines.append("")
    lines.append("extension DTCDictionary {")
    lines.append("    /// Resmi Renault CLIP / PyREN Türkçe DTC açıklaması (ECU bazlı öncelikli, ardından genel eşleşme)")
    lines.append("    static func pyrenDescriptionTR(code: String, ecu: ECUModule) -> String? {")
    lines.append("        let normalized = code.uppercased()")
    lines.append("        if let exact = pyrenCodes(for: ecu)[normalized] {")
    lines.append("            return exact")
    lines.append("        }")
    lines.append("        for module in ECUModule.allCases where module != ecu {")
    lines.append("            if let fallback = pyrenCodes(for: module)[normalized] {")
    lines.append("                return fallback")
    lines.append("            }")
    lines.append("        }")
    lines.append("        return nil")
    lines.append("    }")
    lines.append("")
    lines.append("    /// Resmi Renault CLIP / PyREN alt tip (1.DEF / 2.DEF / CC.0 / UDS FTB) Türkçe açıklaması")
    lines.append("    static func pyrenSubtypeDescriptionTR(code: String, subtypeByte: UInt8, ecu: ECUModule) -> String? {")
    lines.append("        guard subtypeByte > 0 else { return nil }")
    lines.append("        let key = String(format: \"%@-%02X\", code.uppercased(), subtypeByte)")
    lines.append("        if let exact = pyrenSubtypes(for: ecu)[key] {")
    lines.append("            return exact")
    lines.append("        }")
    lines.append("        for module in ECUModule.allCases where module != ecu {")
    lines.append("            if let other = pyrenSubtypes(for: module)[key] {")
    lines.append("                return other")
    lines.append("            }")
    lines.append("        }")
    lines.append("        return pyrenFTBFallbackTR[subtypeByte]")
    lines.append("    }")
    lines.append("")
    lines.append("    private static func pyrenCodes(for ecu: ECUModule) -> [String: String] {")
    lines.append("        switch ecu {")
    for ecu_key in CLIO4_ECU_MAP:
        lines.append(f"        case .{ecu_key}: return pyrenCodes_{ecu_key}")
    lines.append("        }")
    lines.append("    }")
    lines.append("")
    lines.append("    private static func pyrenSubtypes(for ecu: ECUModule) -> [String: String] {")
    lines.append("        switch ecu {")
    for ecu_key in CLIO4_ECU_MAP:
        lines.append(f"        case .{ecu_key}: return pyrenSubtypes_{ecu_key}")
    lines.append("        }")
    lines.append("    }")
    lines.append("")

    # Per-ECU DTC dictionaries
    for ecu_key in CLIO4_ECU_MAP:
        data = ecu_data[ecu_key]
        src_comment = ", ".join(data.source_ecus)
        lines.append(f"    // MARK: - {ecu_key.upper()} ({len(data.codes)} DTC, {len(data.subtypes)} subtype) [{src_comment}]")
        lines.append(f"    private static let pyrenCodes_{ecu_key}: [String: String] = [")
        for code in sorted(data.codes.keys()):
            val = swift_escape(data.codes[code])
            lines.append(f'        "{code}": "{val}",')
        lines.append("    ]")
        lines.append("")
        lines.append(f"    private static let pyrenSubtypes_{ecu_key}: [String: String] = [")
        for sub_key in sorted(data.subtypes.keys()):
            val = swift_escape(data.subtypes[sub_key])
            lines.append(f'        "{sub_key}": "{val}",')
        lines.append("    ]")
        lines.append("")

    # Global ISO 14229 / PyREN FTB fallback dictionary
    lines.append(f"    // MARK: - UDS Failure Type Byte (FTB) Türkçe Genel Sözlük ({len(ftb_fallback)} kayıt)")
    lines.append("    static let pyrenFTBFallbackTR: [UInt8: String] = [")
    for ftb in sorted(ftb_fallback.keys()):
        val = swift_escape(ftb_fallback[ftb])
        lines.append(f'        0x{ftb:02X}: "{val}",')
    lines.append("    ]")
    lines.append("}")
    lines.append("")
    return "\n".join(lines)


def validate_generated_swift(swift_text: str) -> List[str]:
    """Basic syntax, UTF-8, and duplicate-key sanity checks."""
    errors: List[str] = []

    # UTF-8 round-trip
    try:
        swift_text.encode("utf-8").decode("utf-8")
    except UnicodeError as exc:
        errors.append(f"UTF-8 error: {exc}")

    # Replacement char / unexpected non-Turkish mojibake check
    allowed_non_ascii = set("çÇğĞıİöÖşŞüÜ–—°±µ²³")
    for lineno, line in enumerate(swift_text.splitlines(), 1):
        for ch in line:
            if ord(ch) > 127 and ch not in allowed_non_ascii:
                errors.append(
                    f"Unexpected non-Turkish Unicode char U+{ord(ch):04X} ({ch!r}) at line {lineno}"
                )
                break

    # Brace balance
    if swift_text.count("{") != swift_text.count("}"):
        errors.append(
            f"Unbalanced braces: {{={swift_text.count('{')} }}={swift_text.count('}')}"
        )
    if swift_text.count("[") != swift_text.count("]"):
        errors.append(
            f"Unbalanced brackets: [={swift_text.count('[')} ]={swift_text.count(']')}"
        )

    # Check duplicate keys within each dictionary block
    current_dict: Optional[str] = None
    seen_keys: set[str] = set()
    dict_start_re = re.compile(r"static let (\w+)\s*:\s*\[")
    key_re = re.compile(r'^\s*("[^"]+"|0x[0-9A-Fa-f]{2})\s*:')
    for lineno, line in enumerate(swift_text.splitlines(), 1):
        m_start = dict_start_re.search(line)
        if m_start:
            current_dict = m_start.group(1)
            seen_keys = set()
            continue
        if current_dict and line.strip() == "]":
            current_dict = None
            continue
        if current_dict:
            m_key = key_re.match(line)
            if m_key:
                k = m_key.group(1)
                if k in seen_keys:
                    errors.append(f"Duplicate key {k} in {current_dict} at line {lineno}")
                seen_keys.add(k)

    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description="Extract PyREN Turkish DTCs for ClioTelemetryApp")
    parser.add_argument(
        "--pyren-dir",
        default=r"C:\Program Files (x86)\PyREN",
        help="Path to local PyREN installation directory",
    )
    parser.add_argument(
        "--out",
        default=None,
        help="Output Swift file path (defaults to ClioTelemetryApp/Sources/Models/DTCDictionary+PyREN.swift)",
    )
    args = parser.parse_args()

    pyren_dir = Path(args.pyren_dir)
    if args.out:
        out_path = Path(args.out)
    else:
        script_dir = Path(__file__).resolve().parent
        out_path = script_dir.parent / "Sources" / "Models" / "DTCDictionary+PyREN.swift"

    bqm_path = pyren_dir / "Location" / "DiagOnCan_tuerk.bqm"
    uces_path = pyren_dir / "EcuRenault" / "Uces.xml"
    sessions_dir = pyren_dir / "EcuRenault" / "Sessions"

    for p in (bqm_path, uces_path, sessions_dir):
        if not p.exists():
            print(f"ERROR: Missing PyREN path: {p}", file=sys.stderr)
            return 1

    print(f"Loading Turkish string table: {bqm_path}")
    tr_dict = OptFile(bqm_path).dict
    print(f"  Decoded {len(tr_dict)} Turkish entries.")

    print(f"Parsing ECU index: {uces_path}")
    uces_root = ET.parse(uces_path).getroot()
    uces_map: Dict[str, Tuple[str, str, str]] = {}
    for ecu_el in uces_root.findall("EcuData"):
        eid = ecu_el.attrib.get("name", "")
        doc = ecu_el.attrib.get("doc", "")
        mid = ecu_el.findtext("ModelId", "")
        oid = ecu_el.findtext("OptimizerId", "")
        if eid and mid and oid:
            uces_map[eid] = (doc, mid, oid)

    ecu_data: Dict[str, ExtractedECUData] = {}
    global_ftb_votes: Dict[int, Counter] = defaultdict(Counter)

    total_codes = 0
    total_subtypes = 0
    for ecu_key, ecu_ids in CLIO4_ECU_MAP.items():
        data = extract_for_ecu(ecu_key, ecu_ids, uces_map, sessions_dir, tr_dict, global_ftb_votes)
        ecu_data[ecu_key] = data
        total_codes += len(data.codes)
        total_subtypes += len(data.subtypes)
        print(
            f"  {ecu_key:10s}: {len(data.codes):3d} DTCs, {len(data.subtypes):4d} subtypes "
            f"(sources: {', '.join(data.source_ecus)})"
        )

    # Build FTB fallback table: start with ISO 14229-1 Turkish baseline, enrich with PyREN consensus
    # Exclude manufacturer-specific 0xF0..0xFF from global fallback (those stay DTC-specific).
    ftb_fallback: Dict[int, str] = dict(ISO_14229_FTB_TR)
    for ftb, counter in global_ftb_votes.items():
        if ftb < 0xF0 and ftb not in ftb_fallback and counter:
            ftb_fallback[ftb] = counter.most_common(1)[0][0]

    swift_text = generate_swift(ecu_data, ftb_fallback)
    errors = validate_generated_swift(swift_text)
    if errors:
        for err in errors:
            print(f"VALIDATION ERROR: {err}", file=sys.stderr)
        return 1

    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(swift_text, encoding="utf-8", newline="\n")
    print(f"\nGenerated: {out_path}")
    print(
        f"Totals: {total_codes} ECU-DTC entries, {total_subtypes} ECU-subtype entries, "
        f"{len(ftb_fallback)} FTB fallbacks, {len(swift_text.splitlines())} lines, "
        f"{out_path.stat().st_size:,} bytes."
    )
    print("Validation: PASSED (UTF-8 clean, balanced syntax, 0 duplicate keys).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
