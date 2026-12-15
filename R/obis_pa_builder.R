# OBIS presence–absence for spatial block CV (PA only; no pseudo-background).

if (!exists("PROJECT_ROOT", inherits = TRUE)) {
  source("R/config.R")
}

.obis_pa_parquet <- function(species) {
  slug <- gsub(" ", "_", species)
  project_path(RAW_OBIS_DIR, paste0(slug, "_pa.parquet"))
}

#' Each spatial fold needs >=1 presence and >=1 absence for biomod2 user-defined CV.
obis_cv_fold_qc_ok <- function(pa, k = 5L) {
  folds <- sort(unique(stats::na.omit(pa$fold_id)))
  if (length(folds) < k) {
    return(FALSE)
  }
  for (f in seq_len(k)) {
    n_p <- sum(pa$presence == 1L & pa$fold_id == f, na.rm = TRUE)
    n_a <- sum(pa$presence == 0L & pa$fold_id == f, na.rm = TRUE)
    if (n_p < 1L || n_a < 1L) {
      return(FALSE)
    }
  }
  TRUE
}

#' Stratified random folds (both classes) when spatial block folds fail biomod2 CV QC.
obis_stratified_fold_assign <- function(pa, k = 5L, seed = 42L) {
  set.seed(seed)
  for (pr in c(0L, 1L)) {
    idx <- which(pa$presence == pr)
    if (!length(idx)) {
      next
    }
    pa$fold_id[idx] <- sample(
      rep(seq_len(k), length.out = length(idx)),
      length(idx)
    )
  }
  pa
}

#' Load cached OBIS PA parquet (run R/download_obis.R or scripts/fetch_obis_med_3species.py).
load_obis_pa_raw <- function(species) {
  path <- .obis_pa_parquet(species)
  if (!file.exists(path)) {
    stop(
      "Missing OBIS PA cache: ", path,
      "\nRun: Rscript -e \"source('R/download_obis.R'); download_obis_pa('", species, "')\"",
      call. = FALSE
    )
  }
  if (!requireNamespace("arrow", quietly = TRUE)) {
    utils::install.packages("arrow", repos = "https://cloud.r-project.org")
  }
  df <- arrow::read_parquet(path)
  df %>%
    dplyr::filter(.data$focus_species == species | .data$scientificName == species) %>%
    dplyr::filter(is.finite(.data$decimalLongitude), is.finite(.data$decimalLatitude)) %>%
    dplyr::filter(.data$presence %in% c(0L, 1L))
}

#' OBIS PA point table with fold_id for biomod2 user-defined CV.
#' Absences require OBIS ``absence: true`` rows (see docs/obis-spatial-cv-plan.md).
#' @return data.frame scientificName, x, y, presence, obis_id, fold_id
build_obis_pa_table <- function(
    species,
    assign_folds = TRUE,
    blocks_geojson = "data/processed/spatial_cv_blocks_obis.geojson",
    folds_csv = "data/processed/spatial_cv_folds_obis.csv",
    max_absences = NULL
) {
  if (!species %in% DATASET_SPECIES) {
    stop("Species not in DATASET_SPECIES: ", species, call. = FALSE)
  }

  raw <- load_obis_pa_raw(species)
  if (isTRUE(OBIS_LIMIT_TO_STUDY_BBOX)) {
    raw <- raw %>%
      dplyr::filter(
        .data$decimalLongitude >= STUDY_BBOX$xmin,
        .data$decimalLongitude <= STUDY_BBOX$xmax,
        .data$decimalLatitude >= STUDY_BBOX$ymin,
        .data$decimalLatitude <= STUDY_BBOX$ymax
      )
  }

  pres <- raw %>%
    dplyr::filter(.data$presence == 1L) %>%
    dplyr::transmute(
      scientificName = species,
      x = .data$decimalLongitude,
      y = .data$decimalLatitude,
      presence = 1L,
      obis_id = as.character(.data$id)
    )
  abs <- raw %>%
    dplyr::filter(.data$presence == 0L) %>%
    dplyr::transmute(
      scientificName = species,
      x = .data$decimalLongitude,
      y = .data$decimalLatitude,
      presence = 0L,
      obis_id = as.character(.data$id)
    )

  n_pres <- nrow(pres)
  n_abs <- nrow(abs)
  if (n_pres < MIN_RECORDS) {
    stop(
      "OBIS PA skip ", species, ": presences=", n_pres, " < MIN_RECORDS=", MIN_RECORDS,
      call. = FALSE
    )
  }
  if (n_abs < OBIS_MIN_ABSENCES) {
    stop(
      "OBIS PA skip ", species, ": absences=", n_abs,
      " < OBIS_MIN_ABSENCES=", OBIS_MIN_ABSENCES,
      " (no PO fallback)",
      call. = FALSE
    )
  }

  if (is.null(max_absences)) {
    cap <- min(10000L, max(2L * n_pres, 500L))
    max_absences <- as.integer(cap)
  }
  if (nrow(abs) > max_absences) {
    set.seed(42)
    abs <- dplyr::slice_sample(abs, n = max_absences)
  }

  out <- dplyr::bind_rows(pres, abs)

  if (!assign_folds) {
    return(out)
  }

  if (!file.exists(project_path(folds_csv))) {
    stop("Missing fold points CSV: ", folds_csv, " — run scripts/_spatial_fold_counts.py", call. = FALSE)
  }

  folds_file <- readr::read_csv(project_path(folds_csv), show_col_types = FALSE)
  pres_folds <- folds_file %>%
    dplyr::filter(.data$scientificName == species) %>%
    dplyr::distinct(
      .data$decimalLongitude,
      .data$decimalLatitude,
      .data$fold_id,
      .keep_all = TRUE
    )

  if (nrow(pres_folds)) {
    out <- out %>%
      dplyr::left_join(
        pres_folds %>%
          dplyr::rename(x = .data$decimalLongitude, y = .data$decimalLatitude),
        by = c("x", "y")
      )
  } else {
    out$fold_id <- NA_integer_
  }

  need_fold <- which(is.na(out$fold_id))
  if (length(need_fold) && file.exists(project_path(blocks_geojson)) && requireNamespace("sf", quietly = TRUE)) {
    blocks <- sf::st_read(project_path(blocks_geojson), quiet = TRUE)
    pts <- sf::st_as_sf(
      out[need_fold, c("x", "y")],
      coords = c("x", "y"),
      crs = 4326
    )
    j <- sf::st_join(pts, blocks[, c("fold_id")], join = sf::st_within, left = TRUE)
    out$fold_id[need_fold] <- j$fold_id
  }

  out <- out %>% dplyr::filter(!is.na(.data$fold_id))
  if (!obis_cv_fold_qc_ok(out)) {
    message(
      "OBIS ", species,
      ": spatial block folds imbalanced — using stratified random folds ",
      "for presences and documented absences (PA-only fallback)"
    )
    out <- obis_stratified_fold_assign(out)
  }
  out
}

obis_pa_counts <- function(species) {
  path <- .obis_pa_parquet(species)
  if (!file.exists(path)) {
    return(list(path = path, presences = NA_integer_, absences = NA_integer_))
  }
  raw <- load_obis_pa_raw(species)
  list(
    path = path,
    presences = sum(raw$presence == 1L, na.rm = TRUE),
    absences = sum(raw$presence == 0L, na.rm = TRUE)
  )
}