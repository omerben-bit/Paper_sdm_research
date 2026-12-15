# OBIS Mediterranean PA download (presence + documented absence rows).
# Primary: robis::occurrence(..., absence = "include"). Fallback: Python API fetcher.
#
# Usage:
#   source("R/download_obis.R"); download_obis_pa()
#   download_obis_pa(c("Boops boops"), force = TRUE)

if (!exists("PROJECT_ROOT", inherits = TRUE)) {
  source("R/config.R")
}

.obis_med_wkt <- function() {
  sprintf(
    "POLYGON((%s %s,%s %s,%s %s,%s %s,%s %s))",
    STUDY_BBOX$xmin, STUDY_BBOX$ymin,
    STUDY_BBOX$xmax, STUDY_BBOX$ymin,
    STUDY_BBOX$xmax, STUDY_BBOX$ymax,
    STUDY_BBOX$xmin, STUDY_BBOX$ymax,
    STUDY_BBOX$xmin, STUDY_BBOX$ymin
  )
}

.obis_pa_cache_path <- function(species) {
  slug <- gsub(" ", "_", species)
  project_path(RAW_OBIS_DIR, paste0(slug, "_pa.parquet"))
}

.obis_row_presence <- function(absence) {
  if (isTRUE(absence)) 0L else 1L
}

#' Normalize robis/API rows to the parquet schema used by obis_pa_builder.R.
.obis_normalize_df <- function(df, focus_species) {
  keep <- c(
    "id", "occurrenceID", "scientificName", "decimalLongitude", "decimalLatitude",
    "year", "date_mid", "basisOfRecord", "dataset_id", "occurrenceStatus",
    "absence", "individualCount", "institutionCode", "marine", "dropped"
  )
  for (col in keep) {
    if (!col %in% names(df)) df[[col]] <- NA
  }
  df <- df[, keep, drop = FALSE]
  df$focus_species <- focus_species
  if ("absence" %in% names(df)) {
    df$presence <- ifelse(isTRUE(df$absence), 0L, 1L)
  } else {
    df$presence <- 1L
  }
  df$decimalLongitude <- as.numeric(df$decimalLongitude)
  df$decimalLatitude <- as.numeric(df$decimalLatitude)
  df <- df[is.finite(df$decimalLongitude) & is.finite(df$decimalLatitude), , drop = FALSE]
  df <- df[!isTRUE(df$dropped), , drop = FALSE]
  if (isTRUE(OBIS_LIMIT_TO_STUDY_BBOX)) {
    df <- df[
      df$decimalLongitude >= STUDY_BBOX$xmin &
        df$decimalLongitude <= STUDY_BBOX$xmax &
        df$decimalLatitude >= STUDY_BBOX$ymin &
        df$decimalLatitude <= STUDY_BBOX$ymax,
      ,
      drop = FALSE
    ]
  }
  df
}

#' Download one species via robis (paginated).
download_obis_pa_robis <- function(species, force = FALSE) {
  if (!requireNamespace("robis", quietly = TRUE)) {
    return(invisible(NULL))
  }
  out_path <- .obis_pa_cache_path(species)
  if (file.exists(out_path) && !isTRUE(force)) {
    message("Using cached ", out_path)
    return(invisible(out_path))
  }
  dir.create(project_path(RAW_OBIS_DIR), recursive = TRUE, showWarnings = FALSE)
  wkt <- .obis_med_wkt()
  message("robis OBIS PA: ", species)
  res <- robis::occurrence(
    species,
    geometry = wkt,
    absence = "include",
    fields = c(
      "id", "occurrenceID", "scientificName", "decimalLongitude", "decimalLatitude",
      "year", "date_mid", "basisOfRecord", "dataset_id", "occurrenceStatus",
      "absence", "individualCount", "institutionCode", "marine", "dropped"
    )
  )
  if (!is.data.frame(res) || !nrow(res)) {
    warning("No OBIS rows for ", species)
    return(invisible(NULL))
  }
  df <- .obis_normalize_df(res, species)
  df <- df[df$presence %in% c(0L, 1L), , drop = FALSE]
  if ("id" %in% names(df)) {
    df <- df[!duplicated(df$id), , drop = FALSE]
  }
  if (!requireNamespace("arrow", quietly = TRUE)) {
    utils::install.packages("arrow", repos = "https://cloud.r-project.org")
  }
  arrow::write_parquet(df, out_path)
  message(
    "Wrote ", out_path,
    " | pres=", sum(df$presence == 1L),
    " abs=", sum(df$presence == 0L)
  )
  invisible(out_path)
}

#' Download OBIS PA caches for study species (robis, else Python fetcher).
download_obis_pa <- function(species = NULL, force = FALSE) {
  species <- species %||% DATASET_SPECIES
  species <- unique(as.character(species))
  paths <- character()
  for (sp in species) {
    p <- tryCatch(
      download_obis_pa_robis(sp, force = force),
      error = function(e) {
        message("robis failed for ", sp, ": ", conditionMessage(e))
        NULL
      }
    )
    if (is.null(p)) {
      cmd <- c(
        "-3", file.path(PROJECT_ROOT, "scripts/fetch_obis_med_3species.py"),
        "--species", sp
      )
      if (isTRUE(force)) cmd <- c(cmd, "--force")
      status <- system2("py", cmd, stdout = TRUE, stderr = TRUE)
      message(paste(status, collapse = "\n"))
      p <- .obis_pa_cache_path(sp)
    }
    if (file.exists(p)) paths <- c(paths, p)
  }
  invisible(paths)
}

`%||%` <- function(a, b) if (is.null(a)) b else a