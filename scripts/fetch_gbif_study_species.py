#!/usr/bin/env python3
"""Fetch GBIF parquets for all DATASET_SPECIES (spatial CV PO)."""
from __future__ import annotations

import os
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))

from build_gbif_biooracle import SPECIES as DEFAULT_SPECIES, fetch_gbif_species  # noqa: E402

# Study species (WoRMS) — matches R/config.R DATASET_SPECIES
STUDY_SPECIES = [
    "Boops boops",
    "Sparus aurata",
    "Mullus surmuletus",
    "Pagrus pagrus",
    "Diplodus sargus",
    "Merluccius merluccius",
    "Mullus barbatus",
    "Pagellus erythrinus",
    "Pagellus acarne",
    "Serranus hepatus",
    "Spicara smaris",
    "Zeus faber",
    "Citharus linguatula",
    "Diplodus annularis",
    "Phycis blennoides",
    "Engraulis encrasicolus",
    "Sardina pilchardus",
    "Sardinella aurita",
    "Micromesistius poutassou",
    "Trachurus mediterraneus",
    "Trachurus trachurus",
    "Scomber colias",
]

MAX_RUNTIME_SEC = int(os.environ.get("GBIF_BUILD_MAX_SEC", "7200"))


def main() -> None:
    only = os.environ.get("GBIF_SPECIES_LIST", "").strip()
    if only:
        want = [s.strip() for s in only.split(";") if s.strip()]
    else:
        want = STUDY_SPECIES

    t0 = time.monotonic()
    deadline = t0 + MAX_RUNTIME_SEC
    per_species_budget = max(300, (deadline - t0) / max(len(want), 1))

    for sp in want:
        if time.monotonic() >= deadline:
            print(f"Global deadline — skip remaining after {sp}")
            break
        sp_deadline = min(deadline, time.monotonic() + per_species_budget)
        print(f"\n=== {sp} ===")
        df, complete = fetch_gbif_species(sp, sp_deadline)
        print(f"  rows={len(df)} complete={complete}")

    print(f"\nDone in {(time.monotonic() - t0) / 60:.1f} min")


if __name__ == "__main__":
    main()