"""Compute SDM observation counts (GBIF presences + MEDITS PA) matching R pipeline."""
from __future__ import annotations

import json
from pathlib import Path

import pandas as pd
import pyproj

PROJECT = Path(r"C:/Users/omerb/Desktop/Master's")
STUDY = dict(xmin=-6, xmax=37, ymin=30, ymax=46)
SPECIES = ["Boops boops", "Sparus aurata", "Mullus surmuletus"]
MAX_RECORDS = 8000
SDM_BACKGROUND_POINTS = 10000
BLOCK_WIDTH_M = 100_000.0
_TO_METRIC = pyproj.Transformer.from_crs("EPSG:4326", "EPSG:3035", always_xy=True)


def join_key_series(lon: pd.Series, lat: pd.Series, digits: int = 6) -> pd.Series:
    return (
        lon.astype(float).round(digits).astype(str)
        + "_"
        + lat.astype(float).round(digits).astype(str)
    )


def gbif_sdm_presence_counts() -> pd.DataFrame:
    folds = pd.read_csv(PROJECT / "data/processed/spatial_cv_folds_gbif.csv")
    rows = []
    for sp in SPECIES:
        sub = folds.loc[folds["scientificName"] == sp]
        n_fold = len(sub)
        n_sdm = min(n_fold, MAX_RECORDS)
        rows.append(
            {
                "species": sp,
                "gbif_with_fold": n_fold,
                "gbif_sdm_presences": n_sdm,
                "subsampled": n_fold > MAX_RECORDS,
            }
        )
    return pd.DataFrame(rows)


def _block_id_for_xy(lon: pd.Series, lat: pd.Series) -> pd.Series:
    x, y = _TO_METRIC.transform(lon.astype(float), lat.astype(float))
    ix = (pd.Series(x) // BLOCK_WIDTH_M).astype(int)
    iy = (pd.Series(y) // BLOCK_WIDTH_M).astype(int)
    return ix.astype(str) + "_" + iy.astype(str)


def _medits_block_to_fold() -> dict[str, int]:
    gj = json.loads(
        (PROJECT / "data/processed/spatial_cv_blocks_medits.geojson").read_text(
            encoding="utf-8"
        )
    )
    return {
        str(f["properties"]["block_id"]): int(f["properties"]["fold_id"])
        for f in gj["features"]
    }


def medits_pa_counts() -> pd.DataFrame:
    """Replicate build_medits_pa_table fold assignment (R/medits_pa_builder.R)."""
    import pyarrow.csv as pac

    hauls = pac.read_csv(PROJECT / "data/raw/MEDBS_2025/Demersal/TA.csv").to_pandas()
    hauls = hauls.loc[hauls["validity"] == "V"].copy()
    hauls["decimalLatitude"] = hauls["shooting_latitude"].map(_medits_dd)
    hauls["decimalLongitude"] = hauls["shooting_longitude"].map(_medits_dd)
    hauls["depth"] = (
        pd.to_numeric(hauls["shooting_depth"], errors="coerce")
        + pd.to_numeric(hauls["hauling_depth"], errors="coerce")
    ) / 2
    hauls["haul_key"] = (
        hauls["country"].astype(str)
        + "_"
        + hauls["area"].astype(str)
        + "_"
        + hauls["vessel"].astype(str)
        + "_"
        + hauls["year"].astype(str)
        + "_"
        + hauls["haul_number"].astype(str)
    )
    hauls = _clip_med_depth(hauls)
    hauls = hauls.drop_duplicates("haul_key")

    taxa = pd.read_csv(
        PROJECT / "MEDITS/taxa_medits.csv",
        encoding="latin1",
    )
    code_col = [c for c in taxa.columns if c.startswith("MEDITS")][0]
    name_col = [c for c in taxa.columns if "Scientific Name" in c][0]
    lut = pd.DataFrame(
        {
            "medits_code": taxa[code_col].astype(str),
            "scientificName": taxa[name_col].astype(str).str.strip(),
        }
    )

    tb = pac.read_csv(PROJECT / "data/raw/MEDBS_2025/Demersal/TB.csv").to_pandas()
    tb["medits_code"] = tb["genus"].astype(str) + tb["species"].astype(str)
    tb["haul_key"] = (
        tb["country"].astype(str)
        + "_"
        + tb["area"].astype(str)
        + "_"
        + tb["vessel"].astype(str)
        + "_"
        + tb["year"].astype(str)
        + "_"
        + tb["haul_number"].astype(str)
    )

    folds_csv = pd.read_csv(PROJECT / "data/processed/spatial_cv_folds_medits.csv")
    block_to_fold = _medits_block_to_fold()

    rows = []
    for species in SPECIES:
        codes = lut.loc[lut["scientificName"] == species, "medits_code"].tolist()
        pres_hauls = (
            tb.loc[(tb["medits_code"].isin(codes)) & (tb["nbtot"] > 0), "haul_key"]
            .drop_duplicates()
            .tolist()
        )
        pres = hauls.loc[hauls["haul_key"].isin(pres_hauls)].copy()
        pres = pres.assign(scientificName=species, presence=1)
        abs_h = hauls.loc[~hauls["haul_key"].isin(pres_hauls)].copy()
        abs_h = abs_h.assign(scientificName=species, presence=0)

        cap = min(10000, max(2 * len(pres), 500))
        if len(abs_h) > cap:
            abs_h = abs_h.sample(n=cap, random_state=42)
        out = pd.concat(
            [
                pres[["scientificName", "decimalLongitude", "decimalLatitude", "presence"]],
                abs_h[["scientificName", "decimalLongitude", "decimalLatitude", "presence"]],
            ],
            ignore_index=True,
        )
        out = out.rename(columns={"decimalLongitude": "x", "decimalLatitude": "y"})

        pres_folds = folds_csv.loc[folds_csv["scientificName"] == species].drop_duplicates(
            ["decimalLongitude", "decimalLatitude", "fold_id"]
        )
        pf_lut = None
        if len(pres_folds):
            pf = pres_folds.rename(
                columns={"decimalLongitude": "x", "decimalLatitude": "y"}
            )
            pf_lut = pf.groupby(["x", "y"], as_index=False)["fold_id"].first()
        out = (
            out.merge(pf_lut, on=["x", "y"], how="left")
            if pf_lut is not None
            else out.assign(fold_id=pd.NA)
        )
        need = out["fold_id"].isna()
        if need.any():
            bids = _block_id_for_xy(out.loc[need, "x"], out.loc[need, "y"])
            out.loc[need, "fold_id"] = bids.map(block_to_fold)

        out = out.loc[out["fold_id"].notna()]
        rows.append(
            {
                "species": species,
                "medits_presences": int((out["presence"] == 1).sum()),
                "medits_absences": int((out["presence"] == 0).sum()),
                "medits_pa_total": len(out),
            }
        )
    return pd.DataFrame(rows)


def _medits_dd(x) -> float | None:
    """R medits_dd() in med_survey_loaders.R."""
    try:
        v = float(x)
    except (TypeError, ValueError):
        return None
    if pd.isna(v):
        return None
    deg = int(abs(v) // 100)
    minutes = abs(v) - deg * 100
    sign = -1 if v < 0 else 1
    return sign * (deg + minutes / 60.0)


def _clip_med_depth(df: pd.DataFrame) -> pd.DataFrame:
    m = (
        df["decimalLatitude"].notna()
        & df["decimalLongitude"].notna()
        & df["depth"].notna()
        & (df["depth"] > 0)
        & df["decimalLongitude"].between(STUDY["xmin"], STUDY["xmax"])
        & df["decimalLatitude"].between(STUDY["ymin"], STUDY["ymax"])
    )
    return df.loc[m]


def main() -> None:
    g = gbif_sdm_presence_counts()
    print("GBIF (study bbox, species filter, with fold_id; SDM cap MAX_RECORDS=8000):")
    print(g.to_string(index=False))
    print(f"\nPseudo-background per GBIF species run: {SDM_BACKGROUND_POINTS}\n")

    try:
        m = medits_pa_counts()
        print("MEDITS PA (haul presences + capped absences, with fold_id):")
        print(m.to_string(index=False))
    except Exception as e:
        print("MEDITS PA builder failed:", e)
        med_folds = pd.read_csv(PROJECT / "data/processed/spatial_cv_folds_medits.csv")
        print("Fallback: MEDITS presence rows in spatial_cv_folds_medits.csv only:")
        for sp in SPECIES:
            print(f"  {sp}: {len(med_folds[med_folds.scientificName == sp])}")


if __name__ == "__main__":
    main()