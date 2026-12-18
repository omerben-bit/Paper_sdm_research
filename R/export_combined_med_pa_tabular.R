#!/usr/bin/env Rscript
# Export combined Med PA table + SDM predictors for tabular ML (e.g. NVIDIA KumoTabular).
#
#   Rscript R/export_combined_med_pa_tabular.R species="Boops boops"
#   Rscript R/export_combined_med_pa_tabular.R species="Boops boops" test_frac=0.2

parse_export_args <- function() {
  args <- commandArgs(trailingOnly = TRUE)
  out <- list(species = "Boops boops", test_frac = 0.2, seed = 42L)
  for (a in args) {
    if (grepl("^species=", a)) {
      out$species <- trimws(sub("^species=", "", a))
    }
    if (grepl("^test_frac=", a)) {
      out$test_frac <- as.numeric(sub("^test_frac=", "", a))
    }
    if (grepl("^seed=", a)) {
      out$seed <- as.integer(sub("^seed=", "", a))
    }
  }
  out
}

#' @return list paths, n_train, n_test, meta)
export_combined_med_pa_tabular <- function(
    species,
    out_dir = file.path(PROJECT_ROOT, "data/processed/kumo_tabular"),
    test_frac = 0.2,
    seed = 42L) {
  if (!exists("PROJECT_ROOT", inherits = TRUE)) {
    source("R/config.R")
  }
  source("R/combined_med_pa_builder.R")
  suppressPackageStartupMessages(library(dplyr))

  built <- build_combined_med_pa_table(species)
  if (!isTRUE(built$ok)) {
    stop("Cannot export: ", built$meta$skip_reason %||% "build failed", call. = FALSE)
  }
  pa <- built$pa
  env <- load_sdm_env_stack(bbox = STUDY_BBOX)
  env <- sdm_filter_expl_var(env)
  pts <- terra::vect(pa, geom = c("x", "y"), crs = "EPSG:4326")
  ex <- terra::extract(env, pts, method = "simple", ID = FALSE)
  df <- dplyr::bind_cols(
    pa %>%
      dplyr::select(scientificName, x, y, presence, data_source),
    ex
  )
  df$presence <- as.integer(df$presence)

  set.seed(seed)
  n_test <- max(1L, floor(nrow(df) * test_frac))
  test_idx <- sample.int(nrow(df), size = n_test)
  df$split <- "train"
  df$split[test_idx] <- "test"

  sp_slug <- gsub(" ", "_", species)
  dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)
  csv_path <- file.path(out_dir, paste0(sp_slug, "_combined_med_pa_env.csv"))
  utils::write.csv(df, csv_path, row.names = FALSE)

  parquet_path <- NA_character_
  if (requireNamespace("arrow", quietly = TRUE)) {
    parquet_path <- file.path(out_dir, paste0(sp_slug, "_combined_med_pa_env.parquet"))
    arrow::write_parquet(df, parquet_path)
  }

  meta_path <- file.path(out_dir, paste0(sp_slug, "_export_meta.json"))
  meta <- list(
    species = species,
    mode = built$meta$mode,
    n_rows = nrow(df),
    n_train = sum(df$split == "train"),
    n_test = sum(df$split == "test"),
    predictors = names(ex),
    test_frac = test_frac,
    seed = seed,
    sources = built$meta$sources
  )
  jsonlite::write_json(meta, meta_path, auto_unbox = TRUE, pretty = TRUE)

  list(
    csv = csv_path,
    parquet = parquet_path,
    meta = meta_path,
    data = df,
    build_meta = built$meta
  )
}

if (sys.nframe() == 0L) {
  source("R/config.R")
  setwd(PROJECT_ROOT)
  source("R/00_packages.R")
  source("R/biomod2_v4_helpers_spatial.R")
  `%||%` <- function(a, b) if (is.null(a)) b else a
  cli <- parse_export_args()
  res <- export_combined_med_pa_tabular(
    cli$species,
    test_frac = cli$test_frac,
    seed = cli$seed
  )
  message("Wrote ", res$csv)
  if (!is.na(res$parquet) && nzchar(res$parquet)) {
    message("Wrote ", res$parquet)
  }
  message("Meta: ", res$meta)
}