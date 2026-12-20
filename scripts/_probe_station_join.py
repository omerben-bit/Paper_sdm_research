import pandas as pd
from pathlib import Path

ROOT = Path(r"C:/Users/omerb/Desktop/Master's")
down = Path(r"C:/Users/omerb/Downloads")
mit = pd.read_csv(ROOT / "Combined_Menachem_Itai_corrected_May_2026_DBG.csv", index_col=0, low_memory=False)
h = mit.drop_duplicates("SAMPLE_DESC")
h["dn"] = h["Day.Night"]


def parse(s):
    p = str(s).strip().split("-")
    return int(p[0]), int(p[1]), int(p[2]), p[3].strip().upper()[0]


for label, path, dn in [
    ("day", down / "TAU_IOLR_CM_Day.csv", "D"),
    ("night", down / "TAU_IOLR_CM_Night.csv", "N"),
]:
    w = pd.read_csv(path, index_col=0)
    parsed = [parse(x) for x in w["sample_id"]]
    w["st"] = [p[0] for p in parsed]
    w["tow"] = [p[1] for p in parsed]
    w["depth"] = [p[2] for p in parsed]
    w["dn"] = [p[3] for p in parsed]
    # station = first, join SESSION_ID
    j = w.merge(
        h,
        left_on=["st", "depth", "dn"],
        right_on=["SESSION_ID", "DEPTH", "dn"],
        how="left",
    )
    # use station-level coordinates: pick modal lat/lon per SESSION_ID from MIT
    st_coords = (
        h.groupby("SESSION_ID")
        .agg(lat=("LATITUDE", "median"), lon=("LONGITUDE", "median"))
        .reset_index()
    )
    j2 = w.merge(st_coords, left_on="st", right_on="SESSION_ID", how="left")
    print(
        label,
        "haul-session join",
        j["LATITUDE"].notna().mean(),
        "station-only",
        j2["lat"].notna().mean(),
        "stations in coords",
        st_coords["SESSION_ID"].tolist()[:15],
    )
    print("  wide stations", sorted(w["st"].unique()))