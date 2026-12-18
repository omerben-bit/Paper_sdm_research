#!/usr/bin/env python3
"""Fetch Bio-ORACLE 2.2 RCP 2100 surface/bottom temperature zips (sdmpredictors layer URLs).

Run from repo root when R/sdmpredictors download times out:
  python scripts/download_biooracle_2100_layers.py --scenario rcp45

Metadata: Rscript -e "library(sdmpredictors); print(get_layers_info('BO22_RCP45_2100_tempmean_ss')$layer_url)"
"""

from __future__ import annotations

import argparse
import sys
import urllib.request
from pathlib import Path

SCENARIOS = {
    "rcp26": ("RCP26", "BO22_RCP26_2100_tempmean_ss", "BO22_RCP26_2100_tempmean_bdmean"),
    "rcp45": ("RCP45", "BO22_RCP45_2100_tempmean_ss", "BO22_RCP45_2100_tempmean_bdmean"),
    "rcp85": ("RCP85", "BO22_RCP85_2100_tempmean_ss", "BO22_RCP85_2100_tempmean_bdmean"),
}


def layer_url(layer_code: str) -> str:
    import subprocess

    r = subprocess.run(
        [
            "Rscript",
            "-e",
            f"library(sdmpredictors); cat(sdmpredictors::get_layers_info('{layer_code}')$layer_url)",
        ],
        capture_output=True,
        text=True,
        check=False,
    )
    url = (r.stdout or "").strip()
    if not url.startswith("http"):
        raise RuntimeError(f"No URL for {layer_code}: {r.stderr}")
    return url


def download(url: str, dest: Path) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    req = urllib.request.Request(url, headers={"User-Agent": "phd-kb-biooracle/1.0"})
    with urllib.request.urlopen(req, timeout=600) as resp, open(dest, "wb") as out:
        out.write(resp.read())
    print(f"Wrote {dest} ({dest.stat().st_size} bytes)")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--scenario",
        choices=list(SCENARIOS),
        nargs="*",
        default=list(SCENARIOS),
    )
    parser.add_argument(
        "--out-dir",
        type=Path,
        default=Path("data/env/biooracle_future/sdmpredictors_cache"),
    )
    args = parser.parse_args()
    for slug in args.scenario:
        for code in SCENARIOS[slug][1:]:
            url = layer_url(code)
            name = url.rsplit("/", 1)[-1]
            download(url, args.out_dir / name)
    print("Done. Set sdmpredictors_datadir to", args.out_dir, "or rerun R stack build.")
    return 0


if __name__ == "__main__":
    sys.exit(main())