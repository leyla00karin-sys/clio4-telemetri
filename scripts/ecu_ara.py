#!/usr/bin/env python3
"""
2018 Renault Clio IV Phase 2 (x98Ph2) 1.5 dCi (K9K 628) Touch Plus
ddt4all ECU JSON Arama ve Car Scanner Pro Formul Uretici
"""
import argparse
import json
import os
import sys


def resolve_ecu_dir() -> str:
    env_dir = os.environ.get("CLIO4_ECU_DIR")
    if env_dir and os.path.isdir(env_dir):
        return env_dir

    script_dir = os.path.dirname(os.path.abspath(__file__))
    repo_root = os.path.dirname(script_dir)
    candidates = [
        os.path.join(repo_root, "_aktarim", "ECU Projesi", "ecu"),
        os.path.join(repo_root, "ecu"),
        os.path.join(os.path.dirname(repo_root), "ecu"),
        os.path.join(script_dir, "ecu"),
    ]
    for path in candidates:
        if os.path.isdir(path):
            return path
    return candidates[0]


ECU_DIR = resolve_ecu_dir()

CLIO4_MODULES = {
    "ecm": "EDC17C84_170C_240_620_G10_V01_20171108T162843.json",
    "cluster": "Cluster_X98_X87_X82_xHA_X98ph2_X87ph2_xHAph2_v7.8_20180403T170305.json",
    "bcm": "T4_VS_BCM_BIS_DDT2000_SW14_0_V2_20180705T144314.json",
    "emm": "EMM_EDISON_DDT2000_SW15_V1_1_20151020T111203.json",
    "abs": "ABSESC___X10527998_Version_3.8_20180910T160300.json",
    "eps": "X98_87Ph2_EPS_HFP_v3_20171127T154713.json",
    "caman": "X98_X87_CAMAN_V4_2_20161025T110618.json",
    "park": "USA_Bosch_Gen5_V7.7_20180330T165057.json",
    "airbag": "RSAT4FL_T4FL_eng_ACU_v2.6_20180619T145119.json",
    "medianav": "ULC_gen3_v4.0_20170912T094509.json",
}


def byte_letter(idx: int) -> str:
    """0-indexed payload byte -> Car Scanner variable name (A..Z, AA..)."""
    if idx < 26:
        return chr(ord("A") + idx)
    return f"BYTE_{idx}"


def build_formula(cmd: str, firstbyte: int, bitscount: int, signed: bool, step: float, div: float, offset: float) -> str:
    header_len = 3 if cmd.upper().startswith("22") else 2
    p0 = firstbyte - 1 - header_len
    if p0 < 0:
        return "(raw)"

    if bitscount <= 8:
        a = byte_letter(p0)
        raw = f"SIGNED({a})" if signed else a
    elif bitscount <= 16:
        a, b = byte_letter(p0), byte_letter(p0 + 1)
        raw = f"(SIGNED({a})*256+{b})" if signed else f"(({a}*256)+{b})"
    elif bitscount <= 24:
        a, b, c = byte_letter(p0), byte_letter(p0 + 1), byte_letter(p0 + 2)
        raw = f"({a}*65536+{b}*256+{c})"
    else:
        return f"(raw {bitscount}bit @{byte_letter(p0)})"

    expr = raw
    if step != 1:
        expr = f"({expr}*{step:g})"
    if offset != 0:
        sign = "+" if offset > 0 else ""
        expr = f"({expr}{sign}{offset:g})"
    if div != 1:
        expr = f"({expr}/{div:g})"
    return expr


def search_modules(query: str, mod_filter: str | None, limit: int, ecu_dir: str) -> None:
    if not os.path.isdir(ecu_dir):
        print(f"ECU veritabani klasoru bulunamadi: {ecu_dir}", file=sys.stderr)
        print("Ipuclari: --ecu-dir parametresi veya CLIO4_ECU_DIR ortam degiskeni ile belirtin.", file=sys.stderr)
        sys.exit(1)

    terms = [t.lower() for t in query.split()]
    targets = {mod_filter: CLIO4_MODULES[mod_filter]} if mod_filter else CLIO4_MODULES
    total = 0

    for key, fname in targets.items():
        path = os.path.join(ecu_dir, fname)
        if not os.path.exists(path):
            continue
        with open(path, "r", encoding="utf-8", errors="ignore") as f:
            ecu = json.load(f)
        obd = ecu.get("obd", {})
        tx, rx = obd.get("send_id", "?"), obd.get("recv_id", "?")
        data_defs = ecu.get("data", {})

        hits = []
        for req in ecu.get("requests", []):
            cmd = req.get("sentbytes", "")
            if not cmd.upper().startswith(("21", "22")):
                continue
            rname = req.get("name", "")
            minbytes = req.get("minbytes", 0)
            for iname, pos in req.get("receivebyte_dataitems", {}).items():
                hay = f"{rname} {iname}".lower()
                if all(t in hay for t in terms):
                    d = data_defs.get(iname, {})
                    fb = pos.get("firstbyte", 1)
                    bc = d.get("bitscount", 8)
                    sgn = d.get("signed", False)
                    stp = float(d.get("step", 1))
                    div = float(d.get("divideby", 1))
                    off = float(d.get("offset", 0))
                    unit = d.get("unit", "")
                    formula = build_formula(cmd, fb, bc, sgn, stp, div, off)
                    hits.append((cmd, iname, formula, unit, minbytes))

        if hits:
            print(f"\n=== [{key.upper()}] TX={tx} RX={rx} ({fname}) — {len(hits)} eslesme ===")
            for cmd, iname, formula, unit, mb in hits[:limit]:
                mf = " [multi-frame]" if mb > 7 else ""
                print(f"  PID={cmd:<8} | {iname}")
                print(f"               Formul: {formula}  Birim: '{unit}'  (minbytes={mb}{mf})")
                total += 1
            if len(hits) > limit:
                print(f"  ... (+{len(hits) - limit} sonuc daha; --limit ile artirabilirsiniz)")

    if total == 0:
        print("Eslesen okuma parametresi bulunamadi.")


def main() -> None:
    parser = argparse.ArgumentParser(description="Clio IV Ph2 ddt4all ECU Parametre Arama Araci")
    parser.add_argument("query", nargs="+", help="Aranacak kelimeler (ornek: soot, fuel, wheel, evap, battery)")
    parser.add_argument("-m", "--module", choices=sorted(CLIO4_MODULES.keys()), help="Sadece belirli bir modulde ara")
    parser.add_argument("-l", "--limit", type=int, default=15, help="Modul basina max sonuc (varsayilan: 15)")
    parser.add_argument("--ecu-dir", default=ECU_DIR, help="ddt4all ECU JSON klasor yolu")
    args = parser.parse_args()
    search_modules(" ".join(args.query), args.module, args.limit, args.ecu_dir)


if __name__ == "__main__":
    main()
