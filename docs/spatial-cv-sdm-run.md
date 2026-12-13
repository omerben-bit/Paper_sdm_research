# Spatial block CV SDM (GBIF + MEDITS)

**Walkthrough:** open and **Source** `R/spatial_cv_sdm_walkthrough.R` in RStudio (knobs at top of file; default `RUN_MODELS = FALSE` for a quick inspect-only run). Full run guide and walkthrough tables live in the masters Project store `docs/spatial-cv-sdm-run.md`.

See Project Context doc `docs/spatial-cv-sdm-run.md` in the masters Project store for the full run guide. This copy tracks the **RStudio console tables** section in-repo.

## RStudio console tables

During a run (RStudio **Source** on the driver script, or `Rscript` in the **RStudio terminal**), the pipeline prints **knitr `kable`** tables to the console — same numbers as the CSVs:

- After each species × source: per-fold validation (`MAXNET` BOYCE/ROC for GBIF; `GLM` + `MAXNET` TSS/ROC for MEDITS) plus a **mean** row.
- After merge: combined mean metrics for all species in that source.
- After variable-importance export: top predictors (`mean_across_folds`, up to 5 layers, or all 7 if present).

In an interactive RStudio session, `View()` opens up to three summary data frames (validation means, top predictor per model).

**Preview without re-fitting** (uses existing `outputs/reports/*.csv`):

```r
setwd("C:/Users/omerb/Desktop/Master's")
source("R/config.R")
source("R/biomod2_v4_helpers_spatial.R")
spatial_cv_demo_console_from_reports()
```

For a fresh console output end-to-end, run with `smoke=1`.