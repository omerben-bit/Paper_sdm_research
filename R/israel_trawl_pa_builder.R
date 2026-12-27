# Israel trawl (TAU / IOLR) haul-level PA from wide count matrices.

if (!exists("PROJECT_ROOT", inherits = TRUE)) {
  source("R/config.R")
}
if (!exists("project_path", mode = "function")) {
  source("R/biomod2_v4_helpers_spatial.R")
}
suppressPackageStartupMessages(library(dplyr))

.valid_israel_trawl_source <- function(source) {
  src <- match.arg(source, ISRAEL_TRAWL_SOURCES)
  src
}

.israel_trawl_wide_path <- function(source) {
  switch(
    source,
    israel_trawl_day = ISRAEL_TRAWL_DAY_CSV,
    israel_trawl_night = ISRAEL_TRAWL_NIGHT_CSV,
    stop("Unknown source: ", source, call. = FALSE)
  )
}

.israel_trawl_folds_csv <- function(source) {
  switch(
    source,
    israel_trawl_day = "data/processed/spatial_cv_folds_israel_trawl_day.csv",
    israel_trawl_night = "data/processed/spatial_cv_folds_israel_trawl_night.csv",
    stop("Unknown source: ", source, call. = FALSE)
  )
}

.israel_trawl_blocks_geojson <- function(source) {
  switch(
    source,
    israel_trawl_day = "data/processed/spatial_cv_blocks_israel_trawl_day.geojson",
    israel_trawl_night = "data/processed/spatial_cv_blocks_israel_trawl_night.geojson",
    stop("Unknown source: ", source, call. = FALSE)
  )
}

load_israel_trawl_haul_meta <- function(source = NULL) {
  path <- project_path(ISRAEL_TRAWL_HAUL_COORDS)
  if (!file.exists(path)) {
    stop(
      "Missing ", path,
      " — run: py -3 scripts/build_israel_trawl_haul_meta.py",
      call. = FALSE
    )
  }
  meta <- readr::read_csv(path, show_col_types = FALSE)
  meta <- meta %>%
    dplyr::mutate(
      in_study_bbox = .data$in_study_bbox %in% c(TRUE, "TRUE", "True", "true", 1, "1")
    ) %>%
    dplyr::filter(
      !is.na(.data$decimalLatitude),
      !is.na(.data$decimalLongitude),
      .data$in_study_bbox
    )
  if (!is.null(source)) {
    src <- .valid_israel_trawl_source(source)
    meta <- meta %>% dplyr::filter(.data$source == src)
  }
  meta
}

#' Haul-level PA for one species from TAU/IOLR wide matrix (day or night).
#' @return data.frame scientificName, x, y, depth, presence, haul_key, fold_id
build_israel_trawl_pa_table <- function(
    species,
    source = "israel_trawl_day",
    assign_folds = TRUE,
    blocks_geojson = NULL,
    folds_csv = NULL,
    max_absences = NULL
) {
  if (!species %in% DATASET_SPECIES) {
    stop("Species not in DATASET_SPECIES: ", species, call. = FALSE)
  }
  src <- .valid_israel_trawl_source(source)
  wide_path <- project_path(.israel_trawl_wide_path(src))
  if (!file.exists(wide_path)) {
    stop("Missing wide matrix: ", wide_path, call. = FALSE)
  }
  if (is.null(folds_csv)) {
    folds_csv <- .israel_trawl_folds_csv(src)
  }
  if (is.null(blocks_geojson)) {
    blocks_geojson <- switch(
      src,
      israel_trawl_day = "data/processed/spatial_cv_blocks_israel_trawl_day.geojson",
      israel_trawl_night = "data/processed/spatial_cv_blocks_israel_trawl_night.geojson"
    )
  }

  wide <- readr::read_csv(wide_path, show_col_types = FALSE)
  if (!species %in% names(wide)) {
    stop("Species column not in wide matrix: ", species, call. = FALSE)
  }

  meta <- load_israel_trawl_haul_meta(src)
  wide <- wide %>%
    dplyr::filter(.data$sample_id %in% meta$sample_id) %>%
    dplyr::mutate(
      count = dplyr::coalesce(as.numeric(.data[[species]]), 0),
      haul_key = as.character(.data$sample_id)
    ) %>%
    dplyr::left_join(
      meta %>%
        dplyr::select(
          sample_id,
          decimalLatitude,
          decimalLongitude,
          depth
        ),
      by = "sample_id"
    )

  pres <- wide %>%
    dplyr::filter(.data$count > 0) %>%
    dplyr::transmute(
      scientificName = species,
      x = .data$decimalLongitude,
      y = .data$decimalLatitude,
      depth = .data$depth,
      presence = 1L,
      haul_key = .data$haul_key
    )

  abs <- wide %>%
    dplyr::filter(.data$count == 0) %>%
    dplyr::transmute(
      scientificName = species,
      x = .data$decimalLongitude,
      y = .data$decimalLatitude,
      depth = .data$depth,
      presence = 0L,
      haul_key = .data$haul_key
    )

  if (isTRUE(ISRAEL_TRAWL_LIMIT_BBOX) && !is.null(ISRAEL_TRAWL_BBOX)) {
    bb <- ISRAEL_TRAWL_BBOX
    keep <- function(df) {
      df %>%
        dplyr::filter(
          .data$x >= bb$xmin,
          .data$x <= bb$xmax,
          .data$y >= bb$ymin,
          .data$y <= bb$ymax
        )
    }
    pres <- keep(pres)
    abs <- keep(abs)
  }

  if (is.null(max_absences)) {
    cap <- min(10000L, max(2L * nrow(pres), 500L))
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
          dplyr::transmute(
            x = .data$decimalLongitude,
            y = .data$decimalLatitude,
            fold_id = .data$fold_id
          ),
        by = c("x", "y")
      )
  } else {
    out$fold_id <- NA_integer_
  }

  need_fold <- which(is.na(out$fold_id))
  bgj <- project_path(blocks_geojson)
  if (length(need_fold) && file.exists(bgj) && requireNamespace("sf", quietly = TRUE)) {
    blocks <- sf::st_read(bgj, quiet = TRUE)
    pts <- sf::st_as_sf(
      out[need_fold, c("x", "y")],
      coords = c("x", "y"),
      crs = 4326
    )
    j <- sf::st_join(pts, blocks[, c("fold_id")], join = sf::st_within, left = TRUE)
    out$fold_id[need_fold] <- j$fold_id
  }

  out <- out %>% dplyr::filter(!is.na(.data$fold_id))
  if (!nrow(out)) {
    return(out)
  }
  folds <- sort(unique(stats::na.omit(out$fold_id)))
  qc_ok <- length(folds) >= 5L
  if (qc_ok) {
    for (f in seq_len(5L)) {
      n_p <- sum(out$presence == 1L & out$fold_id == f, na.rm = TRUE)
      n_a <- sum(out$presence == 0L & out$fold_id == f, na.rm = TRUE)
      if (n_p < 1L || n_a < 1L) {
        qc_ok <- FALSE
        break
      }
    }
  }
  # Night hauls share few real coordinates inside one 100 km block, so spatial
  # k=5 cannot hold out both classes. Day already has enough blocks; keep day
  # on the spatial assignment used by the existing day CV reports.
  if (!qc_ok && identical(src, "israel_trawl_night")) {
    message(
      src, " ", species,
      ": spatial block folds imbalanced — using stratified random folds ",
      "for presences and absences"
    )
    set.seed(42L)
    for (pr in c(0L, 1L)) {
      idx <- which(out$presence == pr)
      if (!length(idx)) next
      out$fold_id[idx] <- sample(rep(seq_len(5L), length.out = length(idx)), length(idx))
    }
    attr(out, "fold_fallback") <- "stratified_random"
  }
  out
}

israel_trawl_counts_json <- function(species, reports_dir = project_path("outputs/reports")) {
  rows <- list()
  for (src in ISRAEL_TRAWL_SOURCES) {
    row <- list(source = src, species = species)
    pa <- tryCatch(
      build_israel_trawl_pa_table(species, source = src, assign_folds = FALSE),
      error = function(e) {
        row$skip_reason <<- conditionMessage(e)
        NULL
      }
    )
    if (is.null(pa) || !nrow(pa)) {
      if (is.null(row$skip_reason)) {
        row$skip_reason <- "No PA rows after coordinate join"
      }
      row$available <- FALSE
    } else {
      row$available <- sum(pa$presence == 1L) >= MIN_RECORDS
      row$presences <- sum(pa$presence == 1L)
      row$absences <- sum(pa$presence == 0L)
      row$total <- nrow(pa)
      if (!isTRUE(row$available)) {
        row$skip_reason <- paste0(
          "presences=", row$presences, " < MIN_RECORDS=", MIN_RECORDS
        )
      }
    }
    rows[[length(rows) + 1]] <- row
  }
  rows
}