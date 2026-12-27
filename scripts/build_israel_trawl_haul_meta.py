"""Build haul metadata for TAU IOLR wide matrices (day/night)."""
from __future__ import annotations

import re
from pathlib import Path

import pandas as pd

ROOT = Path(r"C:/Users/omerb/Desktop/Master's")
RAW = ROOT / "data/raw/israel_trawl"
OUT = RAW / "israel_trawl_haul_coordinates.csv"

STUDY_BBOX = dict(xmin=-6, xmax=37, ymin=30, ymax=46)


def parse_sample_id(sid: str):
    sid = str(sid).strip()
    if "_" in sid:
        p = sid.split("_")
        if len(p) < 7:
            return None
        lat, lon, depth = float(p[0]), float(p[1]), float(p[2])
        # fix mis-scaled coordinates in a few embedded keys (e.g. 31427 -> 31.427)
        if lat > 90:
            lat = lat / 1000.0
        if lon > 60:
            lon = lon / 1000.0
        if lat > 90 or lon > 60 or lat < 20:
            return None
        return {
            "haul_key": sid,
            "sample_id": sid,
            "decimalLatitude": lat,
            "decimalLongitude": lon,
            "depth": float(depth),
            "coord_source": "embedded_sample_id",
        }
    p = sid.split("-")
    if len(p) < 4:
        return None
    return {
        "haul_key": sid,
        "sample_id": sid,
        "station": int(p[0]),
        "tow": int(p[1]),
        "depth": float(p[2]),
        "day_night": p[3].strip().upper()[0],
        "coord_source": "pending_short",
    }


def clip_med(lat, lon, depth) -> bool:
    if not (STUDY_BBOX["ymin"] <= lat <= STUDY_BBOX["ymax"]):
        return False
    if not (STUDY_BBOX["xmin"] <= lon <= STUDY_BBOX["xmax"]):
        return False
    return depth > 0


def load_mit_hauls() -> pd.DataFrame:
    mit = pd.read_csv(
        ROOT / "Combined_Menachem_Itai_corrected_May_2026_DBG.csv",
        index_col=0,
        low_memory=False,
    )
    return (
        mit.drop_duplicates("SAMPLE_DESC")
        .rename(
            columns={
                "LATITUDE": "decimalLatitude",
                "LONGITUDE": "decimalLongitude",
                "DEPTH": "depth",
                "Day.Night": "day_night",
            }
        )
        .assign(
            day_night=lambda d: d["day_night"].map({"D": "D", "N": "N"}),
            haul_key=lambda d: d["SAMPLE_DESC"],
            coord_source="mit_long",
        )
    )


def attach_short_from_mit(meta: pd.DataFrame, mit: pd.DataFrame) -> pd.DataFrame:
    """Fill short haul IDs from MIT without touching embedded sample_id coordinates.

    A previous merge wrote MIT coordinates onto RangeIndex positions, which
    overwrote parsed embedded night coordinates and collapsed every matched
    night haul onto one MIT point. Match on sample_id / unique session keys
    and write back by sample_id only.
    """
    pending = meta["coord_source"] == "pending_short"
    if not pending.any():
        return meta

    mit_by_desc = (
        mit.dropna(subset=["decimalLatitude", "decimalLongitude"])
        .drop_duplicates("haul_key")
        .set_index("haul_key")
    )
    short = meta.loc[pending, ["sample_id", "station", "depth", "day_night"]].copy()
    desc_hit = short["sample_id"].isin(mit_by_desc.index)
    for sid in short.loc[desc_hit, "sample_id"]:
        row = mit_by_desc.loc[sid]
        idx = meta.index[meta["sample_id"] == sid]
        meta.loc[idx, "decimalLatitude"] = float(row["decimalLatitude"])
        meta.loc[idx, "decimalLongitude"] = float(row["decimalLongitude"])
        meta.loc[idx, "coord_source"] = "mit_sample_desc"

    still = meta["coord_source"] == "pending_short"
    if not still.any():
        return meta

    mit_keys = mit[
        [
            "SESSION_ID",
            "depth",
            "day_night",
            "decimalLatitude",
            "decimalLongitude",
        ]
    ].copy()
    mit_keys["SESSION_ID"] = pd.to_numeric(mit_keys["SESSION_ID"], errors="coerce")
    mit_keys = mit_keys.dropna(subset=["SESSION_ID", "decimalLatitude", "decimalLongitude"])
    mit_keys["SESSION_ID"] = mit_keys["SESSION_ID"].astype(int)
    key_n = mit_keys.groupby(["SESSION_ID", "depth", "day_night"], dropna=False).size()
    unique_keys = key_n[key_n == 1].reset_index()[["SESSION_ID", "depth", "day_night"]]
    mit_unique = mit_keys.merge(unique_keys, on=["SESSION_ID", "depth", "day_night"], how="inner")

    short = meta.loc[still, ["sample_id", "station", "depth", "day_night"]].copy()
    short["SESSION_ID"] = pd.to_numeric(short["station"], errors="coerce")
    j = short.merge(
        mit_unique,
        on=["SESSION_ID", "depth", "day_night"],
        how="left",
    )
    for _, row in j.iterrows():
        if pd.isna(row["decimalLatitude"]) or pd.isna(row["decimalLongitude"]):
            continue
        idx = meta.index[meta["sample_id"] == row["sample_id"]]
        meta.loc[idx, "decimalLatitude"] = float(row["decimalLatitude"])
        meta.loc[idx, "decimalLongitude"] = float(row["decimalLongitude"])
        meta.loc[idx, "coord_source"] = "mit_session_match"
    return meta


def attach_short_from_dwca(meta: pd.DataFrame) -> pd.DataFrame:
    ev_path = ROOT / "data/raw/israel_trawl/dwca/event.txt"
    if not ev_path.exists():
        return meta
    ev = pd.read_csv(ev_path, sep="\t", low_memory=False)
    ev = ev[ev["fieldNumber"].astype(str).str.contains("Fish", na=False)]
    pending = meta["coord_source"] == "pending_short"
    if not pending.any():
        return meta
    short = meta[pending].copy()
    for idx, row in short.iterrows():
        if pd.notna(meta.at[idx, "decimalLatitude"]) and pd.notna(meta.at[idx, "decimalLongitude"]):
            continue
        sub = ev[
            (ev["minimumDepthInMeters"] == row["depth"])
            & (ev["day"] == row["station"])
            & (ev["month"] == row["tow"])
        ]
        if len(sub) == 1:
            meta.at[idx, "decimalLatitude"] = float(sub["decimalLatitude"].iloc[0])
            meta.at[idx, "decimalLongitude"] = float(sub["decimalLongitude"].iloc[0])
            meta.at[idx, "coord_source"] = "dwca_day_month_depth"
    return meta


def build(source: str, path: Path) -> pd.DataFrame:
    wide = pd.read_csv(path, index_col=0)
    parsed = [parse_sample_id(s) for s in wide["sample_id"]]
    meta = pd.DataFrame([p for p in parsed if p is not None])
    meta["source"] = source
    for col in ("decimalLatitude", "decimalLongitude"):
        if col not in meta.columns:
            meta[col] = pd.NA
    mit = load_mit_hauls()
    meta = attach_short_from_mit(meta, mit)
    meta = attach_short_from_dwca(meta)
    ok = meta["decimalLatitude"].notna() & meta["decimalLongitude"].notna()
    meta.loc[ok, "in_study_bbox"] = [
        clip_med(float(a), float(b), float(d))
        for a, b, d in zip(
            meta.loc[ok, "decimalLatitude"],
            meta.loc[ok, "decimalLongitude"],
            meta.loc[ok, "depth"],
        )
    ]
    meta.loc[~ok, "in_study_bbox"] = False
    return meta


def main() -> None:
    RAW.mkdir(parents=True, exist_ok=True)
    day_p = RAW / "tau_iolr_cm_day.csv"
    night_p = RAW / "tau_iolr_cm_night.csv"
    night = build("israel_trawl_night", night_p)
    # Day haul coordinates stay as already written. Rebuilding day would
    # change the georeferenced set used by the existing day spatial CV.
    if OUT.exists():
        prev = pd.read_csv(OUT)
        day = prev.loc[prev["source"] == "israel_trawl_day"].copy()
    else:
        day = build("israel_trawl_day", day_p)
    out = pd.concat([day, night], ignore_index=True)
    out.to_csv(OUT, index=False)
    print("Wrote", OUT, "rows", len(out))
    print(out.groupby(["source", "coord_source"], dropna=False).size())
    night_ok = night["decimalLatitude"].notna() & night["decimalLongitude"].notna()
    print(
        "night coord ok",
        int(night_ok.sum()),
        "/",
        len(night),
        "unique xy",
        night.loc[night_ok, ["decimalLatitude", "decimalLongitude"]].drop_duplicates().shape[0],
    )


if __name__ == "__main__":
    main()