#!/usr/bin/env Rscript
# Export occurrence×env matrices with spatial CV fold id for Kumo 5-fold scoring.
#
#   Rscript R/export_spatial_cv_tabular_for_kumo.R
#   Rscript R/export_spatial_cv_tabular_for_kumo.R source=medits species="Boops boops"

parse_kumo_export_args <- function() {
  args <- commandArgs(trailingOnly = TRUE)
  out <- list(source = NULL, species = NULL)
  for (a in args) {
    if (grepl("^source=", a)) out$source <- sub("^source=", "", a)
    if (grepl("^species=", a)) out$species <- sub("^species=", "", a)
  }
  out
}

spatial_cv_kumo_blocks_geojson <- function(source) {
  switch(
    source,
    gbif = project_path("data/processed/spatial_cv_blocks_gbif.geojson"),
    medits = project_path("data/processed/spatial_cv_blocks_medits.geojson"),
    obis = project_path("data/processed/spatial_cv_blocks_obis.geojson"),
    israel_trawl_day = project_path("data/processed/spatial_cv_blocks_israel_trawl_day.geojson"),
    israel_trawl_night = project_path("data/processed/spatial_cv_blocks_israel_trawl_night.geojson"),
    stop("Unknown source: ", source, call. = FALSE)
  )
}

#' Species × source combos that already have spatial CV per-fold reports.
spatial_cv_kumo_list_combos <- function(reports_dir = project_path("outputs/reports")) {
  sources <- c(
    "gbif", "medits", "obis",
    "israel_trawl_day", "israel_trawl_night"
  )
  out <- list()
  for (src in sources) {
    pat <- paste0("^spatial_cv_", src, "_(.+)_per_fold\\.csv$")
    paths <- list.files(reports_dir, pattern = pat, full.names = FALSE)
    paths <- paths[!grepl("_kumo_per_fold\\.csv$", paths)]
    for (p in paths) {
      sp_slug <- sub(paste0("^spatial_cv_", src, "_"), "", p)
      sp_slug <- sub("_per_fold\\.csv$", "", sp_slug)
      sp_name <- gsub("\\.", " ", sp_slug)
      out[[length(out) + 1]] <- list(source = src, species = sp_name, sp_slug = sp_slug)
    }
  }
  out
}

#' Build the same biomod2-formatted rows + fold_id as spatial block CV.
build_spatial_cv_kumo_tabular <- function(source, species, env = NULL) {
  if (!exists("PROJECT_ROOT", inherits = TRUE)) {
    source("R/config.R")
  }
  suppressPackageStartupMessages({
    library(dplyr)
    library(biomod2)
  })
  sp_name <- gsub(" ", ".", species)
  if (is.null(env)) {
    env <- load_sdm_env_stack(bbox = STUDY_BBOX)
  }
  blocks <- spatial_cv_kumo_blocks_geojson(source)

  if (identical(source, "gbif")) {
    pres <- load_gbif_presence_folds(species)
    po <- biomod2_format_po_data(pres, env, sp_name, blocks_geojson = blocks)
    meta <- match_fold_ids_to_biomod(
      po$bm.format, po$calib_pts,
      blocks_geojson = blocks, presence_only = TRUE
    )
    presence_only <- TRUE
  } else {
    if (identical(source, "medits")) {
      source("R/medits_pa_builder.R")
      pa <- build_medits_pa_table(species)
      filter_raster <- TRUE
    } else if (identical(source, "obis")) {
      source("R/obis_pa_builder.R")
      pa <- build_obis_pa_table(species)
      filter_raster <- FALSE
    } else if (source %in% c("israel_trawl_day", "israel_trawl_night")) {
      source("R/israel_trawl_pa_builder.R")
      pa <- build_israel_trawl_pa_table(species, source = source)
      filter_raster <- FALSE
    } else {
      stop("Unknown source: ", source, call. = FALSE)
    }
    bm <- biomod2_format_pa_data(pa, env, sp_name, filter.raster = filter_raster)
    pa_fit <- if (identical(source, "medits")) align_pa_to_biomod_format(bm, pa) else pa
    meta <- match_fold_ids_to_biomod(
      bm, pa_fit,
      blocks_geojson = blocks, presence_only = FALSE
    )
    presence_only <- FALSE
  }

  sd <- meta$species_data
  resp_col <- meta$resp_col
  fold_id <- as.integer(meta$fold_id)
  if (any(is.na(fold_id))) {
    stop("Missing fold_id on biomod rows for ", species, " (", source, ")", call. = FALSE)
  }

  drop_cols <- c("x", "y", resp_col, grep("^PA", names(sd), value = TRUE))
  pred_cols <- setdiff(names(sd), drop_cols)
  pred_cols <- pred_cols[!pred_cols %in% c("fold_id", ".join_key")]

  df <- as.data.frame(sd[, pred_cols, drop = FALSE])
  df$presence <- as.integer(sd[[resp_col]])
  df$fold <- fold_id
  df$x <- sd$x
  df$y <- sd$y
  df$row_id <- seq_len(nrow(df))
  df$scientificName <- species
  df$data_source <- source

  list(
    data = df,
    predictors = pred_cols,
    presence_only = presence_only,
    species = species,
    sp_slug = sp_name,
    source = source
  )
}

export_spatial_cv_kumo_parquet <- function(
    source,
    species,
    out_root = file.path(PROJECT_ROOT, "data/processed/kumo_tabular/spatial_cv"),
    env = NULL) {
  built <- build_spatial_cv_kumo_tabular(source, species, env = env)
  df <- built$data
  sp_slug <- gsub(" ", "_", built$species)
  out_dir <- file.path(out_root, source)
  dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)
  pq <- file.path(out_dir, paste0(sp_slug, "_pa_env.parquet"))
  if (!requireNamespace("arrow", quietly = TRUE)) {
    utils::install.packages("arrow", repos = "https://cloud.r-project.org")
  }
  arrow::write_parquet(df, pq)
  meta_path <- file.path(out_dir, paste0(sp_slug, "_export_meta.json"))
  jsonlite::write_json(
    list(
      species = built$species,
      source = source,
      presence_only = built$presence_only,
      n_rows = nrow(df),
      predictors = built$predictors,
      n_folds = length(unique(df$fold)),
      folds = sort(unique(df$fold))
    ),
    meta_path,
    auto_unbox = TRUE,
    pretty = TRUE
  )
  list(parquet = pq, meta = meta_path, n_rows = nrow(df))
}

if (sys.nframe() == 0L) {
  source("R/config.R")
  setwd(PROJECT_ROOT)
  source("R/00_packages.R")
  source("R/biomod2_v4_helpers_spatial.R")
  source("R/medits_pa_builder.R")
  source("R/obis_pa_builder.R")
  source("R/israel_trawl_pa_builder.R")
  if (!requireNamespace("jsonlite", quietly = TRUE)) {
    utils::install.packages("jsonlite", repos = "https://cloud.r-project.org")
  }

  cli <- parse_kumo_export_args()
  combos <- spatial_cv_kumo_list_combos()
  if (!is.null(cli$source)) {
    combos <- Filter(function(z) identical(z$source, cli$source), combos)
  }
  if (!is.null(cli$species)) {
    combos <- Filter(function(z) identical(z$species, cli$species), combos)
  }
  if (!length(combos)) {
    message("No spatial_cv_*_per_fold.csv combos to export")
    quit(save = "no", status = 0)
  }

  env <- load_sdm_env_stack(bbox = STUDY_BBOX)
  ok <- 0L
  for (cmb in combos) {
    msg <- paste(cmb$source, cmb$species, sep = " · ")
    res <- tryCatch(
      export_spatial_cv_kumo_parquet(cmb$source, cmb$species, env = env),
      error = function(e) {
        message("SKIP ", msg, " — ", conditionMessage(e))
        NULL
      }
    )
    if (!is.null(res)) {
      ok <- ok + 1L
      message("OK ", msg, " → ", res$parquet, " (n=", res$n_rows, ")")
    }
  }
  message("Exported ", ok, " / ", length(combos), " combos")
}