#!/usr/bin/env python3
"""GBIF occurrences for DATASET_SPECIES + Bio-ORACLE v3 extract at sighting coords."""

from __future__ import annotations

import json
import math
import time
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Dict, Iterable, List, Optional, Tuple

import pandas as pd

ROOT = Path(__file__).resolve().parents[1]

SPECIES = [
    "Boops boops",
    "Sparus aurata",
    "Mullus surmuletus",
]

GBIF_FIELDS = [
    "key", "datasetKey", "occurrenceID", "scientificName", "taxonKey",
    "kingdom", "phylum", "class", "order", "family", "genus", "species",
    "decimalLongitude", "decimalLatitude", "coordinateUncertaintyInMeters",
    "depth", "minimumDepthInMeters", "maximumDepthInMeters",
    "eventDate", "year", "month", "day",
    "basisOfRecord", "individualCount", "occurrenceStatus",
    "institutionCode", "catalogNumber", "locality", "country", "countryCode",
    "stateProvince", "marine", "waterBody", "habitat",
    "samplingProtocol", "identifiedBy", "rightsHolder", "license",
]

# Temperature only; salinity/nitrate/chlorophyll removed — see Project docs/copernicus-sdm-predictors.md
BIOORACLE_LAYERS = {
    "biooracle_thetao_mean_c": (
        "thetao_baseline_2000_2019_depthsurf",
        "thetao_mean",
    ),
}

ERDDAP = "https://erddap.bio-oracle.org/erddap/griddap"
GRID_RES = 0.05
RAW_DIR = ROOT / "data" / "raw" / "gbif"
OUT_CSV = ROOT / "data" / "processed" / "gbif_biooracle_3species.csv"
LIMIT_STUDY_BBOX = False
STUDY_BBOX = dict(xmin=-6, xmax=37, ymin=30, ymax=46)


def http_json(url: str, timeout: int = 90, retries: int = 6) -> dict:
    last_err: Optional[Exception] = None
    for attempt in range(retries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "masters-sdm/1.0"})
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                return json.loads(resp.read().decode("utf-8"))
        except Exception as exc:  # urllib raises varied network errors
            last_err = exc
            wait = min(60.0, 2.0**attempt)
            print(f"  request failed ({attempt + 1}/{retries}): {exc}; sleep {wait:.0f}s")
            time.sleep(wait)
    raise RuntimeError(f"HTTP failed after {retries} tries: {url}") from last_err


def fetch_gbif_species(name: str) -> pd.DataFrame:
    RAW_DIR.mkdir(parents=True, exist_ok=True)
    cache = RAW_DIR / f"{name.replace(' ', '_')}.parquet"
    part = RAW_DIR / f"{name.replace(' ', '_')}_partial.parquet"
    if cache.exists():
        print(f"Using cached GBIF: {cache}")
        return pd.read_parquet(cache)

    fields = ",".join(GBIF_FIELDS)
    base = "https://api.gbif.org/v1/occurrence/search"
    rows: List[dict] = []
    offset = 0
    page = 300
    total = None
    if part.exists():
        partial = pd.read_parquet(part)
        rows = partial.to_dict(orient="records")
        offset = len(rows)
        print(f"Resuming {name} from offset {offset}")

    while True:
        qs = urllib.parse.urlencode(
            {
                "scientificName": name,
                "hasCoordinate": "true",
                "limit": page,
                "offset": offset,
                "fields": fields,
            }
        )
        data = http_json(f"{base}?{qs}")
        if total is None:
            total = int(data.get("count", 0))
            print(f"{name}: {total} records with coordinates")
        batch = data.get("results", [])
        if not batch:
            break
        for rec in batch:
            rec["focus_species"] = name
        rows.extend(batch)
        offset += page
        if offset % 3000 == 0 or data.get("endOfRecords") or offset >= (total or offset):
            pd.DataFrame(rows).to_parquet(part, index=False)
        if offset % 3000 == 0:
            print(f"  {name}: {min(offset, total or offset)}/{total}")
        if data.get("endOfRecords") or offset >= total:
            break
        time.sleep(0.05)

    df = pd.DataFrame(rows)
    if df.empty:
        print(f"Warning: no GBIF rows for {name}")
        df.to_parquet(cache, index=False)
        return df

    for col in ("decimalLongitude", "decimalLatitude"):
        df[col] = pd.to_numeric(df[col], errors="coerce")
    df = df[
        df["decimalLongitude"].between(-180, 180, inclusive="both")
        & df["decimalLatitude"].between(-90, 90, inclusive="both")
    ]

    if LIMIT_STUDY_BBOX:
        df = df[
            df["decimalLongitude"].between(STUDY_BBOX["xmin"], STUDY_BBOX["xmax"])
            & df["decimalLatitude"].between(STUDY_BBOX["ymin"], STUDY_BBOX["ymax"])
        ]
        print(f"After STUDY_BBOX: {len(df)} rows")

    df.to_parquet(cache, index=False)
    if part.exists():
        part.unlink()
    print(f"Cached {len(df)} rows -> {cache}")
    return df


def snap05(x: float) -> float:
    return round(x / GRID_RES) * GRID_RES


def unique_snapped_coords(lons: Iterable[float], lats: Iterable[float]) -> List[Tuple[float, float]]:
    cells = {(snap05(lon), snap05(lat)) for lon, lat in zip(lons, lats)}
    return sorted(cells)


def erddap_bbox_lookup(
    dataset_id: str,
    var: str,
    lon_min: float,
    lon_max: float,
    lat_min: float,
    lat_max: float,
) -> Dict[Tuple[float, float], float]:
    url = (
        f"{ERDDAP}/{dataset_id}.csv?"
        f"{var}[(2000-01-01T00:00:00Z)][({lat_min}):1:({lat_max})][({lon_min}):1:({lon_max})]"
    )
    print(
        f"  ERDDAP {dataset_id} lon[{lon_min:.1f},{lon_max:.1f}] "
        f"lat[{lat_min:.1f},{lat_max:.1f}]"
    )
    table = pd.read_csv(url, timeout=240)
    table = table[table["latitude"] != "degrees_north"]

    lookup: Dict[Tuple[float, float], float] = {}
    for _, row in table.iterrows():
        try:
            lon = float(row["longitude"])
            lat = float(row["latitude"])
            val = float(row[var])
        except (TypeError, ValueError):
            continue
        lookup[(snap05(lon), snap05(lat))] = val
    return lookup


def erddap_layer_map(
    dataset_id: str,
    var: str,
    cells: List[Tuple[float, float]],
    lon_tile: float = 45.0,
) -> Dict[Tuple[float, float], float]:
    if not cells:
        return {}

    lons = [c[0] for c in cells]
    lats = [c[1] for c in cells]
    lat_min, lat_max = min(lats), max(lats)
    lon_min, lon_max = min(lons), max(lons)
    pad = 0.15

    merged: Dict[Tuple[float, float], float] = {}
    lon = math.floor((lon_min - pad) / lon_tile) * lon_tile
    while lon <= lon_max + pad:
        band_lon_min = max(-180.0, lon)
        band_lon_max = min(180.0, lon + lon_tile)
        merged.update(
            erddap_bbox_lookup(
                dataset_id,
                var,
                band_lon_min,
                band_lon_max,
                max(-90.0, lat_min - pad),
                min(90.0, lat_max + pad),
            )
        )
        lon += lon_tile
    return merged


def attach_biooracle(df: pd.DataFrame) -> pd.DataFrame:
    if df.empty:
        return df

    cells = unique_snapped_coords(df["decimalLongitude"], df["decimalLatitude"])
    print(f"Unique Bio-ORACLE cells (0.05°): {len(cells)}")

    lon_snap = df["decimalLongitude"].map(snap05)
    lat_snap = df["decimalLatitude"].map(snap05)
    cell_keys = list(zip(lon_snap, lat_snap))

    # Tile by latitude bands to keep ERDDAP responses manageable
    lat_bands: List[Tuple[float, float]] = []
    lat_min = min(c[1] for c in cells)
    lat_max = max(c[1] for c in cells)
    step = 15.0
    y = math.floor(lat_min / step) * step
    while y <= lat_max:
        lat_bands.append((y, min(90.0, y + step)))
        y += step

    for out_name, (ds, var) in BIOORACLE_LAYERS.items():
        print(f"Bio-ORACLE layer: {out_name}")
        merged: Dict[Tuple[float, float], float] = {}
        for ymin, ymax in lat_bands:
            band_cells = [(lon, lat) for lon, lat in cells if ymin <= lat <= ymax]
            if not band_cells:
                continue
            merged.update(erddap_layer_map(ds, var, band_cells))
        df[out_name] = [merged.get(k) for k in cell_keys]
    return df


def main() -> None:
    frames = [fetch_gbif_species(sp) for sp in SPECIES]
    combined = pd.concat(frames, ignore_index=True)
    print(f"Combined GBIF rows: {len(combined)}")

    enriched = attach_biooracle(combined)
    OUT_CSV.parent.mkdir(parents=True, exist_ok=True)
    enriched.to_csv(OUT_CSV, index=False)
    print(f"Wrote {len(enriched)} rows -> {OUT_CSV}")
    print(enriched.groupby("focus_species").size().sort_values(ascending=False))


if __name__ == "__main__":
    main()