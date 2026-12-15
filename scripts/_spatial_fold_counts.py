"""Permanent k=5 spatial-block CV division for Mediterranean SDM (EPSG:3035).

One fixed block→fold assignment per data source (GBIF, MEDITS, OBIS PA); all species in
a source share the same fold polygon for a given block. Points inherit fold_id
from their block. Greedy load balancing on total presences per block per source.

Outputs (repo):
  data/processed/spatial_cv_folds_gbif.csv
  data/processed/spatial_cv_folds_medits.csv
  data/processed/spatial_cv_blocks_gbif.geojson
  data/processed/spatial_cv_blocks_medits.geojson
  data/processed/spatial_cv_folds_obis.csv
  data/processed/spatial_cv_blocks_obis.geojson

Outputs (project store docs/ + media/):
  spatial-fold-counts.csv, spatial-fold-counts.md (per-species counts)
  spatial-cv-division.md
  spatial_cv_folds_gbif.png, spatial_cv_folds_medits.png, spatial_cv_folds_obis.png
"""
from __future__ import annotations

import json
import math
from pathlib import Path
import matplotlib.pyplot as plt
import pandas as pd
import pyproj
from matplotlib.patches import Patch
from shapely.geometry import Polygon, mapping, box
from shapely.ops import transform as shp_transform

PROJECT_ROOT = Path(r"C:/Users/omerb/Desktop/Master's")
PROCESSED = PROJECT_ROOT / "data/processed"
STORE_ROOT = Path(
    r"C:/Users/omerb/AppData/Local/Cursor/AgentStores/cursor_agent_stores"
    r"/bc-90874986-9bef-494a-b3e6-b5cc1b9c7cc0/files"
)
STORE_DOCS = STORE_ROOT / "docs"
STORE_MEDIA = STORE_ROOT / "media"

STUDY_BBOX = dict(xmin=-6, xmax=37, ymin=30, ymax=46)
BLOCK_WIDTH_M = 100_000.0
K_FOLDS = 5
CRS_WGS84 = "EPSG:4326"
CRS_METRIC = "EPSG:3035"

def dataset_species_from_config() -> list[str]:
    import re

    text = (PROJECT_ROOT / "R" / "config.R").read_text(encoding="utf-8")

    def names_in_block(var: str) -> list[str]:
        m = re.search(rf"{var}\s*<-\s*c\((.*?)\)", text, re.DOTALL)
        if not m:
            return []
        return re.findall(r'"([^"]+)"', m.group(1))

    dem = names_in_block("DATASET_SPECIES_DEMERSAL")
    pel = names_in_block("DATASET_SPECIES_PELAGIC")
    if dem or pel:
        return dem + pel
    m = re.search(r"DATASET_SPECIES\s*<-\s*c\((.*?)\)", text, re.DOTALL)
    if m:
        names = re.findall(r'"([^"]+)"', m.group(1))
        if names:
            return names
    raise RuntimeError("Could not parse study species from R/config.R")


SPECIES = dataset_species_from_config()

def gbif_parquet_path(species: str) -> Path | None:
    slug = species.replace(" ", "_")
    candidates = [
        PROJECT_ROOT / "data/raw/gbif" / f"{slug}.parquet",
        PROJECT_ROOT / "data/raw/gbif" / f"{slug}_partial.parquet",
    ]
    for p in candidates:
        if p.exists():
            return p
    return None

MEDITS_PATH = PROJECT_ROOT / "data/processed/medits_sdm_3species.csv"
OBIS_PA_GLOB = "data/raw/obis/*_pa.parquet"
ISRAEL_TRAWL_DIR = PROJECT_ROOT / "data/raw/israel_trawl"
ISRAEL_TRAWL_COORDS = ISRAEL_TRAWL_DIR / "israel_trawl_haul_coordinates.csv"
ISRAEL_TRAWL_WIDE = {
    "israel_trawl_day": ISRAEL_TRAWL_DIR / "tau_iolr_cm_day.csv",
    "israel_trawl_night": ISRAEL_TRAWL_DIR / "tau_iolr_cm_night.csv",
}
ISRAEL_EEZ = dict(xmin=32, xmax=36.5, ymin=31.2, ymax=34.9)
# Padding around georeferenced haul lon/lat for Israel trawl fold-map zoom (degrees).
ISRAEL_TRAWL_MAP_PADDING_DEG = 0.15
REPO_MEDIA = PROJECT_ROOT / "outputs/reports/media"


def obis_pa_paths() -> dict[str, Path]:
    out: dict[str, Path] = {}
    for species in SPECIES:
        slug = species.replace(" ", "_")
        p = PROJECT_ROOT / "data/raw/obis" / f"{slug}_pa.parquet"
        if p.exists():
            out[species] = p
    return out


TRANSFORMER_TO_METRIC = pyproj.Transformer.from_crs(
    CRS_WGS84, CRS_METRIC, always_xy=True
)
TRANSFORMER_TO_WGS84 = pyproj.Transformer.from_crs(
    CRS_METRIC, CRS_WGS84, always_xy=True
)

FOLD_COLORS = {
    1: "#e41a1c",
    2: "#377eb8",
    3: "#4daf4a",
    4: "#984ea3",
    5: "#ff7f00",
}


def clip_bbox(df: pd.DataFrame, lon_col: str, lat_col: str) -> pd.DataFrame:
    m = (
        df[lon_col].between(STUDY_BBOX["xmin"], STUDY_BBOX["xmax"])
        & df[lat_col].between(STUDY_BBOX["ymin"], STUDY_BBOX["ymax"])
    )
    return df.loc[m].copy()


def add_blocks(df: pd.DataFrame, lon_col: str, lat_col: str) -> pd.DataFrame:
    x, y = TRANSFORMER_TO_METRIC.transform(
        df[lon_col].astype(float), df[lat_col].astype(float)
    )
    out = df.copy()
    out["x_m"] = x
    out["y_m"] = y
    out["block_ix"] = (out["x_m"] // BLOCK_WIDTH_M).astype(int)
    out["block_iy"] = (out["y_m"] // BLOCK_WIDTH_M).astype(int)
    out["block_id"] = (
        out["block_ix"].astype(str) + "_" + out["block_iy"].astype(str)
    )
    return out


def assign_folds_greedy(block_counts: pd.Series, k: int = K_FOLDS) -> dict[str, int]:
    """Assign spatial blocks to folds balancing presence totals (1-indexed fold_id)."""
    fold_loads = [0] * k
    block_to_fold: dict[str, int] = {}
    for block_id, count in block_counts.sort_values(ascending=False).items():
        fold = min(range(k), key=lambda i: fold_loads[i])
        block_to_fold[block_id] = fold + 1
        fold_loads[fold] += int(count)
    return block_to_fold


def parse_block_id(block_id: str) -> tuple[int, int]:
    ix_s, iy_s = block_id.split("_", 1)
    return int(ix_s), int(iy_s)


def block_polygon_metric(block_id: str) -> Polygon:
    ix, iy = parse_block_id(block_id)
    return box(
        ix * BLOCK_WIDTH_M,
        iy * BLOCK_WIDTH_M,
        (ix + 1) * BLOCK_WIDTH_M,
        (iy + 1) * BLOCK_WIDTH_M,
    )


def reproject_polygon(poly: Polygon) -> Polygon:
    return shp_transform(TRANSFORMER_TO_WGS84.transform, poly)


def blocks_to_geojson(
    block_to_fold: dict[str, int], use_wgs84: bool = True
) -> dict:
    crs_name = CRS_WGS84 if use_wgs84 else CRS_METRIC
    features = []
    for block_id, fold_id in sorted(block_to_fold.items()):
        poly = block_polygon_metric(block_id)
        if use_wgs84:
            poly = reproject_polygon(poly)
            crs_name = CRS_WGS84
        else:
            crs_name = CRS_METRIC
        features.append(
            {
                "type": "Feature",
                "properties": {"block_id": block_id, "fold_id": int(fold_id)},
                "geometry": mapping(poly),
            }
        )
    return {
        "type": "FeatureCollection",
        "name": "spatial_cv_blocks",
        "crs": {
            "type": "name",
            "properties": {"name": crs_name},
        },
        "features": features,
    }


def write_geojson(path: Path, fc: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(fc), encoding="utf-8")


def load_gbif_all() -> pd.DataFrame:
    parts = []
    for species in SPECIES:
        path = gbif_parquet_path(species)
        if path is None:
            print(f"  GBIF skip (no parquet): {species}")
            continue
        df = pd.read_parquet(path)
        df = df.dropna(subset=["decimalLongitude", "decimalLatitude"])
        df = clip_bbox(df, "decimalLongitude", "decimalLatitude")
        df = df.copy()
        df["scientificName"] = species
        parts.append(
            df[["scientificName", "decimalLongitude", "decimalLatitude"]]
        )
    return pd.concat(parts, ignore_index=True)


def load_medits_all() -> pd.DataFrame:
    if not MEDITS_PATH.exists():
        raise FileNotFoundError(
            f"Missing {MEDITS_PATH}. Run Rscript R/_build_medits_sdm_3species.R first."
        )
    med = pd.read_csv(MEDITS_PATH)
    if "presence" in med.columns:
        med = med.loc[med["presence"] == 1]
    med = med.loc[med["scientificName"].isin(SPECIES)].copy()
    med = clip_bbox(med, "decimalLongitude", "decimalLatitude")
    return med[["scientificName", "decimalLongitude", "decimalLatitude"]]


def load_israel_trawl_haul_coords(source_key: str) -> pd.DataFrame:
    """All georeferenced hauls for a day/night source (map extent)."""
    if not ISRAEL_TRAWL_COORDS.exists():
        raise FileNotFoundError(
            f"Missing {ISRAEL_TRAWL_COORDS}. Run scripts/build_israel_trawl_haul_meta.py"
        )
    meta = pd.read_csv(ISRAEL_TRAWL_COORDS)
    meta = meta[
        (meta["source"] == source_key)
        & meta["in_study_bbox"].astype(bool)
        & meta["decimalLatitude"].notna()
        & meta["decimalLongitude"].notna()
    ]
    if meta.empty:
        raise RuntimeError(f"No georeferenced hauls for {source_key}")
    return meta[["decimalLongitude", "decimalLatitude"]].copy()


def haul_bbox_with_padding(
    points: pd.DataFrame,
    lon_col: str = "decimalLongitude",
    lat_col: str = "decimalLatitude",
    pad: float = ISRAEL_TRAWL_MAP_PADDING_DEG,
) -> dict[str, float]:
    xmin = float(points[lon_col].min()) - pad
    xmax = float(points[lon_col].max()) + pad
    ymin = float(points[lat_col].min()) - pad
    ymax = float(points[lat_col].max()) + pad
    return dict(
        xmin=max(xmin, ISRAEL_EEZ["xmin"]),
        xmax=min(xmax, ISRAEL_EEZ["xmax"]),
        ymin=max(ymin, ISRAEL_EEZ["ymin"]),
        ymax=min(ymax, ISRAEL_EEZ["ymax"]),
    )


def load_israel_trawl_presences(source_key: str) -> pd.DataFrame:
    wide_path = ISRAEL_TRAWL_WIDE[source_key]
    if not wide_path.exists():
        raise FileNotFoundError(f"Missing {wide_path}")
    if not ISRAEL_TRAWL_COORDS.exists():
        raise FileNotFoundError(
            f"Missing {ISRAEL_TRAWL_COORDS}. Run scripts/build_israel_trawl_haul_meta.py"
        )
    wide = pd.read_csv(wide_path)
    meta = pd.read_csv(ISRAEL_TRAWL_COORDS)
    meta = meta[
        (meta["source"] == source_key)
        & meta["in_study_bbox"].astype(bool)
        & meta["decimalLatitude"].notna()
    ]
    parts: list[pd.DataFrame] = []
    for species in SPECIES:
        if species not in wide.columns:
            continue
        merged = wide.merge(
            meta[["sample_id", "decimalLatitude", "decimalLongitude"]],
            on="sample_id",
            how="inner",
        )
        sub = merged[merged[species].fillna(0).astype(float) > 0].copy()
        if sub.empty:
            continue
        sub["scientificName"] = species
        parts.append(
            sub[["scientificName", "decimalLatitude", "decimalLongitude"]]
        )
    if not parts:
        raise RuntimeError(f"No presence points for {source_key}")
    out = pd.concat(parts, ignore_index=True)
    out = clip_bbox(out, "decimalLongitude", "decimalLatitude")
    m = (
        out["decimalLongitude"].between(ISRAEL_EEZ["xmin"], ISRAEL_EEZ["xmax"])
        & out["decimalLatitude"].between(ISRAEL_EEZ["ymin"], ISRAEL_EEZ["ymax"])
    )
    return out.loc[m].copy()


def load_obis_presence_all() -> pd.DataFrame:
    """Presence coordinates only (fold assignment; absences inherit folds via blocks)."""
    paths = obis_pa_paths()
    if not paths:
        raise FileNotFoundError(
            f"No OBIS PA parquet under {PROJECT_ROOT / 'data/raw/obis'}. "
            "Run scripts/fetch_obis_med_3species.py first."
        )
    parts = []
    for species, path in paths.items():
        df = pd.read_parquet(path)
        df = df.loc[df["presence"] == 1].dropna(
            subset=["decimalLongitude", "decimalLatitude"]
        )
        df = clip_bbox(df, "decimalLongitude", "decimalLatitude")
        df = df.copy()
        df["scientificName"] = species
        parts.append(
            df[["scientificName", "decimalLongitude", "decimalLatitude"]]
        )
    return pd.concat(parts, ignore_index=True)


def load_obis_pa_map_points() -> pd.DataFrame:
    """All PA rows for fold map scatter (pres + abs)."""
    paths = obis_pa_paths()
    parts = []
    for species, path in paths.items():
        df = pd.read_parquet(path)
        df = df.dropna(subset=["decimalLongitude", "decimalLatitude"])
        df = clip_bbox(df, "decimalLongitude", "decimalLatitude")
        df = df.copy()
        df["scientificName"] = species
        parts.append(
            df[["scientificName", "decimalLongitude", "decimalLatitude"]]
        )
    return pd.concat(parts, ignore_index=True)


def apply_fold_assignment(
    df: pd.DataFrame, block_to_fold: dict[str, int]
) -> pd.DataFrame:
    out = df.copy()
    out["fold_id"] = out["block_id"].map(block_to_fold)
    if out["fold_id"].isna().any():
        raise RuntimeError("Some points lack fold_id (block not in assignment).")
    out["fold_id"] = out["fold_id"].astype(int)
    return out[
        [
            "scientificName",
            "decimalLongitude",
            "decimalLatitude",
            "block_id",
            "fold_id",
        ]
    ]


def fold_stats(counts: list[int]) -> tuple[float, float]:
    total = sum(counts)
    if total == 0:
        return float("nan"), float("nan")
    pcts = [100.0 * c / total for c in counts]
    return min(pcts), max(pcts)


def per_species_fold_table(
    points: pd.DataFrame, source: str, n_blocks: int
) -> pd.DataFrame:
    rows = []
    for species in SPECIES:
        sub = points.loc[points["scientificName"] == species]
        fold_counts = [
            int((sub["fold_id"] == i).sum()) for i in range(1, K_FOLDS + 1)
        ]
        min_pct, max_pct = fold_stats(fold_counts)
        rows.append(
            {
                "species": species,
                "source": source,
                "block_width_km": BLOCK_WIDTH_M / 1000.0,
                "crs": CRS_METRIC,
                "n_spatial_blocks": n_blocks,
                "fold_1": fold_counts[0],
                "fold_2": fold_counts[1],
                "fold_3": fold_counts[2],
                "fold_4": fold_counts[3],
                "fold_5": fold_counts[4],
                "total_N": int(len(sub)),
                "min_fold_pct": round(min_pct, 2) if not math.isnan(min_pct) else None,
                "max_fold_pct": round(max_pct, 2) if not math.isnan(max_pct) else None,
            }
        )
    return pd.DataFrame(rows)


def write_markdown_counts(df: pd.DataFrame, path: Path) -> None:
    lines = [
        "# Spatial block CV — presence counts per fold (k=5)",
        "",
        "**Mediterranean study extent:** lon −6 to 37°, lat 30 to 46°.",
        "",
        f"**Block width:** {BLOCK_WIDTH_M / 1000:.0f} km square cells in {CRS_METRIC}.",
        "",
        "**Method:** One **shared** block→fold assignment per data source (GBIF, MEDITS, OBIS PA presences). "
        "Blocks allocated to **k=5** folds with greedy load balancing on **total** "
        "presences per block summed across all three species in that source. Points "
        "inherit `fold_id` from their block.",
        "",
        "Permanent point and polygon files: see `docs/spatial-cv-division.md`.",
        "",
        "| species | source | fold_1 | fold_2 | fold_3 | fold_4 | fold_5 | total_N | blocks | min% | max% |",
        "|---------|--------|-------:|-------:|-------:|-------:|-------:|--------:|-------:|-----:|-----:|",
    ]
    for _, r in df.iterrows():
        lines.append(
            f"| {r['species']} | {r['source']} | "
            f"{int(r['fold_1'])} | {int(r['fold_2'])} | {int(r['fold_3'])} | "
            f"{int(r['fold_4'])} | {int(r['fold_5'])} | {int(r['total_N'])} | "
            f"{int(r['n_spatial_blocks'])} | {r['min_fold_pct']} | {r['max_fold_pct']} |"
        )
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def write_division_doc(
    path: Path,
    gbif_blocks: int,
    medits_blocks: int,
    gbif_loads: list[int],
    medits_loads: list[int],
    obis_blocks: int | None = None,
    obis_loads: list[int] | None = None,
) -> None:
    rel = lambda p: p.relative_to(PROJECT_ROOT).as_posix()
    lines = [
        "# Spatial CV division (k=5, permanent)",
        "",
        "## Design",
        "",
        "- Mediterranean bbox: lon −6–37°, lat 30–46°.",
        f"- Grid: {BLOCK_WIDTH_M / 1000:.0f} km squares in **{CRS_METRIC}** (metric floor on x/y).",
        "- **One** block→fold map per source; species share folds within GBIF, MEDITS, and OBIS PA.",
        "- Assignment: greedy balancing on total presence count per block (all species pooled per source).",
        "",
        "## Repo artifacts",
        "",
        f"| Source | Points CSV | Block polygons |",
        f"|--------|------------|----------------|",
        f"| GBIF | `{rel(PROCESSED / 'spatial_cv_folds_gbif.csv')}` | "
        f"`{rel(PROCESSED / 'spatial_cv_blocks_gbif.geojson')}` |",
        f"| MEDITS | `{rel(PROCESSED / 'spatial_cv_folds_medits.csv')}` | "
        f"`{rel(PROCESSED / 'spatial_cv_blocks_medits.geojson')}` |",
    ]
    if obis_blocks is not None:
        lines.extend(
            [
                f"| OBIS PA | `{rel(PROCESSED / 'spatial_cv_folds_obis.csv')}` | "
                f"`{rel(PROCESSED / 'spatial_cv_blocks_obis.geojson')}` |",
            ]
        )
    lines.extend(
        [
        "",
        "Point CSV columns: `scientificName`, `decimalLongitude`, `decimalLatitude`, "
        "`block_id`, `fold_id` (1–5).",
        "",
        "GeoJSON: WGS84 polygons with `block_id`, `fold_id`.",
        "",
        "## Source-level fold loads (all species)",
        "",
        f"- GBIF: {gbif_blocks} blocks, fold totals {gbif_loads} (N={sum(gbif_loads)}).",
        f"- MEDITS: {medits_blocks} blocks, fold totals {medits_loads} (N={sum(medits_loads)}).",
    ])
    if obis_loads is not None and obis_blocks is not None:
        lines.append(
            f"- OBIS PA (presence coords): {obis_blocks} blocks, fold totals {obis_loads} "
            f"(N={sum(obis_loads)}). True-absence rows inherit `fold_id` via block polygons."
        )
    lines.extend(
        [
        "",
        "## Re-run",
        "",
        "```bash",
        f"py -3 \"{Path(__file__).as_posix()}\"",
        "```",
        "",
        "Refreshes repo `data/processed/spatial_cv_*` and project store docs/maps.",
        ]
    )
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def plot_fold_map(
    points: pd.DataFrame,
    block_to_fold: dict[str, int],
    title: str,
    out_path: Path,
    extent: dict[str, float] | None = None,
) -> None:
    """Map: blocks colored by fold_id, faint presence points."""
    fig, ax = plt.subplots(figsize=(12, 8), dpi=100)

    for block_id, fold_id in block_to_fold.items():
        poly = block_polygon_metric(block_id)
        poly_wgs = reproject_polygon(poly)
        xs, ys = poly_wgs.exterior.xy
        ax.fill(
            xs,
            ys,
            facecolor=FOLD_COLORS.get(fold_id, "#cccccc"),
            edgecolor="0.35",
            linewidth=0.35,
            alpha=0.55,
            zorder=1,
        )

    for species in SPECIES:
        sub = points.loc[points["scientificName"] == species]
        if len(sub) == 0:
            continue
        ax.scatter(
            sub["decimalLongitude"],
            sub["decimalLatitude"],
            s=2,
            c="0.15",
            alpha=0.12,
            linewidths=0,
            zorder=2,
            rasterized=True,
        )

    view = extent if extent is not None else STUDY_BBOX
    ax.set_xlim(view["xmin"], view["xmax"])
    ax.set_ylim(view["ymin"], view["ymax"])
    ax.set_xlabel("Longitude (°E)")
    ax.set_ylabel("Latitude (°N)")
    ax.set_title(title)
    ax.set_aspect("equal", adjustable="box")
    ax.grid(True, linestyle=":", alpha=0.4)

    legend_patches = [
        Patch(facecolor=FOLD_COLORS[i], edgecolor="0.35", label=f"Fold {i}")
        for i in range(1, K_FOLDS + 1)
    ]
    ax.legend(handles=legend_patches, loc="lower left", framealpha=0.9, title="fold_id")

    out_path.parent.mkdir(parents=True, exist_ok=True)
    fig.savefig(out_path, dpi=300, bbox_inches="tight")
    plt.close(fig)


def mirror_fold_map_png(src: Path, *extra_dest: Path) -> None:
    for dest in extra_dest:
        dest.parent.mkdir(parents=True, exist_ok=True)
        if dest.resolve() != src.resolve():
            dest.write_bytes(src.read_bytes())


def process_source(
    raw: pd.DataFrame,
    source_name: str,
    folds_csv: Path,
    blocks_geojson: Path,
    map_png: Path,
    map_points: pd.DataFrame | None = None,
    map_extent: dict[str, float] | None = None,
    map_png_mirror: Path | None = None,
) -> tuple[pd.DataFrame, dict[str, int]]:
    pts = add_blocks(raw, "decimalLongitude", "decimalLatitude")
    block_counts = pts.groupby("block_id").size()
    block_to_fold = assign_folds_greedy(block_counts)
    out_points = apply_fold_assignment(pts, block_to_fold)

    folds_csv.parent.mkdir(parents=True, exist_ok=True)
    out_points.to_csv(folds_csv, index=False)

    fc = blocks_to_geojson(block_to_fold, use_wgs84=True)
    write_geojson(blocks_geojson, fc)

    map_df = map_points if map_points is not None else out_points
    if map_points is not None:
        map_df = add_blocks(map_df, "decimalLongitude", "decimalLatitude")
        map_df = apply_fold_assignment(map_df, block_to_fold)
    plot_fold_map(
        map_df,
        block_to_fold,
        f"Spatial CV folds (k=5) — {source_name}",
        map_png,
        extent=map_extent,
    )
    if map_png_mirror is not None:
        mirror_fold_map_png(map_png, map_png_mirror)

    return out_points, block_to_fold


def main() -> None:
    STORE_DOCS.mkdir(parents=True, exist_ok=True)
    STORE_MEDIA.mkdir(parents=True, exist_ok=True)

    gbif_raw = load_gbif_all()
    medits_raw = load_medits_all()

    gbif_points, gbif_folds = process_source(
        gbif_raw,
        "GBIF",
        PROCESSED / "spatial_cv_folds_gbif.csv",
        PROCESSED / "spatial_cv_blocks_gbif.geojson",
        STORE_MEDIA / "spatial_cv_folds_gbif.png",
    )
    medits_points, medits_folds = process_source(
        medits_raw,
        "MEDITS",
        PROCESSED / "spatial_cv_folds_medits.csv",
        PROCESSED / "spatial_cv_blocks_medits.geojson",
        STORE_MEDIA / "spatial_cv_folds_medits.png",
    )

    obis_points = None
    obis_folds: dict[str, int] | None = None
    obis_loads: list[int] | None = None
    if obis_pa_paths():
        # Greedy balancing on total PA points per block (plan: pres + abs pooled).
        obis_pa_map = load_obis_pa_map_points()
        obis_points, obis_folds = process_source(
            obis_pa_map,
            "OBIS PA",
            PROCESSED / "spatial_cv_folds_obis.csv",
            PROCESSED / "spatial_cv_blocks_obis.geojson",
            STORE_MEDIA / "spatial_cv_folds_obis.png",
            map_points=obis_pa_map,
        )
        obis_loads = [
            int((obis_points["fold_id"] == i).sum()) for i in range(1, K_FOLDS + 1)
        ]

    israel_day_points = None
    israel_night_points = None
    if ISRAEL_TRAWL_WIDE["israel_trawl_day"].exists():
        day_extent = haul_bbox_with_padding(
            load_israel_trawl_haul_coords("israel_trawl_day")
        )
        israel_day_points, _ = process_source(
            load_israel_trawl_presences("israel_trawl_day"),
            "Israel trawl (day)",
            PROCESSED / "spatial_cv_folds_israel_trawl_day.csv",
            PROCESSED / "spatial_cv_blocks_israel_trawl_day.geojson",
            STORE_MEDIA / "spatial_cv_folds_israel_trawl_day.png",
            map_extent=day_extent,
            map_png_mirror=REPO_MEDIA / "spatial_cv_folds_israel_trawl_day.png",
        )
    if ISRAEL_TRAWL_WIDE["israel_trawl_night"].exists():
        night_extent = haul_bbox_with_padding(
            load_israel_trawl_haul_coords("israel_trawl_night")
        )
        israel_night_points, _ = process_source(
            load_israel_trawl_presences("israel_trawl_night"),
            "Israel trawl (night)",
            PROCESSED / "spatial_cv_folds_israel_trawl_night.csv",
            PROCESSED / "spatial_cv_blocks_israel_trawl_night.geojson",
            STORE_MEDIA / "spatial_cv_folds_israel_trawl_night.png",
            map_extent=night_extent,
            map_png_mirror=REPO_MEDIA / "spatial_cv_folds_israel_trawl_night.png",
        )

    gbif_loads = [
        int((gbif_points["fold_id"] == i).sum()) for i in range(1, K_FOLDS + 1)
    ]
    medits_loads = [
        int((medits_points["fold_id"] == i).sum()) for i in range(1, K_FOLDS + 1)
    ]

    count_parts = [
        per_species_fold_table(gbif_points, "GBIF", len(gbif_folds)),
        per_species_fold_table(medits_points, "MEDITS", len(medits_folds)),
    ]
    if obis_points is not None and obis_folds is not None:
        count_parts.append(per_species_fold_table(obis_points, "OBIS", len(obis_folds)))
    if israel_day_points is not None:
        count_parts.append(
            per_species_fold_table(
                israel_day_points, "Israel trawl day", len(israel_day_points["fold_id"].unique())
            )
        )
    if israel_night_points is not None:
        count_parts.append(
            per_species_fold_table(
                israel_night_points,
                "Israel trawl night",
                len(israel_night_points["fold_id"].unique()),
            )
        )
    counts = pd.concat(count_parts, ignore_index=True)

    counts.to_csv(STORE_DOCS / "spatial-fold-counts.csv", index=False)
    write_markdown_counts(counts, STORE_DOCS / "spatial-fold-counts.md")
    write_division_doc(
        STORE_DOCS / "spatial-cv-division.md",
        len(gbif_folds),
        len(medits_folds),
        gbif_loads,
        medits_loads,
        obis_blocks=len(obis_folds) if obis_folds else None,
        obis_loads=obis_loads,
    )

    print(counts.to_string(index=False))
    print("\nGBIF fold loads (all species):", gbif_loads)
    print("MEDITS fold loads (all species):", medits_loads)
    print(f"\nWrote {PROCESSED / 'spatial_cv_folds_gbif.csv'}")
    print(f"Wrote {PROCESSED / 'spatial_cv_folds_medits.csv'}")
    print(f"Wrote {STORE_DOCS / 'spatial-fold-counts.csv'}")


if __name__ == "__main__":
    main()