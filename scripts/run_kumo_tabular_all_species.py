#!/usr/bin/env python3
"""Run Kumo tabular holdout eval for every combined_med status=ok species."""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
from pathlib import Path

import pandas as pd

REPO = Path(__file__).resolve().parents[1]
DEFAULT_SUMMARY = REPO / "outputs/reports/combined_med_fit_summary.csv"
DEFAULT_OUT = REPO / "outputs/reports/kumo_tabular_all_species_metrics.json"
R_EXPORT = REPO / "R/export_combined_med_pa_tabular.R"
KUMO_PY = REPO / "scripts/run_kumo_tabular_sdm.py"
VENV_PY = REPO / ".venv-kumo/Scripts/python.exe"


def run_cmd(cmd: list[str], cwd: Path) -> int:
    print("+", " ".join(cmd), flush=True)
    return subprocess.call(cmd, cwd=str(cwd))


def flatten_species_result(per_species_json: dict) -> dict:
    row: dict = {
        "species": per_species_json.get("species"),
        "n_train": per_species_json.get("n_train_full"),
        "n_test": per_species_json.get("n_test_holdout"),
        "glm_tss": None,
        "glm_auc": None,
        "kumo_tss": None,
        "kumo_auc": None,
        "wall_seconds": None,
        "peak_ram_mb": None,
        "kumo_error": per_species_json.get("kumo_error"),
    }
    for m in per_species_json.get("metrics") or []:
        name = m.get("model", "")
        if "logistic" in name or name == "sklearn_logistic_glm_proxy":
            row["glm_tss"] = m.get("tss")
            row["glm_auc"] = m.get("roc_auc")
        elif "kumo" in name:
            row["kumo_tss"] = m.get("tss")
            row["kumo_auc"] = m.get("roc_auc")
            row["wall_seconds"] = m.get("wall_seconds")
            row["peak_ram_mb"] = m.get("peak_ram_mb")
    return row


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--summary", type=Path, default=DEFAULT_SUMMARY)
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT)
    parser.add_argument("--rscript", default=r"C:\Program Files\R\R-4.3.2\bin\Rscript.exe")
    parser.add_argument("--python", type=Path, default=VENV_PY)
    parser.add_argument("--device", default="cpu")
    parser.add_argument("--size", default="small")
    parser.add_argument("--max-context-rows", type=int, default=1500)
    parser.add_argument("--species", nargs="*", help="Optional subset (binomial); default all status=ok")
    args = parser.parse_args()

    if not args.summary.exists():
        print(f"Missing {args.summary}; run combined Med SDM first", file=sys.stderr)
        return 1
    py = args.python if args.python.exists() else Path(sys.executable)

    summary = pd.read_csv(args.summary)
    if args.species:
        ok = [s for s in args.species]
    else:
        ok = summary.loc[summary["status"] == "ok", "species"].astype(str).tolist()

    rows: list[dict] = []
    tmp_dir = REPO / "outputs/reports/kumo_tabular_per_species"
    tmp_dir.mkdir(parents=True, exist_ok=True)

    for sp in ok:
        slug = sp.replace(" ", "_")
        csv_path = REPO / f"data/processed/kumo_tabular/{slug}_combined_med_pa_env.csv"
        species_json = tmp_dir / f"{slug}_metrics.json"

        rc = run_cmd(
            [args.rscript, str(R_EXPORT), f"species={sp}"],
            REPO,
        )
        if rc != 0:
            rows.append(
                {
                    "species": sp,
                    "n_train": None,
                    "n_test": None,
                    "glm_tss": None,
                    "glm_auc": None,
                    "kumo_tss": None,
                    "kumo_auc": None,
                    "wall_seconds": None,
                    "peak_ram_mb": None,
                    "kumo_error": f"R export failed (exit {rc})",
                }
            )
            continue

        if not csv_path.exists():
            rows.append(
                {
                    "species": sp,
                    "kumo_error": f"missing export CSV {csv_path}",
                }
            )
            continue

        rc = run_cmd(
            [
                str(py),
                str(KUMO_PY),
                "--data",
                str(csv_path),
                "--device",
                args.device,
                "--size",
                args.size,
                "--max-context-rows",
                str(args.max_context_rows),
                "--out",
                str(species_json),
            ],
            REPO,
        )
        if rc != 0 and not species_json.exists():
            rows.append({"species": sp, "kumo_error": f"kumo script exit {rc}"})
            continue

        payload = json.loads(species_json.read_text(encoding="utf-8"))
        rows.append(flatten_species_result(payload))

    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(rows, indent=2), encoding="utf-8")
    print(f"Wrote {len(rows)} species -> {args.out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())