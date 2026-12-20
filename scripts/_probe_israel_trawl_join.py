"""Probe join between TAU wide matrices and MIT long-format coords."""
from pathlib import Path

import pandas as pd

ROOT = Path(r"C:/Users/omerb/Desktop/Master's")
DOWN = Path(r"C:/Users/omerb/Downloads")


def parse_sample_id(s: str):
    s = str(s).strip()
    p = s.split("-")
    if len(p) < 4:
        return None
    return {
        "a": p[0],
        "b": p[1],
        "depth": int(p[2]),
        "dn": p[3].strip().upper()[0],
    }


def main() -> None:
    day = pd.read_csv(DOWN / "TAU_IOLR_CM_Day.csv", index_col=0)
    night = pd.read_csv(DOWN / "TAU_IOLR_CM_Night.csv", index_col=0)
    mit = pd.read_csv(ROOT / "Combined_Menachem_Itai_corrected_May_2026_DBG.csv", index_col=0)

    for name, df in [("day", day), ("night", night)]:
        parsed = df["sample_id"].map(parse_sample_id)
        df = df.assign(
            a=parsed.map(lambda x: x["a"] if x else None),
            b=parsed.map(lambda x: x["b"] if x else None),
            depth=parsed.map(lambda x: x["depth"] if x else None),
            dn=parsed.map(lambda x: x["dn"] if x else None),
        )
        print(name, "hauls", len(df), "unique a", df["a"].nunique())

    mit_h = (
        mit.groupby("SAMPLE_DESC", as_index=False)
        .agg(
            LATITUDE=("LATITUDE", "first"),
            LONGITUDE=("LONGITUDE", "first"),
            DEPTH=("DEPTH", "first"),
            Day_Night=("Day.Night", "first"),
            SESSION_ID=("SESSION_ID", "first"),
            YEAR=("YEAR", "first"),
            MONTH=("MONTH", "first"),
            DAY=("DAY", "first"),
        )
    )
    mit_h["dn"] = mit_h["Day_Night"].map({"D": "D", "N": "N"})

    day_p = day.copy()
    parsed = day_p["sample_id"].map(parse_sample_id)
    day_p = day_p.assign(
        a=parsed.map(lambda x: x["a"] if x else None),
        b=parsed.map(lambda x: x["b"] if x else None),
        depth=parsed.map(lambda x: x["depth"] if x else None),
        dn="D",
    )

    # Attempt joins
    attempts = [
        ("a=SESSION_ID, depth, dn", ["a", "depth", "dn"], ["SESSION_ID", "DEPTH", "dn"]),
        ("a=MONTH, b=DAY, depth, dn", ["a", "b", "depth", "dn"], ["MONTH", "DAY", "DEPTH", "dn"]),
        ("a=DAY, b=MONTH, depth, dn", ["a", "b", "depth", "dn"], ["DAY", "MONTH", "DEPTH", "dn"]),
        ("a=DAY, depth, dn (no month)", ["a", "depth", "dn"], ["DAY", "DEPTH", "dn"]),
    ]
    mit_h["SESSION_ID"] = mit_h["SESSION_ID"].astype(str)
    day_p["a"] = day_p["a"].astype(str)
    day_p["b"] = day_p["b"].astype(str)
    mit_h["DAY"] = mit_h["DAY"].astype(str)
    mit_h["MONTH"] = mit_h["MONTH"].astype(str)

    for label, l_on, r_on in attempts:
        j = day_p.merge(
            mit_h,
            left_on=l_on,
            right_on=r_on,
            how="left",
        )
        m = j["LATITUDE"].notna().sum()
        print(f"join {label}: {m}/{len(j)} ({100*m/len(j):.1f}%)")

    # Parse SAMPLE_DESC tail: lat_lon_depth_day_month_year_session
    parts = mit_h["SAMPLE_DESC"].str.split("_", expand=True)
    if parts.shape[1] >= 7:
        mit_h["desc_session"] = parts[6]
        j2 = day_p.merge(
            mit_h,
            left_on=["a", "b", "depth", "dn"],
            right_on=["desc_session", "DAY", "DEPTH", "dn"],
            how="left",
        )
        m2 = j2["LATITUDE"].notna().sum()
        print(f"join a=desc_session, b=DAY: {m2}/{len(day_p)}")

    # Show unmatched sample_ids
    jbest = day_p.merge(
        mit_h,
        left_on=["a", "depth", "dn"],
        right_on=["SESSION_ID", "DEPTH", "dn"],
        how="left",
    )
    bad = jbest[jbest["LATITUDE"].isna()]["sample_id"].head(10).tolist()
    good = jbest[jbest["LATITUDE"].notna()][["sample_id", "LATITUDE", "LONGITUDE", "DEPTH"]].head(5)
    print("unmatched sample_id examples:", bad)
    print("matched examples:\n", good.to_string(index=False))


if __name__ == "__main__":
    main()