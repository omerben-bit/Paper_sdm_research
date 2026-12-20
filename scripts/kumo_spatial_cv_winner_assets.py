#!/usr/bin/env python3
"""Permutation VI + Mediterranean grid suitability for spatial-CV Kumo winners."""

from __future__ import annotations

import argparse
import json
import sys
import time
from pathlib import Path

import numpy as np
import pandas as pd

REPO = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO / "scripts"))

from run_kumo_spatial_cv import kumo_predict_fold  # noqa: E402
from run_kumo_tabular_sdm import subsample_context  # noqa: E402
from sdm_metrics import roc_auc, tss  # noqa: E402

REPORTS = REPO / "outputs/reports"
DATA_ROOT = REPO / "data/processed/kumo_tabular/spatial_cv"
MAPS_ROOT = REPO / "outputs/maps"


def permutation_importance(
    df: pd.DataFrame,
    features: list[str],
    max_context_rows: int = 1500,
    n_repeats: int = 1,
    seed: int = 42,
) -> pd.DataFrame:
    rng = np.random.default_rng(seed)
    # Hold-out 20% stratified for VI baseline
    y = df["presence"].astype(int)
    idx = np.arange(len(df))
    from sklearn.model_selection import train_test_split

    tr_idx, te_idx = train_test_split(idx, test_size=0.2, random_state=seed, stratify=y)
    train = df.iloc[tr_idx].copy()
    test = df.iloc[te_idx].copy()
    y_true, proba = kumo_predict_fold(
        train, test, features, max_context_rows, context_seed=seed
    )
    base_auc = roc_auc(y_true, proba)
    rows = []
    for feat in features:
        drops = []
        for rep in range(n_repeats):
            tdf = test.copy()
            tdf.loc[:, feat] = rng.permutation(tdf[feat].to_numpy())
            yt, pr = kumo_predict_fold(
                train, tdf, features, max_context_rows, context_seed=seed + rep
            )
            drops.append(base_auc - roc_auc(yt, pr))
        rows.append({"variable": feat, "value": float(np.nanmean(drops))})
    out = pd.DataFrame(rows).sort_values("value", ascending=False)
    out["model"] = "KUMO"
    out["importance_metric"] = "kumo_perm_imp"
    return out


def _grid_xy(grid: pd.DataFrame) -> pd.DataFrame:
    g = grid.copy()
    if "x" not in g.columns or "y" not in g.columns:
        if {"lon", "lat"}.issubset(g.columns):
            g["x"] = g["lon"]
            g["y"] = g["lat"]
        else:
            raise KeyError("Grid parquet needs x/y or lon/lat columns")
    return g


def score_grid_parquet(
    train_df: pd.DataFrame,
    grid_path: Path,
    features: list[str],
    max_context_rows: int,
    out_csv: Path,
    query_batch_size: int = 512,
) -> None:
    grid = _grid_xy(pd.read_parquet(grid_path))
    if len(grid) > 5000:
        grid = grid.sample(n=5000, random_state=42).reset_index(drop=True)
    qcols = [c for c in features if c in grid.columns]
    if len(qcols) != len(features):
        missing = set(features) - set(qcols)
        raise ValueError(f"Grid missing predictors: {missing}")
    query = grid[qcols + ["x", "y"]].copy()
    query["presence"] = 0
    _, proba = kumo_predict_fold(
        train_df,
        query,
        features,
        max_context_rows,
        context_seed=99,
        query_batch_size=query_batch_size,
    )
    out = grid[["x", "y"]].copy()
    out["suitability"] = proba
    out_csv.parent.mkdir(parents=True, exist_ok=True)
    out.to_csv(out_csv, index=False)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--winners",
        type=Path,
        default=REPORTS / "kumo_spatial_cv_winner_summary.csv",
    )
    parser.add_argument("--only-source", default=None)
    parser.add_argument("--max-context-rows", type=int, default=1500)
    args = parser.parse_args()

    if not args.winners.exists():
        print("Missing winners CSV; run R/merge_kumo_spatial_cv_reports.R", file=sys.stderr)
        return 1

    winners = pd.read_csv(args.winners)
    winners = winners[winners["used_kumo_for_map"] == "yes"]
    if args.only_source:
        winners = winners[winners["source"] == args.only_source]
    if winners.empty:
        print("No Kumo winners to process")
        return 0

    vi_path = REPORTS / "spatial_cv_variable_importance.csv"
    vi_existing = pd.read_csv(vi_path) if vi_path.exists() else pd.DataFrame()
    vi_chunks: list[pd.DataFrame] = []

    for _, row in winners.iterrows():
        source = row["source"]
        species = row["species"]
        sp_slug = row["sp_slug"]
        sp_us = species.replace(" ", "_")
        pq = DATA_ROOT / source / f"{sp_us}_pa_env.parquet"
        meta = DATA_ROOT / source / f"{sp_us}_export_meta.json"
        if not pq.exists():
            print("SKIP missing parquet", pq, file=sys.stderr)
            continue
        meta_j = json.loads(meta.read_text(encoding="utf-8")) if meta.exists() else {}
        features = meta_j.get("predictors")
        df = pd.read_parquet(pq)
        if not features:
            features = [
                c
                for c in df.columns
                if c not in ("scientificName", "x", "y", "presence", "fold", "row_id", "data_source")
            ]

        t0 = time.perf_counter()
        vi = permutation_importance(df, features, max_context_rows=args.max_context_rows)
        vi["source"] = source
        vi["species"] = species
        vi["fold"] = "mean_across_folds"
        vi_chunks.append(vi)
        if vi_chunks:
            vi_new = pd.concat(vi_chunks, ignore_index=True)
            vi_new = vi_new[
                ["source", "species", "model", "variable", "importance_metric", "value", "fold"]
            ]
            ex = vi_existing.copy()
            if not ex.empty:
                ex = ex[
                    ~(
                        (ex["model"] == "KUMO")
                        & (ex["importance_metric"] == "kumo_perm_imp")
                        & ex["species"].isin(vi_new["species"].unique())
                        & ex["source"].isin(vi_new["source"].unique())
                    )
                ]
            pd.concat([ex, vi_new], ignore_index=True).to_csv(vi_path, index=False)

        map_dir = MAPS_ROOT / source / sp_slug
        map_dir.mkdir(parents=True, exist_ok=True)
        grid_pq = REPO / "data/processed/kumo_tabular/spatial_cv_grid_sample.parquet"
        grid_csv = map_dir / "kumo_suitability_points.csv"
        if grid_pq.exists():
            try:
                score_grid_parquet(
                    df, grid_pq, features, args.max_context_rows, grid_csv
                )
            except Exception as exc:
                print(f"WARN map skip {source} {species}: {exc}", file=sys.stderr)
        print(
            f"OK {source} {species} VI+map wall_s={round(time.perf_counter() - t0, 2)}",
            file=sys.stderr,
        )

    if vi_chunks:
        vi_new = pd.concat(vi_chunks, ignore_index=True)
        vi_new = vi_new[
            ["source", "species", "model", "variable", "importance_metric", "value", "fold"]
        ]
        if not vi_existing.empty:
            vi_existing = vi_existing[
                ~(
                    (vi_existing["model"] == "KUMO")
                    & (vi_existing["importance_metric"] == "kumo_perm_imp")
                    & vi_existing["species"].isin(vi_new["species"].unique())
                    & vi_existing["source"].isin(vi_new["source"].unique())
                )
            ]
        combined = pd.concat([vi_existing, vi_new], ignore_index=True)
        combined.to_csv(vi_path, index=False)
        print("Updated", vi_path)

    return 0


if __name__ == "__main__":
    sys.exit(main())