#!/usr/bin/env Rscript
# Bio-ORACLE 2100 scenario projections + suitability change vs combined Med current.
#
# Usage:
#   Rscript R/run_biooracle_2100_change.R
#   Rscript R/run_biooracle_2100_change.R species="Boops boops" scenario=rcp45
#   Rscript R/run_biooracle_2100_change.R stacks_only=1
#   Rscript R/run_biooracle_2100_change.R smoke=1

parse_biooracle_2100_args <- function() {
  args <- commandArgs(trailingOnly = TRUE)
  out <- list(
    species = NULL,
    scenario = NULL,
    stacks_only = FALSE,
    smoke = FALSE,
    force = FALSE
  )
  for (a in args) {
    if (grepl("^species=", a)) {
      out$species <- trimws(strsplit(sub("^species=", "", a), ",", fixed = TRUE)[[1]])
    }
    if (grepl("^scenario=", a)) {
      out$scenario <- trimws(sub("^scenario=", "", a))
    }
    if (grepl("^stacks_only=", a)) {
      out$stacks_only <- isTRUE(as.logical(as.integer(sub("^stacks_only=", "", a))))
    }
    if (grepl("^smoke=", a)) {
      out$smoke <- isTRUE(as.logical(as.integer(sub("^smoke=", "", a))))
    }
    if (grepl("^force=", a)) {
      out$force <- isTRUE(as.logical(as.integer(sub("^force=", "", a))))
    }
  }
  out
}

biooracle_2100_log <- function(...) {
  msg <- paste0(format(Sys.time(), "%Y-%m-%d %H:%M:%S %Z"), " | ", paste(..., collapse = " "))
  message(msg)
  log_path <- file.path(PROJECT_ROOT, "outputs/reports/biooracle_2100_change_run.log")
  dir.create(dirname(log_path), recursive = TRUE, showWarnings = FALSE)
  cat(msg, "\n", file = log_path, append = TRUE)
}

source("R/config.R")
setwd(PROJECT_ROOT)
source("R/00_packages.R")
source("R/biomod2_v4_helpers.R")
source("R/biomod2_v4_helpers_spatial.R")
source("R/download_biooracle_future.R")
source("R/combined_med_future_projection.R")
source("R/run_combined_med_sdm.R")

suppressPackageStartupMessages({
  library(terra)
  library(dplyr)
})
`%||%` <- function(a, b) if (is.null(a)) b else a

cli <- parse_biooracle_2100_args()
resolve_biooracle_scenario_slug <- function(x) {
  alias <- c(rcp26 = "optimistic", rcp45 = "central", rcp85 = "pessimistic")
  if (x %in% names(BIOORACLE_2100_SCENARIOS)) {
    return(x)
  }
  if (x %in% names(alias)) {
    return(alias[[x]])
  }
  stop(
    "Unknown scenario=; use central|optimistic|pessimistic or rcp45|rcp26|rcp85",
    call. = FALSE
  )
}
scenario_slugs <- if (is.null(cli$scenario)) {
  names(BIOORACLE_2100_SCENARIOS)
} else {
  vapply(cli$scenario, resolve_biooracle_scenario_slug, character(1))
}

fit_summary_path <- file.path(PROJECT_ROOT, "outputs/reports/combined_med_fit_summary.csv")
if (!file.exists(fit_summary_path)) {
  stop("Run R/run_combined_med_sdm.R first (missing combined_med_fit_summary.csv)")
}
fit_summary <- read.csv(fit_summary_path, stringsAsFactors = FALSE)
ok_species <- fit_summary$species[fit_summary$status == "ok"]
species_vec <- cli$species %||% ok_species
if (isTRUE(cli$smoke) && is.null(cli$species)) {
  species_vec <- ok_species[1L]
}
if (isTRUE(cli$smoke)) {
  scenario_slugs <- scenario_slugs[1L]
}

reports_dir <- file.path(PROJECT_ROOT, "outputs/reports")
media_dir <- file.path(reports_dir, "media", "biooracle_2100")
maps_root <- file.path(PROJECT_ROOT, OUT_MAPS)
dir.create(media_dir, recursive = TRUE, showWarnings = FALSE)

biooracle_2100_log(
  "START Bio-ORACLE 2100 change | scenarios=", paste(scenario_slugs, collapse = ","),
  "| species=", length(species_vec)
)

stack_meta <- list()
for (slug in scenario_slugs) {
  biooracle_2100_log("Building env stack", slug)
  built <- build_biooracle_2100_sdm_env_stack(slug, force = cli$force)
  stack_meta[[slug]] <- built$meta
}

if (isTRUE(cli$stacks_only)) {
  biooracle_2100_log("stacks_only=1 — done")
  quit(save = "no", status = 0)
}

results <- list()
for (slug in scenario_slugs) {
  env_path <- stack_meta[[slug]]$out_path
  env_future <- terra::rast(env_path)
  sc <- BIOORACLE_2100_SCENARIOS[[slug]]
  for (species in species_vec) {
    sp_name <- gsub(" ", ".", species)
    current_tif <- file.path(maps_root, sp_name, "combined_med_ensemble.tif")
    if (!file.exists(current_tif)) {
      biooracle_2100_log("SKIP", species, slug, "— no current ensemble tif")
      next
    }
    map_dir <- file.path(maps_root, sp_name, "biooracle_2100", sc$slug)
    future_out <- file.path(map_dir, "combined_med_ensemble_2100.tif")
    delta_png <- file.path(media_dir, paste0("delta_", sp_name, "_2100_", sc$slug, ".png"))
    pct_png <- file.path(media_dir, paste0("pct_", sp_name, "_2100_", sc$slug, ".png"))
    fut_png <- file.path(media_dir, paste0("future_", sp_name, "_2100_", sc$slug, ".png"))
    delta_tif <- file.path(map_dir, "delta_suitability.tif")
    pct_tif <- file.path(map_dir, "pct_change_suitability.tif")
    if (!isTRUE(cli$force) && file.exists(future_out) && file.exists(delta_tif) && file.exists(pct_tif)) {
      biooracle_2100_log("SKIP", species, slug, "— existing 2100 maps")
      results[[length(results) + 1L]] <- data.frame(
        species = species,
        scenario_slug = slug,
        scenario_label = sc$label,
        rcp = sc$rcp,
        env_stack = env_path,
        future_tif = future_out,
        delta_tif = delta_tif,
        pct_tif = pct_tif,
        future_png = fut_png,
        delta_png = delta_png,
        pct_png = pct_png,
        stringsAsFactors = FALSE
      )
      next
    }
    proj_name <- paste0("med_2100_", sc$slug)
    biooracle_2100_log("PROJECT", species, "|", sc$label)
    fut_tif <- tryCatch(
      combined_med_project_future_from_disk(species, env_future, proj_name),
      error = function(e) {
        biooracle_2100_log("ERROR", species, slug, "—", conditionMessage(e))
        NA_character_
      }
    )
    if (is.na(fut_tif) || !nzchar(fut_tif) || !file.exists(fut_tif)) {
      next
    }
    dir.create(map_dir, recursive = TRUE, showWarnings = FALSE)
    file.copy(fut_tif, future_out, overwrite = TRUE)

    current_r <- terra::rast(current_tif)
    if (terra::nlyr(current_r) > 1L) {
      current_r <- terra::mean(current_r, na.rm = TRUE)
    }
    future_r <- terra::rast(future_out)
    if (terra::nlyr(future_r) > 1L) {
      future_r <- terra::mean(future_r, na.rm = TRUE)
    }
    if (!terra::compareGeom(future_r, current_r, stopOnError = FALSE)) {
      future_r <- terra::resample(future_r, current_r, method = "bilinear")
    }
    maps <- biooracle_2100_delta_maps(current_r, future_r)
    delta_tif <- file.path(map_dir, "delta_suitability.tif")
    pct_tif <- file.path(map_dir, "pct_change_suitability.tif")
    terra::writeRaster(maps$delta, delta_tif, overwrite = TRUE)
    terra::writeRaster(maps$pct, pct_tif, overwrite = TRUE)

    biooracle_delta_map_png(
      future_r,
      fut_png,
      paste0(species, " — 2100 suitability (", sc$label, ")")
    )
    biooracle_delta_map_png(
      maps$delta,
      delta_png,
      paste0(species, " — Δ suitability (2100 − current, ", sc$label, ")")
    )
    biooracle_delta_map_png(
      maps$pct,
      pct_png,
      paste0(species, " — % change suitability (", sc$label, ")")
    )

    results[[length(results) + 1L]] <- data.frame(
      species = species,
      scenario_slug = slug,
      scenario_label = sc$label,
      rcp = sc$rcp,
      env_stack = env_path,
      future_tif = future_out,
      delta_tif = delta_tif,
      pct_tif = pct_tif,
      future_png = fut_png,
      delta_png = delta_png,
      pct_png = pct_png,
      stringsAsFactors = FALSE
    )
  }
}

summary_df <- if (length(results)) dplyr::bind_rows(results) else data.frame()
summary_path <- file.path(reports_dir, "biooracle_2100_change_summary.csv")
if (file.exists(summary_path)) {
  prev <- utils::read.csv(summary_path, stringsAsFactors = FALSE)
  if (nrow(summary_df)) {
    keep <- prev[
      !paste(prev$species, prev$scenario_slug) %in% paste(summary_df$species, summary_df$scenario_slug),
      ,
      drop = FALSE
    ]
    summary_df <- dplyr::bind_rows(keep, summary_df)
  } else if (nrow(prev)) {
    summary_df <- prev
  }
}
utils::write.csv(summary_df, summary_path, row.names = FALSE)
biooracle_2100_log("Wrote", summary_path, "(", nrow(summary_df), "rows)")
biooracle_2100_log("DONE")