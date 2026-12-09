#!/usr/bin/env python3
import csv
import json
import math
import os
import re
import struct
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WORKSPACE = os.path.dirname(ROOT)

CSV_FILES = [
    os.path.join(WORKSPACE, "Clio4_Ph2_TouchPlus_CarScanner_Sensors.csv"),
    os.path.join(WORKSPACE, "Clio4_Ph2_Ek_Paket2_Sensors.csv"),
    os.path.join(WORKSPACE, "Clio4_Ph2_Ek_Paket3_Ekspertiz_Konfor.csv"),
]

ECU_TO_HEADER = {
    "ecm": "7E0",
    "cluster": "743",
    "bcm": "745",
    "emm": "74D",
    "abs": "740",
    "eps": "742",
    "park": "74E",
    "caman": "744",
    "hfm": "799",
    "airbag": "752",
    "medianav": "712",
}


def extract_swift_sensors():
    catalog_files = [
        os.path.join(ROOT, "Sources", "Models", "SensorCatalog.swift"),
        os.path.join(ROOT, "Sources", "Models", "SensorCatalog+Packages.swift"),
    ]
    sensors = []
    pattern = re.compile(
        r'SensorDefinition\(\s*'
        r'id:\s*"([^"]+)",\s*'
        r'name:\s*"([^"]+)",\s*'
        r'shortName:\s*"([^"]+)",\s*'
        r'ecu:\s*\.([a-z]+),\s*'
        r'modeAndPID:\s*"([^"]+)",\s*'
        r'equation:\s*"([^"]+)"',
        re.DOTALL,
    )
    for path in catalog_files:
        text = open(path, encoding="utf-8").read()
        for m in pattern.finditer(text):
            sid, name, short_name, ecu, pid, eq = m.groups()
            sensors.append({
                "id": sid,
                "name": name,
                "shortName": short_name,
                "ecu": ecu,
                "header": ECU_TO_HEADER[ecu],
                "pid": pid,
                "equation": eq,
            })
    return sensors


def byte_index(sym: str) -> int:
    sym = sym.upper()
    if len(sym) == 1:
        return ord(sym) - ord("A")
    return (ord(sym[0]) - ord("A") + 1) * 26 + (ord(sym[1]) - ord("A"))


def eval_formula(equation: str, payload: list[int]) -> float:
    def SIGNED(x):
        v = int(x) & 0xFF
        return v - 256 if v >= 128 else v

    def INT(x):
        return math.floor(x)

    env = {"SIGNED": SIGNED, "INT": INT, "ABS": abs, "__builtins__": {}}
    tokens = set(re.findall(r"\b[A-Za-z]{1,2}\b", equation))
    for tok in tokens:
        idx = byte_index(tok)
        env[tok] = payload[idx]
    return float(eval(equation, env))


def check_balanced_delimiters(text: str, filepath: str) -> list[str]:
    errors = []
    stack = []
    pairs = {"(": ")", "{": "}", "[": "]"}
    closing = {v: k for k, v in pairs.items()}
    in_str = False
    in_line_comment = False
    in_block_comment = False
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        if in_line_comment:
            if ch == "\n":
                in_line_comment = False
            i += 1
            continue
        if in_block_comment:
            if ch == "*" and nxt == "/":
                in_block_comment = False
                i += 2
                continue
            i += 1
            continue
        if in_str:
            if ch == "\\":
                i += 2
                continue
            if ch == '"':
                in_str = False
            i += 1
            continue
        if ch == "/" and nxt == "/":
            in_line_comment = True
            i += 2
            continue
        if ch == "/" and nxt == "*":
            in_block_comment = True
            i += 2
            continue
        if ch == '"':
            in_str = True
            i += 1
            continue
        if ch in pairs:
            stack.append(ch)
        elif ch in closing:
            if not stack or stack[-1] != closing[ch]:
                errors.append(f"{filepath}: dengesiz '{ch}'")
                return errors
            stack.pop()
        i += 1
    if stack:
        errors.append(f"{filepath}: kapatılmamış '{stack[-1]}'")
    return errors


def main() -> int:
    errors = []

    # 1. CSV Parity
    swift_sensors = extract_swift_sensors()
    print(f"Swift SensorCatalog toplam sensör: {len(swift_sensors)}")
    if len(swift_sensors) != 122:
        errors.append(f"Beklenen 122 sensör yerine {len(swift_sensors)} bulundu.")

    swift_ids = [s["id"] for s in swift_sensors]
    if len(swift_ids) != len(set(swift_ids)):
        errors.append("SensorCatalog içinde tekrarlanan sensör ID'si var.")

    swift_signatures = {(s["header"], s["pid"], s["equation"]) for s in swift_sensors}
    csv_count = 0
    for path in CSV_FILES:
        with open(path, encoding="utf-8") as f:
            for row in csv.DictReader(f):
                csv_count += 1
                sig = (row["Header"].strip(), row["ModeAndPID"].strip(), row["Equation"].strip())
                if sig not in swift_signatures:
                    errors.append(f"CSV sensörü eksik/uyumsuz: {row['Name']} -> {sig}")
    print(f"CSV parite kontrolü: {csv_count} / {csv_count} sensör doğrulandı.")

    # 2. Formula Evaluation
    for fill in (0x00, 0x7F, 0x80, 0xFF):
        payload = [fill] * 52
        for s in swift_sensors:
            try:
                val = eval_formula(s["equation"], payload)
                if math.isnan(val) or math.isinf(val):
                    errors.append(f"NaN/Inf sonucu: {s['id']} ({s['equation']})")
            except Exception as ex:
                errors.append(f"Formül hatası {s['id']} (fill={hex(fill)}): {ex}")
    print("Formül sınır testi (0x00, 0x7F, 0x80, 0xFF) tamamlandı.")

    # 3. Swift Structural & iOS 16 Audit
    forbidden_ios17 = ["@Observable", "ContentUnavailableView", ".symbolEffect", "chartScrollableAxes", "SensoryFeedback"]
    swift_files = []
    for base_dir in ("Sources", "Tests"):
        for dirpath, _, filenames in os.walk(os.path.join(ROOT, base_dir)):
            for fn in filenames:
                if fn.endswith(".swift"):
                    swift_files.append(os.path.join(dirpath, fn))

    for sf in swift_files:
        text = open(sf, encoding="utf-8").read()
        errors.extend(check_balanced_delimiters(text, sf))
        for tok in forbidden_ios17:
            if tok in text:
                errors.append(f"iOS 17+ API tespit edildi ({tok}): {sf}")
        if "Chart(" in text and "import Charts" not in text:
            errors.append(f"import Charts eksik: {sf}")
        if "CBCentralManager" in text and "import CoreBluetooth" not in text:
            errors.append(f"import CoreBluetooth eksik: {sf}")
        if ("UIApplication" in text or "UINotificationFeedbackGenerator" in text) and "import UIKit" not in text:
            errors.append(f"import UIKit eksik: {sf}")
        # 2-arg onChange kontrolü (iOS 17+)
        if re.search(r"\.onChange\([^)]+\)\s*\{\s*[^,]+,\s*[^}]+\s+in", text):
            errors.append(f"iOS 17+ iki parametreli onChange bulundu: {sf}")

    print(f"Swift yapısal ve iOS 16 uyumluluk taraması: {len(swift_files)} dosya incelendi.")

    # 4. Config & Asset Validation
    for root_dir, _, filenames in os.walk(os.path.join(ROOT, "Resources", "Assets.xcassets")):
        for fn in filenames:
            if fn.endswith(".json"):
                p = os.path.join(root_dir, fn)
                try:
                    json.load(open(p, encoding="utf-8"))
                except Exception as ex:
                    errors.append(f"Geçersiz JSON ({p}): {ex}")

    icon_path = os.path.join(ROOT, "Resources", "Assets.xcassets", "AppIcon.appiconset", "AppIcon-1024.png")
    if not os.path.exists(icon_path):
        errors.append("AppIcon-1024.png bulunamadı.")
    else:
        with open(icon_path, "rb") as f:
            sig = f.read(8)
            if sig != b"\x89PNG\r\n\x1a\n":
                errors.append("AppIcon-1024.png geçerli PNG başlığına sahip değil.")
            ihdr_len, ihdr_tag, w, h, bit_depth, color_type = struct.unpack(">I4sIIBB", f.read(18))
            if ihdr_tag != b"IHDR" or (w, h) != (1024, 1024):
                errors.append(f"AppIcon-1024.png boyutu 1024x1024 değil: {w}x{h}")
            if color_type != 2:
                errors.append(f"AppIcon-1024.png opaque RGB (color_type=2) değil: {color_type}")

    proj_yml = open(os.path.join(ROOT, "project.yml"), encoding="utf-8").read()
    if "    resources:" in proj_yml or "      - path: Resources/Assets.xcassets" not in proj_yml:
        errors.append("project.yml içinde Resources/Assets.xcassets sources: altında olmalı (resources: olmamalı).")

    for cfg in ("project.yml", os.path.join(".github", "workflows", "build-ipa.yml")):
        p = os.path.join(ROOT, cfg)
        if not os.path.exists(p) or os.path.getsize(p) < 100:
            errors.append(f"Eksik veya boş yapılandırma dosyası: {p}")

    if errors:
        print("\nHATALAR:")
        for e in errors:
            print(" -", e)
        return 1

    print("\nTUM KONTROLLER BASARIYLA GECTI (0 hata).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
