#!/usr/bin/env Rscript
# Fetch GBIF occurrence parquet caches for newly added DATASET_SPECIES (Med bbox).
# Does not overwrite existing complete caches for the original ten species.

source("R/config.R")
setwd(PROJECT_ROOT)

suppressPackageStartupMessages({
  library(httr2)
  library(jsonlite)
  library(dplyr)
})
if (!requireNamespace("arrow", quietly = TRUE)) {
  stop("arrow is required to write GBIF parquet caches", call. = FALSE)
}

ORIGINAL_TEN <- c(
  "Boops boops", "Sparus aurata", "Mullus surmuletus", "Pagrus pagrus",
  "Diplodus sargus", "Engraulis encrasicolus", "Sardina pilchardus",
  "Sardinella aurita", "Micromesistius poutassou", "Trachurus mediterraneus"
)
args <- commandArgs(trailingOnly = TRUE)
want <- if (length(args)) args else DATASET_SPECIES

wkt <- sprintf(
  "POLYGON((%s %s,%s %s,%s %s,%s %s,%s %s))",
  STUDY_BBOX$xmin, STUDY_BBOX$ymin,
  STUDY_BBOX$xmax, STUDY_BBOX$ymin,
  STUDY_BBOX$xmax, STUDY_BBOX$ymax,
  STUDY_BBOX$xmin, STUDY_BBOX$ymax,
  STUDY_BBOX$xmin, STUDY_BBOX$ymin
)

dir.create(RAW_GBIF_DIR, recursive = TRUE, showWarnings = FALSE)

fetch_one <- function(species, page = 300L, max_records = 10000L) {
  slug <- gsub(" ", "_", species)
  cache <- file.path(RAW_GBIF_DIR, paste0(slug, ".parquet"))
  if (file.exists(cache)) {
    message("Cache hit: ", cache)
    return(invisible(cache))
  }
  rows <- list()
  offset <- 0L
  total <- NA_integer_
  repeat {
    req <- request("https://api.gbif.org/v1/occurrence/search") %>%
      req_url_query(
        scientificName = species,
        hasCoordinate = "true",
        geometry = wkt,
        limit = page,
        offset = offset,
        fields = "scientificName,decimalLongitude,decimalLatitude,year,depth,basisOfRecord,species"
      ) %>%
      req_user_agent("masters-sdm/1.0") %>%
      req_timeout(90) %>%
      req_retry(max_tries = 4)
    resp <- req_perform(req)
    data <- resp_body_json(resp, simplifyVector = FALSE)
    if (is.na(total)) {
      total <- as.integer(data$count)
      message(species, ": ", total, " GBIF records in Med bbox")
    }
    batch <- data$results
    if (!length(batch)) break
    rows[[length(rows) + 1L]] <- dplyr::bind_rows(lapply(batch, function(rec) {
      data.frame(
        scientificName = species,
        focus_species = species,
        decimalLongitude = as.numeric(rec$decimalLongitude %||% NA),
        decimalLatitude = as.numeric(rec$decimalLatitude %||% NA),
        year = as.integer(rec$year %||% NA),
        depth = as.numeric(rec$depth %||% NA),
        basisOfRecord = as.character(rec$basisOfRecord %||% NA),
        data_source = "GBIF_occurrence_search",
        stringsAsFactors = FALSE
      )
    }))
    offset <- offset + length(batch)
    message("  ", species, ": ", offset, "/", total)
    if (isTRUE(data$endOfRecords) || offset >= total || offset >= max_records) break
    Sys.sleep(0.05)
  }
  df <- dplyr::bind_rows(rows)
  if (!nrow(df)) {
    df <- data.frame(
      scientificName = character(),
      focus_species = character(),
      decimalLongitude = numeric(),
      decimalLatitude = numeric(),
      year = integer(),
      depth = numeric(),
      basisOfRecord = character(),
      data_source = character(),
      stringsAsFactors = FALSE
    )
  } else {
    df <- df %>%
      dplyr::filter(is.finite(.data$decimalLongitude), is.finite(.data$decimalLatitude))
  }
  arrow::write_parquet(df, cache)
  message("Wrote ", cache, " n=", nrow(df))
  invisible(cache)
}

`%||%` <- function(a, b) if (is.null(a) || length(a) == 0) b else a

for (sp in want) {
  tryCatch(fetch_one(sp), error = function(e) message("GBIF fetch failed for ", sp, ": ", conditionMessage(e)))
}
message("GBIF fetch done")
