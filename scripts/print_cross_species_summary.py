"""Print the cross-species summary numbers used on the SDM summary page."""
from pathlib import Path
import csv

ROOT = Path(__file__).resolve().parents[1]
path = ROOT / "outputs" / "reports" / "cross_species_summary.csv"
print(f"file: {path}")
if not path.exists():
    raise SystemExit("missing cross_species_summary.csv")

rows = list(csv.DictReader(path.open(encoding="utf-8")))
vals = {r["item"]: r["value"] for r in rows}

def num(key):
    raw = vals.get(key, "")
    try:
        return float(raw)
    except (TypeError, ValueError):
        return None

print("CROSS-SPECIES SUMMARY")
print(f"MEDITS TSS n_species: {vals.get('medits_tss_n_species')} mean: {vals.get('medits_tss_mean')} median: {vals.get('medits_tss_median')}")
print(f"GBIF Boyce n_species: {vals.get('gbif_boyce_n_species')} mean: {vals.get('gbif_boyce_mean')} median: {vals.get('gbif_boyce_median')}")
print(f"Temperature importance n_species: {vals.get('temp_n_species')}")
print(f"thetao mean: {vals.get('thetao_importance_mean')} median: {vals.get('thetao_importance_median')}")
print(f"tob mean: {vals.get('tob_importance_mean')} median: {vals.get('tob_importance_median')}")
print(
    "temperature top predictor: "
    f"{vals.get('temperature_top_n')} / {vals.get('temp_n_species')} "
    f"share: {vals.get('temperature_top_share')}"
)
for slug, label in (("rcp26", "RCP 2.6"), ("rcp45", "RCP 4.5"), ("rcp85", "RCP 8.5")):
    print(
        f"{label} n_species: {vals.get(slug + '_n_species')} "
        f"mean_pct: {vals.get(slug + '_mean_pct')} "
        f"median_pct: {vals.get(slug + '_median_pct')} "
        f"lose: {vals.get(slug + '_n_lose')} "
        f"gain: {vals.get(slug + '_n_gain')} "
        f"unchanged: {vals.get(slug + '_n_unchanged')}"
    )
print("oxygen_and_production: held at present CMEMS values; only thetao and tob change in the 2100 stacks")

needed = [
    "medits_tss_mean", "medits_tss_median", "gbif_boyce_mean", "gbif_boyce_median",
    "thetao_importance_mean", "tob_importance_mean", "temperature_top_share",
    "rcp26_mean_pct", "rcp45_mean_pct", "rcp85_mean_pct",
]
missing = [k for k in needed if num(k) is None]
if missing:
    print("FAIL: missing summary numbers:", ", ".join(missing))
    raise SystemExit(1)
print("PASS: cross-species summary numbers are present")
