#!/usr/bin/env python3
"""Smoke: NVIDIA KumoTabular (CPU) on exported combined Med PA — holdout eval only.

Designed for laptops without NVIDIA GPU:
  - device="cpu"
  - KumoTabular(size="small")
  - context capped at --max-context-rows (default 1500)
  - holdout queries in --query-batch-size batches (not full Med grid)

Prerequisites: Python 3.11+, pip install structured-data-models torch pandas scikit-learn pyarrow
  Rscript R/export_combined_med_pa_tabular.R species="Boops boops"

Compares hold-out TSS / ROC-AUC to sklearn logistic regression (GLM proxy) on the same test split.
GLM trains on the full train split; Kumo uses a stratified subsample of train as context.
"""

from __future__ import annotations

import argparse
import json
import sys
import time
import tracemalloc
from pathlib import Path

import numpy as np
import pandas as pd
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import roc_auc_score
from sklearn.model_selection import train_test_split
from sklearn.preprocessing import StandardScaler


def tss(y_true: np.ndarray, y_pred: np.ndarray) -> float:
    tp = np.sum((y_true == 1) & (y_pred == 1))
    tn = np.sum((y_true == 0) & (y_pred == 0))
    fp = np.sum((y_true == 0) & (y_pred == 1))
    fn = np.sum((y_true == 1) & (y_pred == 0))
    sens = tp / (tp + fn) if (tp + fn) else 0.0
    spec = tn / (tn + fp) if (tn + fp) else 0.0
    return sens + spec - 1.0


def subsample_context(
    train: pd.DataFrame,
    target: str,
    max_rows: int,
    seed: int,
) -> pd.DataFrame:
    if len(train) <= max_rows:
        return train.copy()
    y = train[target].astype(int)
    idx, _ = train_test_split(
        train.index,
        train_size=max_rows,
        random_state=seed,
        stratify=y,
    )
    return train.loc[idx].copy()


def run_glm_holdout(
    train: pd.DataFrame, test: pd.DataFrame, features: list[str], target: str = "presence"
) -> dict:
    t0 = time.perf_counter()
    x_tr = train[features].astype(float).fillna(train[features].median())
    x_te = test[features].astype(float).fillna(train[features].median())
    y_tr = train[target].astype(int).values
    y_te = test[target].astype(int).values
    scaler = StandardScaler()
    x_tr_s = scaler.fit_transform(x_tr)
    x_te_s = scaler.transform(x_te)
    clf = LogisticRegression(max_iter=2000, class_weight="balanced", random_state=42)
    clf.fit(x_tr_s, y_tr)
    proba = clf.predict_proba(x_te_s)[:, 1]
    pred = (proba >= 0.5).astype(int)
    return {
        "model": "sklearn_logistic_glm_proxy",
        "n_train": len(train),
        "tss": float(tss(y_te, pred)),
        "roc_auc": float(roc_auc_score(y_te, proba)),
        "wall_seconds": round(time.perf_counter() - t0, 2),
    }


def _proba_from_kumo_output(out) -> np.ndarray:
    """Map KumoTabular classification output to P(y=1) per query row."""
    import sdm
    import torch

    # ICL forward returns TableTensor; detach() is not implemented for it.
    if isinstance(out, sdm.TableTensor):
        frame = out.to_pandas()
        if frame.empty:
            raise ValueError("Empty Kumo classification output")
        for col in ("1", "True", "true"):
            if col in frame.columns:
                return frame[col].to_numpy(dtype=float)
        if frame.shape[1] >= 2:
            if "1" in frame.columns:
                return frame["1"].to_numpy(dtype=float)
            return frame.iloc[:, 1].to_numpy(dtype=float)
        return frame.iloc[:, 0].to_numpy(dtype=float)

    if isinstance(out, torch.Tensor):
        arr = out.cpu().numpy()
    else:
        arr = np.asarray(out.numpy() if hasattr(out, "numpy") else out)
    if arr.ndim == 2 and arr.shape[1] >= 2:
        return arr[:, 1].astype(float)
    return arr.reshape(-1).astype(float)


def run_kumo_holdout_cpu(
    context: pd.DataFrame,
    test: pd.DataFrame,
    features: list[str],
    target: str = "presence",
    device: str = "cpu",
    num_estimators: int = 4,
    size: str = "small",
    query_batch_size: int = 256,
) -> dict:
    import sdm
    import torch

    dev = torch.device(device)
    tracemalloc.start()
    t0 = time.perf_counter()

    def to_table(frame: pd.DataFrame) -> "sdm.TableTensor":
        cols = features + [target]
        sub = frame[cols].copy()
        stypes = sdm.infer_stypes(sub, overrides={target: "categorical"})
        return sdm.TableTensor.from_pandas(df=sub, stypes=stypes, device=dev)

    ctx_table = to_table(context)
    y_ctx = ctx_table[target]
    x_ctx = ctx_table.drop_columns(target)

    model = sdm.models.KumoTabular(
        task="classification", size=size, pretrained=True, device=dev
    )

    y_true_parts: list[np.ndarray] = []
    proba_parts: list[np.ndarray] = []
    n_batches = int(np.ceil(len(test) / query_batch_size))

    for b in range(n_batches):
        batch = test.iloc[b * query_batch_size : (b + 1) * query_batch_size]
        q_frame = batch[features].copy()
        q_frame[target] = 0
        q_table = to_table(q_frame)
        x_qry = q_table.drop_columns(target)
        out = model(
            x_context=x_ctx,
            y_context=y_ctx,
            x_query=x_qry,
            num_estimators=num_estimators,
        )
        proba_parts.append(_proba_from_kumo_output(out))
        y_true_parts.append(batch[target].astype(int).values)

    y_true = np.concatenate(y_true_parts)
    proba = np.concatenate(proba_parts)
    pred = (proba >= 0.5).astype(int)
    _, peak_bytes = tracemalloc.get_traced_memory()
    tracemalloc.stop()

    return {
        "model": f"kumo_tabular_{size}",
        "device": device,
        "num_estimators": num_estimators,
        "n_context": len(context),
        "n_query": len(test),
        "query_batch_size": query_batch_size,
        "query_batches": n_batches,
        "tss": float(tss(y_true, pred)),
        "roc_auc": float(roc_auc_score(y_true, proba)),
        "wall_seconds": round(time.perf_counter() - t0, 2),
        "peak_ram_mb": round(peak_bytes / (1024 * 1024), 1),
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--data",
        type=Path,
        default=Path("data/processed/kumo_tabular/Boops_boops_combined_med_pa_env.csv"),
    )
    parser.add_argument("--meta", type=Path, default=None)
    parser.add_argument("--device", default="cpu")
    parser.add_argument("--num-estimators", type=int, default=4)
    parser.add_argument("--size", choices=["small", "medium", "large"], default="small")
    parser.add_argument("--max-context-rows", type=int, default=1500)
    parser.add_argument("--query-batch-size", type=int, default=256)
    parser.add_argument("--context-seed", type=int, default=42)
    parser.add_argument("--species", default=None, help="Override species label in metrics JSON")
    parser.add_argument(
        "--out",
        type=Path,
        default=Path("outputs/reports/kumo_tabular_smoke_metrics.json"),
    )
    parser.add_argument("--skip-kumo", action="store_true")
    args = parser.parse_args()

    if sys.version_info < (3, 11) and not args.skip_kumo:
        print(
            f"Python {sys.version_info.major}.{sys.version_info.minor} is too old for Kumo; "
            "use --skip-kumo for GLM-only baseline or install Python 3.11+",
            file=sys.stderr,
        )
        return 2

    if not args.data.exists():
        print("Missing data; run R/export_combined_med_pa_tabular.R first", file=sys.stderr)
        return 1

    df = pd.read_csv(args.data)
    meta_path = args.meta or args.data.with_name(
        args.data.stem.replace("_combined_med_pa_env", "_export_meta.json")
    )
    meta: dict = {}
    if meta_path.exists():
        meta = json.loads(meta_path.read_text(encoding="utf-8"))
        features = meta.get("predictors") or [
            c
            for c in df.columns
            if c not in ("scientificName", "x", "y", "presence", "data_source", "split")
        ]
    else:
        features = [
            c
            for c in df.columns
            if c not in ("scientificName", "x", "y", "presence", "data_source", "split")
        ]

    train = df[df["split"] == "train"].copy()
    test = df[df["split"] == "test"].copy()
    if train.empty or test.empty:
        print("Need non-empty train and test splits in exported CSV", file=sys.stderr)
        return 1

    context = subsample_context(
        train, "presence", max_rows=args.max_context_rows, seed=args.context_seed
    )

    results = {
        "species": args.species or meta.get("species"),
        "n_train_full": len(train),
        "n_context": len(context),
        "n_test_holdout": len(test),
        "max_context_rows": args.max_context_rows,
        "features": features,
        "metrics": [],
        "notes": (
            "v1 evaluates holdout points only — not a full Mediterranean suitability grid. "
            "Use CPU + small KumoTabular; batch queries to cap RAM."
        ),
    }

    results["metrics"].append(run_glm_holdout(train, test, features))

    if not args.skip_kumo:
        if args.device != "cpu":
            print("Warning: no NVIDIA GPU expected; forcing device=cpu", file=sys.stderr)
            args.device = "cpu"
        try:
            results["metrics"].append(
                run_kumo_holdout_cpu(
                    context,
                    test,
                    features,
                    device=args.device,
                    num_estimators=args.num_estimators,
                    size=args.size,
                    query_batch_size=args.query_batch_size,
                )
            )
        except Exception as exc:
            results["kumo_error"] = str(exc)
            print("KumoTabular failed:", exc, file=sys.stderr)

    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(results, indent=2), encoding="utf-8")
    print(json.dumps(results, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())