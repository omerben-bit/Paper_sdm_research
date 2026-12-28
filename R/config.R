# Study settings — edit here

PROJECT_ROOT <- "C:/Users/omerb/Desktop/Master's"

#' file:/// URL for Chrome (encodes spaces and apostrophe in folder name).
chrome_file_url <- function(path) {
  p <- normalizePath(path, winslash = "/", mustWork = FALSE)
  p <- gsub(" ", "%20", p, fixed = TRUE)
  p <- gsub("'", "%27", p, fixed = TRUE)
  paste0("file:///", p)
}

FOCUS_SPECIES <- "Boops boops" # WoRMS / SOcurated name

# Singer & Owens cleaned museum occurrences + Bio-ORACLE (see R/03_build_singer_biooracle_dataset.R)
# Not live GBIF API — same curated release as Singer & Owens, Scientific Data 2026
#
# Study species (WoRMS): original ten plus twelve additional Mediterranean fishes
# chosen from MEDITS haul counts (and Israel trawl where the species is listed).
# Demersal: shelf/neritic benthopelagic or demersal guilds (MEDITS haul PA; Pagrus/Diplodus
#   add OBIS-documented absences >= OBIS_MIN_ABSENCES).
# Pelagic: epipelagic small/large pelagics; Trachurus mediterraneus is OBIS-sparse on absences
#   (often skipped for OBIS CV) but retained for GBIF/MEDITS comparability.
DATASET_SPECIES_DEMERSAL <- c(
  "Boops boops",
  "Sparus aurata",
  "Mullus surmuletus",
  "Pagrus pagrus",
  "Diplodus sargus",
  "Merluccius merluccius",
  "Mullus barbatus",
  "Pagellus erythrinus",
  "Pagellus acarne",
  "Serranus hepatus",
  "Spicara smaris",
  "Zeus faber",
  "Citharus linguatula",
  "Diplodus annularis",
  "Phycis blennoides"
)
DATASET_SPECIES_PELAGIC <- c(
  "Engraulis encrasicolus",
  "Sardina pilchardus",
  "Sardinella aurita",
  "Micromesistius poutassou",
  "Trachurus mediterraneus",
  "Trachurus trachurus",
  "Scomber colias"
)
DATASET_SPECIES <- c(DATASET_SPECIES_DEMERSAL, DATASET_SPECIES_PELAGIC)
SPECIES_OVER_30_CSV <- file.path(PROJECT_ROOT, "outputs/reports/species_over_30.csv")
if (file.exists(SPECIES_OVER_30_CSV)) {
  .sp30 <- utils::read.csv(SPECIES_OVER_30_CSV, stringsAsFactors = FALSE)
  if (nrow(.sp30) && "species" %in% names(.sp30)) {
    DATASET_SPECIES <- unique(as.character(.sp30$species))
  }
}

STUDY_SPECIES_HABITAT <- stats::setNames(
  ifelse(DATASET_SPECIES %in% DATASET_SPECIES_PELAGIC, "pelagic", "demersal"),
  DATASET_SPECIES
)
GBIF_LIMIT_TO_STUDY_BBOX <- FALSE # TRUE = clip to STUDY_BBOX below
PROC_SINGER_BIOORACLE <- "data/processed/singer_biooracle_3species.csv"
PROC_GBIF_RAW_BIOORACLE <- "data/processed/gbif_raw_biooracle_3species.csv"
RAW_GBIF_DIR <- "data/raw/gbif"
GBIF_BUILD_MAX_SEC <- 3600L # live GBIF script stops after ~1 h (partial OK)

# OBIS PA (absence: true / absence: false) — see scripts/fetch_obis_med_3species.py
RAW_OBIS_DIR <- "data/raw/obis"
OBIS_LIMIT_TO_STUDY_BBOX <- TRUE
OBIS_MIN_ABSENCES <- 25L # skip species below this; no PO fallback

# Israel trawl (TAU / IOLR wide matrices — haul PA, day vs night)
ISRAEL_TRAWL_DAY_CSV <- "data/raw/israel_trawl/tau_iolr_cm_day.csv"
ISRAEL_TRAWL_NIGHT_CSV <- "data/raw/israel_trawl/tau_iolr_cm_night.csv"
ISRAEL_TRAWL_HAUL_COORDS <- "data/raw/israel_trawl/israel_trawl_haul_coordinates.csv"
ISRAEL_TRAWL_SOURCES <- c("israel_trawl_day", "israel_trawl_night")
ISRAEL_TRAWL_SOURCE_LABELS <- c(
  israel_trawl_day = "Israel trawl — TAU/IOLR (day)",
  israel_trawl_night = "Israel trawl — TAU/IOLR (night)"
)
ISRAEL_TRAWL_LIMIT_BBOX <- TRUE
ISRAEL_TRAWL_BBOX <- list(xmin = 32, xmax = 36.5, ymin = 31.2, ymax = 34.9)

# Mediterranean extent (lon/lat); set NULL for global
STUDY_BBOX <- list(
  xmin = -6, xmax = 37,
  ymin = 30, ymax = 46
)

MIN_RECORDS <- 25L          # minimum presences for SDM
MAX_RECORDS <- 8000L        # subsample cap (runtime)

# TRUE = presence-only MaxEnt-style (MAXNET + background pixels; no GLM).
# Background points are environmental reference, not confirmed absences.
SDM_PRESENCE_ONLY <- TRUE
SDM_BACKGROUND_POINTS <- 10000L

# --- Environmental predictors for 2D SDM -------------------------------------
# Primary source: Copernicus Marine (CMEMS). Bio-ORACLE kept as optional fallback.
ENV_SOURCE <- "copernicus" # "copernicus" | "biooracle"

# Removed from the predictor set (were Bio-ORACLE surface means):
BIOORACLE_LAYERS_REMOVED <- c(
  "BO2_salinitymean_ss",
  "BO2_nitratemean_ss",
  "BO2_chlomean_ss"
)

# Bio-ORACLE fallback: temperature only (superseded by CMEMS thetao when ENV_SOURCE=copernicus)
BIOORACLE_LAYERS <- c("BO2_tempmean_ss")

# Copernicus product identifiers (catalogue); subset uses dataset_id below.
COPERNICUS_PRODUCTS <- list(
  phy = list(
    product_id = "GLOBAL_ANALYSISFORECAST_PHY_001_024",
    documentation = "https://data.marine.copernicus.eu/product/GLOBAL_ANALYSISFORECAST_PHY_001_024"
  ),
  bgc = list(
    product_id = "GLOBAL_ANALYSISFORECAST_BGC_001_028",
    documentation = "https://data.marine.copernicus.eu/product/GLOBAL_ANALYSISFORECAST_BGC_001_028"
  )
)

# dataset_id values are required by `copernicusmarine subset` (not product_id).
# Monthly means (P1M-m) suit climatology-style SDM predictors; aggregate further in R if needed.
COPERNICUS_DEPTH_SURFACE_M <- 0.4940254 # first model level (PHY & BGC PUM)

COPERNICUS_LAYERS <- list(
  list(
    raster_name = "thetao",
    variable = "thetao",
    product = "phy",
    dataset_id = "cmems_mod_glo_phy-thetao_anfc_0.083deg_P1M-m",
    depth_min_m = COPERNICUS_DEPTH_SURFACE_M,
    depth_max_m = COPERNICUS_DEPTH_SURFACE_M,
    role = "predictor",
    note = "Sea water potential temperature at near-surface level (~0.5 m); replaces BO2_tempmean_ss."
  ),
  list(
    raster_name = "nppv",
    variable = "nppv",
    product = "bgc",
    dataset_id = "cmems_mod_glo_bgc-bio_anfc_0.25deg_P1M-m",
    depth_min_m = COPERNICUS_DEPTH_SURFACE_M,
    depth_max_m = COPERNICUS_DEPTH_SURFACE_M,
    role = "predictor",
    note = "Net primary production (mg C m-3 day-1) at surface; new BGC predictor."
  ),
  list(
    raster_name = "tob",
    variable = "tob",
    product = "phy",
    dataset_id = "cmems_mod_glo_phy_anfc_0.083deg_P1D-m",
    depth_min_m = NULL,
    depth_max_m = NULL,
    role = "predictor",
    note = "Sea-bottom potential temperature (2D field); no depth-matching while SDM_USE_OCCURRENCE_DEPTH is FALSE."
  ),
  list(
    raster_name = "mlotst",
    variable = "mlotst",
    product = "phy",
    dataset_id = "cmems_mod_glo_phy_anfc_0.083deg_P1D-m",
    depth_min_m = NULL,
    depth_max_m = NULL,
    role = "predictor",
    note = "Mixed-layer thickness [m]."
  ),
  list(
    raster_name = "o2",
    variable = "o2",
    product = "bgc",
    dataset_id = "cmems_mod_glo_bgc-bio_anfc_0.25deg_P1M-m",
    depth_min_m = COPERNICUS_DEPTH_SURFACE_M,
    depth_max_m = COPERNICUS_DEPTH_SURFACE_M,
    role = "predictor",
    note = "Dissolved oxygen at near-surface level."
  )
)

COPERNICUS_PREDICTOR_LAYERS <- vapply(
  COPERNICUS_LAYERS[vapply(COPERNICUS_LAYERS, function(x) identical(x$role, "predictor"), logical(1))],
  function(x) x$raster_name,
  character(1)
)

# Occurrence depth stays in occurrence tables only (not an expl. var; no depth-matched extraction).
SDM_USE_OCCURRENCE_DEPTH <- FALSE

# Full 2D predictor stack (CMEMS + GEBCO) — band names on data/env/sdm_env_stack.tif
SDM_PREDICTOR_LAYERS <- c(
  "thetao", "tob", "nppv", "mlotst", "o2", "gebco_bathy", "gebco_slope"
)

# Default time window for CMEMS subset (monthly P1M-m); temporal mean in download_copernicus.R
# ANFC monthly products span roughly 2022-06..present — keep inside catalogue bounds.
COPERNICUS_SUBSET_START <- "2024-01-01"
COPERNICUS_SUBSET_END <- "2024-12-31"

ENV_DIR <- "data/env"
COPERNICUS_ENV_DIR <- "data/env/copernicus"

# GEBCO bathymetry + terrain slope (not CMEMS)
GEBCO_LAYERS <- c("gebco_bathy", "gebco_slope")
GEBCO_ENV_DIR <- file.path(ENV_DIR, "gebco")
# Checked in order; set GEBCO_BATHY_LOCAL to a cached GeoTIFF when available.
GEBCO_BATHY_LOCAL <- Sys.getenv("GEBCO_BATHY_LOCAL", unset = "")
GEBCO_BATHY_CANDIDATES <- c(
  GEBCO_BATHY_LOCAL,
  file.path(GEBCO_ENV_DIR, "gebco_2023_subset.tif"),
  file.path(ENV_DIR, "gebco_bathy_source.tif"),
  file.path(PROJECT_ROOT, "data", "raw", "gebco", "gebco_2023_subset.tif")
)
GEBCO_BATHY_CANDIDATES <- GEBCO_BATHY_CANDIDATES[nzchar(GEBCO_BATHY_CANDIDATES)]
OUT_MAPS <- "outputs/maps"
OUT_MODELS <- "outputs/models"

SINGER_CSV <- "data/raw/iDigBioProcessedFishOccurrences_SingerAndOwens.csv"
PROC_OCC <- "data/processed/singer_occurrences_std.csv"

DATASET_DOI <- "10.1038/s41597-026-08535-y"
ZENODO_RECORD <- "22124920"