"""Temporary: compare GBIF parquet vs OBIS API counts (Med bbox)."""
from __future__ import annotations

import json
import urllib.parse
import urllib.request
from pathlib import Path

import pandas as pd

PROJECT_ROOT = Path(r"C:/Users/omerb/Desktop/Master's")
SPECIES = ["Boops boops", "Sparus aurata", "Mullus surmuletus"]
GBIF_FILES = {
    "Boops boops": PROJECT_ROOT / "data/raw/gbif/Boops_boops.parquet",
    "Sparus aurata": PROJECT_ROOT / "data/raw/gbif/Sparus_aurata.parquet",
    "Mullus surmuletus": PROJECT_ROOT / "data/raw/gbif/Mullus_surmuletus_partial.parquet",
}
STUDY_BBOX = dict(xmin=-6, xmax=37, ymin=30, ymax=46)
MED_POLYGON = "POLYGON((-6 30,37 30,37 46,-6 46,-6 30))"


def clip_med(df: pd.DataFrame) -> pd.DataFrame:
    m = df.decimalLongitude.between(STUDY_BBOX["xmin"], STUDY_BBOX["xmax"]) & df.decimalLatitude.between(
        STUDY_BBOX["ymin"], STUDY_BBOX["ymax"]
    )
    return df.loc[m]


def obis_total(scientific_name: str) -> int:
    params = {"scientificname": scientific_name, "geometry": MED_POLYGON, "size": 0}
    url = "https://api.obis.org/v3/occurrence?" + urllib.parse.urlencode(params)
    with urllib.request.urlopen(url, timeout=120) as r:
        d = json.loads(r.read())
    return int(d.get("total", 0))


def main() -> None:
    print("=== GBIF parquet (Med bbox) ===")
    for sp in SPECIES:
        df = pd.read_parquet(GBIF_FILES[sp])
        med = clip_med(df.dropna(subset=["decimalLongitude", "decimalLatitude"]))
        print(f"{sp}: file_total={len(df)} med={len(med)}")

    print("\n=== OBIS API (same bbox polygon) ===")
    for sp in SPECIES:
        print(f"{sp}: obis_total={obis_total(sp)}")

    edelist = PROJECT_ROOT / "data/raw/edelist_occurrence.txt"
    if edelist.exists():
        print("\n=== Edelist (OBIS trawl export in repo) ===")
        # light read — species column only + join coords from event if needed
        occ = pd.read_csv(edelist, sep="\t", usecols=lambda c: c in ("scientificName", "class"), low_memory=False)
        for sp in SPECIES:
            n = (occ["scientificName"] == sp).sum()
            print(f"{sp}: edelist_occ_rows={n}")


if __name__ == "__main__":
    main()