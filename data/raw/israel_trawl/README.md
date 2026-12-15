# Israel trawl (TAU / IOLR)

Wide haul × species count matrices from Tel Aviv University / Israel Oceanographic and Limnological Research demersal surveys.

| File | Original download | Rows (hauls) |
|------|-------------------|--------------|
| `tau_iolr_cm_day.csv` | `C:\Users\omerb\Downloads\TAU_IOLR_CM_Day.csv` | 158 |
| `tau_iolr_cm_night.csv` | `C:\Users\omerb\Downloads\TAU_IOLR_CM_Night.csv` | 133 |

**Columns:** `sample_id` + scientific names (counts per haul).  
**PA semantics:** presence = count &gt; 0; absence = count == 0 on hauls with coordinates.

**Coordinates:** `israel_trawl_haul_coordinates.csv` (run `py -3 scripts/build_israel_trawl_haul_meta.py`).  
`sample_id` is either embedded `lat_lon_depth_...` or short `station-tow-depth-D|N` (partial georeferencing).

Optional reference: `dwca/` — MEDOBIS IPT dump (`fish_invertebrates_israelimediterraneansea` v1.1).