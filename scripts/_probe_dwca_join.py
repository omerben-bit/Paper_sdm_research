import pandas as pd
from pathlib import Path

ROOT = Path(r"C:/Users/omerb/Desktop/Master's")
ev = pd.read_csv(ROOT / "data/raw/_tmp_dwca_israel/event.txt", sep="\t", low_memory=False)
day = pd.read_csv(Path(r"C:/Users/omerb/Downloads/TAU_IOLR_CM_Day.csv"), index_col=0)


def parse_sample_id(s):
    p = str(s).strip().split("-")
    if len(p) < 4:
        return None
    return int(p[0]), int(p[1]), int(p[2]), p[3].strip().upper()[0]


ev_fish = ev[ev["fieldNumber"].astype(str).str.contains("Fish", na=False)].copy()
print("fish events", len(ev_fish))


def try_join(mcol, dcol):
    rows = []
    for sid in day["sample_id"]:
        t = parse_sample_id(sid)
        if not t:
            continue
        a, b, dep, dn = t
        if mcol == "month":
            sub = ev_fish[
                (ev_fish["month"] == a)
                & (ev_fish["day"] == b)
                & (ev_fish["minimumDepthInMeters"] == dep)
            ]
        else:
            sub = ev_fish[
                (ev_fish["day"] == a)
                & (ev_fish["month"] == b)
                & (ev_fish["minimumDepthInMeters"] == dep)
            ]
        rows.append(len(sub))
    matched = sum(1 for x in rows if x > 0)
    print(f"join month={mcol} first/second: {matched}/{len(rows)}")


try_join("month", "day")
try_join("day", "month")

# session-style: first = day, depth, ignore month
t = day["sample_id"].map(parse_sample_id)
day2 = day.assign(
    a=t.map(lambda x: x[0] if x else None),
    b=t.map(lambda x: x[1] if x else None),
    dep=t.map(lambda x: x[2] if x else None),
)
for year in sorted(ev_fish["year"].dropna().unique()):
    sub = ev_fish[ev_fish["year"] == year]
    hits = 0
    for _, r in day2.iterrows():
        m = sub[
            (sub["day"] == r["a"])
            & (sub["month"] == r["b"])
            & (sub["minimumDepthInMeters"] == r["dep"])
        ]
        if len(m):
            hits += 1
    print("year", year, "hits day-month-depth", hits, "/", len(day2))