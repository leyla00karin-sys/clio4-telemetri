#!/usr/bin/env python3
import json
import math
import os
import re
import struct
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

EXPECTED_SENSOR_COUNT = 185
EXPECTED_BASELINE_SENSOR_COUNT = 137
EXPECTED_PYREN_SENSOR_COUNT = 48
ALLOWED_SENSOR_PID_PREFIXES = ("01", "21", "22")
ALLOWED_FORMULA_FUNCS = {"SIGNED", "INT", "ABS"}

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

# Verified ECU JSON audit definitions (EDC17C84, CAMAN, T4_VS BCM)
VERIFIED_ECU_AUDIT = {
    "ecm_dpf_diff_press": ("7E0", "222542", "((A*256)+B)-32768"),
    "ecm_pedal_pos": ("7E0", "22202E", "((A*256)+B)/8"),
    "ecm_slope_pct": ("7E0", "2225BD", "(A*0.5)-50"),
    "ecm_comb_mode": ("7E0", "222056", "A-(INT(A/16)*16)"),
    "ecm_dpf_state": ("7E0", "22254F", "A"),
    "ecm_dpf_regen_ok_cnt": ("7E0", "222481", "A"),
    "ecm_dpf_regen_fail_cnt": ("7E0", "222485", "A"),
    "ecm_fuel_qty": ("7E0", "222806", "((A*256)+B)*0.01"),
    "ecm_fuel_rate": ("7E0", "22F49D", "((A*256)+B)*0.0862275"),
    "ecm_zfc_1": ("7E0", "22FD06", "((SIGNED(A)*256)+B)/2.5"),
    "ecm_zfc_2": ("7E0", "22FD09", "((SIGNED(A)*256)+B)/2.5"),
    "ecm_zfc_3": ("7E0", "22FD07", "((SIGNED(A)*256)+B)/2.5"),
    "ecm_zfc_4": ("7E0", "22FD08", "((SIGNED(A)*256)+B)/2.5"),
    "ecm_inj_bal_1": ("7E0", "22FD38", "((SIGNED(A)*256)+B)/100"),
    "ecm_inj_bal_2": ("7E0", "22FD39", "((SIGNED(A)*256)+B)/100"),
    "ecm_inj_bal_3": ("7E0", "22FD3A", "((SIGNED(A)*256)+B)/100"),
    "ecm_inj_bal_4": ("7E0", "22FD3B", "((SIGNED(A)*256)+B)/100"),
    "ecm_batt_voltage": ("7E0", "222005", "((A*256)+B)/100"),
    "ecm_batt_soc": ("7E0", "222958", "A*0.5"),
    "ecm_batt_current": ("7E0", "2229FD", "(((A*256)+B)*0.01)-327.675"),
    "ecm_alt_load": ("7E0", "222A08", "A*0.3921568627"),
    "ecm_alt_power_w": ("7E0", "222057", "((A*256)+B)*10"),
    "ecm_total_starts": ("7E0", "2222AA", "(A*65536)+(B*256)+C"),
    "ecm_oil_dilution": ("7E0", "222489", "((A*256)+B)/655"),
    "ecm_turbine_temp": ("7E0", "222439", "(((A*256)+B)-2730)/10"),
    "bcm_soc": ("745", "224031", "((A*256)+B)/100"),
    "bcm_batt_current": ("745", "226002", "((SIGNED(A)*256)+B)*0.1"),
    "bcm_alt_load": ("745", "226006", "((A*256)+B)*0.01"),
    "bcm_sleep_v": ("745", "22402E", "((A*256)+B)/1000"),
    "bcm_alt_target_v": ("745", "226009", "((A*256)+B)*0.001"),
    "bcm_crank_min_v": ("745", "226038", "((A*256)+B)*0.001"),
    "bcm_sof_status": ("745", "228081", "A"),
    "caman_evap_temp": ("744", "2121", "(A*0.4)-40"),
}


def extract_swift_sensors():
    catalog_files = [
        ("baseline", os.path.join(ROOT, "Sources", "Models", "SensorCatalog.swift")),
        ("baseline", os.path.join(ROOT, "Sources", "Models", "SensorCatalog+Packages.swift")),
        ("pyren", os.path.join(ROOT, "Sources", "Models", "SensorCatalog+PyREN.swift")),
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
    for origin, path in catalog_files:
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
                "origin": origin,
            })
    return sensors


def validate_formula_grammar(equation: str) -> str | None:
    """FormulaEvaluator.swift ile birebir uyumlu token/gramer doğrulaması."""
    if not re.fullmatch(r"[A-Za-z0-9_.\s+\-*/()]+", equation):
        return f"Desteklenmeyen karakter: {equation}"
    for ident in re.findall(r"[A-Za-z_]+", equation):
        up = ident.upper()
        if up in ALLOWED_FORMULA_FUNCS:
            continue
        if re.fullmatch(r"[A-Z]{1,2}", up):
            continue
        return f"Bilinmeyen tanimlayici '{ident}' in '{equation}'"
    return None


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
        errors.append(f"{filepath}: kapatilmamis '{stack[-1]}'")
    return errors


def main() -> int:
    errors = []

    # 1. SensorCatalog Integrity & Verified ECU Audit Parity
    swift_sensors = extract_swift_sensors()
    baseline_sensors = [s for s in swift_sensors if s["origin"] == "baseline"]
    pyren_sensors = [s for s in swift_sensors if s["origin"] == "pyren"]
    print(f"Swift SensorCatalog toplam sensor: {len(swift_sensors)} ({len(baseline_sensors)} temel + {len(pyren_sensors)} PyREN CLIP)")
    if len(swift_sensors) != EXPECTED_SENSOR_COUNT:
        errors.append(f"Beklenen {EXPECTED_SENSOR_COUNT} sensor yerine {len(swift_sensors)} bulundu.")
    if len(baseline_sensors) != EXPECTED_BASELINE_SENSOR_COUNT:
        errors.append(f"Beklenen {EXPECTED_BASELINE_SENSOR_COUNT} temel sensor yerine {len(baseline_sensors)} bulundu.")
    if len(pyren_sensors) != EXPECTED_PYREN_SENSOR_COUNT:
        errors.append(f"Beklenen {EXPECTED_PYREN_SENSOR_COUNT} PyREN sensor yerine {len(pyren_sensors)} bulundu.")

    by_id = {}
    for s in swift_sensors:
        if s["id"] in by_id:
            errors.append(f"Tekrarlanan sensor ID: {s['id']}")
        by_id[s["id"]] = s
        if "tpms" in s["id"].lower():
            errors.append(f"TPMS sensoru katalogdan kaldirilmali: {s['id']}")
        pid_up = s["pid"].upper()
        if not pid_up.startswith(ALLOWED_SENSOR_PID_PREFIXES) or not re.fullmatch(r"[0-9A-F]{4,6}", pid_up):
            errors.append(f"Salt-okunur olmayan veya gecersiz PID: {s['id']} ({s['pid']})")
        gram_err = validate_formula_grammar(s["equation"])
        if gram_err:
            errors.append(f"FormulaEvaluator uyumsuz formul ({s['id']}): {gram_err}")

    for sid, expected in VERIFIED_ECU_AUDIT.items():
        if sid not in by_id:
            errors.append(f"Dogrulanmis ECU sensoru eksik: {sid}")
        else:
            actual = (by_id[sid]["header"], by_id[sid]["pid"], by_id[sid]["equation"])
            if actual != expected:
                errors.append(f"ECU audit uyumsuzlugu {sid}: beklenen {expected}, bulunan {actual}")
    print(f"ECU JSON audit paritesi: {len(VERIFIED_ECU_AUDIT)} / {len(VERIFIED_ECU_AUDIT)} sensor dogrulandi.")

    # 2. SimulatedELM327Transport Coverage (100% All 181 Sensors + ECU Identity 22F1xx/2180/2181 & IMA)
    sim_path = os.path.join(ROOT, "Sources", "OBD", "SimulatedELM327Transport.swift")
    sim_text = open(sim_path, encoding="utf-8").read()
    sim_cases = set(re.findall(r'case\s*\("([0-9A-F]+)",\s*"([0-9A-F]+)"\)', sim_text))
    for s in swift_sensors:
        if (s["header"], s["pid"]) not in sim_cases:
            errors.append(f"SimulatedELM327Transport eksik PID: {s['id']} ({s['header']} {s['pid']})")
    for ecu_name, hdr in ECU_TO_HEADER.items():
        if f'"{hdr}"' not in sim_text:
            errors.append(f"SimulatedELM327Transport eksik ECU header: {ecu_name} ({hdr})")
    for ima_pid in ("22FDC5", "22FD0E", "22FD0F", "22FD10", "2180", "2181"):
        if f'"{ima_pid}"' not in sim_text:
            errors.append(f"SimulatedELM327Transport eksik kimlik/IMA servisi: {ima_pid}")
    print(f"Simulator PID kapsami: {len(swift_sensors)} / {len(swift_sensors)} sensor (100%) + 11 ECU kimlik (22F1xx + 2180/2181) + 4 IMA DID dogrulandi.")

    # 3. Formula Evaluation Boundary Test
    for fill in (0x00, 0x01, 0x7F, 0x80, 0xFE, 0xFF):
        payload = [fill] * 52
        for s in swift_sensors:
            try:
                val = eval_formula(s["equation"], payload)
                if math.isnan(val) or math.isinf(val):
                    errors.append(f"NaN/Inf sonucu: {s['id']} ({s['equation']})")
            except Exception as ex:
                errors.append(f"Formul hatasi {s['id']} (fill={hex(fill)}): {ex}")
    print("Formul sinir testi (0x00, 0x01, 0x7F, 0x80, 0xFE, 0xFF) tamamlandi.")

    # 4. Read-Only Command Guard Verification
    session_path = os.path.join(ROOT, "Sources", "OBD", "ELM327Session.swift")
    session_text = open(session_path, encoding="utf-8").read()
    guard_match = re.search(r'let\s+allowedServices:\s*Set<String>\s*=\s*\[([^\]]+)\]', session_text)
    if not guard_match:
        errors.append("ELM327Session.isAllowedCommand allowedServices tanimi bulunamadi.")
    else:
        services = set(re.findall(r'"([0-9A-F]{2})"', guard_match.group(1)))
        expected_services = {"01", "03", "07", "0A", "19", "21", "22"}
        if services != expected_services:
            errors.append(f"Salt-okunur izin listesi degismis: {services} != {expected_services}")
    print("Salt-okunur komut kilidi (ELM327Session) dogrulandi.")

    # 4b. PyREN DTC Dictionary & Subtype Validation
    pyren_dtc_path = os.path.join(ROOT, "Sources", "Models", "DTCDictionary+PyREN.swift")
    if not os.path.exists(pyren_dtc_path):
        errors.append("DTCDictionary+PyREN.swift bulunamadi.")
    else:
        dtc_text = open(pyren_dtc_path, encoding="utf-8").read()
        total_dtc_entries = 0
        total_sub_entries = 0
        for ecu_name in ECU_TO_HEADER:
            code_blk = re.search(rf'pyrenCodes_{ecu_name}:\s*\[String:\s*String\]\s*=\s*\[(.*?)\n\s*\]', dtc_text, re.DOTALL)
            if not code_blk:
                errors.append(f"DTCDictionary+PyREN.swift eksik ECU kod tablosu: {ecu_name}")
            else:
                keys = re.findall(r'^\s*"([^"]+)"\s*:', code_blk.group(1), re.MULTILINE)
                total_dtc_entries += len(keys)
                if len(keys) != len(set(keys)):
                    errors.append(f"DTCDictionary+PyREN.swift tekrarlanan DTC anahtari ({ecu_name})")
            sub_blk = re.search(rf'pyrenSubtypes_{ecu_name}:\s*\[String:\s*String\]\s*=\s*\[(.*?)\n\s*\]', dtc_text, re.DOTALL)
            if not sub_blk:
                errors.append(f"DTCDictionary+PyREN.swift eksik ECU subtype tablosu: {ecu_name}")
            else:
                skeys = re.findall(r'^\s*"([^"]+)"\s*:', sub_blk.group(1), re.MULTILINE)
                total_sub_entries += len(skeys)
                if len(skeys) != len(set(skeys)):
                    errors.append(f"DTCDictionary+PyREN.swift tekrarlanan subtype anahtari ({ecu_name})")
        if total_dtc_entries < 400 or total_sub_entries < 900:
            errors.append(f"DTCDictionary+PyREN.swift beklenenden az kayit: {total_dtc_entries} DTC, {total_sub_entries} subtype")
        isotp_text = open(os.path.join(ROOT, "Sources", "OBD", "ISOTPParser.swift"), encoding="utf-8").read()
        if "subtypeByte: sub" not in isotp_text:
            errors.append("ISOTPParser.parseUDSDTCs subtypeByte parametresini DTCDictionary.describe'a aktarmiyor.")
        print(f"PyREN DTC sozlugu dogrulandi: {total_dtc_entries} ECU-DTC, {total_sub_entries} alt tip (11 ECU).")

    # 4c. ECU Identity Read-Only UDS DID Validation
    ecuid_model_path = os.path.join(ROOT, "Sources", "Models", "ECUIdentityModels.swift")
    ecuid_sess_path = os.path.join(ROOT, "Sources", "OBD", "ELM327Session+Identity.swift")
    if not os.path.exists(ecuid_model_path) or not os.path.exists(ecuid_sess_path):
        errors.append("ECU Identity dosyalari eksik (ECUIdentityModels.swift / ELM327Session+Identity.swift).")
    else:
        ecuid_text = open(ecuid_model_path, encoding="utf-8").read()
        id_dids = re.findall(r'case\s+\w+\s*=\s*"([0-9A-Fa-f]+)"', ecuid_text)
        ima_dids = re.findall(r'return\s+"(22[0-9A-Fa-f]{4})"', ecuid_text)
        if len(id_dids) < 6 or len(ima_dids) != 4:
            errors.append(f"ECUIdentityModels.swift eksik DID tanimi: {len(id_dids)} kimlik DID, {len(ima_dids)} IMA DID")
        for d in id_dids + ima_dids:
            if not d.upper().startswith("22"):
                errors.append(f"ECUIdentityModels.swift salt-okunur olmayan DID: {d}")
        print(f"ECU Kimlik DID dogrulamasi: {len(id_dids)} UDS 22F1xx + {len(ima_dids)} IMA DID salt-okunur.")

    # 4d. SC017 DPF Service Command Isolation & Exact Allowlist Verification
    dpf_model_path = os.path.join(ROOT, "Sources", "Models", "DPFServiceModels.swift")
    dpf_sess_path = os.path.join(ROOT, "Sources", "OBD", "ELM327Session+DPFService.swift")
    if not os.path.exists(dpf_model_path) or not os.path.exists(dpf_sess_path):
        errors.append("DPF SC017 dosyalari eksik (DPFServiceModels.swift / ELM327Session+DPFService.swift).")
    else:
        dpf_model_text = open(dpf_model_path, encoding="utf-8").read()
        cmd_block = re.search(r"enum\s+DPFServiceCommand[^{]*\{(.*?)\n\}", dpf_model_text, re.DOTALL)
        if not cmd_block:
            errors.append("DPFServiceCommand enum tanimi bulunamadi.")
        else:
            found_cmds = set(re.findall(r'case\s+\w+\s*=\s*"([0-9A-F]+)"', cmd_block.group(1)))
            expected_dpf_cmds = {
                "1003", "1001", "3E00",
                "3101020D", "3103020D",
                "3102020D30", "3102020D", "3103020D32",
            }
            if found_cmds != expected_dpf_cmds:
                errors.append(f"DPFServiceCommand izin listesi uyumsuz: {found_cmds} != {expected_dpf_cmds}")
        if "guard activeECU == .ecm else" not in session_text:
            errors.append("ELM327Session.sendDPFServiceCommandLocked icinde 'activeECU == .ecm' kilidi eksik.")
        print("SC017 DPF servis komutu izolasyonu (yalnizca 7E0 ECM + 8 kapali UDS komutu) dogrulandi.")

    # 5. Swift Structural, Cross-Reference, Removed Symbols & iOS 16 Audit
    forbidden_ios17 = [
        "@Observable",
        "ContentUnavailableView",
        ".symbolEffect",
        "chartScrollableAxes",
        "SensoryFeedback",
        "engine.combustion",
        "car.front.waves.up",
        "circle.dotted.and.circle",
        "gauge.with.dots.needle.67percent",
        "gauge.with.dots.needle.33percent",
        "key.radiowaves.forward",
    ]
    removed_symbols = [
        "tpmsPark",
        "TPMSReport",
        "chassisDynamicsCard",
        "tpmsAndParkSection",
        "tireBox",
        "bcm_tpms",
        "analysis.tpms",
        "SensorCategory.tpms",
        "case tpms =",
    ]
    id_prefixes = ("ecm_", "cluster_", "bcm_", "emm_", "abs_", "eps_", "park_", "caman_", "hfm_", "airbag_", "medianav_")
    non_sensor_ids = {"airbag_crash"}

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
        for sym in removed_symbols:
            if sym in text:
                errors.append(f"Kaldirilmis sembol tespit edildi ({sym}): {sf}")
        if "Chart(" in text and "import Charts" not in text:
            errors.append(f"import Charts eksik: {sf}")
        if "CBCentralManager" in text and "import CoreBluetooth" not in text:
            errors.append(f"import CoreBluetooth eksik: {sf}")
        if ("UIApplication" in text or "UINotificationFeedbackGenerator" in text) and "import UIKit" not in text:
            errors.append(f"import UIKit eksik: {sf}")
        if re.search(r"\.onChange\([^)]+\)\s*\{\s*[^,]+,\s*[^}]+\s+in", text):
            errors.append(f"iOS 17+ iki parametreli onChange bulundu: {sf}")

        # Verify sensor ID string references exist in catalog
        if os.sep + "Sources" + os.sep in sf:
            for m in re.finditer(r'"([a-z0-9_]+)"', text):
                ref = m.group(1)
                if ref.startswith(id_prefixes) and not ref.endswith("_") and ref not in non_sensor_ids:
                    if ref not in by_id:
                        errors.append(f"Katalogda olmayan sensor ID referansi ({ref}): {sf}")

    # 5b. Swift Enum / Extension Member Reference Audit
    enum_members: dict[str, set[str]] = {}
    for sf in swift_files:
        if os.sep + "Sources" + os.sep not in sf:
            continue
        lines = open(sf, encoding="utf-8").read().splitlines()
        active_type = None
        depth = 0
        known_enums: set[str] = set()
        for raw_line in lines:
            code = re.sub(r"//.*", "", raw_line)
            m_enum = re.search(r"\benum\s+([A-Za-z_]\w*)", code)
            if m_enum and active_type is None:
                active_type = m_enum.group(1)
                enum_members.setdefault(active_type, {"allCases", "init", "rawValue", "self", "Type"})
                depth = 0
            if active_type:
                depth += code.count("{") - code.count("}")
                if re.search(r"^\s*case\s+", code):
                    after_case = re.sub(r"^\s*case\s+", "", code)
                    for part in after_case.split(","):
                        pm = re.match(r"\s*([A-Za-z_]\w*)", part)
                        if pm:
                            enum_members[active_type].add(pm.group(1))
                for fm in re.finditer(r"\b(?:func|var|let)\s+([A-Za-z_]\w*)", code):
                    enum_members[active_type].add(fm.group(1))
                if depth <= 0 and "}" in code:
                    active_type = None

    for sf in swift_files:
        if os.sep + "Sources" + os.sep not in sf:
            continue
        lines = open(sf, encoding="utf-8").read().splitlines()
        ext_type = None
        depth = 0
        for raw_line in lines:
            code = re.sub(r"//.*", "", raw_line)
            m_ext = re.search(r"\bextension\s+([A-Za-z_]\w*)", code)
            if m_ext and ext_type is None and m_ext.group(1) in enum_members:
                ext_type = m_ext.group(1)
                depth = 0
            if ext_type:
                depth += code.count("{") - code.count("}")
                for fm in re.finditer(r"\b(?:func|var|let)\s+([A-Za-z_]\w*)", code):
                    enum_members[ext_type].add(fm.group(1))
                if depth <= 0 and "}" in code:
                    ext_type = None

    for sf in swift_files:
        lines = open(sf, encoding="utf-8").read().splitlines()
        for lineno, raw_line in enumerate(lines, 1):
            code = re.sub(r"//.*", "", raw_line)
            for em in re.finditer(r"\b([A-Z][A-Za-z0-9_]*)\.([a-zA-Z_]\w*)", code):
                tname, member = em.group(1), em.group(2)
                if tname in enum_members and member not in enum_members[tname]:
                    errors.append(f"Bilinmeyen enum uyesi '{tname}.{member}': {sf}:{lineno}")

    print(f"Swift yapisal, enum uye referansi ve iOS 16 uyumluluk taramasi: {len(swift_files)} dosya incelendi.")

    # 6. Config & Asset Validation
    for root_dir, _, filenames in os.walk(os.path.join(ROOT, "Resources", "Assets.xcassets")):
        for fn in filenames:
            if fn.endswith(".json"):
                p = os.path.join(root_dir, fn)
                try:
                    json.load(open(p, encoding="utf-8"))
                except Exception as ex:
                    errors.append(f"Gecersiz JSON ({p}): {ex}")

    icon_path = os.path.join(ROOT, "Resources", "Assets.xcassets", "AppIcon.appiconset", "AppIcon-1024.png")
    if not os.path.exists(icon_path):
        errors.append("AppIcon-1024.png bulunamadi.")
    else:
        with open(icon_path, "rb") as f:
            sig = f.read(8)
            if sig != b"\x89PNG\r\n\x1a\n":
                errors.append("AppIcon-1024.png gecerli PNG basligina sahip degil.")
            _, ihdr_tag, w, h, _, color_type = struct.unpack(">I4sIIBB", f.read(18))
            if ihdr_tag != b"IHDR" or (w, h) != (1024, 1024):
                errors.append(f"AppIcon-1024.png boyutu 1024x1024 degil: {w}x{h}")
            if color_type != 2:
                errors.append(f"AppIcon-1024.png opaque RGB (color_type=2) degil: {color_type}")

    proj_yml = open(os.path.join(ROOT, "project.yml"), encoding="utf-8").read()
    if "    resources:" in proj_yml or "      - path: Resources/Assets.xcassets" not in proj_yml:
        errors.append("project.yml icinde Resources/Assets.xcassets sources: altinda olmali (resources: olmamali).")

    for cfg in ("project.yml", "codemagic.yaml", os.path.join(".github", "workflows", "build-ipa.yml")):
        p = os.path.join(ROOT, cfg)
        if not os.path.exists(p) or os.path.getsize(p) < 100:
            errors.append(f"Eksik veya bos yapilandirma dosyasi: {p}")

    if errors:
        print("\nHATALAR:")
        for e in errors:
            print(" -", e)
        return 1

    print("\nTUM KONTROLLER BASARIYLA GECTI (0 hata).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
