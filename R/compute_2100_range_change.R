#!/usr/bin/env Rscript
# Suitable-area change vs present for combined-Med ensembles projected to 2100.
# Suitable cells are those at or above the ensemble TSS cutoff on the 0-1000 map.
# Usage: Rscript R/compute_2100_range_change.R

source("R/config.R")
setwd(PROJECT_ROOT)
source("R/00_packages.R")
source("R/biomod2_v4_helpers.R")
source("R/combined_med_future_projection.R")

suppressPackageStartupMessages({
  library(terra)
  library(dplyr)
})

reports_dir <- file.path(PROJECT_ROOT, "outputs/reports")
maps_root <- file.path(PROJECT_ROOT, OUT_MAPS)
fit <- utils::read.csv(file.path(reports_dir, "combined_med_fit_summary.csv"), stringsAsFactors = FALSE)
ok_species <- fit$species[fit$status == "ok"]

cutoff_from_eval <- function(ev, metric) {
  if (is.null(ev) || !nrow(ev) || !"metric.eval" %in% names(ev)) {
    return(NA_real_)
  }
  hit <- ev$metric.eval == metric & !is.na(ev$cutoff)
  if (!any(hit)) {
    return(NA_real_)
  }
  mean(as.numeric(ev$cutoff[hit]))
}

ensemble_suitability_cutoff <- function(species) {
  sp_name <- gsub(" ", ".", species)
  model_dir <- file.path(PROJECT_ROOT, OUT_MODELS, sp_name, "combined_med_final")
  with_biomod_workdir(model_dir, {
    ev <- NULL
    ens_path <- file.path(sp_name, paste0(sp_name, ".combined_med_final.ensemble.models.out"))
    if (file.exists(ens_path)) {
      bm.em <- combined_med_load_biomod_out(model_dir, sp_name, "combined_med_final", "ensemble.models")
      ev <- as.data.frame(biomod2::get_evaluations(bm.em))
    }
    if (is.null(ev) || !nrow(ev)) {
      bm.mod <- combined_med_load_biomod_out(model_dir, sp_name, "combined_med_final", "models")
      ev <- as.data.frame(biomod2::get_evaluations(bm.mod))
    }
    tss <- cutoff_from_eval(ev, "TSS")
    if (!is.na(tss)) {
      return(list(cutoff = tss, metric = "TSS"))
    }
    boyce <- cutoff_from_eval(ev, "BOYCE")
    if (!is.na(boyce)) {
      return(list(cutoff = boyce, metric = "BOYCE"))
    }
    list(cutoff = NA_real_, metric = NA_character_)
  })
}

suitable_cells <- function(r, cutoff) {
  vals <- terra::values(r, mat = FALSE)
  sum(!is.na(vals) & vals >= cutoff)
}

cutoff_rows <- list()
change_rows <- list()
scenarios <- list(
  list(slug = "optimistic", folder = "rcp26", rcp = "RCP26", label = "Optimistic — RCP2.6"),
  list(slug = "central", folder = "rcp45", rcp = "RCP45", label = "Central — RCP4.5 (~SSP2-4.5)"),
  list(slug = "pessimistic", folder = "rcp85", rcp = "RCP85", label = "Pessimistic — RCP8.5")
)

present_suitability <- function(species, current_tif) {
  current_r <- terra::rast(current_tif)
  if (terra::nlyr(current_r) > 1L) {
    current_r <- terra::mean(current_r, na.rm = TRUE)
  }
  mx <- as.numeric(terra::minmax(current_r)[2])
  if (!is.na(mx) && mx <= 10) {
    sp_name <- gsub(" ", ".", species)
    proj_dir <- file.path(PROJECT_ROOT, OUT_MODELS, sp_name, "combined_med_final", sp_name, "proj_med_current")
    proj <- list.files(proj_dir, pattern = "\\.tif$", full.names = TRUE)
    proj <- proj[!grepl("ClampingMask|EMmean|ensemble", proj, ignore.case = TRUE)]
    if (length(proj)) {
      st <- terra::rast(proj[[1]])
      current_r <- terra::mean(st, na.rm = TRUE)
    }
  }
  current_r
}

for (i in seq_along(ok_species)) {
  species <- ok_species[[i]]
  sp_name <- gsub(" ", ".", species)
  current_tif <- file.path(maps_root, sp_name, "combined_med_ensemble.tif")
  message(format(Sys.time(), "%H:%M:%S"), " RANGE ", i, "/", length(ok_species), " ", species)
  if (!file.exists(current_tif)) {
    next
  }
  cutoff_info <- tryCatch(
    ensemble_suitability_cutoff(species),
    error = function(e) {
      message("CUTOFF ERROR ", species, " — ", conditionMessage(e))
      list(cutoff = NA_real_, metric = NA_character_)
    }
  )
  cutoff <- cutoff_info$cutoff
  cutoff_metric <- cutoff_info$metric
  cutoff_rows[[length(cutoff_rows) + 1L]] <- data.frame(
    species = species,
    cutoff_metric = cutoff_metric,
    tss_cutoff = cutoff,
    stringsAsFactors = FALSE
  )
  if (is.na(cutoff)) {
    next
  }
  current_r <- present_suitability(species, current_tif)
  n_now <- suitable_cells(current_r, cutoff)
  for (sc in scenarios) {
    future_tif <- file.path(maps_root, sp_name, "biooracle_2100", sc$folder, "combined_med_ensemble_2100.tif")
    if (!file.exists(future_tif)) {
      next
    }
    future_r <- terra::rast(future_tif)
    if (!terra::compareGeom(future_r, current_r, stopOnError = FALSE)) {
      future_r <- terra::resample(future_r, current_r, method = "bilinear")
    }
    n_fut <- suitable_cells(future_r, cutoff)
    pct <- if (n_now > 0) (n_fut - n_now) / n_now * 100 else NA_real_
    direction <- if (is.na(pct)) {
      "undefined"
    } else if (n_fut < n_now) {
      "lose"
    } else if (n_fut > n_now) {
      "gain"
    } else {
      "unchanged"
    }
    change_rows[[length(change_rows) + 1L]] <- data.frame(
      species = species,
      scenario_slug = sc$slug,
      scenario_label = sc$label,
      rcp = sc$rcp,
      cutoff_metric = cutoff_metric,
      tss_cutoff = cutoff,
      suitable_cells_present = n_now,
      suitable_cells_2100 = n_fut,
      pct_change_suitable_area = pct,
      direction = direction,
      stringsAsFactors = FALSE
    )
  }
}

cutoff_df <- if (length(cutoff_rows)) dplyr::bind_rows(cutoff_rows) else data.frame()
change_df <- if (length(change_rows)) dplyr::bind_rows(change_rows) else data.frame()
utils::write.csv(cutoff_df, file.path(reports_dir, "combined_med_ensemble_tss_cutoff.csv"), row.names = FALSE)
utils::write.csv(change_df, file.path(reports_dir, "biooracle_2100_suitable_area_change.csv"), row.names = FALSE)
message("Wrote cutoffs ", nrow(cutoff_df), " and range-change rows ", nrow(change_df))
