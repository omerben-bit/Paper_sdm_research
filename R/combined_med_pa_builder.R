# Merge presence / PA points across GBIF, MEDITS, OBIS, Israel trawl for full Med final SDM.

if (!exists("PROJECT_ROOT", inherits = TRUE)) {
  source("R/config.R")
}
if (!exists("project_path", mode = "function")) {
  source("R/biomod2_v4_helpers_spatial.R")
}
source("R/medits_pa_builder.R")
source("R/obis_pa_builder.R")
source("R/israel_trawl_pa_builder.R")

suppressPackageStartupMessages(library(dplyr))

#' GBIF presences in Mediterranean bbox (no spatial-CV fold requirement).
load_gbif_presences_med <- function(target_species) {
  if (!requireNamespace("arrow", quietly = TRUE)) {
    utils::install.packages("arrow", repos = "https://cloud.r-project.org")
  }
  slug <- gsub(" ", "_", target_species)
  species_paths <- c(
    file.path(project_path(RAW_GBIF_DIR), paste0(slug, ".parquet")),
    file.path(project_path(RAW_GBIF_DIR), paste0(slug, "_partial.parquet"))
  )
  species_paths <- species_paths[file.exists(species_paths)]
  gbif_paths <- if (length(species_paths)) {
    species_paths
  } else {
    list.files(project_path(RAW_GBIF_DIR), pattern = "\\.parquet$", full.names = TRUE)
  }
  if (!length(gbif_paths)) {
    return(NULL)
  }
  gbif_keep <- c("scientificName", "focus_species", "decimalLongitude", "decimalLatitude", "species")
  read_one <- function(p) {
    x <- arrow::read_parquet(p)
    x <- x[, intersect(gbif_keep, names(x)), drop = FALSE]
    if ("focus_species" %in% names(x)) {
      x$scientificName <- dplyr::coalesce(x$focus_species, x$scientificName)
    } else if ("species" %in% names(x)) {
      x$scientificName <- dplyr::coalesce(x$species, x$scientificName)
    }
    x
  }
  df <- dplyr::bind_rows(lapply(gbif_paths, read_one)) %>%
    dplyr::filter(.data$scientificName == .env$target_species) %>%
    dplyr::filter(is.finite(.data$decimalLongitude), is.finite(.data$decimalLatitude))

  if (isTRUE(GBIF_LIMIT_TO_STUDY_BBOX) || isTRUE(get0("COMBINED_MED_CLIP_GBIF_BBOX", ifnotfound = TRUE))) {
    df <- df %>%
      dplyr::filter(
        .data$decimalLongitude >= STUDY_BBOX$xmin,
        .data$decimalLongitude <= STUDY_BBOX$xmax,
        .data$decimalLatitude >= STUDY_BBOX$ymin,
        .data$decimalLatitude <= STUDY_BBOX$ymax
      )
  }

  if (!nrow(df)) {
    return(NULL)
  }
  df %>%
    dplyr::transmute(
      scientificName = .env$target_species,
      x = .data$decimalLongitude,
      y = .data$decimalLatitude,
      presence = 1L,
      data_source = "gbif"
    )
}

combined_med_dedupe_xy <- function(pa) {
  if (!nrow(pa)) {
    return(pa)
  }
  pa %>%
    dplyr::mutate(.join_key = spatial_cv_join_key(.data$x, .data$y)) %>%
    dplyr::group_by(.data$.join_key) %>%
    dplyr::summarise(
      x = dplyr::first(.data$x),
      y = dplyr::first(.data$y),
      scientificName = dplyr::first(.data$scientificName),
      presence = max(.data$presence, na.rm = TRUE),
      data_source = paste(sort(unique(unlist(strsplit(paste(.data$data_source, collapse = "+"), "+", fixed = TRUE)))), collapse = "+"),
      .groups = "drop"
    ) %>%
    dplyr::select(-.join_key)
}

combined_med_subsample_pa <- function(pa, max_pres = MAX_RECORDS, max_abs = NULL) {
  pres <- pa %>% dplyr::filter(.data$presence == 1L)
  abs <- pa %>% dplyr::filter(.data$presence == 0L)
  if (is.null(max_abs)) {
    max_abs <- min(10000L, max(2L * nrow(pres), 500L))
  }
  if (nrow(pres) > max_pres) {
    set.seed(42)
    pres <- dplyr::slice_sample(pres, n = max_pres)
  }
  if (nrow(abs) > max_abs) {
    set.seed(43)
    abs <- dplyr::slice_sample(abs, n = max_abs)
  }
  dplyr::bind_rows(pres, abs)
}

#' @return list(ok, pa, meta) where meta documents sources and algorithm mode.
build_combined_med_pa_table <- function(species) {
  meta <- list(
    species = species,
    sources = list(),
    skip_reason = NA_character_,
    mode = NA_character_
  )
  chunks <- list()

  gbif <- tryCatch(load_gbif_presences_med(species), error = function(e) NULL)
  if (!is.null(gbif) && nrow(gbif)) {
    chunks$gbif <- gbif
    meta$sources$gbif <- list(presences = nrow(gbif), absences = 0L)
  }

  medits <- tryCatch(
    build_medits_pa_table(species, assign_folds = FALSE),
    error = function(e) {
      meta$sources$medits <- list(error = conditionMessage(e))
      NULL
    }
  )
  if (!is.null(medits) && nrow(medits)) {
    med <- medits %>%
      dplyr::transmute(
        scientificName = species,
        x = .data$x,
        y = .data$y,
        presence = as.integer(.data$presence),
        data_source = "medits"
      )
    chunks$medits <- med
    meta$sources$medits <- list(
      presences = sum(med$presence == 1L),
      absences = sum(med$presence == 0L)
    )
  }

  obis <- tryCatch(
    build_obis_pa_table(species, assign_folds = FALSE),
    error = function(e) {
      meta$sources$obis <- list(error = conditionMessage(e))
      NULL
    }
  )
  if (!is.null(obis) && nrow(obis)) {
    ob <- obis %>%
      dplyr::transmute(
        scientificName = species,
        x = .data$x,
        y = .data$y,
        presence = as.integer(.data$presence),
        data_source = "obis"
      )
    chunks$obis <- ob
    meta$sources$obis <- list(
      presences = sum(ob$presence == 1L),
      absences = sum(ob$presence == 0L)
    )
  }

  for (src in ISRAEL_TRAWL_SOURCES) {
    it <- tryCatch(
      build_israel_trawl_pa_table(species, source = src, assign_folds = FALSE),
      error = function(e) {
        meta$sources[[src]] <- list(error = conditionMessage(e))
        NULL
      }
    )
    if (!is.null(it) && nrow(it)) {
      chunk <- it %>%
        dplyr::transmute(
          scientificName = species,
          x = .data$x,
          y = .data$y,
          presence = as.integer(.data$presence),
          data_source = src
        )
      chunks[[src]] <- chunk
      meta$sources[[src]] <- list(
        presences = sum(chunk$presence == 1L),
        absences = sum(chunk$presence == 0L)
      )
    }
  }

  if (!length(chunks)) {
    meta$skip_reason <- "No occurrence rows from any source"
    return(list(ok = FALSE, pa = NULL, meta = meta))
  }

  pa <- combined_med_dedupe_xy(dplyr::bind_rows(chunks))
  pa <- combined_med_subsample_pa(pa)

  n_pres <- sum(pa$presence == 1L)
  n_abs <- sum(pa$presence == 0L)
  meta$n_presences <- n_pres
  meta$n_absences <- n_abs
  meta$n_total <- nrow(pa)

  if (n_pres < MIN_RECORDS) {
    meta$skip_reason <- paste0("presences=", n_pres, " < MIN_RECORDS=", MIN_RECORDS)
    return(list(ok = FALSE, pa = pa, meta = meta))
  }

  if (n_abs >= OBIS_MIN_ABSENCES) {
    meta$mode <- "PA"
    meta$algorithms <- c("GLM", "MAXNET")
  } else {
    meta$mode <- "PO"
    meta$algorithms <- c("MAXNET")
    if (n_abs > 0L) {
      pa <- pa %>% dplyr::filter(.data$presence == 1L)
      meta$n_absences <- 0L
      meta$n_total <- nrow(pa)
      meta$note <- paste0(
        "Documented absences (n=", n_abs,
        ") below OBIS_MIN_ABSENCES; PO MAXNET on presences only"
      )
    }
  }

  list(ok = TRUE, pa = pa, meta = meta)
}