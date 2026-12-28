#!/usr/bin/env python3
"""Fetch OBIS presence–absence tables (PA only) for Mediterranean DATASET_SPECIES.

Defensible absences: OBIS records with ``absence: true`` (paired ``occurrenceStatus: absent``).
Presences: ``absence: false`` with coordinates in the Med bbox.

We do **not** use ``occurrencestatus=absent`` as a query filter (OBIS API returns full totals).
We do **not** infer absences from PO-style background or from ``individualCount`` alone.

Caches: ``data/raw/obis/<Species_slug>_pa.parquet`` (presence 0/1).
Species list: ``DATASET_SPECIES`` in ``R/config.R`` (or ``R/download_obis.R``).

Usage:
  py -3 scripts/fetch_obis_med_3species.py
  py -3 scripts/fetch_obis_med_3species.py --species "Boops boops"
"""

from __future__ import annotations

import argparse
import json
import time
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any, Optional

import pandas as pd

ROOT = Path(__file__).resolve().parents[1]
RAW_DIR = ROOT / "data" / "raw" / "obis"

def dataset_species_from_config() -> list[str]:
    cfg = ROOT / "R" / "config.R"
    text = cfg.read_text(encoding="utf-8")
    import re

    def names_in_block(var: str) -> list[str]:
        m = re.search(rf"{var}\s*<-\s*c\((.*?)\)", text, re.DOTALL)
        if not m:
            return []
        return re.findall(r'"([^"]+)"', m.group(1))

    csv_path = ROOT / "outputs" / "reports" / "species_over_30.csv"
    if csv_path.exists():
        df = pd.read_csv(csv_path)
        if "species" in df.columns and len(df):
            return [str(x) for x in df["species"].tolist()]
    dem = names_in_block("DATASET_SPECIES_DEMERSAL")
    pel = names_in_block("DATASET_SPECIES_PELAGIC")
    if dem or pel:
        return dem + pel
    m = re.search(r"DATASET_SPECIES\s*<-\s*c\((.*?)\)", text, re.DOTALL)
    if m:
        names = re.findall(r'"([^"]+)"', m.group(1))
        if names:
            return names
    raise RuntimeError(f"Could not parse study species from {cfg}")


DEFAULT_SPECIES = dataset_species_from_config()

STUDY_BBOX = dict(xmin=-6, xmax=37, ymin=30, ymax=46)
MED_POLYGON = "POLYGON((-6 30,37 30,37 46,-6 46,-6 30))"

OBIS_FIELDS = [
    "id",
    "occurrenceID",
    "scientificName",
    "decimalLongitude",
    "decimalLatitude",
    "year",
    "date_mid",
    "basisOfRecord",
    "dataset_id",
    "occurrenceStatus",
    "absence",
    "individualCount",
    "institutionCode",
    "marine",
    "dropped",
]

PAGE_SIZE = 1000
# Cap per class when API total is huge (Diplodus-scale); matches SDM MAX_RECORDS spirit.
MAX_ROWS_PER_CLASS = 12_000
OBIS_BASE = "https://api.obis.org/v3/occurrence"


def http_json(url: str, timeout: int = 120, retries: int = 6) -> dict[str, Any]:
    last_err: Optional[Exception] = None
    for attempt in range(retries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "masters-sdm-obis-pa/1.0"})
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                return json.loads(resp.read().decode("utf-8"))
        except Exception as exc:
            last_err = exc
            wait = min(60.0, 2.0**attempt)
            print(f"  request failed ({attempt + 1}/{retries}): {exc}; sleep {wait:.0f}s")
            time.sleep(wait)
    raise RuntimeError(f"HTTP failed after {retries} tries: {url}") from last_err


def normalize_row(row: dict[str, Any], focus_species: str, presence: int) -> dict[str, Any]:
    out = {k: row.get(k) for k in OBIS_FIELDS}
    out["focus_species"] = focus_species
    out["presence"] = presence
    out["decimalLongitude"] = (
        float(row["decimalLongitude"]) if row.get("decimalLongitude") is not None else None
    )
    out["decimalLatitude"] = (
        float(row["decimalLatitude"]) if row.get("decimalLatitude") is not None else None
    )
    return out


def fetch_side(
    scientific_name: str,
    *,
    absence_flag: str,
    presence: int,
) -> pd.DataFrame:
    rows: list[dict[str, Any]] = []
    skip = 0
    total: Optional[int] = None
    label = "abs" if presence == 0 else "pres"
    while True:
        params: dict[str, Any] = {
            "scientificname": scientific_name,
            "geometry": MED_POLYGON,
            "absence": absence_flag,
            "size": PAGE_SIZE,
            "skip": skip,
        }
        url = OBIS_BASE + "?" + urllib.parse.urlencode(params)
        payload = http_json(url)
        if total is None:
            total = int(payload.get("total", 0))
            print(f"  {label}: API total={total}")
        batch = payload.get("results") or []
        if not batch:
            break
        for row in batch:
            if row.get("dropped"):
                continue
            lon, lat = row.get("decimalLongitude"), row.get("decimalLatitude")
            if lon is None or lat is None:
                continue
            if presence == 0 and not row.get("absence"):
                continue
            if presence == 1 and row.get("absence"):
                continue
            rows.append(normalize_row(row, scientific_name, presence))
        skip += len(batch)
        if len(rows) >= MAX_ROWS_PER_CLASS:
            print(f"  {label}: cap reached ({MAX_ROWS_PER_CLASS})")
            break
        # OBIS may return full pages past ``total``; stop once offset reaches reported total.
        if not batch or skip >= total:
            break
        time.sleep(0.25)
    df = pd.DataFrame(rows)
    if len(df) and "id" in df.columns:
        df = df.drop_duplicates(subset=["id"], keep="first")
    if total is not None and len(df) > total:
        df = df.iloc[:total].copy()
    return df


def clip_bbox(df: pd.DataFrame) -> pd.DataFrame:
    m = (
        df["decimalLongitude"].between(STUDY_BBOX["xmin"], STUDY_BBOX["xmax"])
        & df["decimalLatitude"].between(STUDY_BBOX["ymin"], STUDY_BBOX["ymax"])
    )
    return df.loc[m].copy()


def fetch_pa_species(scientific_name: str, *, force: bool = False) -> pd.DataFrame:
    RAW_DIR.mkdir(parents=True, exist_ok=True)
    slug = scientific_name.replace(" ", "_")
    cache = RAW_DIR / f"{slug}_pa.parquet"
    if cache.exists() and not force:
        print(f"Using cached {cache}")
        return pd.read_parquet(cache)

    print(f"Fetching OBIS PA: {scientific_name}")
    pres = fetch_side(scientific_name, absence_flag="false", presence=1)
    abs_df = fetch_side(scientific_name, absence_flag="true", presence=0)
    df = pd.concat([pres, abs_df], ignore_index=True)
    df = clip_bbox(df)
    df.to_parquet(cache, index=False)
    print(
        f"Wrote {cache} | pres={int((df.presence == 1).sum())} "
        f"abs={int((df.presence == 0).sum())}"
    )
    return df


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--species", action="append")
    parser.add_argument("--force", action="store_true")
    args = parser.parse_args()
    for sp in args.species or DEFAULT_SPECIES:
        fetch_pa_species(sp, force=args.force)


if __name__ == "__main__":
    main()