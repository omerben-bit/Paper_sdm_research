#!/usr/bin/env Rscript
# Spatial k=5 CV SDM — GBIF (PO) + MEDITS (PA) + OBIS (PA, documented absences only)
#
# Usage:
#   Rscript R/run_spatial_cv_sdm_gbif_medits.R
#   Rscript R/run_spatial_cv_sdm_gbif_medits.R source=gbif species="Boops boops"
#   Rscript R/run_spatial_cv_sdm_gbif_medits.R source=obis species="Boops boops" smoke=1
#   Rscript R/run_spatial_cv_sdm_gbif_medits.R source=both smoke=1
#
# Args (key=value, optional):
#   source = gbif | medits | obis | israel_trawl_day | israel_trawl_night |
#            israel_trawl | both | all
#            (default both; all = gbif+medits+obis+israel_trawl_day+israel_trawl_night)
#   species = comma-separated WoRMS names (default DATASET_SPECIES)
#   smoke = 1  — smaller sample / one species for quick test
#
# Env:
#   SPATIAL_CV_EXTRA_MODELS = TRUE | 1 | yes  — fit extended model sets (see spatial_cv_models())
#   (unset or FALSE) — GLM+MAXNET (PA) or MAXNET only (GBIF PO)

parse_spatial_cv_args <- function() {
  args <- commandArgs(trailingOnly = TRUE)
  out <- list(source = "both", species = NULL, smoke = FALSE)
  for (a in args) {
    if (grepl("^source=", a)) out$source <- sub("^source=", "", a)
    if (grepl("^species=", a)) {
      out$species <- strsplit(sub("^species=", "", a), ",", fixed = TRUE)[[1]]
      out$species <- trimws(out$species)
    }
    if (grepl("^smoke=", a)) out$smoke <- as.logical(as.integer(sub("^smoke=", "", a)))
  }
  out
}

log_ts <- function(...) {
  msg <- paste0(format(Sys.time(), "%Y-%m-%d %H:%M:%S %Z"), " | ", paste(..., collapse = " "))
  message(msg)
  log_path <- file.path(PROJECT_ROOT, "outputs/reports/spatial_cv_sdm_run.log")
  dir.create(dirname(log_path), recursive = TRUE, showWarnings = FALSE)
  cat(msg, "\n", file = log_path, append = TRUE)
}

spatial_cv_report_done <- function(source, species) {
  sp_name <- gsub(" ", ".", species)
  path <- file.path(PROJECT_ROOT, "outputs/reports", paste0("spatial_cv_", source, "_", sp_name, "_per_fold.csv"))
  file.exists(path)
}

run_one_gbif <- function(species, env) {
  sp_name <- gsub(" ", ".", species)
  if (spatial_cv_report_done("gbif", species)) {
    log_ts("Skip GBIF", species, "— existing per-fold report")
    return(invisible(NULL))
  }
  log_ts("GBIF PO SDM start:", species)

  pres <- load_gbif_presence_folds(species)
  if (!nrow(pres)) {
    log_ts("Skip GBIF", species, "— no folded presences")
    return(invisible(NULL))
  }

  model_dir <- file.path(OUT_MODELS, sp_name, "spatial_cv_gbif")
  with_biomod_workdir(model_dir, {
    po <- biomod2_format_po_data(
      pres,
      env,
      sp_name,
      blocks_geojson = file.path(PROJECT_ROOT, "data/processed/spatial_cv_blocks_gbif.geojson")
    )
    bm.mod <- biomod2_run_spatial_cv(
      po$bm.format,
      po$calib_pts,
      modeling.id = "spatial_cv_gbif",
      presence_only = TRUE,
      blocks_geojson = file.path(PROJECT_ROOT, "data/processed/spatial_cv_blocks_gbif.geojson")
    )
    spatial_cv_write_reports(
      bm.mod, "gbif", species, sp_name,
      reports_dir = file.path(PROJECT_ROOT, "outputs/reports")
    )
    invisible(bm.mod)
  })
}

run_one_obis <- function(species, env) {
  sp_name <- gsub(" ", ".", species)
  if (spatial_cv_report_done("obis", species)) {
    log_ts("Skip OBIS", species, "— existing per-fold report")
    return(invisible(NULL))
  }
  log_ts("OBIS PA SDM start:", species)

  pa <- tryCatch(
    build_obis_pa_table(species),
    error = function(e) {
      log_ts("Skip OBIS", species, "—", conditionMessage(e))
      NULL
    }
  )
  if (is.null(pa) || sum(pa$presence == 1L) < MIN_RECORDS) {
    return(invisible(NULL))
  }

  model_dir <- file.path(OUT_MODELS, sp_name, "spatial_cv_obis")
  SDM_PRESENCE_ONLY <- FALSE
  tryCatch(
    with_biomod_workdir(model_dir, {
      bm <- biomod2_format_pa_data(pa, env, sp_name, filter.raster = FALSE)
      pa_fit <- align_pa_to_biomod_format(bm, pa)
      bm.mod <- biomod2_run_spatial_cv(
        bm,
        pa_fit,
        modeling.id = "spatial_cv_obis",
        presence_only = FALSE,
        blocks_geojson = file.path(PROJECT_ROOT, "data/processed/spatial_cv_blocks_obis.geojson")
      )
      tryCatch(
        spatial_cv_write_reports(
          bm.mod, "obis", species, sp_name,
          reports_dir = file.path(PROJECT_ROOT, "outputs/reports")
        ),
        error = function(e) {
          log_ts("OBIS reports skip", species, "—", conditionMessage(e))
        }
      )
      invisible(bm.mod)
    }),
    error = function(e) {
      log_ts("OBIS modeling skip", species, "—", conditionMessage(e))
    }
  )
}

israel_full_fit_row <- function(species, source, status, n_pres, n_abs, algorithms, skip_reason) {
  data.frame(
    species = species,
    source = source,
    status = status,
    n_presences = n_pres,
    n_absences = n_abs,
    algorithms = algorithms,
    skip_reason = skip_reason,
    stringsAsFactors = FALSE
  )
}

write_israel_full_fit_summary <- function(row, reports_dir) {
  path <- file.path(reports_dir, "israel_full_sample_fit_summary.csv")
  prev <- if (file.exists(path)) {
    utils::read.csv(path, stringsAsFactors = FALSE)
  } else {
    row[0, , drop = FALSE]
  }
  keep <- !(prev$species == row$species & prev$source == row$source)
  out <- rbind(prev[keep, , drop = FALSE], row)
  utils::write.csv(out, path, row.names = FALSE)
  invisible(path)
}

run_one_israel_trawl <- function(species, env, source) {
  sp_name <- gsub(" ", ".", species)
  reports_dir <- file.path(PROJECT_ROOT, "outputs/reports")
  fit_summary <- file.path(reports_dir, "israel_full_sample_fit_summary.csv")
  if (file.exists(fit_summary)) {
    prev <- utils::read.csv(fit_summary, stringsAsFactors = FALSE)
    hit <- prev$species == species & prev$source == source
    if (any(hit) && prev$status[hit][1] %in% c("fitted", "skipped")) {
      log_ts("Skip", source, species, "— existing full-sample summary row")
      return(invisible(NULL))
    }
  }
  log_ts("Israel trawl full-sample SDM start:", source, species)

  pa <- tryCatch(
    build_israel_trawl_pa_table(species, source = source, assign_folds = FALSE),
    error = function(e) {
      log_ts("Skip", source, species, "—", conditionMessage(e))
      write_israel_full_fit_summary(
        israel_full_fit_row(species, source, "skipped", NA_integer_, NA_integer_, NA_character_, conditionMessage(e)),
        reports_dir
      )
      NULL
    }
  )
  if (is.null(pa)) {
    return(invisible(NULL))
  }
  n_pres <- sum(pa$presence == 1L)
  n_abs <- sum(pa$presence == 0L)
  if (n_pres < MIN_RECORDS) {
    reason <- sprintf("presences=%d < MIN_RECORDS=%d", n_pres, MIN_RECORDS)
    log_ts("Skip", source, species, "—", reason)
    write_israel_full_fit_summary(
      israel_full_fit_row(species, source, "skipped", n_pres, n_abs, NA_character_, reason),
      reports_dir
    )
    return(invisible(NULL))
  }
  if (n_abs < 1L) {
    reason <- sprintf("absences=%d; full-sample PA fit needs both classes", n_abs)
    log_ts("Skip", source, species, "—", reason)
    write_israel_full_fit_summary(
      israel_full_fit_row(species, source, "skipped", n_pres, n_abs, NA_character_, reason),
      reports_dir
    )
    return(invisible(NULL))
  }

  model_dir <- file.path(OUT_MODELS, sp_name, paste0("israel_full_", source))
  SDM_PRESENCE_ONLY <- FALSE
  fit <- tryCatch(
    with_biomod_workdir(model_dir, {
      bm <- biomod2_format_pa_data(pa, env, sp_name, filter.raster = FALSE)
      bm.mod <- biomod2_run_full_sample(
        bm,
        modeling.id = paste0("israel_full_", source),
        presence_only = FALSE
      )
      built <- biomod2::get_built_models(bm.mod)
      if (is.null(built) || !length(built)) {
        stop("biomod2 wrote no full-sample models", call. = FALSE)
      }
      built
    }),
    error = function(e) {
      log_ts("Israel trawl modeling skip", source, species, "—", conditionMessage(e))
      e
    }
  )
  if (inherits(fit, "error")) {
    write_israel_full_fit_summary(
      israel_full_fit_row(
        species, source, "skipped", n_pres, n_abs, NA_character_,
        paste0("full-sample fit failed: ", conditionMessage(fit))
      ),
      reports_dir
    )
    return(invisible(NULL))
  }
  algos <- unique(sub("^.*_", "", fit))
  write_israel_full_fit_summary(
    israel_full_fit_row(
      species, source, "fitted", n_pres, n_abs,
      paste(algos, collapse = "+"),
      NA_character_
    ),
    reports_dir
  )
  log_ts("Israel full-sample fit", source, species, "models=", paste(fit, collapse = ","))
  invisible(fit)
}

run_one_medits <- function(species, env) {
  sp_name <- gsub(" ", ".", species)
  if (spatial_cv_report_done("medits", species)) {
    log_ts("Skip MEDITS", species, "— existing per-fold report")
    return(invisible(NULL))
  }
  log_ts("MEDITS PA SDM start:", species)

  pa <- build_medits_pa_table(species)
  if (sum(pa$presence == 1L) < MIN_RECORDS) {
    log_ts("Skip MEDITS", species, "— presences=", sum(pa$presence == 1L))
    return(invisible(NULL))
  }

  model_dir <- file.path(OUT_MODELS, sp_name, "spatial_cv_medits")
  SDM_PRESENCE_ONLY <- FALSE
  with_biomod_workdir(model_dir, {
    bm <- biomod2_format_pa_data(pa, env, sp_name)
    bm.mod <- biomod2_run_spatial_cv(
      bm,
      pa,
      modeling.id = "spatial_cv_medits",
      presence_only = FALSE,
      blocks_geojson = file.path(PROJECT_ROOT, "data/processed/spatial_cv_blocks_medits.geojson")
    )
    spatial_cv_write_reports(
      bm.mod, "medits", species, sp_name,
      reports_dir = file.path(PROJECT_ROOT, "outputs/reports")
    )
    invisible(bm.mod)
  })
}

# --- setup -------------------------------------------------------------------
`%||%` <- function(a, b) if (is.null(a)) b else a

cli <- parse_spatial_cv_args()
source("R/config.R")
setwd(PROJECT_ROOT)

env_extra <- Sys.getenv("SPATIAL_CV_EXTRA_MODELS", unset = "")
SPATIAL_CV_EXTRA_MODELS <- if (nzchar(env_extra)) {
  tolower(env_extra) %in% c("true", "1", "yes")
} else {
  FALSE
}
log_ts("SPATIAL_CV_EXTRA_MODELS:", SPATIAL_CV_EXTRA_MODELS)

if (isTRUE(cli$smoke)) {
  SPATIAL_CV_SMOKE <- TRUE
  MAX_RECORDS <- 400L
  SDM_BACKGROUND_POINTS <- 1500L
  cli$species <- cli$species %||% c("Boops boops")
  log_ts("SMOKE mode: reduced n, default species Boops boops")
} else {
  cli$species <- cli$species %||% DATASET_SPECIES
}

log_ts(
  "Spatial CV SDM | source=", cli$source,
  " | species=", paste(cli$species, collapse = "; ")
)

source("R/00_packages.R")
suppressPackageStartupMessages(library(dplyr))
source("R/biomod2_v4_helpers.R")
source("R/biomod2_v4_helpers_spatial.R")
source("R/medits_pa_builder.R")
source("R/obis_pa_builder.R")
source("R/israel_trawl_pa_builder.R")

ENV_SOURCE <- "copernicus"
SDM_USE_OCCURRENCE_DEPTH <- FALSE
GBIF_LIMIT_TO_STUDY_BBOX <- TRUE

env <- load_sdm_env_stack(bbox = STUDY_BBOX)
log_ts("Env layers:", paste(names(env), collapse = ", "))

if (!requireNamespace("arrow", quietly = TRUE)) {
  utils::install.packages("arrow", repos = "https://cloud.r-project.org")
}

src <- tolower(cli$source)
ok <- character(0)
errs <- character(0)

if (src %in% c("gbif", "both", "all")) {
  for (sp in cli$species) {
    tryCatch(
      {
        run_one_gbif(sp, env)
        ok <<- c(ok, paste0("gbif:", sp))
      },
      error = function(e) {
        errs <<- c(errs, paste0("gbif:", sp, ": ", conditionMessage(e)))
        log_ts("ERROR gbif", sp, ":", conditionMessage(e))
      }
    )
  }
}

if (src %in% c("medits", "both", "all")) {
  for (sp in cli$species) {
    tryCatch(
      {
        run_one_medits(sp, env)
        ok <<- c(ok, paste0("medits:", sp))
      },
      error = function(e) {
        errs <<- c(errs, paste0("medits:", sp, ": ", conditionMessage(e)))
        log_ts("ERROR medits", sp, ":", conditionMessage(e))
      }
    )
  }
}

if (src %in% c("obis", "all")) {
  for (sp in cli$species) {
    tryCatch(
      {
        run_one_obis(sp, env)
        ok <<- c(ok, paste0("obis:", sp))
      },
      error = function(e) {
        errs <<- c(errs, paste0("obis:", sp, ": ", conditionMessage(e)))
        log_ts("ERROR obis", sp, ":", conditionMessage(e))
      }
    )
  }
}

israel_sources <- ISRAEL_TRAWL_SOURCES
if (src == "israel_trawl") {
  israel_sources <- ISRAEL_TRAWL_SOURCES
} else if (src %in% ISRAEL_TRAWL_SOURCES) {
  israel_sources <- src
} else if (!src %in% c("all")) {
  israel_sources <- character(0)
}
if (length(israel_sources)) {
  for (it_src in israel_sources) {
    for (sp in cli$species) {
      tryCatch(
        {
          run_one_israel_trawl(sp, env, it_src)
          ok <<- c(ok, paste0(it_src, ":", sp))
        },
        error = function(e) {
          errs <<- c(errs, paste0(it_src, ":", sp, ": ", conditionMessage(e)))
          log_ts("ERROR", it_src, sp, ":", conditionMessage(e))
        }
      )
    }
  }
}

reports_dir <- file.path(PROJECT_ROOT, "outputs/reports")
merged_gbif <- NULL
merged_medits <- NULL
merged_obis <- NULL
merged_israel_day <- NULL
merged_israel_night <- NULL
if (src %in% c("gbif", "both", "all")) {
  merged_gbif <- spatial_cv_merge_species_reports("gbif", reports_dir = reports_dir)
}
if (src %in% c("medits", "both", "all")) {
  merged_medits <- spatial_cv_merge_species_reports("medits", reports_dir = reports_dir)
}
if (src %in% c("obis", "all")) {
  merged_obis <- spatial_cv_merge_species_reports("obis", reports_dir = reports_dir)
}
if (src %in% c("israel_trawl_day", "israel_trawl_night", "israel_trawl", "all")) {
  log_ts("Israel day/night use full-sample fits; fold-score merge skipped")
}

count_rows <- list()
for (sp in cli$species) {
  count_rows <- c(count_rows, israel_trawl_counts_json(sp, reports_dir = reports_dir))
}
if (length(count_rows)) {
  if (!requireNamespace("jsonlite", quietly = TRUE)) {
    utils::install.packages("jsonlite", repos = "https://cloud.r-project.org")
  }
  counts_path <- file.path(reports_dir, "israel_trawl_spatial_cv_counts.json")
  if (file.exists(counts_path) && !identical(sort(unique(cli$species)), sort(DATASET_SPECIES))) {
    prev <- jsonlite::fromJSON(counts_path, simplifyDataFrame = FALSE)
    new_keys <- vapply(count_rows, function(r) paste(r$source, r$species, sep = "|"), character(1))
    prev_keep <- Filter(function(r) !paste(r$source, r$species, sep = "|") %in% new_keys, prev)
    count_rows <- c(prev_keep, count_rows)
  }
  jsonlite::write_json(count_rows, counts_path, auto_unbox = TRUE, pretty = TRUE)
  log_ts("Wrote counts", counts_path)
}

if (!cli$source %in% c("israel_trawl_night", "israel_trawl_day")) {
  spatial_cv_export_all_variable_importance(DATASET_SPECIES, reports_dir = reports_dir)
} else {
  log_ts("Skip variable-importance rewrite; source=", cli$source, "keeps other-source reports")
}
spatial_cv_console_finish(
  reports_dir = reports_dir,
  merged_gbif = merged_gbif,
  merged_medits = merged_medits,
  merged_obis = merged_obis
)

log_ts("Finished. OK:", length(ok), "| errors:", length(errs))
if (length(errs)) {
  for (e in errs) log_ts(e)
  quit(status = 1L)
}

message("Done. Reports under outputs/reports/spatial_cv_*")