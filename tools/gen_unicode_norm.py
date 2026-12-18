#!/usr/bin/env python3
"""Generate compact Unicode 15.1.0 normalization, General_Category, Bidi_Class,
and UTS #46 non-transitional IDNA mapping tables for (npl unicode) & (npl idna).

Usage: python3 tools/gen_unicode_norm.py [--ucd DIR]

Reads UnicodeData.txt, CompositionExclusions.txt, and IdnaMappingTable.txt for
Unicode 15.1.0 (matching runtime/unicode_tables.h) from --ucd DIR, or downloads
them from unicode.org into a temporary directory.
"""
import argparse
import os
import tempfile
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "lib", "npl", "unicode", "native", "unicode_norm_tables.h")
VERSION = "15.1.0"
UA = "Mozilla/5.0 (compatible; Google-Agent; +https://developers.google.com/crawling/docs/crawlers-fetchers/google-agent)"

UCD_URLS = {
    "UnicodeData.txt": f"https://www.unicode.org/Public/{VERSION}/ucd/UnicodeData.txt",
    "CompositionExclusions.txt": f"https://www.unicode.org/Public/{VERSION}/ucd/CompositionExclusions.txt",
    "IdnaMappingTable.txt": f"https://www.unicode.org/Public/idna/{VERSION}/IdnaMappingTable.txt",
    "ArabicShaping.txt": f"https://www.unicode.org/Public/{VERSION}/ucd/ArabicShaping.txt",
    "DerivedBidiClass.txt": f"https://www.unicode.org/Public/{VERSION}/ucd/extracted/DerivedBidiClass.txt",
}

GC_NAMES = [
    "Cn", "Lu", "Ll", "Lt", "Lm", "Lo",
    "Mn", "Mc", "Me",
    "Nd", "Nl", "No",
    "Pc", "Pd", "Ps", "Pe", "Pi", "Pf", "Po",
    "Sm", "Sc", "Sk", "So",
    "Zs", "Zl", "Zp",
    "Cc", "Cf", "Cs", "Co"
]
GC_MAP = {name: idx for idx, name in enumerate(GC_NAMES)}

BIDI_NAMES = [
    "L", "R", "AL", "EN", "ES", "ET", "AN", "CS", "NSM", "BN",
    "B", "S", "WS", "ON", "LRE", "LRO", "RLE", "RLO", "PDF",
    "LRI", "RLI", "FSI", "PDI"
]
BIDI_MAP = {name: idx for idx, name in enumerate(BIDI_NAMES)}

# UTS #46 non-transitional status codes:
# 0 = valid (keep as-is, includes 'valid' and 'deviation')
# 1 = ignored (drop)
# 2 = mapped (replace using NPL_UTS46_MAP_TABLE)
# 3 = disallowed (reject in UseSTD3ASCIIRules=true)
UTS46_VALID = 0
UTS46_IGNORED = 1
UTS46_MAPPED = 2
UTS46_DISALLOWED = 3


def ensure_ucd(ucd_dir):
    os.makedirs(ucd_dir, exist_ok=True)
    for name, url in UCD_URLS.items():
        path = os.path.join(ucd_dir, name)
        if not os.path.exists(path):
            req = urllib.request.Request(url, headers={"User-Agent": UA})
            tmp_path = path + ".tmp"
            try:
                with urllib.request.urlopen(req, timeout=30) as resp:
                    data = resp.read()
                with open(tmp_path, "wb") as out:
                    out.write(data)
                os.replace(tmp_path, path)
            except Exception:
                if os.path.exists(tmp_path):
                    try:
                        os.remove(tmp_path)
                    except OSError:
                        pass
                raise


def compress_ranges(vals):
    """Given list of (cp, val) sorted by cp, return list of (start, end, val)."""
    out = []
    for cp, v in vals:
        if out and out[-1][1] + 1 == cp and out[-1][2] == v:
            out[-1] = (out[-1][0], cp, v)
        else:
            out.append((cp, cp, v))
    return out


def parse_composition_exclusions(path):
    excl = set()
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.split("#")[0].strip()
            if not line:
                continue
            excl.add(int(line.split()[0], 16))
    return excl


def parse_unicode_data(path):
    gc = [0] * 0x110000
    bidi = [BIDI_MAP["L"]] * 0x110000
    ccc = {}
    canon_raw = {}
    compat_raw = {}

    range_start = None
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            fields = line.split(";")
            cp = int(fields[0], 16)
            name = fields[1]
            cat = GC_MAP.get(fields[2], 0)
            comb = int(fields[3])
            bd = BIDI_MAP.get(fields[4], BIDI_MAP["L"])
            dec = fields[5].strip()

            if name.endswith(", First>"):
                range_start = (cp, cat, comb, bd)
                continue
            elif name.endswith(", Last>"):
                s_cp, s_cat, s_comb, s_bd = range_start
                for c in range(s_cp, cp + 1):
                    gc[c] = s_cat
                    bidi[c] = s_bd
                    if s_comb != 0:
                        ccc[c] = s_comb
                range_start = None
                continue

            gc[cp] = cat
            bidi[cp] = bd
            if comb != 0:
                ccc[cp] = comb
            if dec and not (0xAC00 <= cp <= 0xD7A3):
                parts = dec.split()
                if parts[0].startswith("<"):
                    compat_raw[cp] = [int(x, 16) for x in parts[1:]]
                else:
                    canon_raw[cp] = [int(x, 16) for x in parts]

    return gc, bidi, ccc, canon_raw, compat_raw



BIDI_LONG_TO_SHORT = {
    "Left_To_Right": "L",
    "Right_To_Left": "R",
    "Arabic_Letter": "AL",
    "European_Number": "EN",
    "European_Separator": "ES",
    "European_Terminator": "ET",
    "Arabic_Number": "AN",
    "Common_Separator": "CS",
    "Nonspacing_Mark": "NSM",
    "Boundary_Neutral": "BN",
    "Paragraph_Separator": "B",
    "Segment_Separator": "S",
    "White_Space": "WS",
    "Other_Neutral": "ON",
    "Left_To_Right_Embedding": "LRE",
    "Left_To_Right_Override": "LRO",
    "Right_To_Left_Embedding": "RLE",
    "Right_To_Left_Override": "RLO",
    "Pop_Directional_Format": "PDF",
    "Left_To_Right_Isolate": "LRI",
    "Right_To_Left_Isolate": "RLI",
    "First_Strong_Isolate": "FSI",
    "Pop_Directional_Isolate": "PDI",
}


def parse_derived_bidi_class(path):
    """Parse DerivedBidiClass.txt applying @missing defaults first, then explicit ranges."""
    bidi = [BIDI_MAP["L"]] * 0x110000
    missing_entries = []
    explicit_entries = []
    with open(path, encoding="utf-8") as f:
        for raw in f:
            line = raw.strip()
            if line.startswith("# @missing:"):
                rest = line[len("# @missing:"):].strip()
                parts = [p.strip() for p in rest.split(";")]
                if len(parts) >= 2:
                    rng, cls_name = parts[0], parts[1]
                    short = BIDI_LONG_TO_SHORT.get(cls_name, cls_name)
                    if short in BIDI_MAP:
                        if ".." in rng:
                            a, b = (int(x, 16) for x in rng.split(".."))
                        else:
                            a = b = int(rng, 16)
                        missing_entries.append((a, b, BIDI_MAP[short]))
                continue
            code = line.split("#")[0].strip()
            if not code:
                continue
            parts = [p.strip() for p in code.split(";")]
            if len(parts) < 2:
                continue
            rng, cls_name = parts[0], parts[1]
            short = BIDI_LONG_TO_SHORT.get(cls_name, cls_name)
            if short not in BIDI_MAP:
                continue
            if ".." in rng:
                a, b = (int(x, 16) for x in rng.split(".."))
            else:
                a = b = int(rng, 16)
            explicit_entries.append((a, b, BIDI_MAP[short]))
    for a, b, val in missing_entries:
        for cp in range(a, b + 1):
            bidi[cp] = val
    for a, b, val in explicit_entries:
        for cp in range(a, b + 1):
            bidi[cp] = val
    return bidi


JT_MAP = {"U": 0, "C": 1, "L": 2, "R": 3, "D": 4, "T": 5}

def parse_arabic_shaping(path, gc):
    # Per UAX #44 / RFC 5892: Mn, Me, Cf default to Joining_Type=T (Transparent)
    # unless explicitly overridden in ArabicShaping.txt.
    jt = [0] * 0x110000
    t_cats = {GC_MAP["Mn"], GC_MAP["Me"], GC_MAP["Cf"]}
    for cp in range(0x110000):
        if gc[cp] in t_cats:
            jt[cp] = JT_MAP["T"]
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.split("#")[0].strip()
            if not line:
                continue
            fields = [x.strip() for x in line.split(";")]
            cp = int(fields[0], 16)
            jt[cp] = JT_MAP.get(fields[2], 0)
    return jt

def parse_idna_mapping_table(path):
    status = [UTS46_DISALLOWED] * 0x110000
    mappings = []  # (cp, [mapped_cps])
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.split("#")[0].strip()
            if not line:
                continue
            fields = [x.strip() for x in line.split(";")]
            rng = fields[0]
            st = fields[1]
            if ".." in rng:
                lo_s, hi_s = rng.split("..")
                lo, hi = int(lo_s, 16), int(hi_s, 16)
            else:
                lo = hi = int(rng, 16)

            if st in ("valid", "deviation"):
                # UTS #46 non-transitional: deviation characters stay valid as-is
                for cp in range(lo, hi + 1):
                    status[cp] = UTS46_VALID
            elif st == "ignored":
                for cp in range(lo, hi + 1):
                    status[cp] = UTS46_IGNORED
            elif st == "mapped":
                seq = [int(x, 16) for x in fields[2].split()] if len(fields) > 2 and fields[2] else []
                for cp in range(lo, hi + 1):
                    status[cp] = UTS46_MAPPED
                    mappings.append((cp, seq))
            else:
                # disallowed, disallowed_STD3_valid, disallowed_STD3_mapped
                for cp in range(lo, hi + 1):
                    status[cp] = UTS46_DISALLOWED

    mappings.sort(key=lambda x: x[0])
    return status, mappings


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--ucd", help="Directory containing Unicode 15.1.0 UCD files")
    args = parser.parse_args()

    if args.ucd:
        ucd_dir = args.ucd
        ensure_ucd(ucd_dir)
    else:
        ucd_dir = tempfile.mkdtemp(prefix="npl-ucd-15.1-")
        ensure_ucd(ucd_dir)

    excl = parse_composition_exclusions(os.path.join(ucd_dir, "CompositionExclusions.txt"))
    gc, _bidi_ud, ccc, canon_raw, compat_raw = parse_unicode_data(os.path.join(ucd_dir, "UnicodeData.txt"))
    bidi = parse_derived_bidi_class(os.path.join(ucd_dir, "DerivedBidiClass.txt"))
    uts46_status, uts46_mappings = parse_idna_mapping_table(os.path.join(ucd_dir, "IdnaMappingTable.txt"))
    jt = parse_arabic_shaping(os.path.join(ucd_dir, "ArabicShaping.txt"), gc)
    jt_ranges = compress_ranges([(cp, v) for cp, v in enumerate(jt) if v != 0])

    ccc_entries = sorted(ccc.items())

    decomp_pool = []
    canon_decomp = []
    compat_decomp = []
    comp_pairs = []

    for cp in sorted(canon_raw.keys()):
        seq = canon_raw[cp]
        off = len(decomp_pool)
        decomp_pool.extend(seq)
        canon_decomp.append((cp, off, len(seq)))
        # UAX #15 Full Composition Exclusion: exclude singletons (len != 2),
        # non-starter decompositions (ccc(seq[0]) != 0), and CompositionExclusions.txt
        if len(seq) == 2 and cp not in excl and ccc.get(seq[0], 0) == 0:
            comp_pairs.append((seq[0], seq[1], cp))

    for cp in sorted(compat_raw.keys()):
        seq = compat_raw[cp]
        off = len(decomp_pool)
        decomp_pool.extend(seq)
        compat_decomp.append((cp, off, len(seq)))

    comp_pairs.sort(key=lambda x: (x[0], x[1]))
    gc_ranges = compress_ranges([(cp, v) for cp, v in enumerate(gc) if v != 0])
    bidi_ranges = compress_ranges([(cp, v) for cp, v in enumerate(bidi) if v != 0])

    # Compress UTS #46 non-valid status ranges (default status = UTS46_VALID)
    uts46_status_ranges = compress_ranges(
        [(cp, st) for cp, st in enumerate(uts46_status) if st != UTS46_VALID]
    )
    uts46_pool = []
    uts46_map_entries = []
    for cp, seq in uts46_mappings:
        off = len(uts46_pool)
        uts46_pool.extend(seq)
        uts46_map_entries.append((cp, off, len(seq)))

    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w", encoding="utf-8") as f:
        f.write(f"/* Generated by tools/gen_unicode_norm.py from Unicode {VERSION} UCD & UTS #46 */\n")
        f.write("#ifndef NPL_UNICODE_NORM_TABLES_H\n#define NPL_UNICODE_NORM_TABLES_H\n#include <stdint.h>\n\n")
        f.write(f'#define NPL_UNICODE_VERSION "{VERSION}"\n\n')

        f.write("static const char *const NPL_GC_NAMES[] = {\n  ")
        f.write(", ".join(f'"{n}"' for n in GC_NAMES))
        f.write("\n};\n\n")

        f.write("static const char *const NPL_BIDI_NAMES[] = {\n  ")
        f.write(", ".join(f'"{n}"' for n in BIDI_NAMES))
        f.write("\n};\n\n")

        f.write("typedef struct { uint32_t cp; uint8_t ccc; } NplCccEntry;\n")
        f.write(f"static const NplCccEntry NPL_CCC_TABLE[{len(ccc_entries)}] = {{\n")
        for i in range(0, len(ccc_entries), 6):
            chunk = ccc_entries[i:i+6]
            f.write("  " + ", ".join(f"{{0x{c:X},{v}}}" for c, v in chunk) + ",\n")
        f.write("};\n\n")

        f.write(f"static const uint32_t NPL_DECOMP_POOL[{len(decomp_pool)}] = {{\n")
        for i in range(0, len(decomp_pool), 10):
            chunk = decomp_pool[i:i+10]
            f.write("  " + ", ".join(f"0x{c:X}" for c in chunk) + ",\n")
        f.write("};\n\n")

        f.write("typedef struct { uint32_t cp; uint16_t off; uint8_t len; } NplDecompEntry;\n")
        f.write(f"static const NplDecompEntry NPL_CANON_DECOMP[{len(canon_decomp)}] = {{\n")
        for i in range(0, len(canon_decomp), 5):
            chunk = canon_decomp[i:i+5]
            f.write("  " + ", ".join(f"{{0x{c:X},{o},{l}}}" for c, o, l in chunk) + ",\n")
        f.write("};\n\n")

        f.write(f"static const NplDecompEntry NPL_COMPAT_DECOMP[{len(compat_decomp)}] = {{\n")
        for i in range(0, len(compat_decomp), 5):
            chunk = compat_decomp[i:i+5]
            f.write("  " + ", ".join(f"{{0x{c:X},{o},{l}}}" for c, o, l in chunk) + ",\n")
        f.write("};\n\n")

        f.write("typedef struct { uint32_t first; uint32_t second; uint32_t composed; } NplCompPair;\n")
        f.write(f"static const NplCompPair NPL_COMP_PAIRS[{len(comp_pairs)}] = {{\n")
        for i in range(0, len(comp_pairs), 4):
            chunk = comp_pairs[i:i+4]
            f.write("  " + ", ".join(f"{{0x{a:X},0x{b:X},0x{c:X}}}" for a, b, c in chunk) + ",\n")
        f.write("};\n\n")

        f.write("typedef struct { uint32_t start; uint32_t end; uint8_t val; } NplPropRange;\n")
        f.write(f"static const NplPropRange NPL_GC_RANGES[{len(gc_ranges)}] = {{\n")
        for i in range(0, len(gc_ranges), 5):
            chunk = gc_ranges[i:i+5]
            f.write("  " + ", ".join(f"{{0x{a:X},0x{b:X},{v}}}" for a, b, v in chunk) + ",\n")
        f.write("};\n\n")

        f.write(f"static const NplPropRange NPL_BIDI_RANGES[{len(bidi_ranges)}] = {{\n")
        for i in range(0, len(bidi_ranges), 5):
            chunk = bidi_ranges[i:i+5]
            f.write("  " + ", ".join(f"{{0x{a:X},0x{b:X},{v}}}" for a, b, v in chunk) + ",\n")
        f.write("};\n\n")

        # UTS #46 non-transitional tables
        f.write("#define NPL_UTS46_VALID 0\n")
        f.write("#define NPL_UTS46_IGNORED 1\n")
        f.write("#define NPL_UTS46_MAPPED 2\n")
        f.write("#define NPL_UTS46_DISALLOWED 3\n\n")

        f.write(f"static const NplPropRange NPL_UTS46_STATUS_RANGES[{len(uts46_status_ranges)}] = {{\n")
        for i in range(0, len(uts46_status_ranges), 5):
            chunk = uts46_status_ranges[i:i+5]
            f.write("  " + ", ".join(f"{{0x{a:X},0x{b:X},{v}}}" for a, b, v in chunk) + ",\n")
        f.write("};\n\n")

        f.write(f"static const uint32_t NPL_UTS46_MAP_POOL[{len(uts46_pool)}] = {{\n")
        for i in range(0, len(uts46_pool), 10):
            chunk = uts46_pool[i:i+10]
            f.write("  " + ", ".join(f"0x{c:X}" for c in chunk) + ",\n")
        f.write("};\n\n")

        f.write(f"static const NplDecompEntry NPL_UTS46_MAP_TABLE[{len(uts46_map_entries)}] = {{\n")
        for i in range(0, len(uts46_map_entries), 5):
            chunk = uts46_map_entries[i:i+5]
            f.write("  " + ", ".join(f"{{0x{c:X},{o},{l}}}" for c, o, l in chunk) + ",\n")
        f.write("};\n\n")


        f.write(f"static const NplPropRange NPL_JOINING_TYPE_RANGES[{len(jt_ranges)}] = {{\n")
        for i in range(0, len(jt_ranges), 5):
            chunk = jt_ranges[i:i+5]
            f.write("  " + ", ".join(f"{{0x{a:X},0x{b:X},{v}}}" for a, b, v in chunk) + ",\n")
        f.write("};\n\n")
        f.write("#endif\n")

    print(
        f"Generated {OUT} (Unicode {VERSION}): ccc={len(ccc_entries)}, "
        f"canon={len(canon_decomp)}, compat={len(compat_decomp)}, comp={len(comp_pairs)}, "
        f"gc={len(gc_ranges)}, bidi={len(bidi_ranges)}, "
        f"uts46_ranges={len(uts46_status_ranges)}, uts46_maps={len(uts46_map_entries)}"
    )


if __name__ == "__main__":
    main()
