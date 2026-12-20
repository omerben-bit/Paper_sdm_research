#!/usr/bin/env python3
"""5-fold spatial block CV for KumoTabular — same folds as biomod2 spatial CV."""

from __future__ import annotations

import argparse
import json
import sys
import time
from pathlib import Path

import numpy as np
import pandas as pd
from sklearn.model_selection import train_test_split

REPO = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO / "scripts"))

from run_kumo_tabular_sdm import _proba_from_kumo_output, subsample_context  # noqa: E402
from sdm_metrics import boyce_index, roc_auc, tss  # noqa: E402


def kumo_predict_fold(
    train_df: pd.DataFrame,
    query_df: pd.DataFrame,
    features: list[str],
    max_context_rows: int,
    context_seed: int,
    device: str = "cpu",
    size: str = "small",
    num_estimators: int = 4,
    query_batch_size: int = 256,
) -> tuple[np.ndarray, np.ndarray]:
    """Train context on train_df (subsampled); predict query_df."""
    context = subsample_context(
        train_df, "presence", max_rows=max_context_rows, seed=context_seed
    )
    import sdm
    import torch

    dev = torch.device(device)

    def to_table(frame: pd.DataFrame) -> "sdm.TableTensor":
        cols = features + ["presence"]
        sub = frame[cols].copy()
        stypes = sdm.infer_stypes(sub, overrides={"presence": "categorical"})
        return sdm.TableTensor.from_pandas(df=sub, stypes=stypes, device=dev)

    ctx_table = to_table(context)
    y_ctx = ctx_table["presence"]
    x_ctx = ctx_table.drop_columns("presence")
    model = sdm.models.KumoTabular(
        task="classification", size=size, pretrained=True, device=dev
    )
    proba_parts: list[np.ndarray] = []
    y_parts: list[np.ndarray] = []
    n_batches = int(np.ceil(len(query_df) / query_batch_size))
    for b in range(n_batches):
        batch = query_df.iloc[b * query_batch_size : (b + 1) * query_batch_size]
        q_frame = batch[features].copy()
        q_frame["presence"] = 0
        q_table = to_table(q_frame)
        x_qry = q_table.drop_columns("presence")
        raw = model(
            x_context=x_ctx,
            y_context=y_ctx,
            x_query=x_qry,
            num_estimators=num_estimators,
        )
        proba_parts.append(_proba_from_kumo_output(raw))
        y_parts.append(batch["presence"].astype(int).values)
    y_true = np.concatenate(y_parts)
    proba = np.concatenate(proba_parts)
    return y_true, proba


def fold_metrics(
    y_true: np.ndarray,
    proba: np.ndarray,
    presence_only: bool,
) -> dict[str, float]:
    pred = (proba >= 0.5).astype(int)
    if presence_only:
        pres_mask = y_true == 1
        return {
            "BOYCE": boyce_index(proba, pres_mask),
            "ROC": roc_auc(y_true, proba),
        }
    return {
        "TSS": tss(y_true, pred),
        "ROC": roc_auc(y_true, proba),
    }


def biomod_style_rows(
    source: str,
    species: str,
    sp_name: str,
    fold: int,
    metrics: dict[str, float],
) -> list[dict]:
    rows = []
    for met, val in metrics.items():
        rows.append(
            {
                "full.name": f"{sp_name}_allData_RUN{fold}_KUMO",
                "PA": "allData",
                "run": f"RUN{fold}",
                "algo": "KUMO",
                "metric.eval": met,
                "cutoff": np.nan,
                "sensitivity": np.nan,
                "specificity": np.nan,
                "calibration": np.nan,
                "validation": val,
                "evaluation": np.nan,
                "source": source,
                "species": species,
                "sp_name": sp_name,
            }
        )
    return rows


def run_spatial_cv(
    parquet_path: Path,
    meta_path: Path | None,
    out_csv: Path,
    presence_only: bool | None = None,
    max_context_rows: int = 1500,
    context_seed: int = 42,
    device: str = "cpu",
    size: str = "small",
    num_estimators: int = 4,
    query_batch_size: int = 256,
) -> dict:
    t_all = time.perf_counter()
    df = pd.read_parquet(parquet_path)
    meta: dict = {}
    if meta_path and meta_path.exists():
        meta = json.loads(meta_path.read_text(encoding="utf-8"))
    features = meta.get("predictors")
    if not features:
        features = [
            c
            for c in df.columns
            if c
            not in (
                "scientificName",
                "x",
                "y",
                "presence",
                "fold",
                "row_id",
                "data_source",
            )
        ]
    if presence_only is None:
        presence_only = bool(meta.get("presence_only", False))

    source = str(meta.get("source") or df["data_source"].iloc[0])
    species = str(meta.get("species") or df["scientificName"].iloc[0])
    sp_name = species.replace(" ", ".")

    all_rows: list[dict] = []
    folds = sorted(int(f) for f in df["fold"].unique())
    fold_times: dict[str, float] = {}

    for k in folds:
        t0 = time.perf_counter()
        train = df[df["fold"] != k].copy()
        query = df[df["fold"] == k].copy()
        if train.empty or query.empty:
            continue
        y_true, proba = kumo_predict_fold(
            train,
            query,
            features,
            max_context_rows=max_context_rows,
            context_seed=context_seed + k,
            device=device,
            size=size,
            num_estimators=num_estimators,
            query_batch_size=query_batch_size,
        )
        mets = fold_metrics(y_true, proba, presence_only=presence_only)
        for key, val in mets.items():
            if val is not None and not (isinstance(val, float) and np.isnan(val)):
                mets[key] = round(float(val), 3)
        all_rows.extend(biomod_style_rows(source, species, sp_name, k, mets))
        fold_times[str(k)] = round(time.perf_counter() - t0, 2)

    out_csv.parent.mkdir(parents=True, exist_ok=True)
    pd.DataFrame(all_rows).to_csv(out_csv, index=False)
    summary = {
        "source": source,
        "species": species,
        "n_rows": len(df),
        "folds_scored": folds,
        "presence_only": presence_only,
        "out_csv": str(out_csv),
        "wall_seconds": round(time.perf_counter() - t_all, 2),
        "fold_wall_seconds": fold_times,
    }
    return summary


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--parquet", type=Path, required=True)
    parser.add_argument("--meta", type=Path, default=None)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--max-context-rows", type=int, default=1500)
    parser.add_argument("--device", default="cpu")
    parser.add_argument("--size", default="small")
    parser.add_argument("--num-estimators", type=int, default=4)
    parser.add_argument("--query-batch-size", type=int, default=256)
    args = parser.parse_args()

    if sys.version_info < (3, 11):
        print("Python 3.11+ required for Kumo", file=sys.stderr)
        return 2

    meta = args.meta
    if meta is None:
        meta = args.parquet.with_name(
            args.parquet.stem.replace("_pa_env", "_export_meta") + ".json"
        )
        if not meta.exists():
            meta = args.parquet.with_name(
                args.parquet.name.replace("_pa_env.parquet", "_export_meta.json")
            )

    try:
        summary = run_spatial_cv(
            args.parquet,
            meta,
            args.out,
            max_context_rows=args.max_context_rows,
            device=args.device,
            size=args.size,
            num_estimators=args.num_estimators,
            query_batch_size=args.query_batch_size,
        )
    except Exception as exc:
        print("Kumo spatial CV failed:", exc, file=sys.stderr)
        return 1

    print(json.dumps(summary, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())