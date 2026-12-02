# GEBCO bathymetry + derived slope for 2D SDM (not CMEMS)

if (!exists("GEBCO_LAYERS", inherits = TRUE)) {
  source("R/config.R")
}

gebco_resolve_bathy_path <- function() {
  for (p in GEBCO_BATHY_CANDIDATES) {
    if (file.exists(p)) return(normalizePath(p))
  }
  NULL
}

#' Minimal bathymetry stub for smoke tests when no GEBCO cache is present
write_gebco_bathy_stub <- function(bbox = STUDY_BBOX, out_path = file.path(GEBCO_ENV_DIR, "gebco_bathy_stub.tif")) {
  if (!requireNamespace("terra", quietly = TRUE)) {
    stop("Install terra for GEBCO stub raster", call. = FALSE)
  }
  dir.create(dirname(out_path), recursive = TRUE, showWarnings = FALSE)
  res <- 0.0833333 # ~same order as CMEMS PHY
  x <- seq(bbox$xmin, bbox$xmax, by = res)
  y <- seq(bbox$ymin, bbox$ymax, by = res)
  if (length(x) < 2L || length(y) < 2L) {
    x <- c(bbox$xmin, bbox$xmax)
    y <- c(bbox$ymin, bbox$ymax)
  }
  lon <- terra::rast(ncols = length(x), nrows = length(y), xmin = min(x), xmax = max(x),
                     ymin = min(y), ymax = max(y), crs = "EPSG:4326")
  vals <- outer(y, x, function(lat, lon_i) -50 - 1800 * ((lat - bbox$ymin) / (bbox$ymax - bbox$ymin + 1e-6)))
  terra::values(lon) <- as.vector(vals)
  names(lon) <- "gebco_bathy"
  terra::writeRaster(lon, out_path, overwrite = TRUE)
  message("Wrote GEBCO bathy stub (no cache found): ", out_path)
  out_path
}

gebco_load_bathy <- function(bbox = STUDY_BBOX, force_stub = FALSE) {
  if (!requireNamespace("terra", quietly = TRUE)) {
    stop("Install terra", call. = FALSE)
  }
  src <- if (isTRUE(force_stub)) NULL else gebco_resolve_bathy_path()
  if (is.null(src)) {
    src <- write_gebco_bathy_stub(bbox = bbox)
  }
  r <- terra::rast(src)
  if (terra::nlyr(r) > 1L) r <- r[[1L]]
  ext <- terra::ext(
    as.numeric(bbox$xmin), as.numeric(bbox$xmax),
    as.numeric(bbox$ymin), as.numeric(bbox$ymax)
  )
  r <- terra::crop(r, ext)
  names(r) <- "gebco_bathy"
  r
}

#' Bathy + slope rasters for SDM (EPSG:4326)
download_gebco_stack <- function(
    layer_names = GEBCO_LAYERS,
    bbox = STUDY_BBOX,
    reference = NULL,
    force_stub = FALSE) {
  dir.create(GEBCO_ENV_DIR, recursive = TRUE, showWarnings = FALSE)

  bathy <- gebco_load_bathy(bbox = bbox, force_stub = force_stub)
  slope <- terra::terrain(bathy, v = "slope", unit = "degrees")
  names(slope) <- "gebco_slope"

  layers <- list(gebco_bathy = bathy, gebco_slope = slope)
  layers <- layers[names(layers) %in% layer_names]
  if (length(layers) == 0L) {
    stop("No GEBCO layers match layer_names", call. = FALSE)
  }

  if (!is.null(reference)) {
    layers <- lapply(layers, function(r) {
      if (!terra::compareGeom(r, reference, stopOnError = FALSE)) {
        terra::resample(r, reference, method = "bilinear")
      } else {
        r
      }
    })
  }

  stack <- Reduce(function(a, b) c(a, b), layers)
  names(stack) <- names(layers)

  for (nm in names(stack)) {
    out_one <- file.path(GEBCO_ENV_DIR, paste0(nm, ".tif"))
    terra::writeRaster(stack[[nm]], out_one, overwrite = TRUE)
  }
  message("GEBCO layers ready: ", paste(names(stack), collapse = ", "))
  stack
}