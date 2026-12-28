#!/usr/bin/env python3
"""Live-run print of the >30 observation species list."""
from pathlib import Path

import pandas as pd

ROOT = Path(__file__).resolve().parents[1]
path = ROOT / "outputs" / "reports" / "species_over_30.csv"
df = pd.read_csv(path)
print(f"file: {path}")
print(f"n_species: {len(df)}")
print(f"study_range: 6W-37E, 30-46N")
print(f"keep_rule: any modeled source count > 30")
print(f"min_max_source_n: {df['max_source_n'].min()}")
print(f"n_with_max_source_n_le_30: {int((df['max_source_n'] <= 30).sum())}")
print("species,medits,gbif,obis,israel_trawl_day,israel_trawl_night,max_source_n,qualifying_sources")
for row in df.itertuples(index=False):
    print(
        f"{row.species},{row.medits},{row.gbif},{row.obis},"
        f"{row.israel_trawl_day},{row.israel_trawl_night},"
        f"{row.max_source_n},{row.qualifying_sources}"
    )
if (df["max_source_n"] <= 30).any():
    raise SystemExit("FAIL: at least one listed species has max_source_n <= 30")
print("PASS: every listed species has more than 30 observations in the study range")
