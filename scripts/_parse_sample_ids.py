import pandas as pd
from pathlib import Path


def parse_coord_row(sid: str):
    sid = str(sid).strip()
    if "_" in sid:
        p = sid.split("_")
        if len(p) >= 7:
            return {
                "kind": "desc",
                "lat": float(p[0]),
                "lon": float(p[1]),
                "depth": float(p[2]),
                "day": int(p[3]),
                "month": int(p[4]),
                "year": int(p[5]),
                "session": p[6],
            }
    p = sid.split("-")
    if len(p) >= 4:
        return {
            "kind": "short",
            "st": int(p[0]),
            "tow": int(p[1]),
            "depth": int(p[2]),
            "dn": p[3].strip().upper()[0],
        }
    return {"kind": "unknown"}


mit = pd.read_csv(
    Path(r"C:/Users/omerb/Desktop/Master's/Combined_Menachem_Itai_corrected_May_2026_DBG.csv"),
    index_col=0,
    low_memory=False,
)
sess = set(mit["SESSION_ID"].unique())

for name in ["TAU_IOLR_CM_Day.csv", "TAU_IOLR_CM_Night.csv"]:
    w = pd.read_csv(Path(r"C:/Users/omerb/Downloads") / name, index_col=0)
    kinds = w["sample_id"].map(lambda s: parse_coord_row(s)["kind"])
    print(name, kinds.value_counts())
    print("  short example", w[kinds == "short"]["sample_id"].iloc[0])
    if (kinds == "desc").any():
        print("  desc example", w[kinds == "desc"]["sample_id"].iloc[0])

    short = w[kinds == "short"]
    if len(short):
        sts = sorted({int(str(s).split("-")[0]) for s in short["sample_id"]})
        print("  short stations", sts)
        print(
            "  in MIT SESSION_ID",
            [x for x in sts if x in sess],
            "missing",
            [x for x in sts if x not in sess],
        )