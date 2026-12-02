# MEDITS presence–absence point table for SDM (haul-level absences).

if (!exists("PROJECT_ROOT", inherits = TRUE)) {
  source("R/config.R")
}
source("R/med_survey_loaders.R")

#' Valid demersal hauls (Med bbox) with coordinates and depth.
medits_valid_hauls <- function() {
  readr::read_csv(
    "data/raw/MEDBS_2025/Demersal/TA.csv",
    show_col_types = FALSE,
    progress = FALSE
  ) %>%
    dplyr::filter(.data$validity == "V") %>%
    dplyr::transmute(
      country,
      area,
      vessel,
      year = as.integer(.data$year),
      haul_number,
      decimalLatitude = medits_dd(.data$shooting_latitude),
      decimalLongitude = medits_dd(.data$shooting_longitude),
      depth = (as.numeric(.data$shooting_depth) + as.numeric(.data$hauling_depth)) / 2,
      haul_key = paste(country, area, vessel, year, haul_number, sep = "_")
    ) %>%
    dplyr::filter(
      is.finite(decimalLatitude),
      is.finite(decimalLongitude),
      is.finite(depth),
      depth > 0
    ) %>%
    clip_med_depth() %>%
    dplyr::group_by(.data$haul_key) %>%
    dplyr::slice(1) %>%
    dplyr::ungroup()
}

medits_taxa_lut <- function() {
  taxa <- readr::read_csv(
    "MEDITS/taxa_medits.csv",
    show_col_types = FALSE,
    locale = readr::locale(encoding = "latin1")
  )
  code_col <- names(taxa)[grepl("^MEDITS", names(taxa))]
  name_col <- names(taxa)[grepl("Scientific Name", names(taxa), fixed = TRUE)]
  taxa %>%
    dplyr::transmute(
      medits_code = .data[[code_col[1]]],
      scientificName = stringr::str_squish(.data[[name_col[1]]])
    )
}

#' Presence and true-absence points at haul locations for one species.
#' @return data.frame: scientificName, x, y, depth, presence (0/1), haul_key, fold_id (optional)
build_medits_pa_table <- function(
    species,
    assign_folds = TRUE,
    blocks_geojson = "data/processed/spatial_cv_blocks_medits.geojson",
    folds_csv = "data/processed/spatial_cv_folds_medits.csv",
    max_absences = NULL
) {
  if (!species %in% DATASET_SPECIES) {
    stop("Species not in DATASET_SPECIES: ", species, call. = FALSE)
  }

  hauls <- medits_valid_hauls()
  lut <- medits_taxa_lut()
  target <- lut %>% dplyr::filter(.data$scientificName == species)
  if (!nrow(target)) {
    stop("No MEDITS code for ", species, call. = FALSE)
  }
  codes <- target$medits_code

  tb <- readr::read_csv(
    "data/raw/MEDBS_2025/Demersal/TB.csv",
    show_col_types = FALSE,
    progress = FALSE
  ) %>%
    dplyr::mutate(
      year = as.integer(.data$year),
      medits_code = paste0(.data$genus, .data$species),
      haul_key = paste(
        .data$country, .data$area, .data$vessel, .data$year, .data$haul_number,
        sep = "_"
      )
    )

  pres_hauls <- tb %>%
    dplyr::filter(.data$medits_code %in% codes, .data$nbtot > 0) %>%
    dplyr::distinct(.data$haul_key) %>%
    dplyr::pull(.data$haul_key)

  pres <- hauls %>%
    dplyr::filter(.data$haul_key %in% pres_hauls) %>%
    dplyr::transmute(
      scientificName = species,
      x = .data$decimalLongitude,
      y = .data$decimalLatitude,
      depth = .data$depth,
      presence = 1L,
      haul_key = .data$haul_key
    )

  abs <- hauls %>%
    dplyr::filter(!(.data$haul_key %in% pres_hauls)) %>%
    dplyr::transmute(
      scientificName = species,
      x = .data$decimalLongitude,
      y = .data$decimalLatitude,
      depth = .data$depth,
      presence = 0L,
      haul_key = .data$haul_key
    )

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

  folds_file <- readr::read_csv(folds_csv, show_col_types = FALSE)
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
  if (length(need_fold) && file.exists(blocks_geojson) && requireNamespace("sf", quietly = TRUE)) {
    blocks <- sf::st_read(blocks_geojson, quiet = TRUE)
    pts <- sf::st_as_sf(
      out[need_fold, c("x", "y")],
      coords = c("x", "y"),
      crs = 4326
    )
    j <- sf::st_join(pts, blocks[, c("fold_id")], join = sf::st_within, left = TRUE)
    out$fold_id[need_fold] <- j$fold_id
  }

  out <- out %>% dplyr::filter(!is.na(.data$fold_id))
  out
}