#!/usr/bin/env python3
"""Fetch all GBIF Actinopterygii in Mediterranean bbox with depth (API depth filter).

GBIF occurrence search is capped at offset+limit <= 100,000 per query, so the Med
bbox is fetched as recursively subdivided lat/lon tiles.
"""

from __future__ import annotations

import json
import math
import time
import urllib.parse
import urllib.request
from pathlib import Path

import pandas as pd

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / "data" / "processed" / "gbif_med_fish_depth_occurrences.parquet"
CHUNK_DIR = ROOT / "data" / "processed" / "gbif_med_fish_depth_chunks"
PROGRESS = CHUNK_DIR / "progress.json"
SUMMARY_PATH = ROOT / "outputs" / "reports" / "gbif_mediterranean_depth_full_summary.csv"

MED = dict(xmin=-6, xmax=37, ymin=30, ymax=46)
API = "https://api.gbif.org/v1/occurrence/search"
PAGE = 300
FLUSH_ROWS = 60_000
MAX_TILE_COUNT = 95_000  # subdivide before hitting the 100k paging cap
MAX_OFFSET = 99_700  # offset + PAGE must stay <= 100_000


def http_json(url: str, timeout: int = 120, retries: int = 8) -> dict:
    last = None
    for attempt in range(retries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "masters-sdm/1.0"})
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                return json.loads(resp.read().decode("utf-8"))
        except Exception as exc:
            last = exc
            time.sleep(min(60.0, 2.0**attempt))
    raise RuntimeError(f"Failed: {url}") from last


def box_key(box: dict) -> str:
    return (
        f"{box['xmin']:.4f}_{box['xmax']:.4f}_"
        f"{box['ymin']:.4f}_{box['ymax']:.4f}"
    )


def build_url(offset: int, box: dict) -> str:
    params = {
        "class": "Actinopterygii",
        "decimalLatitude": f"{box['ymin']},{box['ymax']}",
        "decimalLongitude": f"{box['xmin']},{box['xmax']}",
        "hasCoordinate": "true",
        "depth": "1,5000",
        "limit": PAGE,
        "offset": offset,
    }
    return API + "?" + urllib.parse.urlencode(params)


def count_box(box: dict) -> int:
    return int(http_json(build_url(0, box))["count"])


def subdivide(box: dict) -> list[dict]:
    lon_mid = (box["xmin"] + box["xmax"]) / 2.0
    lat_mid = (box["ymin"] + box["ymax"]) / 2.0
    if (box["xmax"] - box["xmin"]) >= (box["ymax"] - box["ymin"]):
        left = dict(box, xmax=lon_mid)
        right = dict(box, xmin=lon_mid)
        return [left, right]
    lower = dict(box, ymax=lat_mid)
    upper = dict(box, ymin=lat_mid)
    return [lower, upper]


def depth_m(rec: dict) -> float | None:
    for k in ("depth", "minimumDepthInMeters", "maximumDepthInMeters"):
        v = rec.get(k)
        if v is None or v == "":
            continue
        try:
            x = float(v)
            if math.isfinite(x) and x > 0:
                return x
        except (TypeError, ValueError):
            pass
    try:
        a, b = rec.get("minimumDepthInMeters"), rec.get("maximumDepthInMeters")
        if a is not None and b is not None:
            return (float(a) + float(b)) / 2.0
    except (TypeError, ValueError):
        pass
    return None


def var_safe(s: pd.Series) -> float:
    s = pd.to_numeric(s, errors="coerce").dropna()
    return float(s.var(ddof=1)) if len(s) >= 2 else float("nan")


def flush_chunk(rows: list, chunk_idx: int) -> int:
    if not rows:
        return chunk_idx
    CHUNK_DIR.mkdir(parents=True, exist_ok=True)
    path = CHUNK_DIR / f"part_{chunk_idx:05d}.parquet"
    pd.DataFrame(rows).to_parquet(path, index=False)
    rows.clear()
    return chunk_idx + 1


def load_state() -> dict:
    default = {
        "api_total_full_med": None,
        "rows_total": 0,
        "tiles_done": [],
        "tile_queue": [MED],
        "chunk_idx": len(list(CHUNK_DIR.glob("part_*.parquet"))) if CHUNK_DIR.exists() else 0,
    }
    if not PROGRESS.exists():
        return default
    try:
        with open(PROGRESS, encoding="utf-8") as f:
            state = json.load(f)
    except (OSError, json.JSONDecodeError):
        return default
    # Reset single-offset progress from an older script version
    if "next_offset" in state and "tile_queue" not in state:
        return default
    for k, v in default.items():
        state.setdefault(k, v)
    if not state.get("tile_queue"):
        state["tile_queue"] = [MED]
    return state


def save_state(state: dict) -> None:
    CHUNK_DIR.mkdir(parents=True, exist_ok=True)
    with open(PROGRESS, "w", encoding="utf-8") as f:
        json.dump(state, f, indent=0)


def rows_from_results(results: list, box: dict) -> list[dict]:
    rows = []
    for r in results:
        lat, lon = r.get("decimalLatitude"), r.get("decimalLongitude")
        dep = depth_m(r)
        if dep is None:
            continue
        try:
            lat, lon = float(lat), float(lon)
        except (TypeError, ValueError):
            continue
        if not (
            MED["ymin"] <= lat <= MED["ymax"]
            and MED["xmin"] <= lon <= MED["xmax"]
        ):
            continue
        if not (
            box["ymin"] <= lat <= box["ymax"] and box["xmin"] <= lon <= box["xmax"]
        ):
            continue
        rows.append(
            {
                "scientificName": r.get("species") or r.get("scientificName") or "",
                "decimalLatitude": lat,
                "decimalLongitude": lon,
                "depth": dep,
                "gbifKey": r.get("key"),
            }
        )
    return rows


def fetch_tile(box: dict, state: dict, buffer: list, t0: float) -> list:
    key = box_key(box)
    if key in state["tiles_done"]:
        return buffer

    n = count_box(box)
    if n > MAX_TILE_COUNT:
        subs = subdivide(box)
        print(f"  tile {key} count={n} -> subdivide")
        state["tile_queue"] = subs + state["tile_queue"]
        save_state(state)
        time.sleep(0.08)
        return buffer

    if n == 0:
        state["tiles_done"].append(key)
        save_state(state)
        return buffer

    offset = 0
    cap = min(n, MAX_OFFSET + PAGE)
    tile_buf: list = []
    while offset < cap:
        data = http_json(build_url(offset, box))
        results = data.get("results") or []
        if not results:
            break
        tile_buf.extend(rows_from_results(results, box))
        offset += PAGE
        if offset % 3000 == 0:
            elapsed = (time.time() - t0) / 60.0
            print(
                f"  tile {key} offset {offset}/{cap} | "
                f"rows ~{state['rows_total'] + len(buffer) + len(tile_buf)} | {elapsed:.1f} min"
            )
        time.sleep(0.12)
        if len(results) < PAGE:
            break

    if n > cap:
        print(f"WARNING: tile {key} truncated at API paging cap ({cap} < {n})")

    buffer.extend(tile_buf)
    if len(buffer) >= FLUSH_ROWS:
        state["rows_total"] += len(buffer)
        state["chunk_idx"] = flush_chunk(buffer, state["chunk_idx"])
        buffer.clear()

    state["tiles_done"].append(key)
    save_state(state)
    print(f"  done tile {key} (api={n}) | tiles {len(state['tiles_done'])}")
    return buffer


def main() -> None:
    state = load_state()
    if state["api_total_full_med"] is None:
        state["api_total_full_med"] = count_box(MED)
        save_state(state)
    total = int(state["api_total_full_med"])
    print(f"GBIF Mediterranean Actinopterygii with depth (API filter): {total}")
    print(f"Tiles done: {len(state['tiles_done'])}; queue: {len(state['tile_queue'])}")

    buffer: list = []
    t0 = time.time()

    while state["tile_queue"]:
        box = state["tile_queue"].pop(0)
        buffer = fetch_tile(box, state, buffer, t0)

    if buffer:
        state["rows_total"] += len(buffer)
        state["chunk_idx"] = flush_chunk(buffer, state["chunk_idx"])
        save_state(state)

    parts = sorted(CHUNK_DIR.glob("part_*.parquet"))
    if not parts:
        print("No records.")
        return

    df = pd.concat([pd.read_parquet(p) for p in parts], ignore_index=True)
    df = df.drop_duplicates(subset=["gbifKey"], keep="first")
    CACHE.parent.mkdir(parents=True, exist_ok=True)
    df.to_parquet(CACHE, index=False)
    print(f"Wrote {len(df)} unique rows -> {CACHE}")

    summary_row = {
        "dataset": "GBIF",
        "scope": "Mediterranean bbox; class=Actinopterygii; depth 1-5000m (GBIF API, tiled)",
        "n_obs_with_depth": len(df),
        "n_species": df["scientificName"].nunique(),
        "var_latitude": var_safe(df["decimalLatitude"]),
        "var_longitude": var_safe(df["decimalLongitude"]),
        "var_location": var_safe(df["decimalLatitude"]) + var_safe(df["decimalLongitude"]),
        "var_depth": var_safe(df["depth"]),
        "gbif_api_total_matching": total,
        "n_tiles_fetched": len(state["tiles_done"]),
    }
    SUMMARY_PATH.parent.mkdir(parents=True, exist_ok=True)
    pd.DataFrame([summary_row]).to_csv(SUMMARY_PATH, index=False)

    top20 = (
        df.groupby("scientificName", as_index=False)
        .agg(
            n_obs_with_depth=("depth", "size"),
            var_latitude=("decimalLatitude", var_safe),
            var_longitude=("decimalLongitude", var_safe),
            var_depth=("depth", var_safe),
        )
        .assign(var_location=lambda x: x["var_latitude"] + x["var_longitude"])
        .sort_values("n_obs_with_depth", ascending=False)
        .head(20)
        .reset_index(drop=True)
    )
    top20.insert(0, "rank", range(1, len(top20) + 1))
    top20_path = ROOT / "outputs" / "reports" / "gbif_mediterranean_top20_species_depth.csv"
    top20.to_csv(top20_path, index=False)
    print(summary_row)
    print(top20[["scientificName", "n_obs_with_depth"]].to_string(index=False))


if __name__ == "__main__":
    main()