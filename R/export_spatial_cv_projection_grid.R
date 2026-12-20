#!/usr/bin/env Rscript
# Sample Mediterranean env grid for Kumo winner map scoring (CPU batched queries).
source("R/config.R")
setwd(PROJECT_ROOT)
source("R/00_packages.R")
source("R/biomod2_v4_helpers_spatial.R")
suppressPackageStartupMessages(library(terra))

out <- file.path(PROJECT_ROOT, "data/processed/kumo_tabular/spatial_cv_grid_sample.parquet")
n_samp <- 12000L
set.seed(42L)
env <- load_sdm_env_stack(bbox = STUDY_BBOX)
env <- sdm_filter_expl_var(env)
samp <- terra::spatSample(
  env, size = n_samp, method = "random", df = TRUE, na.rm = TRUE, xy = TRUE
)
if (!("x" %in% names(samp))) {
  if (all(c("lon", "lat") %in% names(samp))) {
    samp$x <- samp$lon
    samp$y <- samp$lat
  } else {
    pts <- terra::spatSample(env, size = n_samp, method = "random", xy = TRUE, na.rm = TRUE)
    pts <- as.data.frame(pts)
    names(pts)[1:2] <- c("x", "y")
    vals <- terra::extract(env, pts[, c("x", "y")], method = "simple", ID = FALSE)
    samp <- cbind(pts, vals)
  }
}
if (!requireNamespace("arrow", quietly = TRUE)) {
  utils::install.packages("arrow", repos = "https://cloud.r-project.org")
}
dir.create(dirname(out), recursive = TRUE, showWarnings = FALSE)
arrow::write_parquet(samp, out)
message("Wrote grid sample n=", nrow(samp), " → ", out)