"""Match TAU wide haul rows to MIT SAMPLE_DESC via species count fingerprints."""
import hashlib
from pathlib import Path

import pandas as pd

ROOT = Path(r"C:/Users/omerb/Desktop/Master's")
DOWN = Path(r"C:/Users/omerb/Downloads")


def haul_fingerprint(df: pd.DataFrame, id_col: str) -> pd.DataFrame:
    species_cols = [c for c in df.columns if c not in (id_col,)]
    rows = []
    for _, r in df.iterrows():
        parts = []
        for sp in species_cols:
            v = int(r[sp]) if pd.notna(r[sp]) else 0
            if v > 0:
                parts.append(f"{sp}:{v}")
        parts.sort()
        sig = hashlib.md5("|".join(parts).encode()).hexdigest()
        rows.append({id_col: r[id_col], "signature": sig, "n_species": len(parts)})
    return pd.DataFrame(rows)


def mit_fingerprints(mit: pd.DataFrame) -> pd.DataFrame:
    g = mit.groupby(["SAMPLE_DESC", "ID_SPECIES"], as_index=False).size()
    g = g.rename(columns={"size": "cnt"})
    rows = []
    for desc, sub in g.groupby("SAMPLE_DESC"):
        parts = [
            f"{r.ID_SPECIES}:{int(r.cnt)}"
            for _, r in sub.iterrows()
            if int(r.cnt) > 0
        ]
        parts.sort()
        sig = hashlib.md5("|".join(parts).encode()).hexdigest()
        haul = mit[mit["SAMPLE_DESC"] == desc].iloc[0]
        rows.append(
            {
                "SAMPLE_DESC": desc,
                "signature": sig,
                "LATITUDE": haul["LATITUDE"],
                "LONGITUDE": haul["LONGITUDE"],
                "DEPTH": haul["DEPTH"],
                "Day.Night": haul["Day.Night"],
                "n_species": len(parts),
            }
        )
    return pd.DataFrame(rows)


def match_file(path: Path, dn: str):
    wide = pd.read_csv(path, index_col=0)
    fp_tau = haul_fingerprint(wide, "sample_id")
    mit = pd.read_csv(
        ROOT / "Combined_Menachem_Itai_corrected_May_2026_DBG.csv",
        index_col=0,
        low_memory=False,
    )
    mit_h = mit[mit["Day.Night"] == dn]
    fp_mit = mit_fingerprints(mit_h)
    j = fp_tau.merge(fp_mit, on="signature", how="left")
    rate = j["LATITUDE"].notna().mean()
    print(path.name, dn, f"match {j['LATITUDE'].notna().sum()}/{len(j)} ({100*rate:.1f}%)")
  # duplicates?
    dup = j[j.duplicated("signature", keep=False) & j["LATITUDE"].notna()]
    print("  ambiguous signatures", len(dup))
    bad = j[j["LATITUDE"].isna()]["sample_id"].head(5).tolist()
    print("  unmatched examples", bad)
    return j


if __name__ == "__main__":
    match_file(DOWN / "TAU_IOLR_CM_Day.csv", "D")
    match_file(DOWN / "TAU_IOLR_CM_Night.csv", "N")