import pandas as pd
from pathlib import Path

SPECIES = [
    "Boops boops",
    "Sparus aurata",
    "Mullus surmuletus",
    "Pagrus pagrus",
    "Diplodus sargus",
    "Engraulis encrasicolus",
    "Sardina pilchardus",
    "Sardinella aurita",
    "Micromesistius poutassou",
    "Trachurus mediterraneus",
]
down = Path(r"C:/Users/omerb/Downloads")


def haul_coords(sid):
    sid = str(sid).strip()
    if "_" in sid:
        p = sid.split("_")
        return float(p[0]), float(p[1]), float(p[2]), True
    return None, None, None, False


def presences(path):
    w = pd.read_csv(path, index_col=0)
    rows = []
    for sp in SPECIES:
        if sp not in w.columns:
            rows.append((sp, 0, 0))
            continue
        has = w[sp].fillna(0).astype(float) > 0
        coord_ok = w["sample_id"].map(lambda s: haul_coords(s)[3])
        rows.append((sp, int(has.sum()), int((has & coord_ok).sum())))
    return pd.DataFrame(rows, columns=["species", "pres_hauls_all", "pres_hauls_coord"])


for name in ["TAU_IOLR_CM_Day.csv", "TAU_IOLR_CM_Night.csv"]:
    print(name)
    print(presences(down / name).to_string(index=False))