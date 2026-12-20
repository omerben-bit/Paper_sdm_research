import pandas as pd
from pathlib import Path

down = Path(r"C:/Users/omerb/Downloads")
w = pd.read_csv(down / "TAU_IOLR_CM_Day.csv", index_col=0)
desc = w[w["sample_id"].str.contains("_", na=False)]


def parse_desc(sid):
    p = str(sid).split("_")
    return {
        "lat": float(p[0]),
        "lon": float(p[1]),
        "depth": float(p[2]),
        "session": int(p[6].split("-")[0]) if "-" not in p[6] else int(p[6]),
    }


rows = [parse_desc(s) for s in desc["sample_id"]]
d = pd.DataFrame(rows)
print("desc sessions", sorted(d["session"].unique())[:30], "n", d["session"].nunique())
by_sess = d.groupby("session").agg(lat=("lat", "median"), lon=("lon", "median"), n=("lat", "count"))
print(by_sess.head(15))
short_st = sorted({int(s.split("-")[0]) for s in w["sample_id"] if "_" not in str(s)})
print("short st in desc sessions", [x for x in short_st if x in set(d["session"])])