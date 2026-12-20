import pandas as pd
from pathlib import Path

mit = pd.read_csv(
    Path(r"C:/Users/omerb/Desktop/Master's/Combined_Menachem_Itai_corrected_May_2026_DBG.csv"),
    index_col=0,
    low_memory=False,
)
h = mit.drop_duplicates("SAMPLE_DESC")
for sid in ["10", "12", "14", "3"]:
    sub = h[(h["SESSION_ID"].astype(str) == sid) & (h["Day.Night"] == "D")]
    print("SESSION", sid, "n hauls", len(sub), "depths", sorted(sub["DEPTH"].unique())[:20])
sub10_40 = h[
    (h["SESSION_ID"].astype(str) == "10")
    & (h["DEPTH"] == 40)
    & (h["Day.Night"] == "D")
]
print("SESSION 10 depth 40 day:", len(sub10_40))
if len(sub10_40):
    print(sub10_40[["SAMPLE_DESC", "LATITUDE", "LONGITUDE", "YEAR"]].head())

# second field `b` in sample_id as replicate at same station-depth?
day = pd.read_csv(Path(r"C:/Users/omerb/Downloads/TAU_IOLR_CM_Day.csv"), index_col=0)
print("sample 10-*:", day[day["sample_id"].str.startswith("10-")]["sample_id"].tolist()[:8])

for a, b, dep in [(10, 1, 40), (10, 2, 40), (12, 3, 40)]:
    sub = h[
        (h["MONTH"] == a)
        & (h["DAY"] == b)
        & (h["DEPTH"] == dep)
        & (h["Day.Night"] == "D")
    ]
    print(f"M{a} D{b} depth {dep}: {len(sub)}")
    if len(sub):
        print(sub[["LATITUDE", "LONGITUDE", "YEAR", "SESSION_ID"]].head(2))

print("SESSION_ID unique range", h["SESSION_ID"].min(), h["SESSION_ID"].max())
print("SESSION_ID value counts top", h["SESSION_ID"].value_counts().head())