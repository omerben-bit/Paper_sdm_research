#!/usr/bin/env python3
"""Singer & Owens cleaned museum occurrences + Bio-ORACLE (not live GBIF)."""

from __future__ import annotations

import math
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import pandas as pd

ROOT = Path(__file__).resolve().parents[1]
SINGER_CSV = ROOT / "data" / "raw" / "iDigBioProcessedFishOccurrences_SingerAndOwens.csv"
OUT_CSV = ROOT / "data" / "processed" / "singer_biooracle_3species.csv"
DATASET_DOI = "10.1038/s41597-026-08535-y"

SPECIES = ["Boops boops", "Sparus aurata", "Mullus surmuletus"]
LIMIT_STUDY_BBOX = False
STUDY_BBOX = dict(xmin=-6, xmax=37, ymin=30, ymax=46)

# Temperature only via Bio-ORACLE ERDDAP; full 2D predictor set uses Copernicus in R.
BIOORACLE_LAYERS = {
    "biooracle_thetao_mean_c": ("thetao_baseline_2000_2019_depthsurf", "thetao_mean"),
}
ERDDAP = "https://erddap.bio-oracle.org/erddap/griddap"
GRID_RES = 0.05


def load_singer_species() -> pd.DataFrame:
    if not SINGER_CSV.exists():
        raise FileNotFoundError(
            f"Missing Singer & Owens CSV. Zenodo 22124920 ->\n  {SINGER_CSV}"
        )
    print("Reading Singer & Owens...")
    raw = pd.read_csv(SINGER_CSV, low_memory=False)
    occ = pd.DataFrame(
        {
            "scientificName": raw["SOcurated_scientificName"],
            "decimalLongitude": pd.to_numeric(raw["iDigBio_dwc_decimalLongitude"], errors="coerce"),
            "decimalLatitude": pd.to_numeric(raw["iDigBio_dwc_decimalLatitude"], errors="coerce"),
            "depth_m": pd.to_numeric(raw["SOcurated_depth"], errors="coerce"),
            "depth_min": pd.to_numeric(raw["SOcurated_minimumDepthInMeters"], errors="coerce"),
            "depth_max": pd.to_numeric(raw["SOcurated_maximumDepthInMeters"], errors="coerce"),
            "year": pd.to_numeric(raw["iDigBio_dwc_year"], errors="coerce"),
            "basisOfRecord": raw["iDigBio_dwc_basisOfRecord"],
            "catalogNumber": raw["iDigBio_dwc_catalogNumber"],
            "institutionCode": raw["iDigBio_dwc_institutionCode"],
            "occurrence_id": raw["iDigBio_coreid"],
            "dataset": "Singer_Owens_2026_iDigBio",
            "data_source_doi": DATASET_DOI,
        }
    )
    occ = occ[occ["scientificName"].isin(SPECIES)]
    occ = occ[
        occ["decimalLongitude"].between(-180, 180)
        & occ["decimalLatitude"].between(-90, 90)
    ]
    if LIMIT_STUDY_BBOX:
        occ = occ[
            occ["decimalLongitude"].between(STUDY_BBOX["xmin"], STUDY_BBOX["xmax"])
            & occ["decimalLatitude"].between(STUDY_BBOX["ymin"], STUDY_BBOX["ymax"])
        ]
    print(occ.groupby("scientificName").size())
    return occ


def snap05(x: float) -> float:
    return round(x / GRID_RES) * GRID_RES


def erddap_point(dataset_id: str, var: str, lon: float, lat: float) -> Optional[float]:
    url = (
        f"{ERDDAP}/{dataset_id}.csv?"
        f"{var}[(2000-01-01T00:00:00Z)][({lat})][({lon})]"
    )
    table = pd.read_csv(url)
    table = table[table["latitude"] != "degrees_north"]
    if table.empty:
        return None
    try:
        return float(table[var].iloc[0])
    except (TypeError, ValueError, IndexError):
        return None


def attach_biooracle(df: pd.DataFrame) -> pd.DataFrame:
    cells = {
        (snap05(float(row.decimalLongitude)), snap05(float(row.decimalLatitude)))
        for row in df.itertuples(index=False)
    }
    print(f"Unique grid cells: {len(cells)}")

    lookups: Dict[str, Dict[Tuple[float, float], float]] = {}
    for out_name, (ds, var) in BIOORACLE_LAYERS.items():
        print(f"Bio-ORACLE: {out_name}")
        layer: Dict[Tuple[float, float], float] = {}
        for lon, lat in cells:
            val = erddap_point(ds, var, lon, lat)
            if val is not None:
                layer[(lon, lat)] = val
        lookups[out_name] = layer

    keys = list(zip(df["decimalLongitude"].map(snap05), df["decimalLatitude"].map(snap05)))
    for out_name in BIOORACLE_LAYERS:
        df[out_name] = [lookups[out_name].get(k) for k in keys]
    return df


def main() -> None:
    occ = load_singer_species()
    enriched = attach_biooracle(occ)
    OUT_CSV.parent.mkdir(parents=True, exist_ok=True)
    enriched.to_csv(OUT_CSV, index=False)
    print(f"Wrote {len(enriched)} rows -> {OUT_CSV}")


if __name__ == "__main__":
    main()