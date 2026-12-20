#!/usr/bin/env python3
"""GBIF Mediterranean Actinopterygii: occurrences with depth — count + summary CSV."""

from __future__ import annotations

import json
import math
import time
import urllib.parse
import urllib.request
from pathlib import Path

import pandas as pd

ROOT = Path(__file__).resolve().parents[1]
OUT_SUMMARY = ROOT / "outputs" / "reports" / "gbif_mediterranean_depth_summary.csv"
OUT_TOP20 = ROOT / "outputs" / "reports" / "gbif_mediterranean_top20_species_depth.csv"
CACHE = ROOT / "data" / "processed" / "gbif_med_fish_depth_occurrences.parquet"

MED = dict(xmin=-6, xmax=37, ymin=30, ymax=46)
API = "https://api.gbif.org/v1/occurrence/search"

# Actinopterygii (ray-finned fish) — backbone key
ACTINO_TAXON_KEY = 5  # GBIF root actinopterygii - verify
# class Actinopterygii key is typically 204428 on GBIF backbone


def http_get(url: str, timeout: int = 120) -> dict:
    req = urllib.request.Request(url, headers={"User-Agent": "masters-sdm/1.0 (educational)"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8"))


def occ_count() -> int:
    params = {
        "taxonKey": "204428",
        "decimalLatitude": f"{MED['ymin']},{MED['ymax']}",
        "decimalLongitude": f"{MED['xmin']},{MED['xmax']}",
        "hasCoordinate": "true",
        "limit": 0,
    }
    url = API + "?" + urllib.parse.urlencode(params)
    return int(http_get(url)["count"])


def depth_from_rec(r: dict) -> float | None:
    for k in ("depth", "minimumDepthInMeters", "maximumDepthInMeters"):
        v = r.get(k)
        if v is None or v == "":
            continue
        try:
            fv = float(v)
            if math.isfinite(fv) and fv > 0:
                return fv
        except (TypeError, ValueError):
            pass
    dmin = r.get("minimumDepthInMeters")
    dmax = r.get("maximumDepthInMeters")
    try:
        if dmin is not None and dmax is not None:
            return (float(dmin) + float(dmax)) / 2.0
    except (TypeError, ValueError):
        pass
    return None


def fetch_page(offset: int, limit: int = 300) -> list[dict]:
    params = {
        "taxonKey": "204428",
        "decimalLatitude": f"{MED['ymin']},{MED['ymax']}",
        "decimalLongitude": f"{MED['xmin']},{MED['xmax']}",
        "hasCoordinate": "true",
        "limit": limit,
        "offset": offset,
    }
    url = API + "?" + urllib.parse.urlencode(params)
    data = http_get(url)
    return data.get("results") or []


def var_safe(s: pd.Series) -> float:
    s = pd.to_numeric(s, errors="coerce").dropna()
    if len(s) < 2:
        return float("nan")
    return float(s.var(ddof=1))


def main() -> None:
    OUT_SUMMARY.parent.mkdir(parents=True, exist_ok=True)
    total = occ_count()
    print(f"GBIF Actinopterygii in Med bbox (all, with coords): {total}")

  # Paginate until we have enough for summary OR cap for runtime
    max_fetch = min(total, 100_000)  # cap 100k for first pass; user may want full download
    print(f"Fetching up to {max_fetch} records for depth stats...")

    rows: list[dict] = []
    offset = 0
    page = 300
    while offset < max_fetch:
        batch = fetch_page(offset, page)
        if not batch:
            break
        for r in batch:
            lat = r.get("decimalLatitude")
            lon = r.get("decimalLongitude")
            dep = depth_from_rec(r)
            if dep is None:
                continue
            if lat is None or lon is None:
                continue
            try:
                lat, lon = float(lat), float(lon)
            except (TypeError, ValueError):
                continue
            if not (MED["ymin"] <= lat <= MED["ymax"] and MED["xmin"] <= lon <= MED["xmax"]):
                continue
            name = r.get("species") or r.get("scientificName") or ""
            rows.append(
                dict(
                    scientificName=str(name),
                    decimalLatitude=lat,
                    decimalLongitude=lon,
                    depth=dep,
                )
            )
        offset += page
        if offset % 3000 == 0:
            print(f"  offset {offset}, depth rows {len(rows)}")
        time.sleep(0.15)
        if len(batch) < page:
            break

    df = pd.DataFrame(rows)
    if df.empty:
        print("No depth records in sample.")
        return

    df.to_parquet(CACHE, index=False)
    print(f"Cached {len(df)} depth rows -> {CACHE}")

    summary = pd.DataFrame(
        [
            dict(
                dataset="GBIF",
                row_type="dataset_summary",
                rank=pd.NA,
                scientificName=pd.NA,
                n_obs_with_depth=len(df),
                n_species=df["scientificName"].nunique(),
                var_latitude=var_safe(df["decimalLatitude"]),
                var_longitude=var_safe(df["decimalLongitude"]),
                var_location=var_safe(df["decimalLatitude"]) + var_safe(df["decimalLongitude"]),
                var_depth=var_safe(df["depth"]),
                note=f"Sample/cap: fetched offsets 0-{offset}; total GBIF in bbox={total}",
            )
        ]
    )
    summary.to_csv(OUT_SUMMARY, index=False)

    top20 = (
        df.groupby("scientificName")
        .agg(
            n_obs_with_depth=("depth", "size"),
            var_latitude=("decimalLatitude", var_safe),
            var_longitude=("decimalLongitude", var_safe),
            var_depth=("depth", var_safe),
        )
        .reset_index()
    )
    top20["var_location"] = top20["var_latitude"] + top20["var_longitude"]
    top20 = top20.sort_values("n_obs_with_depth", ascending=False).head(20)
    top20.insert(0, "rank", range(1, len(top20) + 1))
    top20.to_csv(OUT_TOP20, index=False)
    print(top20[["scientificName", "n_obs_with_depth"]].to_string(index=False))


if __name__ == "__main__":
    main()