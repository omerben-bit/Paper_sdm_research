#!/usr/bin/env Rscript
# Merge per-species spatial CV CSVs + export VI (no fitting).
source("R/config.R")
setwd(PROJECT_ROOT)
source("R/00_packages.R")
source("R/biomod2_v4_helpers_spatial.R")

reports_dir <- file.path(PROJECT_ROOT, "outputs/reports")
sources <- c(
  "gbif", "medits", "obis",
  "israel_trawl_day", "israel_trawl_night"
)
for (src in sources) {
  spatial_cv_merge_species_reports(src, reports_dir = reports_dir)
}
spatial_cv_export_all_variable_importance(DATASET_SPECIES, reports_dir = reports_dir)
if (length(list.files(reports_dir, pattern = "_kumo_per_fold\\.csv$"))) {
  source("R/merge_kumo_spatial_cv_reports.R")
}
message("Merged reports under ", reports_dir)