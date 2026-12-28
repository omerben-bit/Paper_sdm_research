#!/usr/bin/env Rscript
# Append spatial-block fold rows for newly added DATASET_SPECIES.
# Existing species rows and block→fold maps stay unchanged.

source("R/config.R")
setwd(PROJECT_ROOT)
source("R/biomod2_v4_helpers_spatial.R")
source("R/medits_pa_builder.R")
source("R/obis_pa_builder.R")
source("R/israel_trawl_pa_builder.R")

suppressPackageStartupMessages({
  library(dplyr)
  library(readr)
  library(sf)
})

ORIGINAL_TEN <- c(
  "Boops boops", "Sparus aurata", "Mullus surmuletus", "Pagrus pagrus",
  "Diplodus sargus", "Engraulis encrasicolus", "Sardina pilchardus",
  "Sardinella aurita", "Micromesistius poutassou", "Trachurus mediterraneus"
)
new_species <- DATASET_SPECIES
if (!length(new_species)) {
  stop("No species in DATASET_SPECIES.", call. = FALSE)
}

block_id_from_xy <- function(x, y, blocks) {
  pts <- sf::st_as_sf(data.frame(x = x, y = y), coords = c("x", "y"), crs = 4326)
  j <- sf::st_join(pts, blocks[, c("block_id", "fold_id")], join = sf::st_within, left = TRUE)
  data.frame(
    block_id = as.character(j$block_id),
    fold_id = as.integer(j$fold_id),
    stringsAsFactors = FALSE
  )
}

append_folds <- function(folds_csv, blocks_geojson, pts, species) {
  if (!nrow(pts)) {
    message("No points for ", species, " -> ", folds_csv)
    return(invisible(0L))
  }
  existing <- if (file.exists(folds_csv)) {
    readr::read_csv(folds_csv, show_col_types = FALSE)
  } else {
    data.frame(
      scientificName = character(),
      decimalLongitude = numeric(),
      decimalLatitude = numeric(),
      block_id = character(),
      fold_id = integer(),
      stringsAsFactors = FALSE
    )
  }
  if (species %in% existing$scientificName) {
    message("Folds already present for ", species, " in ", basename(folds_csv))
    return(invisible(0L))
  }
  blocks <- sf::st_read(blocks_geojson, quiet = TRUE)
  bf <- block_id_from_xy(pts$x, pts$y, blocks)
  add <- data.frame(
    scientificName = species,
    decimalLongitude = pts$x,
    decimalLatitude = pts$y,
    block_id = bf$block_id,
    fold_id = bf$fold_id,
    stringsAsFactors = FALSE
  ) %>%
    dplyr::filter(!is.na(.data$fold_id)) %>%
    dplyr::distinct(.data$scientificName, .data$decimalLongitude, .data$decimalLatitude, .keep_all = TRUE)
  out <- dplyr::bind_rows(existing, add)
  tmp <- paste0(folds_csv, ".tmp")
  ok <- FALSE
  for (attempt in seq_len(8L)) {
    tryCatch(
      {
        readr::write_csv(out, tmp)
        if (file.exists(folds_csv)) file.remove(folds_csv)
        file.rename(tmp, folds_csv)
        ok <- TRUE
      },
      error = function(e) {
        message("Write retry ", attempt, " for ", basename(folds_csv), ": ", conditionMessage(e))
        Sys.sleep(0.5 * attempt)
      }
    )
    if (ok) break
  }
  if (!ok) stop("Could not write ", folds_csv, call. = FALSE)
  message("Appended ", nrow(add), " fold rows for ", species, " -> ", basename(folds_csv))
  invisible(nrow(add))
}

gbif_presence_xy <- function(species) {
  if (!requireNamespace("arrow", quietly = TRUE)) {
    return(data.frame(x = numeric(), y = numeric()))
  }
  slug <- gsub(" ", "_", species)
  species_paths <- c(
    file.path(RAW_GBIF_DIR, paste0(slug, ".parquet")),
    file.path(RAW_GBIF_DIR, paste0(slug, "_partial.parquet"))
  )
  species_paths <- species_paths[file.exists(species_paths)]
  paths <- if (length(species_paths)) {
    species_paths
  } else {
    list.files(RAW_GBIF_DIR, pattern = "\\.parquet$", full.names = TRUE)
  }
  if (!length(paths)) {
    return(data.frame(x = numeric(), y = numeric()))
  }
  keep <- c("scientificName", "focus_species", "decimalLongitude", "decimalLatitude", "species")
  read_one <- function(p) {
    if (!file.exists(p) || isTRUE(file.info(p)$size < 8)) {
      return(NULL)
    }
    x <- tryCatch(arrow::read_parquet(p), error = function(e) NULL)
    if (is.null(x)) {
      return(NULL)
    }
    x <- x[, intersect(keep, names(x)), drop = FALSE]
    if ("focus_species" %in% names(x)) {
      x$scientificName <- dplyr::coalesce(x$focus_species, x$scientificName)
    } else if ("species" %in% names(x)) {
      x$scientificName <- dplyr::coalesce(x$species, x$scientificName)
    }
    x
  }
  dplyr::bind_rows(lapply(paths, read_one)) %>%
    dplyr::filter(.data$scientificName == .env$species) %>%
    dplyr::filter(is.finite(.data$decimalLongitude), is.finite(.data$decimalLatitude)) %>%
    dplyr::filter(
      .data$decimalLongitude >= STUDY_BBOX$xmin,
      .data$decimalLongitude <= STUDY_BBOX$xmax,
      .data$decimalLatitude >= STUDY_BBOX$ymin,
      .data$decimalLatitude <= STUDY_BBOX$ymax
    ) %>%
    dplyr::transmute(x = .data$decimalLongitude, y = .data$decimalLatitude) %>%
    dplyr::distinct()
}

folds_has_species <- function(folds_csv, species) {
  if (!file.exists(folds_csv)) {
    return(FALSE)
  }
  existing <- readr::read_csv(folds_csv, show_col_types = FALSE)
  species %in% existing$scientificName
}

for (sp in new_species) {
  if (!folds_has_species("data/processed/spatial_cv_folds_gbif.csv", sp)) {
    gbif_pts <- gbif_presence_xy(sp)
    append_folds(
      "data/processed/spatial_cv_folds_gbif.csv",
      "data/processed/spatial_cv_blocks_gbif.geojson",
      gbif_pts,
      sp
    )
  } else {
    message("Folds already present for ", sp, " in spatial_cv_folds_gbif.csv")
  }

  if (!folds_has_species("data/processed/spatial_cv_folds_medits.csv", sp)) {
    medits_pts <- tryCatch(
      {
        pa <- build_medits_pa_table(sp, assign_folds = FALSE)
        pa %>%
          dplyr::filter(.data$presence == 1L) %>%
          dplyr::transmute(x = .data$x, y = .data$y) %>%
          dplyr::distinct()
      },
      error = function(e) {
        message("MEDITS points skip ", sp, ": ", conditionMessage(e))
        data.frame(x = numeric(), y = numeric())
      }
    )
    append_folds(
      "data/processed/spatial_cv_folds_medits.csv",
      "data/processed/spatial_cv_blocks_medits.geojson",
      medits_pts,
      sp
    )
  } else {
    message("Folds already present for ", sp, " in spatial_cv_folds_medits.csv")
  }

  if (!folds_has_species("data/processed/spatial_cv_folds_obis.csv", sp)) {
    obis_pts <- tryCatch(
      {
        raw <- load_obis_pa_raw(sp)
        raw %>%
          dplyr::filter(.data$presence == 1L) %>%
          dplyr::filter(
            .data$decimalLongitude >= STUDY_BBOX$xmin,
            .data$decimalLongitude <= STUDY_BBOX$xmax,
            .data$decimalLatitude >= STUDY_BBOX$ymin,
            .data$decimalLatitude <= STUDY_BBOX$ymax
          ) %>%
          dplyr::transmute(x = .data$decimalLongitude, y = .data$decimalLatitude) %>%
          dplyr::distinct()
      },
      error = function(e) {
        message("OBIS points skip ", sp, ": ", conditionMessage(e))
        data.frame(x = numeric(), y = numeric())
      }
    )
    append_folds(
      "data/processed/spatial_cv_folds_obis.csv",
      "data/processed/spatial_cv_blocks_obis.geojson",
      obis_pts,
      sp
    )
  } else {
    message("Folds already present for ", sp, " in spatial_cv_folds_obis.csv")
  }

  # Israel day/night use full-sample fits; spatial folds are not assigned.
}

message("Done appending folds for: ", paste(new_species, collapse = "; "))
