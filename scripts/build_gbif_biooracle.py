#!/usr/bin/env python3
"""Live GBIF occurrence search + Bio-ORACLE v3 (uncleaned; not Singer & Owens)."""

from __future__ import annotations

import json
import math
import os
import time
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Dict, List, Optional, Set, Tuple

import pandas as pd

ROOT = Path(__file__).resolve().parents[1]

SPECIES = ["Boops boops", "Sparus aurata", "Mullus surmuletus"]
MAX_RUNTIME_SEC = int(os.environ.get("GBIF_BUILD_MAX_SEC", "3600"))
ENV_RESERVE_SEC = 600  # keep ~10 min for Bio-ORACLE within the hour

GBIF_FIELDS = [
    "key", "datasetKey", "occurrenceID", "scientificName", "taxonKey",
    "decimalLongitude", "decimalLatitude", "coordinateUncertaintyInMeters",
    "depth", "minimumDepthInMeters", "maximumDepthInMeters",
    "eventDate", "year", "month", "day",
    "basisOfRecord", "individualCount", "occurrenceStatus",
    "institutionCode", "catalogNumber", "locality", "country", "countryCode",
    "stateProvince", "waterBody", "license", "datasetName",
]
RAW_DIR = ROOT / "data" / "raw" / "gbif"
OUT_CSV = ROOT / "data" / "processed" / "gbif_raw_biooracle_3species.csv"
OUT_GBIF_ONLY = ROOT / "data" / "processed" / "gbif_raw_3species.parquet"

LIMIT_STUDY_BBOX = False
STUDY_BBOX = dict(xmin=-6, xmax=37, ymin=30, ymax=46)

# Legacy ERDDAP extract: temperature only. Salinity, nitrate, chlorophyll removed;
# nppv + CMEMS thetao come from R/download_copernicus.R (see docs/copernicus-sdm-predictors.md).
BIOORACLE_LAYERS = {
    "biooracle_thetao_mean_c": ("thetao_baseline_2000_2019_depthsurf", "thetao_mean"),
}
ERDDAP = "https://erddap.bio-oracle.org/erddap/griddap"
GRID_RES = 0.05
TILE_DEG = 10.0


def http_json(url: str, timeout: int = 90, retries: int = 4) -> dict:
    last_err: Optional[Exception] = None
    for attempt in range(retries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "masters-sdm/1.0"})
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                return json.loads(resp.read().decode("utf-8"))
        except Exception as exc:
            last_err = exc
            time.sleep(min(30.0, 1.5**attempt))
    raise RuntimeError(f"HTTP failed: {url}") from last_err


def _finalize_df(rows: List[dict], name: str) -> pd.DataFrame:
    df = pd.DataFrame(rows)
    if df.empty:
        return df
    for col in ("decimalLongitude", "decimalLatitude"):
        df[col] = pd.to_numeric(df[col], errors="coerce")
    df = df.dropna(subset=["decimalLongitude", "decimalLatitude"])
    if LIMIT_STUDY_BBOX:
        df = df[
            df["decimalLongitude"].between(STUDY_BBOX["xmin"], STUDY_BBOX["xmax"])
            & df["decimalLatitude"].between(STUDY_BBOX["ymin"], STUDY_BBOX["ymax"])
        ]
    df["focus_species"] = name
    df["data_source"] = "GBIF_occurrence_search"
    return df


def fetch_gbif_species(name: str, gbif_deadline: float) -> Tuple[pd.DataFrame, bool]:
    """Returns (dataframe, fully_downloaded)."""
    RAW_DIR.mkdir(parents=True, exist_ok=True)
    cache = RAW_DIR / f"{name.replace(' ', '_')}.parquet"
    part = RAW_DIR / f"{name.replace(' ', '_')}_partial.parquet"

    if cache.exists():
        print(f"Cache hit: {cache}")
        return pd.read_parquet(cache), True

    rows: List[dict] = []
    offset = 0
    page = 300
    total: Optional[int] = None
    complete = False

    if part.exists():
        rows = pd.read_parquet(part).to_dict(orient="records")
        offset = len(rows)
        print(f"Resume {name} @ {offset}")

    base = "https://api.gbif.org/v1/occurrence/search"
    fields = ",".join(GBIF_FIELDS)

    while time.monotonic() < gbif_deadline:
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
            total = int(data["count"])
            print(f"{name}: {total} available on GBIF")

        batch = data.get("results", [])
        if not batch:
            break
        for rec in batch:
            rec["focus_species"] = name
            rec["data_source"] = "GBIF_occurrence_search"
        rows.extend(batch)
        offset += len(batch)
        if offset % 1500 < page or data.get("endOfRecords"):
            pd.DataFrame(rows).to_parquet(part, index=False)
            print(f"  {name}: {offset}/{total}")
        if data.get("endOfRecords") or offset >= total:
            complete = True
            break
        time.sleep(0.04)
    else:
        print(f"GBIF time budget reached for {name} at {offset} records (saving partial)")

    df = _finalize_df(rows, name)
    if df.empty:
        return df, False

    pd.DataFrame(rows).to_parquet(part, index=False)
    if complete:
        df.to_parquet(cache, index=False)
        part.unlink(missing_ok=True)
        print(f"Complete: {len(df)} -> {cache}")
    else:
        snapshot = RAW_DIR / f"{name.replace(' ', '_')}_snapshot.parquet"
        df.to_parquet(snapshot, index=False)
        print(f"Partial snapshot: {len(df)} -> {snapshot}")
    return df, complete


def snap05(x: float) -> float:
    return round(x / GRID_RES) * GRID_RES


def tile_index(v: float, size: float = TILE_DEG) -> int:
    return int(math.floor(v / size))


def erddap_bbox(
    dataset_id: str, var: str, lon0: float, lat0: float, size: float = TILE_DEG
) -> Dict[Tuple[float, float], float]:
    lon1 = min(180.0, lon0 + size)
    lat1 = min(90.0, lat0 + size)
    url = (
        f"{ERDDAP}/{dataset_id}.csv?"
        f"{var}[(2000-01-01T00:00:00Z)][({lat0}):1:({lat1})][({lon0}):1:({lon1})]"
    )
    print(f"    tile lon[{lon0:.0f},{lon1:.0f}] lat[{lat0:.0f},{lat1:.0f}]")
    table = pd.read_csv(url)
    table = table[table["latitude"] != "degrees_north"]
    out: Dict[Tuple[float, float], float] = {}
    for _, row in table.iterrows():
        try:
            out[(snap05(float(row["longitude"])), snap05(float(row["latitude"])))] = float(row[var])
        except (TypeError, ValueError):
            continue
    return out


def attach_biooracle(df: pd.DataFrame, final_deadline: float) -> pd.DataFrame:
    if df.empty:
        return df
    cells: Set[Tuple[float, float]] = set(
        zip(df["decimalLongitude"].map(snap05), df["decimalLatitude"].map(snap05))
    )
    needed_tiles: Set[Tuple[int, int]] = set()
    for lon, lat in cells:
        needed_tiles.add((tile_index(lon), tile_index(lat)))

    print(f"Rows {len(df)}, unique cells {len(cells)}, tiles {len(needed_tiles)}")

    for out_name, (ds, var) in BIOORACLE_LAYERS.items():
        if time.monotonic() >= final_deadline:
            print("Time limit: skipping remaining Bio-ORACLE layers")
            break
        print(f"Bio-ORACLE: {out_name}")
        merged: Dict[Tuple[float, float], float] = {}
        for ix, iy in sorted(needed_tiles):
            if time.monotonic() >= final_deadline:
                print("Time limit mid-layer; using partial env values")
                break
            lon0 = ix * TILE_DEG
            lat0 = iy * TILE_DEG
            merged.update(erddap_bbox(ds, var, lon0, lat0))
        keys = list(zip(df["decimalLongitude"].map(snap05), df["decimalLatitude"].map(snap05)))
        df[out_name] = [merged.get(k) for k in keys]
    return df


def main() -> None:
    t0 = time.monotonic()
    final_deadline = t0 + MAX_RUNTIME_SEC
    gbif_deadline = min(final_deadline, t0 + max(300, MAX_RUNTIME_SEC - ENV_RESERVE_SEC))

    print(f"Max runtime: {MAX_RUNTIME_SEC}s (~{MAX_RUNTIME_SEC / 60:.0f} min)")

    frames: List[pd.DataFrame] = []
    flags: List[str] = []
    for sp in SPECIES:
        if time.monotonic() >= gbif_deadline:
            print(f"Skipping {sp} — GBIF window ended")
            flags.append(f"{sp}:skipped")
            continue
        df, complete = fetch_gbif_species(sp, gbif_deadline)
        if not df.empty:
            frames.append(df)
        flags.append(f"{sp}:{'complete' if complete else 'partial'}")

    if not frames:
        print("No GBIF rows collected.")
        return

    combined = pd.concat(frames, ignore_index=True)
    combined["gbif_download_status"] = "; ".join(flags)
    combined["build_max_runtime_sec"] = MAX_RUNTIME_SEC

    OUT_GBIF_ONLY.parent.mkdir(parents=True, exist_ok=True)
    combined.to_parquet(OUT_GBIF_ONLY, index=False)
    print(f"GBIF parquet: {len(combined)} rows -> {OUT_GBIF_ONLY}")

    enriched = attach_biooracle(combined, final_deadline)
    enriched.to_csv(OUT_CSV, index=False)
    elapsed = time.monotonic() - t0
    print(f"Wrote {len(enriched)} rows -> {OUT_CSV} (elapsed {elapsed / 60:.1f} min)")
    print(enriched.groupby("focus_species").size())


if __name__ == "__main__":
    main()