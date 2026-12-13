# =============================================================================
# Spatial block CV SDM — interactive walkthrough (RStudio)
# =============================================================================
# One script to inspect data, understand spatial CV, optionally fit models, and
# read validation / variable-importance tables.
#
# biomod2 details live in R/biomod2_v4_helpers_spatial.R (sourced once below).
#
# How to run in RStudio:
#   1. Open this file.
#   2. Set the USER KNOBS block (defaults: inspect only, no model fit).
#   3. Session -> Set Working Directory -> To Source File Location, OR:
#        setwd("C:/Users/omerb/Desktop/Master's")   # forward slashes only
#   4. Source the entire script (Ctrl+Shift+Enter / Source button).
#
# Batch equivalent: Rscript R/spatial_cv_sdm_walkthrough.R
# =============================================================================

# ---- USER KNOBS ----------------------------------------------------------------
RUN_GBIF   <- TRUE    # inspect / model GBIF presence-only path
RUN_MEDITS <- TRUE    # inspect / model MEDITS presence-absence path
SMOKE_TEST <- FALSE   # if TRUE and RUN_MODELS: smaller n, 1 species unless SPECIES set
RUN_MODELS <- FALSE # FALSE = stop after Sections A–C (+ E from disk if CSVs exist)

SPECIES <- c(        # WoRMS names; NULL uses DATASET_SPECIES from config.R
  "Boops boops",
  "Sparus aurata",
  "Mullus surmuletus"
)

# Show Section E from outputs/reports/*.csv when not fitting this session
RESULTS_FROM_REPORTS <- !isTRUE(RUN_MODELS)

# Paths: PROJECT_ROOT and study settings come from R/config.R
PROJECT_ROOT <- "C:/Users/omerb/Desktop/Master's"

# =============================================================================
# A — SETUP
# =============================================================================
cat("\n========== A — SETUP ==========\n")

setwd(PROJECT_ROOT)
source("R/config.R")
setwd(PROJECT_ROOT)

if (is.null(SPECIES)) SPECIES <- DATASET_SPECIES

if (isTRUE(SMOKE_TEST)) {
  SPATIAL_CV_SMOKE <- TRUE
  MAX_RECORDS <- 400L
  SDM_BACKGROUND_POINTS <- 1500L
  if (length(SPECIES) > 1L) SPECIES <- SPECIES[1L]
  message("SMOKE_TEST: MAX_RECORDS=", MAX_RECORDS, ", species=", SPECIES[1L])
}

source("R/00_packages.R")
suppressPackageStartupMessages({
  library(dplyr)
  library(readr)
})
source("R/biomod2_v4_helpers.R")
source("R/biomod2_v4_helpers_spatial.R") # spatial CV, console tables, biomod2 runs
source("R/medits_pa_builder.R")

ENV_SOURCE <- "copernicus"
SDM_USE_OCCURRENCE_DEPTH <- FALSE
GBIF_LIMIT_TO_STUDY_BBOX <- TRUE

env_stack_path <- file.path(PROJECT_ROOT, ENV_DIR, "sdm_env_stack.tif")
if (!file.exists(env_stack_path)) {
  stop("Missing env stack: ", env_stack_path, call. = FALSE)
}
env_meta <- terra::rast(env_stack_path)
cat("Env stack:", env_stack_path, "\n")
cat("  Band count:", terra::nlyr(env_meta), "\n")
cat("  Band names:", paste(names(env_meta), collapse = ", "), "\n")
cat("  SDM_PREDICTOR_LAYERS (target):", paste(SDM_PREDICTOR_LAYERS, collapse = ", "), "\n")

env <- load_sdm_env_stack(bbox = STUDY_BBOX)
cat("  Layers used after crop/filter:", paste(names(env), collapse = ", "), "\n")

if (!requireNamespace("arrow", quietly = TRUE)) {
  message("Installing arrow for GBIF parquet …")
  utils::install.packages("arrow", repos = "https://cloud.r-project.org")
}

GBIF_FOLDS_CSV  <- file.path(PROJECT_ROOT, "data/processed/spatial_cv_folds_gbif.csv")
GBIF_BLOCKS_GJ  <- file.path(PROJECT_ROOT, "data/processed/spatial_cv_blocks_gbif.geojson")
MEDITS_FOLDS_CSV <- file.path(PROJECT_ROOT, "data/processed/spatial_cv_folds_medits.csv")
MEDITS_BLOCKS_GJ <- file.path(PROJECT_ROOT, "data/processed/spatial_cv_blocks_medits.geojson")
REPORTS_DIR     <- file.path(PROJECT_ROOT, "outputs/reports")

# =============================================================================
# B — DATA STRUCTURE
# =============================================================================
cat("\n========== B — DATA STRUCTURE ==========\n")
#
# GBIF = presence-only (PO): citizen-science / aggregate occurrences. We add
#   pseudo-background points (0) on the env raster — environmental reference,
#   NOT confirmed absences. Model: MAXNET; metrics BOYCE + ROC.
# MEDITS = presence-absence (PA): survey hauls with true zeros when species
#   absent from catch. Model: GLM + MAXNET; metrics TSS + ROC.

summarize_folds_csv <- function(path, label) {
  cat("\n---", label, ": fold assignment CSV ---\n")
  cat("Path:", path, "\n")
  if (!file.exists(path)) {
    message("  (file missing)")
    return(invisible(NULL))
  }
  folds <- read_csv(path, show_col_types = FALSE)
  str(folds, give.len = TRUE)
  print(head(folds, 3))
  if ("scientificName" %in% names(folds)) {
    for (sp in SPECIES) {
      sub <- folds %>% filter(.data$scientificName == sp)
      cat("\n  ", sp, " — nrow=", nrow(sub), "\n", sep = "")
      print(table(sub$fold_id))
    }
  } else {
    cat("\n  fold_id (all rows):\n")
    print(table(folds$fold_id))
  }
  invisible(folds)
}

gbif_folds <- if (RUN_GBIF) summarize_folds_csv(GBIF_FOLDS_CSV, "GBIF") else NULL
medits_folds <- if (RUN_MEDITS) summarize_folds_csv(MEDITS_FOLDS_CSV, "MEDITS") else NULL

print_sdm_observation_counts <- function() {
  cat("\n--- SDM observation counts (spatial CV inputs) ---\n")
  cat(sprintf(
    "  Filters: study bbox; GBIF_LIMIT_TO_STUDY_BBOX=%s; MAX_RECORDS=%d; SDM_BACKGROUND_POINTS=%d\n",
    GBIF_LIMIT_TO_STUDY_BBOX, MAX_RECORDS, SDM_BACKGROUND_POINTS
  ))
  hdr <- sprintf(
    "  %-22s %10s %10s %10s %10s %10s\n",
    "Species", "GBIF_pres", "GBIF_bg", "MED_pres", "MED_abs", "MED_total"
  )
  cat(hdr)
  cat(paste(rep("-", nchar(hdr) - 1), collapse = ""), "\n", sep = "")
  for (sp in SPECIES) {
    gbif_n <- NA_integer_
    if (RUN_GBIF) {
      gbif_n <- nrow(load_gbif_presence_folds(sp))
    }
    med_p <- med_a <- med_t <- NA_integer_
    if (RUN_MEDITS) {
      pa <- build_medits_pa_table(sp)
      med_p <- sum(pa$presence == 1L)
      med_a <- sum(pa$presence == 0L)
      med_t <- nrow(pa)
    }
    cat(sprintf(
      "  %-22s %10s %10s %10s %10s %10s\n",
      sp,
      if (is.na(gbif_n)) "—" else format(gbif_n, big.mark = ","),
      if (!RUN_GBIF) "—" else format(SDM_BACKGROUND_POINTS, big.mark = ","),
      if (is.na(med_p)) "—" else format(med_p, big.mark = ","),
      if (is.na(med_a)) "—" else format(med_a, big.mark = ","),
      if (is.na(med_t)) "—" else format(med_t, big.mark = ",")
    ))
  }
  cat("  (GBIF_bg = pseudo-background pixels per species, not presences.)\n")
  invisible(NULL)
}

print_sdm_observation_counts()

sample_gbif_parquet <- function(species, n = 5L) {
  cat("\n--- GBIF parquet sample:", species, "---\n")
  pat <- gsub(" ", "_", species)
  paths <- list.files(
    file.path(PROJECT_ROOT, RAW_GBIF_DIR),
    pattern = paste0(pat, ".*\\.parquet$"),
    full.names = TRUE
  )
  if (!length(paths)) {
    paths <- list.files(file.path(PROJECT_ROOT, RAW_GBIF_DIR), pattern = "\\.parquet$", full.names = TRUE)
    message("  No exact match; trying all parquets (", length(paths), " files)")
  }
  if (!length(paths)) {
    message("  No parquet in ", RAW_GBIF_DIR)
    return(invisible(NULL))
  }
  gbif_keep <- c(
    "scientificName", "focus_species", "species",
    "decimalLongitude", "decimalLatitude"
  )
  x <- arrow::read_parquet(paths[1L])
  x <- x[, intersect(gbif_keep, names(x)), drop = FALSE]
  cat("  File:", basename(paths[1L]), " | cols:", paste(names(x), collapse = ", "), "\n")
  if ("focus_species" %in% names(x)) {
    x$scientificName <- dplyr::coalesce(x$focus_species, x$scientificName)
  } else if ("species" %in% names(x)) {
    x$scientificName <- dplyr::coalesce(x$species, x$scientificName)
  }
  if (!"scientificName" %in% names(x)) {
    message("  No species column — showing first rows with coordinates only")
    df <- utils::head(x, n)
    print(df)
    return(invisible(x))
  }
  sp_col <- if ("focus_species" %in% names(x)) {
    dplyr::coalesce(x$focus_species, x$scientificName)
  } else {
    x$scientificName
  }
  keep <- (!is.na(sp_col) & sp_col == species) |
    (!is.na(x$scientificName) & startsWith(x$scientificName, paste0(species, " ")))
  df <- x[keep, , drop = FALSE]
  df$scientificName <- sp_col[keep]
  df <- df[, c("scientificName", "decimalLongitude", "decimalLatitude"), drop = FALSE]
  cat("  Matching rows:", nrow(df), "\n")
  print(utils::head(df, n))
  invisible(df)
}

if (RUN_GBIF) {
  for (sp in SPECIES) sample_gbif_parquet(sp)
}

inspect_medits_pa <- function(species) {
  cat("\n--- MEDITS PA table:", species, "---\n")
  pa <- tryCatch(
    build_medits_pa_table(species),
    error = function(e) {
      message("  build_medits_pa_table failed: ", conditionMessage(e))
      NULL
    }
  )
  if (is.null(pa)) return(invisible(NULL))
  str(pa, give.len = TRUE)
  print(head(pa, 5))
  cat("  presence table:\n")
  print(table(pa$presence))
  if ("fold_id" %in% names(pa)) {
    cat("  fold_id (presences only):\n")
    print(table(pa$fold_id[pa$presence == 1L]))
    cat("  fold_id (absences only):\n")
    print(table(pa$fold_id[pa$presence == 0L]))
  }
  invisible(pa)
}

medits_pa_list <- list()
if (RUN_MEDITS) {
  for (sp in SPECIES) medits_pa_list[[sp]] <- inspect_medits_pa(sp)
}

# =============================================================================
# C — CV DESIGN (k = 5, 100 km blocks in EPSG:3035 — see scripts/_spatial_fold_counts.py)
# =============================================================================
cat("\n========== C — CV DESIGN ==========\n")
cat(
  "Spatial folds: k =", SPATIAL_CV_K,
  "| blocks are 100 km wide in EPSG:3035 (Mediterranean study bbox).\n",
  "Same block -> fold_id for all species within a source (GBIF vs MEDITS).\n",
  "biomod2: CV.strategy = 'user.defined'; CV.user.table built in spatial_cv_user_table().\n",
  "Each column RUN1..RUNk: TRUE = use row for calibration; FALSE = held out for evaluation.\n"
)

block_fold_summary <- function(blocks_geojson, label) {
  cat("\n--- Block polygons:", label, "---\n")
  if (!file.exists(blocks_geojson)) {
    message("  Missing ", blocks_geojson)
    return(invisible(NULL))
  }
  if (!requireNamespace("sf", quietly = TRUE)) {
    message("  Install sf for block counts")
    return(invisible(NULL))
  }
  blocks <- sf::st_read(blocks_geojson, quiet = TRUE)
  cat("  n_blocks:", nrow(blocks), "\n")
  if ("fold_id" %in% names(blocks)) {
    cat("  blocks per fold_id:\n")
    print(table(blocks$fold_id))
  }
  invisible(blocks)
}

if (RUN_GBIF) block_fold_summary(GBIF_BLOCKS_GJ, "GBIF")
if (RUN_MEDITS) block_fold_summary(MEDITS_BLOCKS_GJ, "MEDITS")

demo_cv_user_table <- function(species, source = c("gbif", "medits")) {
  source <- match.arg(source)
  cat("\n--- CV.user.table preview |", source, "|", species, "---\n")
  sp_name <- gsub(" ", ".", species)
  blocks_gj <- if (source == "gbif") GBIF_BLOCKS_GJ else MEDITS_BLOCKS_GJ
  po <- presence_only <- (source == "gbif")

  pts_with_folds <- if (po) {
    pres <- load_gbif_presence_folds(species)
    pres %>% mutate(presence = 1L)
  } else {
    build_medits_pa_table(species)
  }

  if (po) {
    fmt <- biomod2_format_po_data(pres, env, sp_name, blocks_geojson = blocks_gj)
    bm <- fmt$bm.format
    calib <- fmt$calib_pts
  } else {
    bm <- biomod2_format_pa_data(pts_with_folds, env, sp_name)
    calib <- pts_with_folds
  }

  cv_tab <- spatial_cv_user_table(
    bm, calib,
    k = SPATIAL_CV_K,
    blocks_geojson = blocks_gj,
    presence_only = po
  )
  cat("  CV.user.table dim:", paste(dim(cv_tab), collapse = " x "), "\n")
  cat("  Columns:", paste(colnames(cv_tab), collapse = ", "), "\n")

  meta <- match_fold_ids_to_biomod(bm, calib, blocks_geojson = blocks_gj, presence_only = po)
  for (k in seq_len(SPATIAL_CV_K)) {
    hold <- sum(!cv_tab[[k]] & !is.na(meta$fold_id))
    cat("  RUN", k, ": rows held out (FALSE) with fold_id==", k, ": ", hold, "\n", sep = "")
  }

  cat("  First 6 rows (calibration flags per fold):\n")
  print(utils::head(cv_tab, 6))

  models <- spatial_cv_models(po)
  metrics <- spatial_cv_metric_set(po)
  cat("  Models:", paste(models, collapse = ", "),
      "| Metrics:", paste(metrics, collapse = ", "),
      "| var.import = 3 (biomod2 permutations)\n")
  invisible(cv_tab)
}

walk_species <- if (length(SPECIES)) SPECIES[1L] else DATASET_SPECIES[1L]
if (RUN_GBIF) demo_cv_user_table(walk_species, "gbif")
if (RUN_MEDITS) demo_cv_user_table(walk_species, "medits")

if (!isTRUE(RUN_MODELS)) {
  cat("\n========== RUN_MODELS is FALSE — skipping Section D (fit). ==========\n")
} else {
  # ===========================================================================
  # D — MODELS (delegates to biomod2_v4_helpers_spatial.R)
  # ===========================================================================
  cat("\n========== D — MODELS ==========\n")

  run_one_gbif <- function(species, env_rast) {
    sp_name <- gsub(" ", ".", species)
    message("GBIF PO SDM: ", species)
    pres <- load_gbif_presence_folds(species)
    if (!nrow(pres)) {
      message("  Skip — no folded presences")
      return(invisible(NULL))
    }
    model_dir <- file.path(OUT_MODELS, sp_name, "spatial_cv_gbif")
    with_biomod_workdir(model_dir, {
      po <- biomod2_format_po_data(pres, env_rast, sp_name, blocks_geojson = GBIF_BLOCKS_GJ)
      bm.mod <- biomod2_run_spatial_cv(
        po$bm.format, po$calib_pts,
        modeling.id = "spatial_cv_gbif",
        presence_only = TRUE,
        blocks_geojson = GBIF_BLOCKS_GJ,
        var.import = 3L
      )
      long <- spatial_cv_write_reports(
        bm.mod, "gbif", species, sp_name, reports_dir = REPORTS_DIR
      )
      if (!is.null(long) && nrow(long)) {
        spatial_cv_print_species_fold_validation(long, "gbif", species)
      }
      invisible(bm.mod)
    })
  }

  run_one_medits <- function(species, env_rast) {
    sp_name <- gsub(" ", ".", species)
    message("MEDITS PA SDM: ", species)
    pa <- build_medits_pa_table(species)
    if (sum(pa$presence == 1L) < MIN_RECORDS) {
      message("  Skip — presences=", sum(pa$presence == 1L))
      return(invisible(NULL))
    }
    model_dir <- file.path(OUT_MODELS, sp_name, "spatial_cv_medits")
    with_biomod_workdir(model_dir, {
      bm <- biomod2_format_pa_data(pa, env_rast, sp_name)
      bm.mod <- biomod2_run_spatial_cv(
        bm, pa,
        modeling.id = "spatial_cv_medits",
        presence_only = FALSE,
        blocks_geojson = MEDITS_BLOCKS_GJ,
        var.import = 3L
      )
      long <- spatial_cv_write_reports(
        bm.mod, "medits", species, sp_name, reports_dir = REPORTS_DIR
      )
      if (!is.null(long) && nrow(long)) {
        spatial_cv_print_species_fold_validation(long, "medits", species)
      }
      invisible(bm.mod)
    })
  }

  merged_gbif <- NULL
  merged_medits <- NULL

  if (RUN_GBIF) {
    for (sp in SPECIES) {
      tryCatch(run_one_gbif(sp, env), error = function(e) message("ERROR gbif ", sp, ": ", conditionMessage(e)))
    }
    merged_gbif <- spatial_cv_merge_species_reports("gbif", reports_dir = REPORTS_DIR)
  }
  if (RUN_MEDITS) {
    for (sp in SPECIES) {
      tryCatch(run_one_medits(sp, env), error = function(e) message("ERROR medits ", sp, ": ", conditionMessage(e)))
    }
    merged_medits <- spatial_cv_merge_species_reports("medits", reports_dir = REPORTS_DIR)
  }

  spatial_cv_export_all_variable_importance(SPECIES, reports_dir = REPORTS_DIR)
  spatial_cv_console_finish(
    reports_dir = REPORTS_DIR,
    merged_gbif = merged_gbif,
    merged_medits = merged_medits
  )
}

# =============================================================================
# E — RESULTS (CSV + console; optional HTML)
# =============================================================================
if (isTRUE(RESULTS_FROM_REPORTS) || isTRUE(RUN_MODELS)) {
  cat("\n========== E — RESULTS ==========\n")
  cat("Reports directory:", REPORTS_DIR, "\n")

  html_path <- file.path(REPORTS_DIR, "spatial-cv-sdm-summary.html")
  if (file.exists(html_path)) {
    cat("HTML summary:", html_path, "\n")
    if (exists("chrome_file_url", mode = "function")) {
      cat("  Open in browser:", chrome_file_url(html_path), "\n")
    }
  }

  demo_sp <- gsub(" ", ".", walk_species)
  spatial_cv_demo_console_from_reports(reports_dir = REPORTS_DIR, species_id = demo_sp)

  vi_path <- file.path(REPORTS_DIR, "spatial_cv_variable_importance.csv")
  if (file.exists(vi_path)) {
    cat("\nVariable importance CSV:", vi_path, "\n")
  }
}

cat("\n========== Walkthrough complete ==========\n")
if (!isTRUE(RUN_MODELS)) {
  cat("To fit models: set RUN_MODELS <- TRUE (optionally SMOKE_TEST <- TRUE).\n")
}
cat("Full batch driver: R/run_spatial_cv_sdm_gbif_medits.R\n")