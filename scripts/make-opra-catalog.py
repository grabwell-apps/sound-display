#!/usr/bin/env python3
"""Builds the app's headphone correction catalogue from OPRA (https://github.com/opra-project/OPRA).

OPRA's data is CC BY-SA 4.0, so the catalogue this writes (an adaptation: parametric presets kept, logos, artwork and
blurbs left out, fields renamed and made compact) is CC BY-SA 4.0 too. Resources/OPRA/NOTICE.txt says so and credits
OPRA, the preset creators and AutoEQ.

Usage: python3 -I scripts/make-opra-catalog.py <OPRA commit sha> [database_v1.jsonl]
Without a local file it downloads dist/database_v1.jsonl at that commit. Writes Resources/OPRA/catalog.json,
Resources/OPRA/NOTICE.txt and Resources/OPRA/opra-logo.png.

catalog.json: {"source": {...}, "vendors": {id: name}, "products": [[id, name, vendor_id, subtype]],
"presets": [[product index, author, details, link, preamp dB, [[type, Hz, dB, Q], ...]]]}
Filter types: p = peak, ls = low shelf, hs = high shelf, lp = low pass.
"""
import json, os, sys, urllib.request

REPO = "https://raw.githubusercontent.com/opra-project/OPRA"
TYPES = {"peak_dip": "p", "low_shelf": "ls", "high_shelf": "hs", "low_pass": "lp"}

def fetch(url):
    with urllib.request.urlopen(url, timeout=120) as r:
        return r.read()

def main():
    sha = sys.argv[1]
    lines = (open(sys.argv[2], "rb").read() if len(sys.argv) > 2 else fetch(f"{REPO}/{sha}/dist/database_v1.jsonl")).decode()
    vendors, products, eqs = {}, {}, []
    for line in lines.splitlines():
        if not line.strip():
            continue
        o = json.loads(line)
        if o["type"] == "vendor":
            vendors[o["id"]] = o["data"]["name"]
        elif o["type"] == "product":
            d = o["data"]
            products[o["id"]] = (d["name"], d.get("vendor_id", ""), d.get("subtype") or d.get("type") or "")
        elif o["type"] == "eq":
            eqs.append(o)
    pindex, plist, presets, skipped = {}, [], [], 0
    for o in eqs:
        d = o["data"]
        p = d.get("parameters") or {}
        if d.get("type") != "parametric_eq" or not isinstance(p, dict) or o["data"]["product_id"] not in products:
            skipped += 1
            continue
        bands = []
        for b in p.get("bands", []):
            t = TYPES.get(b.get("type"))
            if t is None:
                bands = None
                break
            bands.append([t, round(b["frequency"], 1), round(b.get("gain_db", 0), 2), round(b.get("q", 0.707), 3)])
        if not bands:
            skipped += 1
            continue
        pid = d["product_id"]
        if pid not in pindex:
            name, vendor, sub = products[pid]
            pindex[pid] = len(plist)
            plist.append([pid, name, vendor, sub])
        presets.append([pindex[pid], d.get("author", ""), d.get("details", ""), d.get("link", ""),
                        round(p.get("gain_db", 0), 2), bands])
    used = {p[2] for p in plist}
    out = {"source": {"name": "OPRA", "url": "https://github.com/opra-project/OPRA", "commit": sha,
                      "license": "CC BY-SA 4.0", "presets": len(presets), "products": len(plist),
                      "vendors": len(used)},
           "vendors": {k: v for k, v in sorted(vendors.items()) if k in used},
           "products": plist, "presets": presets}
    os.makedirs("Resources/OPRA", exist_ok=True)
    with open("Resources/OPRA/catalog.json", "w") as f:
        json.dump(out, f, ensure_ascii=False, separators=(",", ":"))
    with open("Resources/OPRA/opra-logo.png", "wb") as f:
        f.write(fetch(f"{REPO}/{sha}/images/opra_logo.png"))
    with open("Resources/OPRA/NOTICE.txt", "w") as f:
        f.write(f"""Headphone correction presets: OPRA
https://github.com/opra-project/OPRA (commit {sha})

OPRA is an open, community-maintained directory of headphone product information and EQ correction curves, started
at Roon Labs. Each preset is credited to its creator in the app (for example oratory1990, AutoEQ, Rtings/AutoEQ).

OPRA's manufacturer, product and EQ data is licensed under Creative Commons Attribution-ShareAlike 4.0 International
(CC BY-SA 4.0): https://creativecommons.org/licenses/by-sa/4.0/

Changes made for this app: only parametric presets are kept ({len(presets)} presets for {len(plist)} products from
{len(used)} brands; {skipped} entries left out); vendor logos, product artwork and descriptions are left out; fields
are renamed and stored in a compact form (catalog.json). This adapted catalogue is licensed under CC BY-SA 4.0 as
well. You may copy, adapt and share it under those terms, independently of the app's own MIT licence.

OPRA includes data from the AutoEQ project (https://github.com/jaakkopasanen/AutoEq), MIT License,
Copyright (c) 2018-2022 Jaakko Pasanen.

The OPRA logo (opra-logo.png) is shown as OPRA asks, to attribute the catalogue.
""")
    print(f"{len(presets)} presets, {len(plist)} products, {len(used)} vendors, {skipped} skipped; "
          f"catalog.json {os.path.getsize('Resources/OPRA/catalog.json')} bytes")

if __name__ == "__main__":
    main()
