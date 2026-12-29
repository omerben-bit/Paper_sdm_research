#!/usr/bin/env Rscript
# Rebuild biooracle_2100_change_summary.csv from maps already on disk.

source("R/config.R")
setwd(PROJECT_ROOT)

reports_dir <- file.path(PROJECT_ROOT, "outputs/reports")
media_dir <- file.path(reports_dir, "media", "biooracle_2100")
maps_root <- file.path(PROJECT_ROOT, OUT_MAPS)
fit <- utils::read.csv(file.path(reports_dir, "combined_med_fit_summary.csv"), stringsAsFactors = FALSE)
ok_species <- fit$species[fit$status == "ok"]

scenarios <- list(
  list(slug = "central", folder = "rcp45", rcp = "RCP45", label = "Central — RCP4.5 (~SSP2-4.5)", stack = "data/env/biooracle_future/sdm_env_stack_2100_rcp45.tif"),
  list(slug = "optimistic", folder = "rcp26", rcp = "RCP26", label = "Optimistic — RCP2.6", stack = "data/env/biooracle_future/sdm_env_stack_2100_rcp26.tif"),
  list(slug = "pessimistic", folder = "rcp85", rcp = "RCP85", label = "Pessimistic — RCP8.5", stack = "data/env/biooracle_future/sdm_env_stack_2100_rcp85.tif")
)

rows <- list()
for (species in ok_species) {
  sp_name <- gsub(" ", ".", species)
  for (sc in scenarios) {
    map_dir <- file.path(maps_root, sp_name, "biooracle_2100", sc$folder)
    future_out <- file.path(map_dir, "combined_med_ensemble_2100.tif")
    delta_tif <- file.path(map_dir, "delta_suitability.tif")
    pct_tif <- file.path(map_dir, "pct_change_suitability.tif")
    if (!file.exists(future_out)) next
    rows[[length(rows) + 1L]] <- data.frame(
      species = species,
      scenario_slug = sc$slug,
      scenario_label = sc$label,
      rcp = sc$rcp,
      env_stack = sc$stack,
      future_tif = normalizePath(future_out, winslash = "/", mustWork = FALSE),
      delta_tif = normalizePath(delta_tif, winslash = "/", mustWork = FALSE),
      pct_tif = normalizePath(pct_tif, winslash = "/", mustWork = FALSE),
      future_png = normalizePath(file.path(media_dir, paste0("future_", sp_name, "_2100_", sc$folder, ".png")), winslash = "/", mustWork = FALSE),
      delta_png = normalizePath(file.path(media_dir, paste0("delta_", sp_name, "_2100_", sc$folder, ".png")), winslash = "/", mustWork = FALSE),
      pct_png = normalizePath(file.path(media_dir, paste0("pct_", sp_name, "_2100_", sc$folder, ".png")), winslash = "/", mustWork = FALSE),
      stringsAsFactors = FALSE
    )
  }
}
out <- if (length(rows)) do.call(rbind, rows) else data.frame()
utils::write.csv(out, file.path(reports_dir, "biooracle_2100_change_summary.csv"), row.names = FALSE)
message("Wrote ", nrow(out), " rows")
