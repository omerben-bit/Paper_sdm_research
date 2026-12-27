#!/usr/bin/env Rscript
# Document every skipped or partial SDM species-source with a concrete reason.
# Usage: Rscript R/write_partial_run_reasons.R

source("R/config.R")
setwd(PROJECT_ROOT)
source("R/biomod2_v4_helpers_spatial.R")
source("R/medits_pa_builder.R")
source("R/obis_pa_builder.R")
source("R/israel_trawl_pa_builder.R")

reports_dir <- file.path(PROJECT_ROOT, "outputs/reports")
out_path <- file.path(reports_dir, "partial_run_reasons.csv")

sp_slug <- function(sp) gsub(" ", ".", sp, fixed = TRUE)

per_fold_path <- function(source, sp) {
  file.path(reports_dir, sprintf("spatial_cv_%s_%s_per_fold.csv", source, sp_slug(sp)))
}

fold_runs <- function(path) {
  if (!file.exists(path)) {
    return(character())
  }
  df <- utils::read.csv(path, stringsAsFactors = FALSE)
  if (!nrow(df) || !"run" %in% names(df)) {
    return(character())
  }
  sort(unique(as.character(df$run)))
}

n_eval_folds <- function(path) {
  runs <- fold_runs(path)
  length(runs)
}

algo_fold_gaps <- function(path, expected_algos) {
  if (!file.exists(path)) {
    return(character())
  }
  df <- utils::read.csv(path, stringsAsFactors = FALSE)
  if (!nrow(df) || !all(c("run", "algo") %in% names(df))) {
    return(character())
  }
  gaps <- character()
  for (algo in expected_algos) {
    have <- unique(as.character(df$run[df$algo == algo]))
    miss <- setdiff(paste0("RUN", 1:5), have)
    if (length(miss)) {
      gaps <- c(gaps, sprintf("%s missing %s", algo, paste(miss, collapse = ",")))
    }
  }
  gaps
}

gbif_fold_n <- function(sp) {
  path <- file.path(PROJECT_ROOT, "data/processed/spatial_cv_folds_gbif.csv")
  if (!file.exists(path)) {
    return(0L)
  }
  folds <- utils::read.csv(path, stringsAsFactors = FALSE)
  sum(folds$scientificName == sp, na.rm = TRUE)
}

gbif_parquet_exists <- function(sp) {
  slug <- gsub(" ", "_", sp, fixed = TRUE)
  any(file.exists(file.path(
    PROJECT_ROOT, RAW_GBIF_DIR,
    c(paste0(slug, ".parquet"), paste0(slug, "_partial.parquet"))
  )))
}

reason_gbif <- function(sp) {
  path <- per_fold_path("gbif", sp)
  n_folds <- n_eval_folds(path)
  n_pts <- gbif_fold_n(sp)
  if (n_folds >= 5L) {
    return(list(status = "fitted", reason = sprintf("MAXNET spatial CV completed; folded presences=%d", n_pts)))
  }
  if (n_folds > 0L) {
    return(list(
      status = "partial",
      reason = sprintf("per-fold CSV has %d of 5 CV runs; folded presences=%d", n_folds, n_pts)
    ))
  }
  if (!gbif_parquet_exists(sp)) {
    return(list(
      status = "skipped",
      reason = sprintf("no GBIF parquet for %s; folded presences=%d < MIN_RECORDS=%d", sp, n_pts, MIN_RECORDS)
    ))
  }
  if (n_pts < MIN_RECORDS) {
    return(list(
      status = "skipped",
      reason = sprintf("Too few GBIF presences with folds for %s: %d (MIN_RECORDS=%d)", sp, n_pts, MIN_RECORDS)
    ))
  }
  list(
    status = "skipped",
    reason = sprintf("GBIF folded presences=%d but no spatial_cv_gbif_%s_per_fold.csv", n_pts, sp_slug(sp))
  )
}

reason_medits <- function(sp) {
  path <- per_fold_path("medits", sp)
  n_folds <- n_eval_folds(path)
  pa <- tryCatch(build_medits_pa_table(sp), error = function(e) e)
  if (inherits(pa, "error")) {
    return(list(status = "skipped", reason = conditionMessage(pa)))
  }
  n_pres <- sum(pa$presence == 1L)
  if (n_folds >= 5L) {
    return(list(status = "fitted", reason = sprintf("GLM+MAXNET spatial CV completed; presences=%d", n_pres)))
  }
  if (n_folds > 0L) {
    return(list(
      status = "partial",
      reason = sprintf("per-fold CSV has %d of 5 CV runs; MEDITS presences=%d", n_folds, n_pres)
    ))
  }
  if (n_pres < MIN_RECORDS) {
    return(list(
      status = "skipped",
      reason = sprintf("presences=%d < MIN_RECORDS=%d", n_pres, MIN_RECORDS)
    ))
  }
  list(
    status = "skipped",
    reason = sprintf("MEDITS presences=%d but no spatial_cv_medits_%s_per_fold.csv", n_pres, sp_slug(sp))
  )
}

reason_obis <- function(sp) {
  path <- per_fold_path("obis", sp)
  n_folds <- n_eval_folds(path)
  raw <- tryCatch(load_obis_pa_raw(sp), error = function(e) e)
  if (inherits(raw, "error")) {
    return(list(status = "skipped", reason = conditionMessage(raw)))
  }
  n_abs <- sum(raw$presence == 0L)
  n_pres <- sum(raw$presence == 1L)
  pa <- tryCatch(build_obis_pa_table(sp), error = function(e) e)
  if (n_folds >= 5L) {
    return(list(
      status = "fitted",
      reason = sprintf("OBIS PA spatial CV completed; presences=%d absences=%d", n_pres, n_abs)
    ))
  }
  if (n_folds > 0L) {
    return(list(
      status = "partial",
      reason = sprintf("per-fold CSV has %d of 5 CV runs; OBIS presences=%d absences=%d", n_folds, n_pres, n_abs)
    ))
  }
  if (inherits(pa, "error")) {
    return(list(status = "skipped", reason = conditionMessage(pa)))
  }
  if (n_abs < OBIS_MIN_ABSENCES) {
    return(list(
      status = "skipped",
      reason = sprintf(
        "OBIS PA skip %s: absences=%d < OBIS_MIN_ABSENCES=%d (no PO fallback)",
        sp, n_abs, OBIS_MIN_ABSENCES
      )
    ))
  }
  if (n_pres < MIN_RECORDS) {
    return(list(
      status = "skipped",
      reason = sprintf("presences=%d < MIN_RECORDS=%d", n_pres, MIN_RECORDS)
    ))
  }
  if (is.null(pa) || !nrow(pa)) {
    return(list(status = "skipped", reason = "OBIS PA table empty after fold assignment"))
  }
  log_path <- file.path(reports_dir, "spatial_cv_sdm_run.log")
  log_reason <- NA_character_
  if (file.exists(log_path)) {
    lg <- readLines(log_path, warn = FALSE, encoding = "UTF-8")
    hits <- grep(paste0("OBIS modeling skip ", sp, " —"), lg, fixed = TRUE)
    if (length(hits)) {
      log_reason <- sub("^.*OBIS modeling skip [^—]+ — ", "", lg[[hits[[length(hits)]]]])
      log_reason <- trimws(log_reason)
    }
  }
  if (!is.na(log_reason) && nzchar(log_reason)) {
    return(list(
      status = "skipped",
      reason = sprintf(
        "OBIS PA table built (presences=%d absences=%d) but modeling skipped: %s; no per-fold CSV",
        n_pres, n_abs, log_reason
      )
    ))
  }
  list(
    status = "skipped",
    reason = sprintf(
      "OBIS presences=%d absences=%d but no spatial_cv_obis_%s_per_fold.csv (biomod2 wrote no evaluations)",
      n_pres, n_abs, sp_slug(sp)
    )
  )
}

reason_israel <- function(sp, source) {
  path <- per_fold_path(source, sp)
  n_folds <- n_eval_folds(path)
  pa_err <- NULL
  pa <- tryCatch(
    build_israel_trawl_pa_table(sp, source = source, assign_folds = TRUE),
    error = function(e) {
      pa_err <<- conditionMessage(e)
      NULL
    }
  )
  if (!is.null(pa_err)) {
    return(list(status = "skipped", reason = pa_err))
  }
  if (is.null(pa) || !nrow(pa)) {
    raw <- tryCatch(
      build_israel_trawl_pa_table(sp, source = source, assign_folds = FALSE),
      error = function(e) e
    )
    if (inherits(raw, "error")) {
      return(list(status = "skipped", reason = conditionMessage(raw)))
    }
    n_pres <- if (is.data.frame(raw)) sum(raw$presence == 1L) else 0L
    if (n_pres < MIN_RECORDS) {
      return(list(
        status = "skipped",
        reason = sprintf("presences=%d < MIN_RECORDS=%d", n_pres, MIN_RECORDS)
      ))
    }
    return(list(status = "skipped", reason = "No PA rows after fold assignment"))
  }
  n_pres <- sum(pa$presence == 1L)
  n_abs <- sum(pa$presence == 0L)
  n_xy <- nrow(unique(pa[, c("x", "y")]))
  fallback <- attr(pa, "fold_fallback")
  fold_note <- if (!is.null(fallback)) {
    sprintf(
      "spatial 100 km blocks could not make k=5 both-class folds (%d unique coordinates); used stratified random folds",
      n_xy
    )
  } else {
    "spatial block folds"
  }
  if (n_pres < MIN_RECORDS) {
    return(list(
      status = "skipped",
      reason = sprintf("presences=%d < MIN_RECORDS=%d", n_pres, MIN_RECORDS)
    ))
  }
  gaps <- algo_fold_gaps(path, c("GLM", "MAXNET"))
  if (n_folds >= 5L && !length(gaps)) {
    extra <- if (!is.null(fallback)) paste0("; ", fold_note) else ""
    return(list(
      status = "fitted",
      reason = sprintf("GLM+MAXNET CV completed; presences=%d absences=%d%s", n_pres, n_abs, extra)
    ))
  }
  if (n_folds > 0L) {
    missing <- setdiff(paste0("RUN", 1:5), fold_runs(path))
    miss_txt <- if (length(missing)) paste(missing, collapse = ",") else "none"
    why <- sprintf(
      "partial CV: %d of 5 folds evaluated (missing %s); presences=%d absences=%d",
      n_folds, miss_txt, n_pres, n_abs
    )
    if (length(gaps)) {
      why <- paste0(why, "; ", paste(gaps, collapse = "; "))
    }
    if (n_abs < 5L) {
      why <- paste0(
        why,
        sprintf("; only %d absences so k=5 cannot put both classes in every fold", n_abs)
      )
    }
    if (any(grepl("MAXNET", gaps))) {
      why <- paste0(why, "; MAXNET failed on some folds (single-value or NA predictions)")
    }
    if (!is.null(fallback)) {
      why <- paste0(why, "; ", fold_note)
    }
    return(list(status = "partial", reason = why))
  }
  list(
    status = "skipped",
    reason = sprintf(
      "presences=%d absences=%d unique_xy=%d but biomod2 wrote no evaluations (%s)",
      n_pres, n_abs, n_xy, fold_note
    )
  )
}

reason_combined <- function(sp) {
  path <- file.path(reports_dir, "combined_med_fit_summary.csv")
  if (!file.exists(path)) {
    return(list(status = "skipped", reason = "combined_med_fit_summary.csv missing"))
  }
  fit <- utils::read.csv(path, stringsAsFactors = FALSE)
  row <- fit[fit$species == sp, , drop = FALSE]
  if (!nrow(row)) {
    return(list(status = "skipped", reason = "species not in combined_med_fit_summary.csv"))
  }
  st <- as.character(row$status[1])
  skip <- as.character(row$skip_reason[1])
  if (identical(st, "ok") || identical(st, "fitted")) {
    return(list(
      status = "fitted",
      reason = sprintf(
        "PA %s; n_presences=%s n_absences=%s",
        as.character(row$algorithms[1]),
        as.character(row$n_presences[1]),
        as.character(row$n_absences[1])
      )
    ))
  }
  if (!is.na(skip) && nzchar(skip) && skip != "NA") {
    return(list(status = "skipped", reason = skip))
  }
  list(status = "skipped", reason = sprintf("combined Med status=%s with no skip_reason", st))
}

rows <- list()
add_row <- function(sp, source, info) {
  rows[[length(rows) + 1L]] <<- data.frame(
    species = sp,
    source = source,
    status = info$status,
    reason = info$reason,
    stringsAsFactors = FALSE
  )
}

for (sp in DATASET_SPECIES) {
  add_row(sp, "gbif", reason_gbif(sp))
  add_row(sp, "medits", reason_medits(sp))
  add_row(sp, "obis", reason_obis(sp))
  add_row(sp, "israel_trawl_day", reason_israel(sp, "israel_trawl_day"))
  add_row(sp, "israel_trawl_night", reason_israel(sp, "israel_trawl_night"))
  add_row(sp, "combined_med", reason_combined(sp))
}

out <- do.call(rbind, rows)
# Every skipped or partial row must carry a concrete reason.
bad <- out$status %in% c("skipped", "partial") & (is.na(out$reason) | !nzchar(out$reason) | out$reason == "NA")
if (any(bad)) {
  stop("Missing reason for: ", paste(out$species[bad], out$source[bad], sep = "/", collapse = "; "))
}
utils::write.csv(out, out_path, row.names = FALSE)
message("Wrote ", out_path, " (", nrow(out), " rows)")
print(out[out$status != "fitted", c("species", "source", "status", "reason")], row.names = FALSE)
