import pandas as pd
from pathlib import Path

ROOT = Path(r"C:/Users/omerb/Desktop/Master's")
mit = pd.read_csv(ROOT / "Combined_Menachem_Itai_corrected_May_2026_DBG.csv", index_col=0, low_memory=False)
h = mit.drop_duplicates("SAMPLE_DESC").copy()
h["dn"] = h["Day.Night"]


def parse_short(sid):
    p = str(sid).strip().split("-")
    if len(p) < 4 or "_" in sid:
        return None
    return int(p[0]), int(p[1]), int(p[2]), p[3].strip().upper()[0]


def match_short(path, dn_char):
    w = pd.read_csv(path, index_col=0)
    short = w[w["sample_id"].map(lambda s: parse_short(s) is not None)]
    attempts = []
    for mcol, dcol in [("MONTH", "DAY"), ("DAY", "MONTH")]:
        hits = 0
        for sid in short["sample_id"]:
            st, tow, dep, dn = parse_short(sid)
            sub = h[
                (h[mcol] == st)
                & (h[dcol] == tow)
                & (h["DEPTH"] == dep)
                & (h["dn"] == dn_char)
            ]
            if len(sub):
                hits += 1
        attempts.append((mcol, dcol, hits, len(short)))
    for mcol, dcol, hits, n in attempts:
        print(path.name, f"{mcol}-{dcol} match", hits, "/", n)
    # year loop
    for yr in sorted(h["YEAR"].unique()):
        hits = 0
        for sid in short["sample_id"]:
            st, tow, dep, dn = parse_short(sid)
            sub = h[
                (h["YEAR"] == yr)
                & (h["MONTH"] == st)
                & (h["DAY"] == tow)
                & (h["DEPTH"] == dep)
                & (h["dn"] == dn_char)
            ]
            if len(sub):
                hits += 1
        if hits:
            print("  year", yr, "month-day-depth hits", hits)
    # specific combo 10-1-40-D
    sub = h[
        (h["MONTH"] == 10)
        & (h["DAY"] == 1)
        & (h["DEPTH"] == 40)
        & (h["dn"] == dn_char)
        & (h["YEAR"].between(2008, 2012))
    ]
    print("  explicit 10-1-40 in 2008-2012", len(sub))
    if len(sub):
        print(sub[["LATITUDE", "LONGITUDE", "YEAR"]].head())


match_short(Path(r"C:/Users/omerb/Downloads/TAU_IOLR_CM_Day.csv"), "D")
match_short(Path(r"C:/Users/omerb/Downloads/TAU_IOLR_CM_Night.csv"), "N")