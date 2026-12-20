"""Shared SDM validation metrics (match biomod2 spatial CV columns where possible)."""

from __future__ import annotations

import numpy as np
from sklearn.metrics import roc_auc_score


def tss(y_true: np.ndarray, y_pred: np.ndarray) -> float:
    y_true = y_true.astype(int)
    y_pred = y_pred.astype(int)
    tp = np.sum((y_true == 1) & (y_pred == 1))
    tn = np.sum((y_true == 0) & (y_pred == 0))
    fp = np.sum((y_true == 0) & (y_pred == 1))
    fn = np.sum((y_true == 1) & (y_pred == 0))
    sens = tp / (tp + fn) if (tp + fn) else 0.0
    spec = tn / (tn + fp) if (tn + fp) else 0.0
    return float(sens + spec - 1.0)


def roc_auc(y_true: np.ndarray, proba: np.ndarray) -> float:
    y_true = y_true.astype(int)
    if len(np.unique(y_true)) < 2:
        return float("nan")
    return float(roc_auc_score(y_true, proba))


def boyce_index(
    proba: np.ndarray,
    presence_mask: np.ndarray,
    n_bins: int = 10,
) -> float:
    """Continuous Boyce index (Hirzel et al.) on predicted suitability.

    Evaluated on presence locations only (GBIF PO path, same as biomod2 BOYCE).
    Returns Pearson correlation between bin-centred predicted frequency and
    observed-to-expected ratio; NaN if insufficient presences.
    """
    proba = np.asarray(proba, dtype=float)
    pres = proba[presence_mask.astype(bool)]
    if pres.size < 5:
        return float("nan")
    all_scores = proba[np.isfinite(proba)]
    if all_scores.size < n_bins:
        return float("nan")
    q = np.linspace(0, 100, n_bins + 1)
    edges = np.unique(np.percentile(all_scores, q))
    if edges.size < 3:
        return float("nan")
    bin_idx_pres = np.digitize(pres, edges[1:-1], right=True)
    bin_idx_all = np.digitize(all_scores, edges[1:-1], right=True)
    n_bins_eff = len(edges) - 1
    ratios = []
    centres = []
    for b in range(n_bins_eff):
        n_pres_b = np.sum(bin_idx_pres == b)
        f_pres = n_pres_b / pres.size if pres.size else 0.0
        n_all_b = np.sum(bin_idx_all == b)
        f_all = n_all_b / all_scores.size if all_scores.size else 0.0
        if f_all <= 0:
            continue
        ratios.append(f_pres / f_all)
        centres.append((edges[b] + edges[b + 1]) / 2.0)
    if len(ratios) < 3:
        return float("nan")
    ratios = np.array(ratios, dtype=float)
    centres = np.array(centres, dtype=float)
    if np.std(ratios) < 1e-9 or np.std(centres) < 1e-9:
        return float("nan")
    return float(np.corrcoef(centres, ratios)[0, 1])