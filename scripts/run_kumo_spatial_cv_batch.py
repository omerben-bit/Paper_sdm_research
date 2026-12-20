#!/usr/bin/env python3
"""Batch 5-fold Kumo spatial CV for all exported parquet combos."""

from __future__ import annotations

import json
import subprocess
import sys
import time
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
VENV_PY = REPO / ".venv-kumo/Scripts/python.exe"
KUMO_CV = REPO / "scripts/run_kumo_spatial_cv.py"
DATA_ROOT = REPO / "data/processed/kumo_tabular/spatial_cv"
REPORTS = REPO / "outputs/reports"
LOG = REPORTS / "kumo_spatial_cv_batch.log"


def py_exe() -> str:
    if VENV_PY.exists():
        return str(VENV_PY)
    return sys.executable


def discover_parquets() -> list[Path]:
    if not DATA_ROOT.exists():
        return []
    return sorted(DATA_ROOT.glob("*/*_pa_env.parquet"))


def source_species_from_path(pq: Path) -> tuple[str, str]:
    source = pq.parent.name
    species_slug = pq.name.replace("_pa_env.parquet", "")
    species = species_slug.replace("_", " ")
    return source, species


def sp_dot_name(species: str) -> str:
    return species.replace(" ", ".")


def main() -> int:
    parquets = discover_parquets()
    if not parquets:
        print("No parquet under", DATA_ROOT, file=sys.stderr)
        print("Run Rscript R/export_spatial_cv_tabular_for_kumo.R first", file=sys.stderr)
        return 1

    REPORTS.mkdir(parents=True, exist_ok=True)
    rows: list[dict] = []
    t_all = time.perf_counter()

    with LOG.open("a", encoding="utf-8") as logf:
        logf.write(f"\n=== batch start {time.strftime('%Y-%m-%d %H:%M:%S')} ===\n")

        for pq in parquets:
            source, species = source_species_from_path(pq)
            sp_name = sp_dot_name(species)
            meta = pq.with_name(pq.name.replace("_pa_env.parquet", "_export_meta.json"))
            out_kumo = REPORTS / f"spatial_cv_{source}_{sp_name}_kumo_per_fold.csv"
            if out_kumo.exists() and out_kumo.stat().st_size > 200:
                existing = out_kumo.read_text(encoding="utf-8")
                if existing.count("KUMO") >= 10:
                    rows.append(
                        {
                            "source": source,
                            "species": species,
                            "skipped": True,
                            "out_csv": str(out_kumo),
                            "exit_code": 0,
                            "wall_seconds": 0,
                        }
                    )
                    logf.write(f"  skip (exists) {source} {species}\n")
                    continue
            cmd = [
                py_exe(),
                str(KUMO_CV),
                "--parquet",
                str(pq),
                "--meta",
                str(meta),
                "--out",
                str(out_kumo),
            ]
            logf.write(f"RUN {source} {species}\n")
            t0 = time.perf_counter()
            rc = subprocess.call(cmd)
            wall = round(time.perf_counter() - t0, 2)
            rows.append(
                {
                    "source": source,
                    "species": species,
                    "parquet": str(pq),
                    "out_csv": str(out_kumo),
                    "exit_code": rc,
                    "wall_seconds": wall,
                }
            )
            logf.write(f"  exit={rc} wall_s={wall}\n")

        logf.write(f"=== batch done wall_s={round(time.perf_counter() - t_all, 2)} ===\n")

    summary_path = REPORTS / "kumo_spatial_cv_batch_summary.json"
    summary_path.write_text(json.dumps(rows, indent=2), encoding="utf-8")
    print(json.dumps({"n": len(rows), "summary": str(summary_path)}, indent=2))
    failed = sum(1 for r in rows if r["exit_code"] != 0)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())